import 'package:flutter/material.dart';

import 'core/di/app_dependencies.dart';
import 'core/theme/app_theme.dart';
import 'features/sources/sources_screen.dart';

/// 光匣应用根组件
class PhotoViewApp extends StatelessWidget {
  const PhotoViewApp({
    super.key,
    required this.deps,
  });

  final AppDependencies deps;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: deps.sourceStore,
      builder: (BuildContext context, _) {
        return MaterialApp(
          title: '光匣 · 局域网照片查看器',
          debugShowCheckedModeBanner: false,
          themeMode: deps.sourceStore.settings.themeMode,
          theme: AppTheme.buildLight(),
          darkTheme: AppTheme.buildDark(),
          home: SourcesScreen(deps: deps),
        );
      },
    );
  }
}
