import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view_mobile/app.dart';
import 'package:photo_view_mobile/core/di/app_dependencies.dart';
import 'package:photo_view_mobile/data/cache/photo_cache_manager.dart';
import 'package:photo_view_mobile/data/repositories/demo_smb_repository.dart';
import 'package:photo_view_mobile/data/repositories/source_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('首页渲染并可一键进入内置暗房演示图库浏览多列文件夹与照片', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});

    final store = SourceStore();
    final demoRepo = DemoSmbRepository();
    addTearDown(demoRepo.dispose);

    final deps = AppDependencies(
      sourceStore: store,
      nativeRepository: demoRepo,
      demoRepository: demoRepo,
      cacheManager: PhotoCacheManager(enableDiskCache: false),
    );
    await deps.init();

    await tester.pumpWidget(PhotoViewApp(deps: deps));
    await tester.pumpAndSettle();

    expect(find.text('光匣'), findsOneWidget);
    expect(find.text('先体验内置演示图库'), findsOneWidget);

    await tester.tap(find.text('先体验内置演示图库'));
    await tester.pumpAndSettle();

    // 验证成功进入画廊并以多列网格直接平铺展示演示子目录
    expect(find.text('暗房演示图库'), findsOneWidget);
    expect(find.text('2026_旅行精选'), findsOneWidget);
    expect(find.text('人像原片'), findsOneWidget);
  });
}
