import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view_mobile/core/constants/media_formats.dart';
import 'package:photo_view_mobile/data/cache/photo_cache_manager.dart';
import 'package:photo_view_mobile/data/models/photo_exif.dart';
import 'package:photo_view_mobile/data/models/smb_entry.dart';
import 'package:photo_view_mobile/data/models/smb_source.dart';
import 'package:photo_view_mobile/data/repositories/demo_smb_repository.dart';

void main() {
  group('MediaFormats 与 EXIF 格式化测试', () {
    test('常见图片格式判定与角标生成正确', () {
      expect(MediaFormats.isSupportedImage('IMG_001.JPG'), isTrue);
      expect(MediaFormats.isSupportedImage('shot.heic'), isTrue);
      expect(MediaFormats.isSupportedImage('anim.webp'), isTrue);
      expect(MediaFormats.isSupportedImage('note.txt'), isFalse);

      expect(MediaFormats.badgeLabel('IMG_001.JPG'), isNull);
      expect(MediaFormats.badgeLabel('IMG_001.HEIC'), equals('HEIC'));
      expect(MediaFormats.badgeLabel('clip.gif'), equals('GIF'));
    });

    test('文件体积格式化准确', () {
      expect(MediaFormats.formatBytes(0), equals('0 B'));
      expect(MediaFormats.formatBytes(512), equals('512 B'));
      expect(MediaFormats.formatBytes(1536), equals('1.5 KB'));
      expect(MediaFormats.formatBytes(6 * 1024 * 1024), equals('6.0 MB'));
    });

    test('EXIF 器材与拍摄参数格式化正确', () {
      const exif = PhotoExif(
        pixelWidth: 6000,
        pixelHeight: 4000,
        cameraMake: 'Leica Camera AG',
        cameraModel: 'LEICA Q3',
        dateTimeOriginal: '2026:11:19 20:12:04',
        fNumber: 1.7,
        exposureTime: 1 / 125,
        iso: 800,
        focalLength: 28,
        focalLength35mm: 28,
        latitude: 35.6595,
        longitude: 139.7004,
      );

      expect(exif.cameraTitle, equals('Leica Camera AG LEICA Q3'));
      expect(exif.apertureLabel, equals('f/1.7'));
      expect(exif.shutterLabel, equals('1/125s'));
      expect(exif.isoLabel, equals('ISO 800'));
      expect(exif.focalLengthLabel, equals('28mm'));
      expect(exif.formattedDate, equals('2026-11-19 20:12:04'));
      expect(exif.resolutionLabel, equals('6000 × 4000 (24.0 MP)'));
      expect(exif.gpsLabel, equals('35.6595°N, 139.7004°E'));
    });
  });

  group('SmbEntry 排序逻辑测试', () {
    final items = <SmbEntry>[
      const SmbEntry(
        name: 'B.JPG',
        path: 'B.JPG',
        isDirectory: false,
        size: 1000,
        modifiedAtMs: 200,
      ),
      const SmbEntry(
        name: 'A.HEIC',
        path: 'A.HEIC',
        isDirectory: false,
        size: 5000,
        modifiedAtMs: 100,
      ),
    ];

    test('按最新时间降序与体积降序正确', () {
      final byDate = List<SmbEntry>.from(items)
        ..sort((a, b) => SmbEntry.comparePhotos(a, b, GallerySortMode.dateDesc));
      expect(byDate.first.name, equals('B.JPG'));

      final bySize = List<SmbEntry>.from(items)
        ..sort((a, b) => SmbEntry.comparePhotos(a, b, GallerySortMode.sizeDesc));
      expect(bySize.first.name, equals('A.HEIC'));
    });
  });

  group('PhotoCacheManager 二级缓存与预加载测试', () {
    late Directory tempRoot;
    late PhotoCacheManager cacheManager;
    late DemoSmbRepository demoRepo;
    final demoSource = SmbSource.demo();

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('photoview_test_');
      cacheManager = PhotoCacheManager(
        overrideCacheRoot: tempRoot,
        maxMemoryItems: 10,
      );
      demoRepo = DemoSmbRepository();
    });

    tearDown(() async {
      await demoRepo.dispose();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('首次拉取写入 L1/L2 缓存，二次加载内存同步命中并统计省流', () async {
      final entries = await demoRepo.listDirectory(demoSource);
      final firstPhoto = entries.firstWhere((e) => !e.isDirectory);

      final bytes = await cacheManager.loadThumbnail(
        repository: demoRepo,
        source: demoSource,
        entry: firstPhoto,
        maxPixelSize: 420,
        preferExifHeader: true,
      );

      expect(bytes, isNotNull);
      expect(bytes!.length, greaterThan(54));

      final key = cacheManager.buildThumbKey(demoSource, firstPhoto, 420);
      expect(cacheManager.getMemoryThumbnail(key), isNotNull);

      final stats = await cacheManager.computeStats();
      expect(stats.memoryThumbCount, equals(1));
      expect(stats.exifFastHits + stats.fullDecodeFallbacks, equals(1));
    });

    test('原片下载落盘缓存与清理生效', () async {
      final entries = await demoRepo.listDirectory(demoSource);
      final photo = entries.firstWhere((e) => !e.isDirectory);

      final file = await cacheManager.loadOriginalFile(
        repository: demoRepo,
        source: demoSource,
        entry: photo,
      );
      expect(await file.exists(), isTrue);
      expect(await file.length(), greaterThan(54));

      final cached = await cacheManager.getCachedOriginalFile(demoSource, photo);
      expect(cached?.path, equals(file.path));

      await cacheManager.clearAllCaches();
      final afterClear = await cacheManager.computeStats();
      expect(afterClear.totalDiskBytes, equals(0));
      expect(afterClear.memoryThumbCount, equals(0));
    });
  });
}
