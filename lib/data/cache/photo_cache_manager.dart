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

/// 缓存统计快照
class CacheStats {
  const CacheStats({
    required this.memoryThumbCount,
    required this.memoryBytes,
    required this.diskThumbCount,
    required this.diskThumbBytes,
    required this.diskOriginalCount,
    required this.diskOriginalBytes,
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
  final int exifFastHits;
  final int fullDecodeFallbacks;
  final int estimatedBytesSaved;

  int get totalDiskBytes => diskThumbBytes + diskOriginalBytes;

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

class _QueuedTask {
  _QueuedTask({
    required this.token,
    required this.run,
    required this.onCancelled,
  });

  final ThumbnailRequestToken token;
  final void Function() run;
  final void Function() onCancelled;
}

/// 极速照片二级缓存与并发调度引擎：
/// - L1：内存 LRU 缩略图缓存（默认 80MB / 400 张，同步 0 帧闪烁命中）
/// - L2：磁盘持久化缩略图缓存（SHA-256 指纹校验，支持修改自动失效）
/// - 原片临时盘缓存：最多保留最近 16 张原片，支持大图前后预加载与 0 秒无损保存到相册
/// - 调度器：受控并发池 + 同键去重合并 + 离屏快速取消排队任务
class PhotoCacheManager {
  PhotoCacheManager({
    this.maxMemoryBytes = 80 * 1024 * 1024,
    this.maxMemoryItems = 400,
    this.maxCachedOriginals = 16,
    int maxConcurrency = 6,
    Directory? overrideCacheRoot,
    this.enableDiskCache = true,
  })  : _maxConcurrency = maxConcurrency.clamp(2, 12),
        _overrideCacheRoot = overrideCacheRoot;

  final int maxMemoryBytes;
  final int maxMemoryItems;
  final int maxCachedOriginals;
  final Directory? _overrideCacheRoot;
  final bool enableDiskCache;

  int _maxConcurrency;
  int _activeThumbJobs = 0;
  final Queue<_QueuedTask> _pendingThumbQueue = Queue<_QueuedTask>();

  final LinkedHashMap<String, Uint8List> _memoryThumbs = LinkedHashMap<String, Uint8List>();
  int _currentMemoryBytes = 0;

  final Map<String, Future<Uint8List?>> _inFlightThumbs = <String, Future<Uint8List?>>{};
  final Map<String, Future<File>> _inFlightOriginals = <String, Future<File>>{};
  final Map<String, PhotoExif> _memoryExif = <String, PhotoExif>{};

  Directory? _thumbsDir;
  Directory? _originalsDir;
  bool _dirsReady = false;

  int _exifFastHits = 0;
  int _fullDecodeFallbacks = 0;
  int _estimatedBytesSaved = 0;

  void updateConcurrency(int maxConcurrency) {
    _maxConcurrency = maxConcurrency.clamp(2, 12);
    _drainQueue();
  }

  Future<void> _ensureDirs() async {
    if (_dirsReady) return;
    final root = _overrideCacheRoot ?? await getTemporaryDirectory();
    _thumbsDir = Directory('${root.path}${Platform.pathSeparator}photoview_cache${Platform.pathSeparator}thumbs');
    _originalsDir = Directory('${root.path}${Platform.pathSeparator}photoview_cache${Platform.pathSeparator}originals');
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

  /// 读取或拉取 EXIF 元数据（仅读前 192KB，无需等原图下完）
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

  /// 获取缩略图：L1 内存 -> L2 磁盘 -> SMB 原生 EXIF 头部切片 / 硬件降采样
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

    // 2. 合并进行中的相同请求
    final inFlight = _inFlightThumbs[key];
    if (inFlight != null) return inFlight;

    final completer = Completer<Uint8List?>();
    _inFlightThumbs[key] = completer.future;

    Future<void> execute() async {
      try {
        if (token?.isCancelled ?? false) {
          completer.complete(null);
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
              completer.complete(diskBytes);
              return;
            }
          }
        }

        if (token?.isCancelled ?? false) {
          completer.complete(null);
          return;
        }

        // 4. 远端 SMB 原生极速拉取（优先 EXIF 128KB 头部切片）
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
          if (diskFile != null) {
            unawaited(_writeBytesSafely(diskFile, result.bytes));
          }
          completer.complete(result.bytes);
        } else {
          completer.complete(null);
        }
      } catch (_) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      } finally {
        unawaited(_inFlightThumbs.remove(key));
      }
    }

