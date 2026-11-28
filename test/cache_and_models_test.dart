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

  group('PhotoCacheManager 纯内存零落盘与调度测试', () {
    late Directory tempRoot;
    late PhotoCacheManager cacheManager;
    late DemoSmbRepository demoRepo;
    final demoSource = SmbSource.demo();

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('photoview_test_');
      cacheManager = PhotoCacheManager(
        overrideLegacyCacheRoot: tempRoot,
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

    test('缩略图与原图仅存内存不落盘，并正确统计省流与清理', () async {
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

      // 确认未向磁盘创建任何缓存文件
      final diskFiles = await tempRoot.list(recursive: true).toList();
      expect(diskFiles, isEmpty);

      final key = cacheManager.buildThumbKey(demoSource, firstPhoto, 420);
      expect(cacheManager.getMemoryThumbnail(key), isNotNull);

      final origBytes = await cacheManager.loadOriginalBytes(
        repository: demoRepo,
        source: demoSource,
        entry: firstPhoto,
      );
      expect(origBytes.length, greaterThan(54));
      expect(cacheManager.getMemoryOriginal(demoSource, firstPhoto), isNotNull);

      final stats = cacheManager.computeStats();
      expect(stats.memoryThumbCount, equals(1));
      expect(stats.memoryOriginalCount, equals(1));
      expect(stats.exifFastHits + stats.fullDecodeFallbacks, equals(1));

      cacheManager.clearOriginalMemoryCache();
      expect(cacheManager.getMemoryOriginal(demoSource, firstPhoto), isNull);

      await cacheManager.clearAllCaches();
      final afterClear = cacheManager.computeStats();
      expect(afterClear.totalMemoryBytes, equals(0));
      expect(afterClear.memoryThumbCount, equals(0));
    });

    test('启动清理老版本遗留的磁盘图片缓存目录', () async {
      final legacyDir = Directory('${tempRoot.path}${Platform.pathSeparator}photoview_cache');
      await legacyDir.create(recursive: true);
      final staleFile = File('${legacyDir.path}${Platform.pathSeparator}old.jpg');
      await staleFile.writeAsBytes(<int>[1, 2, 3, 4]);
      expect(await staleFile.exists(), isTrue);

      await cacheManager.purgeLegacyDiskCache();
      expect(await legacyDir.exists(), isFalse);
    });

    test('多订阅者并发请求同一缩略图时，单个旧订阅者取消不误杀其余订阅者', () async {
      final entries = await demoRepo.listDirectory(demoSource);
      final photo = entries.firstWhere((e) => !e.isDirectory);

      final tokenA = ThumbnailRequestToken();
      final tokenB = ThumbnailRequestToken();

      cacheManager.pauseThumbnails();
      final futA = cacheManager.loadThumbnail(
        repository: demoRepo,
        source: demoSource,
        entry: photo,
        maxPixelSize: 420,
        preferExifHeader: true,
        token: tokenA,
      );
      final futB = cacheManager.loadThumbnail(
        repository: demoRepo,
        source: demoSource,
        entry: photo,
        maxPixelSize: 420,
        preferExifHeader: true,
        token: tokenB,
      );

      // 模拟旧瓦片滚出视口被销毁，但新瓦片仍在等待
      tokenA.cancel();
      cacheManager.resumeThumbnails();

      final resultB = await futB;
      final resultA = await futA;
      expect(resultB, isNotNull);
      expect(resultA, isNotNull);
    });
  });
}
