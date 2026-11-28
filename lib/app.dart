import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'core/di/app_dependencies.dart';
import 'core/theme/app_theme.dart';
import 'features/sources/sources_screen.dart';

/// 光匣应用根组件：
/// - 首帧零阻塞直接渲染暗房界面，异步初始化持久化配置
/// - 监听前后台切换：退后台立即释放空闲 SMB 连接，避免切回时复用系统已断开的半死连接干等超时
/// - 监听系统内存压力：低内存时主动清空临时图片缓存，保障零崩溃
class PhotoViewApp extends StatefulWidget {
  const PhotoViewApp({
    super.key,
    required this.deps,
  });

  final AppDependencies deps;

  @override
  State<PhotoViewApp> createState() => _PhotoViewAppState();
}

class _PhotoViewAppState extends State<PhotoViewApp> with WidgetsBindingObserver {
  late bool _ready;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ready = widget.deps.sourceStore.isInitialized;
    if (!_ready) {
      unawaited(_bootstrap());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await widget.deps.init();
    if (mounted) {
      setState(() => _ready = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      // 退到后台时 iOS/Android 会挂起或回收 TCP Socket，提前主动清理连接池防止切回时卡死等待超时
      unawaited(widget.deps.nativeRepository.disconnectAll());
      widget.deps.cacheManager.clearOriginalMemoryCache();
    }
  }

  @override
  void didHaveMemoryPressure() {
    widget.deps.cacheManager.handleMemoryPressure();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.deps.sourceStore,
      builder: (BuildContext context, _) {
        return MaterialApp(
          title: '光匣 · 局域网照片查看器',
          debugShowCheckedModeBanner: false,
          themeMode: widget.deps.sourceStore.settings.themeMode,
          theme: AppTheme.buildLight(),
          darkTheme: AppTheme.buildDark(),
          home: _ready
              ? SourcesScreen(deps: widget.deps)
              : const _DarkroomBootPlaceholder(),
        );
      },
    );
  }
}

/// 极短初始化期间的暗房过渡画布（与原生启动页深黑色无缝衔接，彻底消除白屏）
class _DarkroomBootPlaceholder extends StatelessWidget {
  const _DarkroomBootPlaceholder();

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Scaffold(
      backgroundColor: palette.canvas,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '光匣',
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
            const SizedBox(height: 14),
            CupertinoActivityIndicator(radius: 10, color: palette.accent),
          ],
        ),
      ),
    );
  }
}
