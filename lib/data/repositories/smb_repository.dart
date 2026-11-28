import 'dart:async';
import 'dart:typed_data';

import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../models/discovered_host.dart';
import '../models/photo_exif.dart';
import '../models/smb_entry.dart';
import '../models/smb_source.dart';

/// 缩略图获取返回对象
class ThumbnailFetchResult {
  const ThumbnailFetchResult({
    required this.bytes,
    required this.usedExifHeader,
    this.bytesRead = 0,
  });

  final Uint8List bytes;
  final bool usedExifHeader;
  final int bytesRead;
}

/// SMB 照片仓储抽象层（屏蔽原生 SMB2 桥接与本地演示模式的差异）
abstract class SmbRepository {
  Stream<NativeDownloadProgress> get downloadProgressStream;

  Future<List<DiscoveredHost>> discoverHosts({int timeoutMs = 2600});

  Future<List<SmbShareInfo>> listShares({
    required String host,
    int port = 445,
    String username = '',
    String password = '',
    String domain = '',
    bool isGuest = false,
  });

  Future<bool> testConnection(SmbSource source, {String? overridePassword});

  Future<List<SmbEntry>> listDirectory(SmbSource source, {String path = ''});

  Future<ThumbnailFetchResult> fetchThumbnail(
    SmbSource source, {
    required SmbEntry entry,
    int maxPixelSize = 420,
    int quality = 82,
    bool preferExifHeader = true,
  });

  Future<PhotoExif> fetchExif(SmbSource source, {required SmbEntry entry});

  Future<void> downloadOriginalToFile(
    SmbSource source, {
    required SmbEntry entry,
    required String localFilePath,
    required String taskId,
  });

  Future<void> cancelDownload(String taskId);

  Future<void> saveOriginalToGallery({
    required String localFilePath,
    required String fileName,
    int? creationTimestampMs,
  });

  Future<void> disconnectAll();
}
