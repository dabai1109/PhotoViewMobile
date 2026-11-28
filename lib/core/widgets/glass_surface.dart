import 'dart:ui';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// iOS 原生质感毛玻璃容器（带极细微边框，用于浮层栏、胶囊与抽屉）
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.padding,
    this.sigma = 22,
    this.color,
    this.borderColor,
    this.showBorder = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double sigma;
  final Color? color;
  final Color? borderColor;
  final bool showBorder;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: color ?? palette.glassFill,
            borderRadius: borderRadius,
            border: showBorder
                ? Border.all(
                    color: borderColor ?? palette.hairline,
                    width: 0.7,
                  )
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}
