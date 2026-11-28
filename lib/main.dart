import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/di/app_dependencies.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // 屏幕方向配置异步生效，绝不阻塞首帧渲染
  unawaited(
    SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]),
  );

  final deps = AppDependencies.create();
  // 立即启动首帧渲染，避免在原生启动页停留白屏
  runApp(PhotoViewApp(deps: deps));
}
