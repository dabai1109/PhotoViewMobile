import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../models/photo_exif.dart';
import '../models/smb_entry.dart';
import '../models/smb_source.dart';
import '../repositories/smb_repository.dart';

/// 内存缓存与省流统计快照（零手机磁盘持久化占用）
class CacheStats {
  const CacheStats({
    required this.memoryThumbCount,
    required this.memoryThumbBytes,
    required this.memoryOriginalCount,
    required this.memoryOriginalBytes,
    required this.exifFastHits,
    required this.fullDecodeFallbacks,
    required this.estimatedBytesSaved,
  });

  final int memoryThumbCount;
  final int memoryThumbBytes;
  final int memoryOriginalCount;
  final int memoryOriginalBytes;
  final int exifFastHits;
  final int fullDecodeFallbacks;
  final int estimatedBytesSaved;

  int get totalMemoryBytes => memoryThumbBytes + memoryOriginalBytes;

  double get exifFastHitRate {
    final total = exifFastHits + fullDecodeFallbacks;
    if (total == 0) return 0;
    return exifFastHits / total;
  }
}

/// 可取消的并发缩略图请求句柄（滚出视口时立即取消排队任务）
class ThumbnailRequestToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class _InFlightThumbJob {
  _InFlightThumbJob({required this.completer});

  final Completer<Uint8List?> completer;
  final Set<ThumbnailRequestToken> subscribers = <ThumbnailRequestToken>{};

  bool get allCancelled =>
      subscribers.isNotEmpty && subscribers.every((ThumbnailRequestToken t) => t.isCancelled);
}

class _QueuedThumbTask {
  _QueuedThumbTask({
    required this.job,
    required this.run,
    required this.onCancelled,
  });

  final _InFlightThumbJob job;
  final void Function() run;
  final void Function() onCancelled;
}

/// 纯内存零落盘极速照片缓存与并发调度引擎：
/// - 绝不把任何缩略图或原图写入手机磁盘存储（退出/释放即彻底清零）
/// - 缩略图 L1 内存 LRU（默认 60MB / 300 张，同步 0 帧直出）
/// - 原片会话级轻量内存 LRU（默认最多 2 张 / 48MB，退出大图页自动释放）
/// - 多订阅者安全去重：旧瓦片销毁绝不会误杀新瓦片共享的进行中请求（杜绝无故灰块）
/// - 原图查看器高优让路：进入大图立即暂停后台缩略图排队，把 100% 局域网带宽留给当前原图
class PhotoCacheManager {
  PhotoCacheManager({
    this.maxMemoryBytes = 60 * 1024 * 1024,
    this.maxMemoryItems = 300,
    this.maxOriginalMemoryBytes = 48 * 1024 * 1024,
    this.maxOriginalMemoryItems = 2,
    int maxConcurrency = 4,
    Directory? overrideLegacyCacheRoot,
  })  : _maxConcurrency = maxConcurrency.clamp(2, 8),
        _overrideLegacyCacheRoot = overrideLegacyCacheRoot;

  final int maxMemoryBytes;
  final int maxMemoryItems;
  final int maxOriginalMemoryBytes;
  final int maxOriginalMemoryItems;
  final Directory? _overrideLegacyCacheRoot;

  int _maxConcurrency;
  int _activeThumbJobs = 0;
  int _thumbPauseDepth = 0;
  final Queue<_QueuedThumbTask> _pendingThumbQueue = Queue<_QueuedThumbTask>();

  // 缩略图纯内存 LRU
  final LinkedHashMap<String, Uint8List> _memoryThumbs = LinkedHashMap<String, Uint8List>();
  int _currentThumbMemoryBytes = 0;

  // 原图会话级纯内存 LRU（退出大图页即清空，绝不落盘）
  final LinkedHashMap<String, Uint8List> _memoryOriginals = LinkedHashMap<String, Uint8List>();
  int _currentOriginalMemoryBytes = 0;

