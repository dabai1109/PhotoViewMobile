/// 照片 EXIF 与拍摄器材元数据
class PhotoExif {
  const PhotoExif({
    this.pixelWidth,
    this.pixelHeight,
    this.cameraMake,
    this.cameraModel,
    this.lensModel,
    this.dateTimeOriginal,
    this.fNumber,
    this.exposureTime,
    this.iso,
    this.focalLength,
    this.focalLength35mm,
    this.exposureBias,
    this.colorProfile,
    this.latitude,
    this.longitude,
  });

  factory PhotoExif.fromMap(Map<String, Object?> map) {
    return PhotoExif(
      pixelWidth: _toInt(map['pixelWidth']),
      pixelHeight: _toInt(map['pixelHeight']),
      cameraMake: _toString(map['cameraMake']),
      cameraModel: _toString(map['cameraModel']),
      lensModel: _toString(map['lensModel']),
      dateTimeOriginal: _toString(map['dateTimeOriginal']),
      fNumber: _toDouble(map['fNumber']),
      exposureTime: _toDouble(map['exposureTime']),
      iso: _toInt(map['iso']),
      focalLength: _toDouble(map['focalLength']),
      focalLength35mm: _toInt(map['focalLength35mm']),
      exposureBias: _toDouble(map['exposureBias']),
      colorProfile: _toString(map['colorProfile']),
      latitude: _toDouble(map['latitude']),
      longitude: _toDouble(map['longitude']),
    );
  }

  final int? pixelWidth;
  final int? pixelHeight;
  final String? cameraMake;
  final String? cameraModel;
  final String? lensModel;
  final String? dateTimeOriginal;
  final double? fNumber;
  final double? exposureTime;
  final int? iso;
  final double? focalLength;
  final int? focalLength35mm;
  final double? exposureBias;
  final String? colorProfile;
  final double? latitude;
  final double? longitude;

  bool get isEmpty =>
      pixelWidth == null &&
      cameraModel == null &&
      fNumber == null &&
      exposureTime == null &&
      iso == null &&
      dateTimeOriginal == null;

  /// 组合机身名称（避免品牌重复，如 "Apple iPhone 16 Pro" 而非 "Apple Apple iPhone"）
  String? get cameraTitle {
    final make = cameraMake?.trim() ?? '';
    final model = cameraModel?.trim() ?? '';
    if (make.isEmpty && model.isEmpty) return null;
    if (model.isEmpty) return make;
    if (make.isEmpty) return model;
    if (model.toLowerCase().startsWith(make.toLowerCase())) return model;
    return '$make $model';
  }

  String? get resolutionLabel {
    if (pixelWidth == null || pixelHeight == null) return null;
    final mp = (pixelWidth! * pixelHeight!) / 1000000.0;
    return '$pixelWidth × $pixelHeight (${mp.toStringAsFixed(1)} MP)';
  }

  String? get apertureLabel {
    if (fNumber == null || fNumber! <= 0) return null;
    final formatted = fNumber! % 1 == 0
        ? fNumber!.toStringAsFixed(0)
        : fNumber!.toStringAsFixed(1);
    return 'f/$formatted';
  }

  String? get shutterLabel {
    final t = exposureTime;
    if (t == null || t <= 0) return null;
    if (t >= 1.0) {
      return t % 1 == 0 ? '${t.toStringAsFixed(0)}s' : '${t.toStringAsFixed(1)}s';
    }
    final denom = (1.0 / t).round();
    return '1/${denom}s';
  }

  String? get isoLabel => iso != null && iso! > 0 ? 'ISO $iso' : null;

  String? get focalLengthLabel {
    if (focalLength == null || focalLength! <= 0) return null;
    final raw = focalLength! % 1 == 0
        ? '${focalLength!.toStringAsFixed(0)}mm'
        : '${focalLength!.toStringAsFixed(1)}mm';
    if (focalLength35mm != null &&
        focalLength35mm! > 0 &&
        (focalLength35mm! - focalLength!).abs() >= 2) {
      return '$raw (等效${focalLength35mm}mm)';
    }
    return raw;
  }

  String? get formattedDate {
    final raw = dateTimeOriginal?.trim();
    if (raw == null || raw.isEmpty) return null;
    // 标准 EXIF 日期格式为 "2026:10:12 17:42:08"
    final parts = raw.split(' ');
    if (parts.length == 2) {
      return '${parts[0].replaceAll(':', '-')} ${parts[1]}';
    }
    return raw;
  }

  String? get gpsLabel {
    if (latitude == null || longitude == null) return null;
    final latRef = latitude! >= 0 ? 'N' : 'S';
    final lonRef = longitude! >= 0 ? 'E' : 'W';
    return '${latitude!.abs().toStringAsFixed(4)}°$latRef, ${longitude!.abs().toStringAsFixed(4)}°$lonRef';
  }

  static int? _toInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return null;
  }

  static double? _toDouble(Object? v) {
    if (v is double) return v;
    if (v is num) return v.toDouble();
    return null;
  }

  static String? _toString(Object? v) {
    if (v is String && v.trim().isNotEmpty) return v.trim();
    return null;
  }
}