    _enqueueThumbJob(
      token ?? ThumbnailRequestToken(),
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

  /// 拉取原片到本地缓存目录（支持多处共享同一下载任务、实时进度通知与预加载）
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
      // 更新访问时间用于 LRU 保留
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
        unawaited(_trimOriginalsLru());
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

  /// 大图查看器智能预加载前后相邻原片（后台低干扰拉取，出错静默忽略）
  void preloadAdjacentOriginals({
    required SmbRepository repository,
    required SmbSource source,
    required List<SmbEntry> photos,
    required int currentIndex,
    int radius = 2,
  }) {
    if (photos.isEmpty) return;
    final indices = <int>[];
    for (int offset = 1; offset <= radius; offset++) {
      if (currentIndex + offset < photos.length) {
        indices.add(currentIndex + offset);
      }
      if (currentIndex - offset >= 0) {
        indices.add(currentIndex - offset);
      }
    }

    for (final idx in indices) {
      final entry = photos[idx];
      unawaited(
        loadOriginalFile(
          repository: repository,
          source: source,
          entry: entry,
        ).catchError((_) => _originalFileFor(source, entry)),
      );
    }
  }

  /// 计算当前内存与磁盘缓存统计
  Future<CacheStats> computeStats() async {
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
      exifFastHits: _exifFastHits,
      fullDecodeFallbacks: _fullDecodeFallbacks,
      estimatedBytesSaved: _estimatedBytesSaved,
    );
  }

  /// 清空全部缓存（内存 + 磁盘缩略图 + 原片临时缓存）
  Future<void> clearAllCaches() async {
    _memoryThumbs.clear();
    _currentMemoryBytes = 0;
    _memoryExif.clear();

    await _ensureDirs();
    await _clearDir(_thumbsDir!);
    await _clearDir(_originalsDir!);
  }

  /// 仅清理原片临时缓存（保留缩略图缓存让二次进文件夹依然秒开）
  Future<void> clearOriginalCacheOnly() async {
    await _ensureDirs();
    await _clearDir(_originalsDir!);
  }

  File _originalFileFor(SmbSource source, SmbEntry entry) {
    final key = buildOriginalKey(source, entry);
    final ext = MediaFormats.extractExtension(entry.name);
    final suffix = ext.isEmpty ? 'img' : ext;
    return File('${_originalsDir!.path}${Platform.pathSeparator}$key.$suffix');
  }

  void _enqueueThumbJob(
    ThumbnailRequestToken token,
    Future<void> Function() task, {
    required void Function() onCancelled,
  }) {
    _pendingThumbQueue.add(
      _QueuedTask(
        token: token,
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
    while (_activeThumbJobs < _maxConcurrency && _pendingThumbQueue.isNotEmpty) {
      final next = _pendingThumbQueue.removeFirst();
      if (next.token.isCancelled) {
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

  Future<void> _writeBytesSafely(File file, Uint8List bytes) async {
    try {
      await file.writeAsBytes(bytes, flush: false);
    } catch (_) {
      // 磁盘写缓存失败不影响展示
    }
  }

  Future<void> _trimOriginalsLru() async {
    try {
      final files = <File>[];
      await for (final entity in _originalsDir!.list()) {
        if (entity is File && !entity.path.endsWith('.part')) {
          files.add(entity);
        }
      }
      if (files.length <= maxCachedOriginals) return;
      final withStats = <(File, DateTime)>[];
      for (final f in files) {
        final stat = await f.stat();
        withStats.add((f, stat.modified));
      }
      withStats.sort((a, b) => b.$2.compareTo(a.$2));
      for (int i = maxCachedOriginals; i < withStats.length; i++) {
        await withStats[i].$1.delete();
      }
    } catch (_) {
      // 忽略后台清理竞态
    }
  }

  Future<(int, int)> _measureDir(Directory dir) async {
    int count = 0;
    int bytes = 0;
    if (!await dir.exists()) return (0, 0);
    await for (final entity in dir.list()) {
      if (entity is File) {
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
