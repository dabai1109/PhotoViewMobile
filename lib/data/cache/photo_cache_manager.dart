import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/constants/media_formats.dart';
import '../models/photo_exif.dart';
import '../models/smb_entry.dart';
import '../models/smb_source.dart';
import '../repositories/smb_repository.dart';

/// 缓存统计快照（包含本地磁盘 1 GB 硬上限配额信息）
class CacheStats {
  const CacheStats({
    required this.memoryThumbCount,
    required this.memoryBytes,
    required this.diskThumbCount,
    required this.diskThumbBytes,
    required this.diskOriginalCount,
    required this.diskOriginalBytes,
    required this.maxDiskBytes,
    required this.exifFastHits,
    required this.fullDecodeFallbacks,
    required this.estimatedBytesSaved,
  });

  final int memoryThumbCount;
  final int memoryBytes;
  final int diskThumbCount;
  final int diskThumbBytes;
  final int diskOriginalCount;
  final int diskOriginalBytes;
  final int maxDiskBytes;
  final int exifFastHits;
  final int fullDecodeFallbacks;
  final int estimatedBytesSaved;

  int get totalDiskBytes => diskThumbBytes + diskOriginalBytes;

  double get diskUsageRatio {
    if (maxDiskBytes <= 0) return 0;
    return (totalDiskBytes / maxDiskBytes).clamp(0.0, 1.0);
  }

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
      subscribers.isNotEmpty &&
      subscribers.every((ThumbnailRequestToken t) => t.isCancelled);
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

class _DiskCacheItem {
  const _DiskCacheItem({
    required this.file,
    required this.size,
    required this.modified,
    required this.isOriginal,
  });

  final File file;
  final int size;
  final DateTime modified;
  final bool isOriginal;
}

/// 极速照片二级缓存与并发调度引擎（本地磁盘总缓存严格上限 1 GB）：
/// - L1：内存 LRU 缩略图缓存（默认 80MB / 400 张，同步 0 帧闪烁直出）
/// - L2：本地磁盘缩略图与原片缓存（总容量硬上限 1 GB，超限按 LRU 自动淘汰，优先清理旧原片）
/// - 多订阅者安全去重：旧瓦片销毁不会误杀新瓦片共享的进行中请求
/// - 原图高优让路：进入大图查看器立即暂停后台缩略图排队，退出后自动恢复
class PhotoCacheManager {
  PhotoCacheManager({
    this.maxMemoryBytes = 80 * 1024 * 1024,
    this.maxMemoryItems = 400,
    this.maxDiskBytes = 1024 * 1024 * 1024, // 严格 1 GB 本地缓存总上限
    int maxConcurrency = 4,
    Directory? overrideCacheRoot,
    this.enableDiskCache = true,
  })  : _maxConcurrency = maxConcurrency.clamp(2, 8),
        _overrideCacheRoot = overrideCacheRoot;

  final int maxMemoryBytes;
  final int maxMemoryItems;
  final int maxDiskBytes;
  final Directory? _overrideCacheRoot;
  final bool enableDiskCache;

  int _maxConcurrency;
  int _activeThumbJobs = 0;
  int _thumbPauseDepth = 0;
  final Queue<_QueuedThumbTask> _pendingThumbQueue = Queue<_QueuedThumbTask>();

  final LinkedHashMap<String, Uint8List> _memoryThumbs = LinkedHashMap<String, Uint8List>();
  int _currentMemoryBytes = 0;

  final Map<String, _InFlightThumbJob> _inFlightThumbs = <String, _InFlightThumbJob>{};
  final Map<String, Future<File>> _inFlightOriginals = <String, Future<File>>{};
  final Map<String, PhotoExif> _memoryExif = <String, PhotoExif>{};

  Directory? _thumbsDir;
  Directory? _originalsDir;
  bool _dirsReady = false;
  bool _quotaRunning = false;
  Timer? _quotaDebounceTimer;

  int _exifFastHits = 0;
  int _fullDecodeFallbacks = 0;
  int _estimatedBytesSaved = 0;
  String? _lastThumbnailError;

