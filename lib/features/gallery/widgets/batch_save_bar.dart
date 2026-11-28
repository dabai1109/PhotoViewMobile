import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../core/constants/media_formats.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/glass_surface.dart';

/// 批量多选无损保存原片的底部毛玻璃控制浮栏
class BatchSaveBar extends StatelessWidget {
  const BatchSaveBar({
    super.key,
    required this.selectedCount,
    required this.totalSelectedBytes,
    required this.allSelected,
    required this.isSaving,
    required this.completedCount,
    required this.totalCount,
    required this.currentFileProgress,
    required this.onToggleSelectAll,
    required this.onStartSave,
    required this.onCancelSave,
  });

  final int selectedCount;
  final int totalSelectedBytes;
  final bool allSelected;
  final bool isSaving;
  final int completedCount;
  final int totalCount;
  final double currentFileProgress;
  final VoidCallback onToggleSelectAll;
  final VoidCallback onStartSave;
  final VoidCallback onCancelSave;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final double overallProgress = totalCount > 0
        ? ((completedCount + currentFileProgress) / totalCount).clamp(0.0, 1.0)
        : 0;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: GlassSurface(
          borderRadius: BorderRadius.circular(20),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: isSaving
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const CupertinoActivityIndicator(radius: 9),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '正在无损保存原片到相册 ($completedCount / $totalCount)',
                            style: AppTheme.tabularDigits.copyWith(
                              color: palette.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: onCancelSave,
                          style: TextButton.styleFrom(
                            foregroundColor: palette.danger,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            minimumSize: const Size(0, 32),
                          ),
                          child: const Text('取消'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: overallProgress,
                        minHeight: 4,
                        backgroundColor: palette.hairline,
                        valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
                      ),
                    ),
                  ],
                )
              : Row(
                  children: <Widget>[
                    TextButton(
                      onPressed: onToggleSelectAll,
                      style: TextButton.styleFrom(
                        foregroundColor: palette.textPrimary,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: Text(allSelected ? '取消全选' : '全选'),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '已选 $selectedCount 张原片',
                            style: AppTheme.tabularDigits.copyWith(
                              color: palette.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            selectedCount > 0
                                ? '共 ${MediaFormats.formatBytes(totalSelectedBytes)} · 保留 EXIF'
                                : '轻触照片加入批量队列',
                            style: AppTheme.tabularDigits.copyWith(
                              color: palette.textSecondary,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: selectedCount > 0 ? onStartSave : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      icon: const Icon(CupertinoIcons.arrow_down_to_line, size: 16),
                      label: const Text('存原片'),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