  final Map<String, _InFlightThumbJob> _inFlightThumbs = <String, _InFlightThumbJob>{};
  final Map<String, Future<Uint8List>> _inFlightOriginals = <String, Future<Uint8List>>{};
  final Map<String, PhotoExif> _memoryExif = <String, PhotoExif>{};

  int _exifFastHits = 0;
  int _fullDecodeFallbacks = 0;
  int _estimatedBytesSaved = 0;

  bool get isThumbnailsPaused => _thumbPauseDepth > 0;

  void updateConcurrency(int maxConcurrency) {
    _maxConcurrency = maxConcurrency.clamp(2, 8);
    _drainQueue();
  }

  /// 进入大图查看器时暂停后台缩略图拉取，将 100% 局域网带宽让给当前原图
  void pauseThumbnails() {
    _thumbPauseDepth++;
  }

  /// 离开大图查看器后恢复缩略图调度队列
  void resumeThumbnails() {
    if (_thumbPauseDepth > 0) {
      _thumbPauseDepth--;
    }
    if (_thumbPauseDepth == 0) {
      _drainQueue();
    }
  }

  /// 启动时清理历史版本可能遗留在手机临时目录的磁盘图片缓存，保证零磁盘残留
  Future<void> purgeLegacyDiskCache() async {
    try {
      final root = _overrideLegacyCacheRoot ?? await getTemporaryDirectory();
      final legacyDir = Directory('${root.path}${Platform.pathSeparator}photoview_cache');
      if (await legacyDir.exists()) {
        await legacyDir.delete(recursive: true);
      }
    } catch (_) {
      // 单元测试或无权限环境静默忽略
    }
  }

  /// 生成唯一且包含文件大小与修改时间的稳定缓存键
  String buildThumbKey(SmbSource source, SmbEntry entry, int maxPixelSize) {
    final raw = '${source.id}|${entry.versionSignature}|$maxPixelSize';
    return sha256.convert(utf8.encode(raw)).toString().substring(0, 32);
  }

  String buildOriginalKey(SmbSource source, SmbEntry entry) {
    final raw = 'orig|${source.id}|${entry.versionSignature}';
    return sha256.convert(utf8.encode(raw)).toString().substring(0, 32);
  }

  /// 缩略图内存同步命中查询（用于 build 阶段 0 帧直出）
  Uint8List? getMemoryThumbnail(String key) {
    final hit = _memoryThumbs.remove(key);
    if (hit != null) {
      _memoryThumbs[key] = hit; // 刷新 LRU 热度
    }
    return hit;
  }

  /// 原图内存同步命中查询（用于大图翻页 0 帧直出）
  Uint8List? getMemoryOriginal(SmbSource source, SmbEntry entry) {
    final key = buildOriginalKey(source, entry);
    final hit = _memoryOriginals.remove(key);
    if (hit != null) {
      _memoryOriginals[key] = hit;
    }
    return hit;
  }

  /// 检查 EXIF 内存缓存
  PhotoExif? getCachedExif(SmbSource source, SmbEntry entry) {
    return _memoryExif['${source.id}|${entry.versionSignature}'];
  }

  /// 读取或拉取 EXIF 元数据（仅读前 192KB，按需触发）
  Future<PhotoExif> loadExif({
    required SmbRepository repository,
    required SmbSource source,
    required SmbEntry entry,
  }) async {
    final key = '${source.id}|${entry.versionSignature}';
    final cached = _memoryExif[key];
    if (cached != null) return cached;

    final fetched = await repository.fetchExif(source, entry: entry);
    _memoryExif[key] = fetched;
    return fetched;
  }

