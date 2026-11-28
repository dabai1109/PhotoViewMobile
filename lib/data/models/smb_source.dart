/// 已保存的 Windows SMB 共享源元数据（密码不存 JSON，单独加密存于原生 Keychain / Keystore）
class SmbSource {
  const SmbSource({
    required this.id,
    required this.name,
    required this.host,
    required this.shareName,
    this.port = 445,
    this.username = '',
    this.domain = '',
    this.isGuest = false,
    this.isDemo = false,
    this.lastConnectedAtMs = 0,
  });

  factory SmbSource.demo() => const SmbSource(
        id: 'demo_local_studio',
        name: '暗房演示图库',
        host: '192.168.1.100',
        shareName: 'StudioPhotos',
        username: 'demo',
        isGuest: true,
        isDemo: true,
      );

  factory SmbSource.fromJson(Map<String, Object?> json) {
    return SmbSource(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      host: (json['host'] as String?) ?? '',
      shareName: (json['shareName'] as String?) ?? '',
      port: (json['port'] as int?) ?? 445,
      username: (json['username'] as String?) ?? '',
      domain: (json['domain'] as String?) ?? '',
      isGuest: (json['isGuest'] as bool?) ?? false,
      isDemo: (json['isDemo'] as bool?) ?? false,
      lastConnectedAtMs: (json['lastConnectedAtMs'] as int?) ?? 0,
    );
  }

  final String id;
  final String name;
  final String host;
  final String shareName;
  final int port;
  final String username;
  final String domain;
  final bool isGuest;
  final bool isDemo;
  final int lastConnectedAtMs;

  String get displayAddress => port == 445 ? '//$host/$shareName' : '//$host:$port/$shareName';

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'host': host,
        'shareName': shareName,
        'port': port,
        'username': username,
        'domain': domain,
        'isGuest': isGuest,
        'isDemo': isDemo,
        'lastConnectedAtMs': lastConnectedAtMs,
      };

  SmbSource copyWith({
    String? name,
    String? host,
    String? shareName,
    int? port,
    String? username,
    String? domain,
    bool? isGuest,
    int? lastConnectedAtMs,
  }) {
    return SmbSource(
      id: id,
      name: name ?? this.name,
      host: host ?? this.host,
      shareName: shareName ?? this.shareName,
      port: port ?? this.port,
      username: username ?? this.username,
      domain: domain ?? this.domain,
      isGuest: isGuest ?? this.isGuest,
      isDemo: isDemo,
      lastConnectedAtMs: lastConnectedAtMs ?? this.lastConnectedAtMs,
    );
  }
}
