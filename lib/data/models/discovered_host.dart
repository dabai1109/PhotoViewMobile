/// 局域网发现的 Windows / NAS SMB 主机
class DiscoveredHost {
  const DiscoveredHost({
    required this.host,
    required this.displayName,
    this.port = 445,
    this.source = 'lan_scan',
  });

  final String host;
  final String displayName;
  final int port;
  final String source; // bonjour | lan_scan | demo

  String get sourceLabel => switch (source) {
        'bonjour' => 'Bonjour',
        'demo' => '演示设备',
        _ => '局域网 445',
      };
}

/// 主机共享目录描述
class SmbShareInfo {
  const SmbShareInfo({
    required this.name,
    this.comment = '',
  });

  final String name;
  final String comment;
}