  /// 获取缩略图：纯内存 L1 -> SMB 原生 EXIF 头部切片 / 硬件降采样（零落盘）
  Future<Uint8List?> loadThumbnail({
    required SmbRepository repository,
    required SmbSource source,
    required SmbEntry entry,
    required int maxPixelSize,
    required bool preferExifHeader,
    ThumbnailRequestToken? token,
  }) async {
    final key = buildThumbKey(source, entry, maxPixelSize);

    // 1. 内存秒中
    final memHit = getMemoryThumbnail(key);
    if (memHit != null) return memHit;

    final effectiveToken = token ?? ThumbnailRequestToken();

    // 2. 多订阅者安全合并进行中的相同请求：注册当前 token，避免旧瓦片取消误杀新瓦片
    final existingJob = _inFlightThumbs[key];
    if (existingJob != null) {
      existingJob.subscribers.add(effectiveToken);
      return existingJob.completer.future;
    }

    final completer = Completer<Uint8List?>();
    final job = _InFlightThumbJob(completer: completer);
    job.subscribers.add(effectiveToken);
    _inFlightThumbs[key] = job;

    Future<void> execute() async {
      try {
        if (job.allCancelled) {
          if (!completer.isCompleted) completer.complete(null);
          return;
        }

        final result = await repository.fetchThumbnail(
          source,
          entry: entry,
          maxPixelSize: maxPixelSize,
          preferExifHeader: preferExifHeader,
        );

        if (result.usedExifHeader) {
          _exifFastHits++;
          if (entry.size > result.bytesRead) {
            _estimatedBytesSaved += entry.size - result.bytesRead;
          }
        } else {
          _fullDecodeFallbacks++;
        }

        if (result.bytes.isNotEmpty) {
          _putMemoryThumbnail(key, result.bytes);
          if (!completer.isCompleted) completer.complete(result.bytes);
        } else {
          if (!completer.isCompleted) completer.complete(null);
        }
      } catch (_) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      } finally {
        _inFlightThumbs.remove(key);
      }
    }

    _enqueueThumbJob(
      job,
      execute,
      onCancelled: () {
        _inFlightThumbs.remove(key);
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
    );
    return completer.future;
  }

  /// 零落盘极速读取原图原始字节至内存（走专属原图高速 SMB 通道，不写手机磁盘）
  Future<Uint8List> loadOriginalBytes({
    required SmbRepository repository,
    required SmbSource source,
    required SmbEntry entry,
    String? taskId,
  }) async {
    final key = buildOriginalKey(source, entry);
    final memHit = getMemoryOriginal(source, entry);
    if (memHit != null) return memHit;

    final existing = _inFlightOriginals[key];
    if (existing != null) return existing;

    final future = () async {
      try {
        final bytes = await repository.readOriginalBytes(
          source,
          entry: entry,
          taskId: taskId ?? key,
        );
        if (bytes.isEmpty) {
          throw StateError('原图数据为空');
        }
        _putMemoryOriginal(key, bytes);
        return bytes;
      } finally {
        unawaited(_inFlightOriginals.remove(key));
      }
    }();

    _inFlightOriginals[key] = future;
    return future;
  }

  /// 仅在当前原图渲染完成后，低干扰预加载下一张原图到内存（零落盘、单张限量、绝不抢主图带宽）
  void preloadNextOriginalInMemory({
    required SmbRepository repository,
    required SmbSource source,
    required List<SmbEntry> photos,
    required int currentIndex,
  }) {
    final nextIndex = currentIndex + 1;
    if (nextIndex < 0 || nextIndex >= photos.length) return;
    // 若当前已有其他原图正在下载中，放弃预加载避免抢占原图专属通道
    if (_inFlightOriginals.isNotEmpty) return;

    final nextEntry = photos[nextIndex];
    // 超大单图 (> 24MB) 不做自动预加载，节省内存与局域网流量
    if (nextEntry.size > 24 * 1024 * 1024) return;
    if (getMemoryOriginal(source, nextEntry) != null) return;

    unawaited(
      loadOriginalBytes(
        repository: repository,
        source: source,
        entry: nextEntry,
        taskId: 'preload_${buildOriginalKey(source, nextEntry)}',
      ).catchError((_) => Uint8List(0)),
    );
  }

