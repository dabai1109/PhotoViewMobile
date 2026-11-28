import 'dart:typed_data';

/// SMB 连接配置（传递给原生桥接层）
class NativeSmbConfig {
  const NativeSmbConfig({
    required this.host,
    this.port = 445,
    this.shareName = '',
    this.username = '',
    this.password = '',
    this.domain = '',
    this.isGuest = false,
  });

  final String host;
  final int port;
  final String shareName;
  final String username;
  final String password;
  final String domain;
  final bool isGuest;

  Map<String, Object?> toMap() => <String, Object?>{
        'host': host,
        'port': port,
        'shareName': shareName,
        'username': isGuest ? 'guest' : username,
        'password': isGuest ? '' : password,
        'domain': domain,
        'isGuest': isGuest,
      };
}

/// 局域网发现的 SMB 主机信息
class NativeDiscoveredHost {
  const NativeDiscoveredHost({
    required this.host,
    required this.displayName,
    this.port = 445,
    this.source = 'lan_scan',
  });

  factory NativeDiscoveredHost.fromMap(Map<Object?, Object?> map) {
    return NativeDiscoveredHost(
      host: (map['host'] as String?) ?? '',
      displayName: (map['displayName'] as String?) ?? (map['host'] as String? ?? ''),
      port: (map['port'] as int?) ?? 445,
      source: (map['source'] as String?) ?? 'lan_scan',
    );
  }

  final String host;
  final String displayName;
  final int port;
  final String source;
}

/// Windows 共享目录信息
class NativeSmbShare {
  const NativeSmbShare({
    required this.name,
    this.comment = '',
  });

  factory NativeSmbShare.fromMap(Map<Object?, Object?> map) {
    return NativeSmbShare(
      name: (map['name'] as String?) ?? '',
      comment: (map['comment'] as String?) ?? '',
    );
  }

  final String name;
  final String comment;
}

/// 远程文件/文件夹元数据
class NativeSmbEntry {
  const NativeSmbEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.modifiedAtMs,
    this.createdAtMs = 0,
  });

  factory NativeSmbEntry.fromMap(Map<Object?, Object?> map) {
    return NativeSmbEntry(
      name: (map['name'] as String?) ?? '',
      path: (map['path'] as String?) ?? '',
      isDirectory: (map['isDirectory'] as bool?) ?? false,
      size: (map['size'] as int?) ?? 0,
      modifiedAtMs: (map['modifiedAtMs'] as int?) ?? 0,
      createdAtMs: (map['createdAtMs'] as int?) ?? 0,
    );
  }

  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final int modifiedAtMs;
  final int createdAtMs;
}

/// 缩略图返回结果（包含来源策略，用于性能统计）
class NativeThumbnailResult {
  const NativeThumbnailResult({
    required this.bytes,
    required this.source,
    this.width = 0,
    this.height = 0,
    this.bytesRead = 0,
  });

  factory NativeThumbnailResult.fromMap(Map<Object?, Object?> map) {
    return NativeThumbnailResult(
      bytes: (map['bytes'] as Uint8List?) ?? Uint8List(0),
      source: (map['source'] as String?) ?? 'full_decode',
      width: (map['width'] as int?) ?? 0,
      height: (map['height'] as int?) ?? 0,
      bytesRead: (map['bytesRead'] as int?) ?? 0,
    );
  }

  final Uint8List bytes;
  final String source; // exif_header | full_decode
  final int width;
  final int height;
  final int bytesRead;
}

/// 实时下载进度事件
class NativeDownloadProgress {
  const NativeDownloadProgress({
    required this.taskId,
    required this.bytesReceived,
    required this.totalBytes,
  });

  factory NativeDownloadProgress.fromMap(Map<Object?, Object?> map) {
    return NativeDownloadProgress(
      taskId: (map['taskId'] as String?) ?? '',
      bytesReceived: (map['bytesReceived'] as int?) ?? 0,
      totalBytes: (map['totalBytes'] as int?) ?? 0,
    );
  }

  final String taskId;
  final int bytesReceived;
  final int totalBytes;

  double get fraction {
    if (totalBytes <= 0) return 0;
    return (bytesReceived / totalBytes).clamp(0.0, 1.0);
  }
}
