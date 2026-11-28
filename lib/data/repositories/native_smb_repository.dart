import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../models/discovered_host.dart';
import '../models/photo_exif.dart';
import '../models/smb_entry.dart';
import '../models/smb_source.dart';
import 'smb_repository.dart';
import 'source_store.dart';

/// 真实 SMB2/3 原生仓储（自动从 Keychain 注入密码，对接 iOS AMSMB2 / Android smbj）
class NativeSmbRepository implements SmbRepository {
  NativeSmbRepository({
    required SourceStore sourceStore,
    SmbNativeBridge? bridge,
  })  : _sourceStore = sourceStore,
        _bridge = bridge ?? SmbNativeBridge.instance;

  final SourceStore _sourceStore;
  final SmbNativeBridge _bridge;

  @override
  Stream<NativeDownloadProgress> get downloadProgressStream =>
      _bridge.downloadProgressStream;

  @override
  Future<List<DiscoveredHost>> discoverHosts({int timeoutMs = 2600}) async {
    try {
      final hosts = await _bridge.discoverHosts(timeoutMs: timeoutMs);
      return hosts
          .map(
            (NativeDiscoveredHost h) => DiscoveredHost(
              host: h.host,
              displayName: h.displayName,
              port: h.port,
              source: h.source,
            ),
          )
          .toList(growable: false);
    } on MissingPluginException {
      return const <DiscoveredHost>[];
    }
  }

  @override
  Future<List<SmbShareInfo>> listShares({
    required String host,
    int port = 445,
    String username = '',
    String password = '',
    String domain = '',
    bool isGuest = false,
  }) async {
    final shares = await _bridge.listShares(
      NativeSmbConfig(
        host: host,
        port: port,
        username: username,
        password: password,
        domain: domain,
        isGuest: isGuest,
      ),
    );
    return shares
        .map((NativeSmbShare s) => SmbShareInfo(name: s.name, comment: s.comment))
        .toList(growable: false);
  }

  @override
  Future<bool> testConnection(SmbSource source, {String? overridePassword}) async {
    final config = await _buildConfig(source, overridePassword: overridePassword);
    return _bridge.testConnection(config);
  }

  @override
  Future<List<SmbEntry>> listDirectory(SmbSource source, {String path = ''}) async {
    final config = await _buildConfig(source);
    final entries = await _bridge.listDirectory(config, path: path);
    return entries
        .map(
          (NativeSmbEntry e) => SmbEntry(
            name: e.name,
            path: e.path,
            isDirectory: e.isDirectory,
            size: e.size,
            modifiedAtMs: e.modifiedAtMs,
            createdAtMs: e.createdAtMs,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<ThumbnailFetchResult> fetchThumbnail(
    SmbSource source, {
    required SmbEntry entry,
    int maxPixelSize = 420,
    int quality = 82,
    bool preferExifHeader = true,
  }) async {
    final config = await _buildConfig(source);
    final result = await _bridge.fetchThumbnail(
      config,
      path: entry.path,
      maxPixelSize: maxPixelSize,
      quality: quality,
      preferExifHeader: preferExifHeader,
    );
    return ThumbnailFetchResult(
      bytes: result.bytes,
      usedExifHeader: result.source == 'exif_header',
      bytesRead: result.bytesRead,
    );
  }

  @override
  Future<PhotoExif> fetchExif(SmbSource source, {required SmbEntry entry}) async {
    final config = await _buildConfig(source);
    final raw = await _bridge.fetchExif(config, path: entry.path);
    return PhotoExif.fromMap(raw);
  }

  @override
  Future<Uint8List> readOriginalBytes(
    SmbSource source, {
    required SmbEntry entry,
    required String taskId,
  }) async {
    final config = await _buildConfig(source);
    return _bridge.readFileBytes(
      config,
      remotePath: entry.path,
      taskId: taskId,
    );
  }

  @override
  Future<void> downloadOriginalToFile(
    SmbSource source, {
    required SmbEntry entry,
    required String localFilePath,
    required String taskId,
  }) async {
    final config = await _buildConfig(source);
    await _bridge.downloadToFile(
      config,
      remotePath: entry.path,
      localFilePath: localFilePath,
      taskId: taskId,
    );
  }

  @override
  Future<void> cancelDownload(String taskId) => _bridge.cancelDownload(taskId);

  @override
  Future<void> saveOriginalBytesToGallery({
    required Uint8List bytes,
    required String fileName,
    int? creationTimestampMs,
  }) {
    return _bridge.saveOriginalBytesToGallery(
      bytes: bytes,
      fileName: fileName,
      creationTimestampMs: creationTimestampMs,
    );
  }

  @override
  Future<void> saveRemoteOriginalToGallery(
    SmbSource source, {
    required SmbEntry entry,
    required String taskId,
  }) async {
    final config = await _buildConfig(source);
    await _bridge.saveRemoteOriginalToGallery(
      config,
      remotePath: entry.path,
      fileName: entry.name,
      taskId: taskId,
      creationTimestampMs:
          entry.createdAtMs > 0 ? entry.createdAtMs : entry.modifiedAtMs,
    );
  }

  @override
  Future<void> saveOriginalToGallery({
    required String localFilePath,
    required String fileName,
    int? creationTimestampMs,
  }) {
    return _bridge.saveOriginalToGallery(
      localFilePath: localFilePath,
      fileName: fileName,
      creationTimestampMs: creationTimestampMs,
    );
  }

  @override
  Future<void> disconnectAll() async {
    try {
      await _bridge.disconnectAll();
    } on MissingPluginException {
      // 忽略
    }
  }

  Future<NativeSmbConfig> _buildConfig(
    SmbSource source, {
    String? overridePassword,
  }) async {
    final password = source.isGuest
        ? ''
        : (overridePassword ?? await _sourceStore.readPassword(source.id));
    return NativeSmbConfig(
      host: source.host,
      port: source.port,
      shareName: source.shareName,
      username: source.username,
      password: password,
      domain: source.domain,
      isGuest: source.isGuest,
    );
  }
}