  /// 计算当前纯内存缓存统计
  CacheStats computeStats() {
    return CacheStats(
      memoryThumbCount: _memoryThumbs.length,
      memoryThumbBytes: _currentThumbMemoryBytes,
      memoryOriginalCount: _memoryOriginals.length,
      memoryOriginalBytes: _currentOriginalMemoryBytes,
      exifFastHits: _exifFastHits,
      fullDecodeFallbacks: _fullDecodeFallbacks,
      estimatedBytesSaved: _estimatedBytesSaved,
    );
  }

  /// 清空全部内存缓存（同时顺便清理可能存在的旧版本磁盘目录）
  Future<void> clearAllCaches() async {
    _memoryThumbs.clear();
    _currentThumbMemoryBytes = 0;
    clearOriginalMemoryCache();
    _memoryExif.clear();
    await purgeLegacyDiskCache();
  }

  /// 退出大图查看器或退后台时立即释放全部原图内存
  void clearOriginalMemoryCache() {
    _memoryOriginals.clear();
    _currentOriginalMemoryBytes = 0;
  }

  /// 收到系统低内存警告时立即释放原图并收缩缩略图内存
  void handleMemoryPressure() {
    clearOriginalMemoryCache();
    while (_memoryThumbs.length > 40) {
      final oldestKey = _memoryThumbs.keys.first;
      final removed = _memoryThumbs.remove(oldestKey);
      if (removed != null) {
        _currentThumbMemoryBytes -= removed.lengthInBytes;
      }
    }
  }

  void _enqueueThumbJob(
    _InFlightThumbJob job,
    Future<void> Function() task, {
    required void Function() onCancelled,
  }) {
    _pendingThumbQueue.add(
      _QueuedThumbTask(
        job: job,
        onCancelled: onCancelled,
        run: () {
          _activeThumbJobs++;
          unawaited(
            task().whenComplete(() {
              _activeThumbJobs--;
              _drainQueue();
            }),
          );
        },
      ),
    );
    _drainQueue();
  }

  void _drainQueue() {
    if (_thumbPauseDepth > 0) return;
    while (_activeThumbJobs < _maxConcurrency && _pendingThumbQueue.isNotEmpty) {
      final next = _pendingThumbQueue.removeFirst();
      if (next.job.allCancelled) {
        next.onCancelled();
        continue;
      }
      next.run();
    }
  }

  void _putMemoryThumbnail(String key, Uint8List bytes) {
    final old = _memoryThumbs.remove(key);
    if (old != null) {
      _currentThumbMemoryBytes -= old.lengthInBytes;
    }
    _memoryThumbs[key] = bytes;
    _currentThumbMemoryBytes += bytes.lengthInBytes;

    while ((_currentThumbMemoryBytes > maxMemoryBytes ||
            _memoryThumbs.length > maxMemoryItems) &&
        _memoryThumbs.length > 1) {
      final oldestKey = _memoryThumbs.keys.first;
      final removed = _memoryThumbs.remove(oldestKey);
      if (removed != null) {
        _currentThumbMemoryBytes -= removed.lengthInBytes;
      }
    }
  }

  void _putMemoryOriginal(String key, Uint8List bytes) {
    final old = _memoryOriginals.remove(key);
    if (old != null) {
      _currentOriginalMemoryBytes -= old.lengthInBytes;
    }
    _memoryOriginals[key] = bytes;
    _currentOriginalMemoryBytes += bytes.lengthInBytes;

    while ((_currentOriginalMemoryBytes > maxOriginalMemoryBytes ||
            _memoryOriginals.length > maxOriginalMemoryItems) &&
        _memoryOriginals.length > 1) {
      final oldestKey = _memoryOriginals.keys.first;
      final removed = _memoryOriginals.remove(oldestKey);
      if (removed != null) {
        _currentOriginalMemoryBytes -= removed.lengthInBytes;
      }
    }
  }
}
