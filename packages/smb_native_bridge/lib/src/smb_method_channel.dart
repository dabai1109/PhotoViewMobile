import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'models.dart';

/// 原生 SMB2/3、ImageIO 极速缩略图、无损相册保存与 Keychain 桥接客户端
class SmbNativeBridge {
  SmbNativeBridge._();

  static final SmbNativeBridge instance = SmbNativeBridge._();

  static const MethodChannel _channel = MethodChannel('com.photoview/smb_bridge');
  static const EventChannel _progressChannel = EventChannel('com.photoview/smb_progress');

  Stream<NativeDownloadProgress>? _progressStream;

  /// 下载进度广播流
  Stream<NativeDownloadProgress> get downloadProgressStream {
    _progressStream ??= _progressChannel.receiveBroadcastStream().map((Object? event) {
      if (event is Map<Object?, Object?>) {
        return NativeDownloadProgress.fromMap(event);
      }
      return const NativeDownloadProgress(taskId: '', bytesReceived: 0, totalBytes: 0);
    });
    return _progressStream!;
  }

  /// 扫描局域网中的 SMB 主机（Bonjour _smb._tcp + 子网 445 并发探测）
  Future<List<NativeDiscoveredHost>> discoverHosts({int timeoutMs = 2500}) async {
    final List<Object?>? result = await _channel.invokeListMethod<Object?>(
      'discoverHosts',
      <String, Object?>{'timeoutMs': timeoutMs},
    );
    if (result == null) return const <NativeDiscoveredHost>[];
    return result
        .whereType<Map<Object?, Object?>>()
        .map(NativeDiscoveredHost.fromMap)
        .toList(growable: false);
  }

  /// 列出指定 Windows/SMB 主机的可见共享目录
  Future<List<NativeSmbShare>> listShares(NativeSmbConfig config) async {
    final List<Object?>? result = await _channel.invokeListMethod<Object?>(
      'listShares',
      <String, Object?>{'config': config.toMap()},
    );
    if (result == null) return const <NativeSmbShare>[];
    return result
        .whereType<Map<Object?, Object?>>()
        .map(NativeSmbShare.fromMap)
        .toList(growable: false);
  }

  /// 测试连接共享是否可达
  Future<bool> testConnection(NativeSmbConfig config) async {
    final bool? ok = await _channel.invokeMethod<bool>(
      'testConnection',
      <String, Object?>{'config': config.toMap()},
    );
    return ok ?? false;
  }

  /// 列出共享内指定目录的内容
  Future<List<NativeSmbEntry>> listDirectory(
    NativeSmbConfig config, {
    String path = '',
  }) async {
    final List<Object?>? result = await _channel.invokeListMethod<Object?>(
      'listDirectory',
      <String, Object?>{
        'config': config.toMap(),
        'path': path,
      },
    );
    if (result == null) return const <NativeSmbEntry>[];
    return result
        .whereType<Map<Object?, Object?>>()
        .map(NativeSmbEntry.fromMap)
        .toList(growable: false);
  }

  /// 极速提取缩略图：优先 SMB Range Read 头部 128KB 提取 EXIF 缩略图，无则原生硬解降采样
  Future<NativeThumbnailResult> fetchThumbnail(
    NativeSmbConfig config, {
    required String path,
    int maxPixelSize = 420,
    int quality = 82,
    bool preferExifHeader = true,
  }) async {
    final Map<Object?, Object?>? result =
        await _channel.invokeMapMethod<Object?, Object?>(
      'fetchThumbnail',
      <String, Object?>{
        'config': config.toMap(),
        'path': path,
        'maxPixelSize': maxPixelSize,
        'quality': quality,
        'preferExifHeader': preferExifHeader,
      },
    );
    if (result == null) {
      throw PlatformException(
        code: 'EMPTY_THUMBNAIL',
        message: '原生层未返回缩略图数据',
      );
    }
    return NativeThumbnailResult.fromMap(result);
  }

  /// 仅读取文件头部解析完整 EXIF 元数据（无需等待整张原片下载）
  Future<Map<String, Object?>> fetchExif(
    NativeSmbConfig config, {
    required String path,
  }) async {
    final Map<Object?, Object?>? result =
        await _channel.invokeMapMethod<Object?, Object?>(
      'fetchExif',
      <String, Object?>{
        'config': config.toMap(),
        'path': path,
      },
    );
    if (result == null) return const <String, Object?>{};
    return result.map(
      (Object? key, Object? value) => MapEntry<String, Object?>(key.toString(), value),
    );
  }

