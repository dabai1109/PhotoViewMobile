import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view_mobile/app.dart';
import 'package:photo_view_mobile/core/di/app_dependencies.dart';
import 'package:photo_view_mobile/data/cache/photo_cache_manager.dart';
import 'package:photo_view_mobile/data/repositories/demo_smb_repository.dart';
import 'package:photo_view_mobile/data/repositories/source_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('首页渲染并可一键进入内置暗房演示图库浏览照片', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final tempDir = await Directory.systemTemp.createTemp('photoview_widget_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final store = SourceStore();
    final demoRepo = DemoSmbRepository();
    final deps = AppDependencies(
      sourceStore: store,
      nativeRepository: demoRepo,
      demoRepository: demoRepo,
      cacheManager: PhotoCacheManager(overrideCacheRoot: tempDir),
    );
    await deps.init();

    await tester.pumpWidget(PhotoViewApp(deps: deps));
    await tester.pumpAndSettle();

    expect(find.text('光匣'), findsOneWidget);
    expect(find.text('先体验内置演示图库'), findsOneWidget);

    await tester.tap(find.text('先体验内置演示图库'));
    await tester.pumpAndSettle();

    // 验证成功进入画廊并展示演示子目录
    expect(find.text('暗房演示图库'), findsOneWidget);
    expect(find.text('2026_旅行精选'), findsOneWidget);
  });
}
