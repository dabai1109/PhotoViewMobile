import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../models/discovered_host.dart';
import '../models/photo_exif.dart';
import '../models/smb_entry.dart';
import '../models/smb_source.dart';
import 'smb_repository.dart';

/// 本地高保真演示仓储：
/// 无需真实 Windows 局域网环境即可体验全部极速加载、文件夹浏览、EXIF 参数查看与原片保存流程，
/// 同时也是自动化测试与设计验收的可靠数据源。
class DemoSmbRepository implements SmbRepository {
  DemoSmbRepository();

  final StreamController<NativeDownloadProgress> _progressController =
      StreamController<NativeDownloadProgress>.broadcast();
  final Set<String> _cancelledTasks = <String>{};
  final Map<String, Uint8List> _generatedImageCache = <String, Uint8List>{};

  static final List<_DemoAsset> _assets = <_DemoAsset>[
    _DemoAsset(
      folder: '',
      name: 'KYOTO_DUSK_01.HEIC',
      size: 6_842_120,
      modifiedAtMs: DateTime(2026, 11, 20, 17, 46).millisecondsSinceEpoch,
      palette: const <int>[0xFF1A1423, 0xFF6B3E54, 0xFFE5A93C],
      seed: 11,
      exif: const PhotoExif(
        pixelWidth: 4032,
        pixelHeight: 3024,
        cameraMake: 'Apple',
        cameraModel: 'iPhone 16 Pro Max',
        lensModel: '24mm f/1.78 Fusion Main',
        dateTimeOriginal: '2026:11:20 17:46:18',
        fNumber: 1.8,
        exposureTime: 1 / 640,
        iso: 64,
        focalLength: 6.8,
        focalLength35mm: 24,
        colorProfile: 'Display P3',
        latitude: 35.0116,
        longitude: 135.7681,
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'LEICA_STREET_02.JPG',
      size: 14_250_880,
      modifiedAtMs: DateTime(2026, 11, 19, 20, 12).millisecondsSinceEpoch,
      palette: const <int>[0xFF0E131F, 0xFF284B63, 0xFFF4A261],
      seed: 22,
      exif: const PhotoExif(
        pixelWidth: 9520,
        pixelHeight: 6336,
        cameraMake: 'Leica Camera AG',
        cameraModel: 'LEICA Q3',
        lensModel: 'SUMMILUX 1:1.7/28 ASPH.',
        dateTimeOriginal: '2026:11:19 20:12:04',
        fNumber: 1.7,
        exposureTime: 1 / 125,
        iso: 800,
        focalLength: 28,
        focalLength35mm: 28,
        colorProfile: 'sRGB IEC61966-2.1',
        latitude: 35.6595,
        longitude: 139.7004,
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'GLACIER_MORNING_03.JPG',
      size: 11_912_400,
      modifiedAtMs: DateTime(2026, 11, 16, 8, 25).millisecondsSinceEpoch,
      palette: const <int>[0xFF102A43, 0xFF486581, 0xFFD9E2EC],
      seed: 33,
      exif: const PhotoExif(
        pixelWidth: 7008,
        pixelHeight: 4672,
        cameraMake: 'SONY',
        cameraModel: 'ILCE-7RM5',
        lensModel: 'FE 35mm F1.4 GM',
        dateTimeOriginal: '2026:11:16 08:25:33',
        fNumber: 4.0,
        exposureTime: 1 / 1250,
        iso: 100,
        focalLength: 35,
        focalLength35mm: 35,
        colorProfile: 'Adobe RGB (1998)',
        latitude: 64.0485,
        longitude: -16.1794,
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'STUDIO_PORTRAIT_04.PNG',
      size: 9_441_024,
      modifiedAtMs: DateTime(2026, 11, 14, 15, 10).millisecondsSinceEpoch,
      palette: const <int>[0xFF1B1918, 0xFF5C4033, 0xFFD4A373],
      seed: 44,
      exif: const PhotoExif(
        pixelWidth: 6240,
        pixelHeight: 4160,
        cameraMake: 'FUJIFILM',
        cameraModel: 'X100VI',
        lensModel: 'FUJINON 23mm f/2',
        dateTimeOriginal: '2026:11:14 15:10:49',
        fNumber: 2.0,
        exposureTime: 1 / 250,
        iso: 160,
        focalLength: 23,
        focalLength35mm: 35,
        colorProfile: 'Display P3',
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'AURORA_VALLEY_05.WEBP',
      size: 4_120_910,
      modifiedAtMs: DateTime(2026, 11, 10, 23, 55).millisecondsSinceEpoch,
      palette: const <int>[0xFF07131A, 0xFF115E59, 0xFF5EEAD4],
      seed: 55,
      exif: const PhotoExif(
        pixelWidth: 6000,
        pixelHeight: 4000,
        cameraMake: 'Nikon',
        cameraModel: 'Z8',
        lensModel: 'NIKKOR Z 14-24mm f/2.8 S',
        dateTimeOriginal: '2026:11:10 23:55:11',
        fNumber: 2.8,
        exposureTime: 4.0,
        iso: 1600,
        focalLength: 14,
        focalLength35mm: 14,
        colorProfile: 'Display P3',
        latitude: 69.6492,
        longitude: 18.9553,
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'GOLDEN_AUTUMN_06.JPG',
      size: 13_482_500,
      modifiedAtMs: DateTime(2026, 11, 6, 16, 40).millisecondsSinceEpoch,
      palette: const <int>[0xFF2B1B12, 0xFF9A3412, 0xFFF59E0B],
      seed: 66,
      exif: const PhotoExif(
        pixelWidth: 8192,
        pixelHeight: 5464,
        cameraMake: 'Canon',
        cameraModel: 'EOS R5',
        lensModel: 'RF 50mm F1.2L USM',
        dateTimeOriginal: '2026:11:06 16:40:02',
        fNumber: 1.4,
        exposureTime: 1 / 2000,
        iso: 100,
        focalLength: 50,
        focalLength35mm: 50,
        colorProfile: 'Display P3',
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'NEON_RAIN_07.GIF',
      size: 3_200_440,
      modifiedAtMs: DateTime(2026, 11, 2, 22, 18).millisecondsSinceEpoch,
      palette: const <int>[0xFF120C21, 0xFF7E22CE, 0xFFEC4899],
      seed: 77,
      exif: const PhotoExif(
        pixelWidth: 2048,
        pixelHeight: 1536,
        cameraMake: 'RICOH',
        cameraModel: 'GR IIIx',
        lensModel: '26.1mm f/2.8',
        dateTimeOriginal: '2026:11:02 22:18:30',
        fNumber: 2.8,
        exposureTime: 1 / 60,
        iso: 3200,
        focalLength: 26.1,
        focalLength35mm: 40,
        colorProfile: 'sRGB',
      ),
    ),
    _DemoAsset(
      folder: '',
      name: 'COAST_FOG_08.HEIC',
      size: 5_610_300,
      modifiedAtMs: DateTime(2026, 10, 28, 6, 52).millisecondsSinceEpoch,
      palette: const <int>[0xFF1F2937, 0xFF64748B, 0xFFE2E8F0],
      seed: 88,
      exif: const PhotoExif(
        pixelWidth: 4032,
        pixelHeight: 3024,
        cameraMake: 'Apple',
        cameraModel: 'iPhone 16 Pro Max',
        lensModel: '120mm f/2.8 Telephoto',
        dateTimeOriginal: '2026:10:28 06:52:41',
        fNumber: 2.8,
        exposureTime: 1 / 800,
        iso: 80,
        focalLength: 15.7,
        focalLength35mm: 120,
        colorProfile: 'Display P3',
      ),
    ),
    _DemoAsset(
      folder: '2026_旅行精选',
      name: 'ALPS_RIDGE_01.JPG',
      size: 16_120_000,
      modifiedAtMs: DateTime(2026, 10, 15, 11, 30).millisecondsSinceEpoch,
      palette: const <int>[0xFF0F172A, 0xFF0369A1, 0xFFBAE6FD],
      seed: 101,
      exif: const PhotoExif(
        pixelWidth: 8640,
        pixelHeight: 5760,
        cameraMake: 'Hasselblad',
        cameraModel: 'X2D 100C',
        lensModel: 'XCD 55V f/2.5',
        dateTimeOriginal: '2026:10:15 11:30:12',
        fNumber: 5.6,
        exposureTime: 1 / 500,
        iso: 64,
        focalLength: 55,
        focalLength35mm: 43,
        colorProfile: 'Display P3',
      ),
    ),
    _DemoAsset(
      folder: '2026_旅行精选',
      name: 'DESERT_DUNES_02.HEIC',
      size: 7_220_400,
      modifiedAtMs: DateTime(2026, 10, 14, 18, 20).millisecondsSinceEpoch,
      palette: const <int>[0xFF3F1D0B, 0xFFB45309, 0xFFFDE68A],
      seed: 102,
      exif: const PhotoExif(
        pixelWidth: 4032,
        pixelHeight: 3024,
        cameraMake: 'Leica Camera AG',
        cameraModel: 'LEICA M11',
        lensModel: 'APO-SUMMICRON-M 50 f/2 ASPH.',
        dateTimeOriginal: '2026:10:14 18:20:08',
        fNumber: 2.0,
        exposureTime: 1 / 1000,
        iso: 64,
        focalLength: 50,
        focalLength35mm: 50,
        colorProfile: 'Display P3',
      ),
    ),
    _DemoAsset(
      folder: '人像原片',
      name: 'FILM_MONO_01.JPG',
      size: 10_820_100,
      modifiedAtMs: DateTime(2026, 10, 5, 14, 12).millisecondsSinceEpoch,
      palette: const <int>[0xFF0A0A0A, 0xFF52525B, 0xFFE4E4E7],
      seed: 201,
      exif: const PhotoExif(
        pixelWidth: 6000,
        pixelHeight: 4000,
        cameraMake: 'Leica Camera AG',
        cameraModel: 'M11 Monochrom',
        lensModel: 'SUMMILUX-M 35 f/1.4 ASPH.',
        dateTimeOriginal: '2026:10:05 14:12:45',
        fNumber: 1.4,
        exposureTime: 1 / 4000,
        iso: 125,
        focalLength: 35,
        focalLength35mm: 35,
        colorProfile: 'Gray Gamma 2.2',
      ),
    ),
  ];

  @override
  Stream<NativeDownloadProgress> get downloadProgressStream =>
      _progressController.stream;

  @override
  Future<List<DiscoveredHost>> discoverHosts({int timeoutMs = 2600}) async {
    await Future<void>.delayed(const Duration(milliseconds: 220));
    return const <DiscoveredHost>[
      DiscoveredHost(
        host: '192.168.1.100',
        displayName: 'WIN11-STUDIO (演示)',
        port: 445,
        source: 'demo',
      ),
    ];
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
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return const <SmbShareInfo>[
      SmbShareInfo(name: 'StudioPhotos', comment: '演示图库根目录'),
    ];
  }

  @override
  Future<bool> testConnection(SmbSource source, {String? overridePassword}) async {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return true;
  }

  @override
  Future<List<SmbEntry>> listDirectory(SmbSource source, {String path = ''}) async {
    await Future<void>.delayed(const Duration(milliseconds: 70));
    final normalized = path.trim();
    final entries = <SmbEntry>[];

    if (normalized.isEmpty) {
      entries.addAll(<SmbEntry>[
        SmbEntry(
          name: '2026_旅行精选',
          path: '2026_旅行精选',
          isDirectory: true,
          size: 0,
          modifiedAtMs: DateTime(2026, 10, 15, 11, 30).millisecondsSinceEpoch,
        ),
        SmbEntry(
          name: '人像原片',
          path: '人像原片',
          isDirectory: true,
          size: 0,
          modifiedAtMs: DateTime(2026, 10, 5, 14, 12).millisecondsSinceEpoch,
        ),
      ]);
    }

    for (final asset in _assets) {
      if (asset.folder == normalized) {
        final fullPath = normalized.isEmpty ? asset.name : '$normalized/${asset.name}';
        entries.add(
          SmbEntry(
            name: asset.name,
            path: fullPath,
            isDirectory: false,
            size: asset.size,
            modifiedAtMs: asset.modifiedAtMs,
            createdAtMs: asset.modifiedAtMs,
          ),
        );
      }
    }
    return entries;
  }

  @override
  Future<ThumbnailFetchResult> fetchThumbnail(
    SmbSource source, {
    required SmbEntry entry,
    int maxPixelSize = 420,
    int quality = 82,
    bool preferExifHeader = true,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 35));
    final asset = _findAsset(entry.path);
    final key = 'thumb_${entry.path}_$maxPixelSize';
    final bytes = _generatedImageCache.putIfAbsent(
      key,
      () => _renderSyntheticBmp(
        width: 180,
        height: 135,
        palette: asset.palette,
        seed: asset.seed,
      ),
    );
    final isExifCapable = entry.extension == 'jpg' || entry.extension == 'heic';
    return ThumbnailFetchResult(
      bytes: bytes,
      usedExifHeader: preferExifHeader && isExifCapable,
      bytesRead: preferExifHeader && isExifCapable ? 96 * 1024 : entry.size,
    );
  }

  @override
  Future<PhotoExif> fetchExif(SmbSource source, {required SmbEntry entry}) async {
    await Future<void>.delayed(const Duration(milliseconds: 25));
    return _findAsset(entry.path).exif;
  }

  @override
  Future<Uint8List> readOriginalBytes(
    SmbSource source, {
    required SmbEntry entry,
    required String taskId,
  }) async {
    _cancelledTasks.remove(taskId);
    final asset = _findAsset(entry.path);
    final total = asset.size;

    for (int step = 1; step <= 4; step++) {
      if (_cancelledTasks.contains(taskId)) {
        _cancelledTasks.remove(taskId);
        throw StateError('加载已取消');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
      _progressController.add(
        NativeDownloadProgress(
          taskId: taskId,
          bytesReceived: (total * step) ~/ 4,
          totalBytes: total,
        ),
      );
    }

    return _generatedImageCache.putIfAbsent(
      'full_${entry.path}',
      () => _renderSyntheticBmp(
        width: 480,
        height: 360,
        palette: asset.palette,
        seed: asset.seed,
      ),
    );
  }

  @override
  Future<void> downloadOriginalToFile(
    SmbSource source, {
    required SmbEntry entry,
    required String localFilePath,
    required String taskId,
  }) async {
    final hiResBytes = await readOriginalBytes(source, entry: entry, taskId: taskId);
    final file = File(localFilePath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(hiResBytes, flush: true);
  }

  @override
  Future<void> cancelDownload(String taskId) async {
    _cancelledTasks.add(taskId);
  }

  @override
  Future<void> saveOriginalBytesToGallery({
    required Uint8List bytes,
    required String fileName,
    int? creationTimestampMs,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }

  @override
  Future<void> saveRemoteOriginalToGallery(
    SmbSource source, {
    required SmbEntry entry,
    required String taskId,
  }) async {
    await readOriginalBytes(source, entry: entry, taskId: taskId);
    await Future<void>.delayed(const Duration(milliseconds: 60));
  }

  @override
  Future<void> saveOriginalToGallery({
    required String localFilePath,
    required String fileName,
    int? creationTimestampMs,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 90));
  }

  @override
  Future<void> disconnectAll() async {}

  Future<void> dispose() async {
    await _progressController.close();
  }

  _DemoAsset _findAsset(String path) {
    final normalized = path.trim();
    return _assets.firstWhere(
      (_DemoAsset a) {
        final full = a.folder.isEmpty ? a.name : '${a.folder}/${a.name}';
        return full == normalized;
      },
      orElse: () => _assets.first,
    );
  }

  /// 生成 100% 合法且 Flutter `Image.memory` / `Image.file` 原生秒解的 24-bit BMP 摄影风渐变样图
  static Uint8List _renderSyntheticBmp({
    required int width,
    required int height,
    required List<int> palette,
    required int seed,
  }) {
    final rowStride = ((width * 3 + 3) ~/ 4) * 4;
    final pixelDataSize = rowStride * height;
    final fileSize = 54 + pixelDataSize;
    final bytes = Uint8List(fileSize);
    final bd = ByteData.view(bytes.buffer);

    // BMP File Header
    bytes[0] = 0x42; // 'B'
    bytes[1] = 0x4D; // 'M'
    bd.setUint32(2, fileSize, Endian.little);
    bd.setUint32(10, 54, Endian.little);

    // DIB Header (BITMAPINFOHEADER)
    bd.setUint32(14, 40, Endian.little);
    bd.setInt32(18, width, Endian.little);
    bd.setInt32(22, -height, Endian.little); // top-down
    bd.setUint16(26, 1, Endian.little);
    bd.setUint16(28, 24, Endian.little);
    bd.setUint32(34, pixelDataSize, Endian.little);

    final c0 = palette[0];
    final c1 = palette[1];
    final c2 = palette[2];
    final sunX = 0.25 + ((seed * 17) % 50) / 100.0;
    final sunY = 0.28 + ((seed * 13) % 30) / 100.0;

    for (int y = 0; y < height; y++) {
      final ny = y / height;
      final rowOffset = 54 + y * rowStride;
      for (int x = 0; x < width; x++) {
        final nx = x / width;

        // 背景天空三段平滑插值
        final t = (ny * 0.85 + nx * 0.15).clamp(0.0, 1.0);
        int r;
        int g;
        int b;
        if (t < 0.55) {
          final k = t / 0.55;
          r = _lerpChannel((c0 >> 16) & 0xFF, (c1 >> 16) & 0xFF, k);
          g = _lerpChannel((c0 >> 8) & 0xFF, (c1 >> 8) & 0xFF, k);
          b = _lerpChannel(c0 & 0xFF, c1 & 0xFF, k);
        } else {
          final k = (t - 0.55) / 0.45;
          r = _lerpChannel((c1 >> 16) & 0xFF, (c2 >> 16) & 0xFF, k);
          g = _lerpChannel((c1 >> 8) & 0xFF, (c2 >> 8) & 0xFF, k);
          b = _lerpChannel(c1 & 0xFF, c2 & 0xFF, k);
        }

        // 柔和光源辉光
        final dx = nx - sunX;
        final dy = (ny - sunY) * (height / width);
        final dist = math.sqrt(dx * dx + dy * dy);
        final glow = math.max(0.0, 1.0 - dist * 2.8);
        final glowBoost = glow * glow * 0.52;
        r = (r + ((c2 >> 16) & 0xFF) * glowBoost).round().clamp(0, 255);
        g = (g + ((c2 >> 8) & 0xFF) * glowBoost).round().clamp(0, 255);
        b = (b + (c2 & 0xFF) * glowBoost).round().clamp(0, 255);

        // 远山剪影轮廓，增加摄影构图层次感
        final ridge = 0.64 +
            0.09 * math.sin(nx * 6.2 + seed) +
            0.04 * math.cos(nx * 14.5 - seed * 0.7);
        if (ny > ridge) {
          final shadow = ((ny - ridge) * 3.0).clamp(0.25, 0.78);
          r = (r * (1.0 - shadow)).round().clamp(0, 255);
          g = (g * (1.0 - shadow)).round().clamp(0, 255);
          b = (b * (1.0 - shadow)).round().clamp(0, 255);
        }

        final px = rowOffset + x * 3;
        bytes[px] = b;
        bytes[px + 1] = g;
        bytes[px + 2] = r;
      }
    }

    return bytes;
  }

  static int _lerpChannel(int a, int b, double t) =>
      (a + (b - a) * t).round().clamp(0, 255);
}

class _DemoAsset {
  const _DemoAsset({
    required this.folder,
    required this.name,
    required this.size,
    required this.modifiedAtMs,
    required this.palette,
    required this.seed,
    required this.exif,
  });

  final String folder;
  final String name;
  final int size;
  final int modifiedAtMs;
  final List<int> palette;
  final int seed;
  final PhotoExif exif;
}
