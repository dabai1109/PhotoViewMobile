import '../../core/constants/media_formats.dart';

/// 画廊排序方式
enum GallerySortMode {
  dateDesc('最新拍摄优先'),
  dateAsc('最早拍摄优先'),
  nameAsc('文件名 A → Z'),
  nameDesc('文件名 Z → A'),
  sizeDesc('文件体积大 → 小');

  const GallerySortMode(this.label);
  final String label;
}

/// 远程 SMB 文件或文件夹条目
class SmbEntry {
  const SmbEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.modifiedAtMs,
    this.createdAtMs = 0,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final int modifiedAtMs;
  final int createdAtMs;

  String get extension => MediaFormats.extractExtension(name);
  String? get badgeLabel => isDirectory ? null : MediaFormats.badgeLabel(name);

  /// 用于缓存失效判定的版本指纹（同名文件被修改后会生成新指纹）
  String get versionSignature => '$path|$size|$modifiedAtMs';

  static int comparePhotos(SmbEntry a, SmbEntry b, GallerySortMode mode) {
    return switch (mode) {
      GallerySortMode.dateDesc => _compareIntDesc(a.modifiedAtMs, b.modifiedAtMs, a.name, b.name),
      GallerySortMode.dateAsc => _compareIntAsc(a.modifiedAtMs, b.modifiedAtMs, a.name, b.name),
      GallerySortMode.nameAsc => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      GallerySortMode.nameDesc => b.name.toLowerCase().compareTo(a.name.toLowerCase()),
      GallerySortMode.sizeDesc => _compareIntDesc(a.size, b.size, a.name, b.name),
    };
  }

  static int _compareIntDesc(int a, int b, String nameA, String nameB) {
    final cmp = b.compareTo(a);
    return cmp != 0 ? cmp : nameA.toLowerCase().compareTo(nameB.toLowerCase());
  }

  static int _compareIntAsc(int a, int b, String nameA, String nameB) {
    final cmp = a.compareTo(b);
    return cmp != 0 ? cmp : nameA.toLowerCase().compareTo(nameB.toLowerCase());
  }
}