  /// 零落盘极速流式读取远程原图原始字节至内存（走专属高速 SMB 通道，支持实时进度与随时取消）
  Future<Uint8List> readFileBytes(
    NativeSmbConfig config, {
    required String remotePath,
    required String taskId,
  }) async {
    final Uint8List? bytes = await _channel.invokeMethod<Uint8List>(
      'readFileBytes',
      <String, Object?>{
        'config': config.toMap(),
        'remotePath': remotePath,
        'taskId': taskId,
      },
    );
    if (bytes == null || bytes.isEmpty) {
      throw PlatformException(
        code: 'EMPTY_ORIGINAL',
        message: '原生层未返回原图数据',
      );
    }
    return bytes;
  }

  /// 将远程原片流式下载到本地文件路径（支持进度流与取消）
  Future<void> downloadToFile(
    NativeSmbConfig config, {
    required String remotePath,
    required String localFilePath,
    required String taskId,
  }) async {
    await _channel.invokeMethod<void>(
      'downloadToFile',
      <String, Object?>{
        'config': config.toMap(),
        'remotePath': remotePath,
        'localFilePath': localFilePath,
        'taskId': taskId,
      },
    );
  }

  /// 取消正在进行的原片下载任务
  Future<void> cancelDownload(String taskId) async {
    await _channel.invokeMethod<void>(
      'cancelDownload',
      <String, Object?>{'taskId': taskId},
    );
  }

  /// 将内存中的原片原始字节无损写入系统相册（全程零磁盘临时文件，100% 保留原始格式与 EXIF）
  Future<void> saveOriginalBytesToGallery({
    required Uint8List bytes,
    required String fileName,
    int? creationTimestampMs,
  }) async {
    await _channel.invokeMethod<void>(
      'saveOriginalBytesToGallery',
      <String, Object?>{
        'bytes': bytes,
        'fileName': fileName,
        'creationTimestampMs': creationTimestampMs,
      },
    );
  }

  /// 直接将远程原片流式拉取并无损写入系统相册（原生层用完即删瞬时文件，手机零缓存残留）
  Future<void> saveRemoteOriginalToGallery(
    NativeSmbConfig config, {
    required String remotePath,
    required String fileName,
    required String taskId,
    int? creationTimestampMs,
  }) async {
    await _channel.invokeMethod<void>(
      'saveRemoteOriginalToGallery',
      <String, Object?>{
        'config': config.toMap(),
        'remotePath': remotePath,
        'fileName': fileName,
        'taskId': taskId,
        'creationTimestampMs': creationTimestampMs,
      },
    );
  }

  /// 将已下载到本地的原片无损写入系统相册（iOS PHPhotoLibrary / Android MediaStore）
  /// 100% 保留原始格式、EXIF、拍摄时间与色彩配置
  Future<void> saveOriginalToGallery({
    required String localFilePath,
    required String fileName,
    int? creationTimestampMs,
  }) async {
    await _channel.invokeMethod<void>(
      'saveOriginalToGallery',
      <String, Object?>{
        'localFilePath': localFilePath,
        'fileName': fileName,
        'creationTimestampMs': creationTimestampMs,
      },
    );
  }

  /// 断开并释放指定主机的连接池会话
  Future<void> disconnectAll() async {
    await _channel.invokeMethod<void>('disconnectAll');
  }

  // ==================== 原生安全凭据存储（iOS Keychain / Android Keystore） ====================

  Future<void> writeSecret({required String key, required String value}) async {
    await _channel.invokeMethod<void>(
      'writeSecret',
      <String, Object?>{'key': key, 'value': value},
    );
  }

  Future<String?> readSecret({required String key}) async {
    return _channel.invokeMethod<String>(
      'readSecret',
      <String, Object?>{'key': key},
    );
  }

  Future<void> deleteSecret({required String key}) async {
    await _channel.invokeMethod<void>(
      'deleteSecret',
      <String, Object?>{'key': key},
    );
  }
}
