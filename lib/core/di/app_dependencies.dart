import 'dart:async';

import '../../data/cache/photo_cache_manager.dart';
import '../../data/models/smb_source.dart';
import '../../data/repositories/demo_smb_repository.dart';
import '../../data/repositories/native_smb_repository.dart';
import '../../data/repositories/smb_repository.dart';
import '../../data/repositories/source_store.dart';

/// 轻量应用依赖容器（零外部 DI 框架开销）
class AppDependencies {
  AppDependencies({
    required this.sourceStore,
    required this.nativeRepository,
    required this.demoRepository,
    required this.cacheManager,
  });

  factory AppDependencies.create() {
    final store = SourceStore();
    final nativeRepo = NativeSmbRepository(sourceStore: store);
    final demoRepo = DemoSmbRepository();
    final cache = PhotoCacheManager();
    return AppDependencies(
      sourceStore: store,
      nativeRepository: nativeRepo,
      demoRepository: demoRepo,
      cacheManager: cache,
    );
  }

  final SourceStore sourceStore;
  final SmbRepository nativeRepository;
  final DemoSmbRepository demoRepository;
  final PhotoCacheManager cacheManager;

  Future<void> init() async {
    await sourceStore.init();
    cacheManager.updateConcurrency(sourceStore.settings.maxConcurrency);
    // 启动后后台校验本地缓存总大小，确保严格不超过 1 GB 上限
    unawaited(cacheManager.enforceDiskQuota());
  }

  SmbRepository repositoryFor(SmbSource source) {
    return source.isDemo ? demoRepository : nativeRepository;
  }
}
