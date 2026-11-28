/// 支持的常见图片格式与人类可读格式化工具
enum PhotoFormatFilter {
  all('全部格式'),
  jpeg('JPG'),
  heic('HEIC'),
  png('PNG'),
  webp('WebP'),
  gif('GIF');

  const PhotoFormatFilter(this.label);
  final String label;

  bool matchesExtension(String ext) {
    final lower = ext.toLowerCase();
    return switch (this) {
      PhotoFormatFilter.all => true,
      PhotoFormatFilter.jpeg => lower == 'jpg' || lower == 'jpeg',
      PhotoFormatFilter.heic => lower == 'heic' || lower == 'heif',
      PhotoFormatFilter.png => lower == 'png',
      PhotoFormatFilter.webp => lower == 'webp',
      PhotoFormatFilter.gif => lower == 'gif',
    };
  }
}

class MediaFormats {
  MediaFormats._();

  static const Set<String> supportedExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'heic',
    'heif',
    'webp',
    'gif',
  };

  static String extractExtension(String fileName) {
    final idx = fileName.lastIndexOf('.');
    if (idx <= 0 || idx >= fileName.length - 1) return '';
    return fileName.substring(idx + 1).toLowerCase();
  }

  static bool isSupportedImage(String fileName) {
    return supportedExtensions.contains(extractExtension(fileName));
  }

  /// 是否需要在缩略图角落展示精简格式角标（常见 JPG 不打扰画面）
  static String? badgeLabel(String fileName) {
    final ext = extractExtension(fileName);
    return switch (ext) {
      'heic' || 'heif' => 'HEIC',
      'gif' => 'GIF',
      'webp' => 'WEBP',
      'png' => 'PNG',
      _ => null,
    };
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    double size = bytes.toDouble();
    int unitIndex = 0;
    while (size >= 1024 && unitIndex < units.length - 1) {
      size /= 1024;
      unitIndex++;
    }
    if (unitIndex == 0) return '$bytes B';
    if (size >= 100) return '${size.toStringAsFixed(0)} ${units[unitIndex]}';
    return '${size.toStringAsFixed(1)} ${units[unitIndex]}';
  }

  static String formatDateTime(int timestampMs) {
    if (timestampMs <= 0) return '未知时间';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  static String formatShortDate(int timestampMs) {
    if (timestampMs <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}/${pad(dt.month)}/${pad(dt.day)}';
  }
}
