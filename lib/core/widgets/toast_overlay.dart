import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'glass_surface.dart';

enum ToastTone { info, success, error }

/// 非阻塞悬浮胶囊提示（严格替代原生 alert 弹窗）
class ToastOverlay {
  ToastOverlay._();

  static OverlayEntry? _currentEntry;
  static Timer? _dismissTimer;

  static void show(
    BuildContext context,
    String message, {
    ToastTone tone = ToastTone.info,
    Duration duration = const Duration(milliseconds: 2300),
  }) {
    _dismissTimer?.cancel();
    _currentEntry?.remove();
    _currentEntry = null;

    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;

    final palette = AppPalette.of(context);
    final (IconData icon, Color iconColor) = switch (tone) {
      ToastTone.success => (CupertinoIcons.checkmark_circle_fill, palette.success),
      ToastTone.error => (CupertinoIcons.exclamationmark_triangle_fill, palette.danger),
      ToastTone.info => (CupertinoIcons.sparkles, palette.accent),
    };

    final entry = OverlayEntry(
      builder: (BuildContext ctx) {
        final topInset = MediaQuery.of(ctx).padding.top;
        return Positioned(
          top: topInset + 12,
          left: 20,
          right: 20,
          child: IgnorePointer(
            child: Center(
              child: Material(
                color: Colors.transparent,
                child: TweenAnimationBuilder<double>(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  tween: Tween<double>(begin: 0, end: 1),
                  builder: (BuildContext _, double value, Widget? child) {
                    return Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, -10 * (1 - value)),
                        child: child,
                      ),
                    );
                  },
                  child: GlassSurface(
                    borderRadius: BorderRadius.circular(999),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(icon, size: 17, color: iconColor),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            message,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    _currentEntry = entry;
    overlay.insert(entry);
    _dismissTimer = Timer(duration, () {
      entry.remove();
      if (_currentEntry == entry) {
        _currentEntry = null;
      }
    });
  }
}