  bool get isThumbnailsPaused => _thumbPauseDepth > 0;
  String? get lastThumbnailError => _lastThumbnailError;

  void updateConcurrency(int maxConcurrency) {
    _maxConcurrency = maxConcurrency.clamp(2, 8);
    _drainQueue();
  }

  /// 进入大图查看器时暂停后台缩略图拉取，将局域网带宽优先留给当前原图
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

  Future<void> _ensureDirs() async {
    if (_dirsReady) return;
    final root = _overrideCacheRoot ?? await getTemporaryDirectory();
    _thumbsDir = Directory(
      '${root.path}${Platform.pathSeparator}photoview_cache${Platform.pathSeparator}thumbs',
    );
    _originalsDir = Directory(
      '${root.path}${Platform.pathSeparator}photoview_cache${Platform.pathSeparator}originals',
    );
    await _thumbsDir!.create(recursive: true);
    await _originalsDir!.create(recursive: true);
    _dirsReady = true;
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

  /// L1 内存同步命中查询（用于 build 阶段 0 帧直出）
  Uint8List? getMemoryThumbnail(String key) {
    final hit = _memoryThumbs.remove(key);
    if (hit != null) {
      _memoryThumbs[key] = hit; // 刷新 LRU 热度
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

  /// 获取缩略图：L1 内存 -> L2 本地磁盘(<=1GB配额) -> SMB 原生 EXIF 头部切片 / 硬件降采样
  Future<Uint8List?> loadThumbnail({
    required SmbRepository repository,
    required SmbSource source,
    required SmbEntry entry,
    required int maxPixelSize,
    required bool preferExifHeader,
    ThumbnailRequestToken? token,
  }) async {
    final key = buildThumbKey(source, entry, maxPixelSize);

    // 1. L1 内存秒中
    final memHit = getMemoryThumbnail(key);
    if (memHit != null) return memHit;

    final effectiveToken = token ?? ThumbnailRequestToken();

    // 2. 多订阅者安全合并进行中的相同请求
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

        File? diskFile;
        if (enableDiskCache) {
          await _ensureDirs();
          diskFile = File('${_thumbsDir!.path}${Platform.pathSeparator}$key.jpg');

          // 3. L2 磁盘持久化命中
          if (await diskFile.exists()) {
            final diskBytes = await diskFile.readAsBytes();
            if (diskBytes.isNotEmpty) {
              _putMemoryThumbnail(key, diskBytes);
              unawaited(diskFile.setLastModified(DateTime.now()).catchError((_) => diskFile!));
              if (!completer.isCompleted) completer.complete(diskBytes);
              return;
            }
          }
        }

        if (job.allCancelled) {
          if (!completer.isCompleted) completer.complete(null);
          return;
        }

        // 4. 远端 SMB 原生极速拉取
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
          _lastThumbnailError = null;
          _putMemoryThumbnail(key, result.bytes);
          if (diskFile != null) {
            unawaited(_writeThumbAndScheduleQuota(diskFile, result.bytes));
          }
          if (!completer.isCompleted) completer.complete(result.bytes);
        } else {
          _lastThumbnailError = '缩略图返回空数据';
          if (!completer.isCompleted) completer.complete(null);
        }
      } catch (e) {
        _lastThumbnailError = e.toString();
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

  /// 检查某张原片是否已在本地原片缓存中（命中则大图秒开、保存相册 0 秒完成）
  Future<File?> getCachedOriginalFile(SmbSource source, SmbEntry entry) async {
    await _ensureDirs();
    final file = _originalFileFor(source, entry);
    if (await file.exists()) {
      final len = await file.length();
      if (len > 0) return file;
    }
    return null;
  }

  /// 拉取原片到本地缓存目录（走原生专属原图通道，落盘后自动执行 1 GB 配额 LRU 管控）
  Future<File> loadOriginalFile({
    required SmbRepository repository,
    required SmbSource source,
    required SmbEntry entry,
    String? taskId,
  }) async {
    await _ensureDirs();
    final key = buildOriginalKey(source, entry);
    final targetFile = _originalFileFor(source, entry);

    if (await targetFile.exists() && await targetFile.length() > 0) {
      unawaited(targetFile.setLastModified(DateTime.now()).catchError((_) => targetFile));
      return targetFile;
    }

    final existing = _inFlightOriginals[key];
    if (existing != null) return existing;

    final future = () async {
      final tempPath = '${targetFile.path}.part';
      try {
        await repository.downloadOriginalToFile(
          source,
          entry: entry,
          localFilePath: tempPath,
          taskId: taskId ?? key,
        );
        final tempFile = File(tempPath);
        if (await targetFile.exists()) {
          await targetFile.delete();
        }
        final finalFile = await tempFile.rename(targetFile.path);
        // 原片写入后立即校验 1 GB 磁盘总配额
        unawaited(enforceDiskQuota(keepPaths: <String>{finalFile.path}));
        return finalFile;
      } catch (e) {
        final partial = File(tempPath);
        if (await partial.exists()) {
          unawaited(partial.delete().catchError((_) => partial));
        }
        rethrow;
      } finally {
        unawaited(_inFlightOriginals.remove(key));
      }
    }();

    _inFlightOriginals[key] = future;
    return future;
  }

  /// 仅在当前原图渲染完成后，低干扰预加载下一张原片至本地 1 GB 缓存（返回可取消的 taskId，滑走时可立刻中断）
  String? preloadNextOriginal({
    required SmbRepository repository,
    required SmbSource source,
    required List<SmbEntry> photos,
    required int currentIndex,
  }) {
    final nextIndex = currentIndex + 1;
    if (nextIndex < 0 || nextIndex >= photos.length) return null;
    if (_inFlightOriginals.isNotEmpty) return null;

    final nextEntry = photos[nextIndex];
    final taskId = 'preload_${buildOriginalKey(source, nextEntry)}';
    unawaited(
      loadOriginalFile(
        repository: repository,
        source: source,
        entry: nextEntry,
        taskId: taskId,
      ).catchError((_) => _originalFileFor(source, nextEntry)),
    );
    return taskId;
  }

  /// 强制执行本地磁盘缓存总配额限制（严格不超过 maxDiskBytes，默认 1 GB）
  /// 超限时按 LRU（最久未访问优先）淘汰至上限的 85%，优先淘汰占空间大的旧原片，再淘汰最旧缩略图
  Future<void> enforceDiskQuota({Set<String> keepPaths = const <String>{}}) async {
    if (!enableDiskCache || maxDiskBytes <= 0) return;
    if (_quotaRunning) return;
    _quotaRunning = true;
    try {
      await _ensureDirs();
      final items = <_DiskCacheItem>[];
      int totalBytes = 0;

      Future<void> scanDir(Directory dir, {required bool isOriginal}) async {
        if (!await dir.exists()) return;
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          if (entity.path.endsWith('.part')) continue;
          try {
            final stat = await entity.stat();
            totalBytes += stat.size;
            items.add(
              _DiskCacheItem(
                file: entity,
                size: stat.size,
                modified: stat.modified,
                isOriginal: isOriginal,
              ),
            );
          } catch (_) {
            // 忽略并发删除
          }
        }
      }

      await scanDir(_originalsDir!, isOriginal: true);
      await scanDir(_thumbsDir!, isOriginal: false);

      if (totalBytes <= maxDiskBytes) return;

      final targetBytes = (maxDiskBytes * 0.85).round();

      // 优先淘汰最久未访问的原片，再淘汰最久未访问的缩略图
      items.sort((_DiskCacheItem a, _DiskCacheItem b) {
        if (a.isOriginal != b.isOriginal) {
          return a.isOriginal ? -1 : 1;
        }
        return a.modified.compareTo(b.modified);
      });

      for (final item in items) {
        if (totalBytes <= targetBytes) break;
        if (keepPaths.contains(item.file.path)) continue;
        try {
          await item.file.delete();
          totalBytes -= item.size;
        } catch (_) {
          // 忽略删除竞态
        }
      }
    } finally {
      _quotaRunning = false;
    }
  }

  /// 计算当前内存与磁盘缓存统计
  Future<CacheStats> computeStats() async {
    if (!enableDiskCache) {
      return CacheStats(
        memoryThumbCount: _memoryThumbs.length,
        memoryBytes: _currentMemoryBytes,
        diskThumbCount: 0,
        diskThumbBytes: 0,
        diskOriginalCount: 0,
        diskOriginalBytes: 0,
        maxDiskBytes: maxDiskBytes,
        exifFastHits: _exifFastHits,
        fullDecodeFallbacks: _fullDecodeFallbacks,
        estimatedBytesSaved: _estimatedBytesSaved,
      );
    }
    await _ensureDirs();
    final thumbStat = await _measureDir(_thumbsDir!);
    final origStat = await _measureDir(_originalsDir!);
    return CacheStats(
      memoryThumbCount: _memoryThumbs.length,
      memoryBytes: _currentMemoryBytes,
      diskThumbCount: thumbStat.$1,
      diskThumbBytes: thumbStat.$2,
      diskOriginalCount: origStat.$1,
      diskOriginalBytes: origStat.$2,
      maxDiskBytes: maxDiskBytes,
      exifFastHits: _exifFastHits,
      fullDecodeFallbacks: _fullDecodeFallbacks,
      estimatedBytesSaved: _estimatedBytesSaved,
    );
  }

  /// 清空全部缓存（内存 + 磁盘缩略图 + 原片缓存）
  Future<void> clearAllCaches() async {
    _memoryThumbs.clear();
    _currentMemoryBytes = 0;
    _memoryExif.clear();

    if (enableDiskCache) {
      await _ensureDirs();
      await _clearDir(_thumbsDir!);
      await _clearDir(_originalsDir!);
    }
  }

  /// 仅清理原片缓存（保留缩略图缓存让二次进文件夹依然秒开）
  Future<void> clearOriginalCacheOnly() async {
    if (!enableDiskCache) return;
    await _ensureDirs();
    await _clearDir(_originalsDir!);
  }

  /// 收到系统低内存警告时收缩内存缩略图 LRU（不影响本地磁盘缓存）
  void handleMemoryPressure() {
    while (_memoryThumbs.length > 40) {
      final oldestKey = _memoryThumbs.keys.first;
      final removed = _memoryThumbs.remove(oldestKey);
      if (removed != null) {
        _currentMemoryBytes -= removed.lengthInBytes;
      }
    }
  }

  File _originalFileFor(SmbSource source, SmbEntry entry) {
    final key = buildOriginalKey(source, entry);
    final ext = MediaFormats.extractExtension(entry.name);
    final suffix = ext.isEmpty ? 'img' : ext;
    return File('${_originalsDir!.path}${Platform.pathSeparator}$key.$suffix');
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
      _currentMemoryBytes -= old.lengthInBytes;
    }
    _memoryThumbs[key] = bytes;
    _currentMemoryBytes += bytes.lengthInBytes;

    while ((_currentMemoryBytes > maxMemoryBytes || _memoryThumbs.length > maxMemoryItems) &&
        _memoryThumbs.length > 1) {
      final oldestKey = _memoryThumbs.keys.first;
      final removed = _memoryThumbs.remove(oldestKey);
      if (removed != null) {
        _currentMemoryBytes -= removed.lengthInBytes;
      }
    }
  }

  Future<void> _writeThumbAndScheduleQuota(File file, Uint8List bytes) async {
    try {
      await file.writeAsBytes(bytes, flush: false);
      _quotaDebounceTimer?.cancel();
      _quotaDebounceTimer = Timer(const Duration(seconds: 2), () {
        unawaited(enforceDiskQuota());
      });
    } catch (_) {
      // 磁盘写缓存失败不影响展示
    }
  }

  Future<(int, int)> _measureDir(Directory dir) async {
    int count = 0;
    int bytes = 0;
    if (!await dir.exists()) return (0, 0);
    await for (final entity in dir.list()) {
      if (entity is File && !entity.path.endsWith('.part')) {
        count++;
        bytes += await entity.length();
      }
    }
    return (count, bytes);
  }

  Future<void> _clearDir(Directory dir) async {
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      try {
        await entity.delete(recursive: true);
      } catch (_) {}
    }
  }
}
