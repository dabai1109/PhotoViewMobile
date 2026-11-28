import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../core/constants/media_formats.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/glass_surface.dart';
import '../../../data/models/photo_exif.dart';
import '../../../data/models/smb_entry.dart';
import '../../../data/models/smb_source.dart';

/// 摄影师级 EXIF 拍摄参数毛玻璃详情抽屉
class ExifDetailSheet extends StatelessWidget {
  const ExifDetailSheet({
    super.key,
    required this.source,
    required this.entry,
    required this.exifFuture,
  });

  final SmbSource source;
  final SmbEntry entry;
  final Future<PhotoExif> exifFuture;

  static Future<void> show(
    BuildContext context, {
    required SmbSource source,
    required SmbEntry entry,
    required Future<PhotoExif> exifFuture,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext _) => ExifDetailSheet(
        source: source,
        entry: entry,
        exifFuture: exifFuture,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return GlassSurface(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: SafeArea(
        top: false,
        child: FutureBuilder<PhotoExif>(
          future: exifFuture,
          builder: (BuildContext context, AsyncSnapshot<PhotoExif> snapshot) {
            final exif = snapshot.data;
            final loading = snapshot.connectionState == ConnectionState.waiting;

            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: palette.textTertiary.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              entry.name,
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 16.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${entry.extension.toUpperCase()} · ${MediaFormats.formatBytes(entry.size)}',
                              style: AppTheme.tabularDigits.copyWith(
                                color: palette.textSecondary,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (loading)
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: CupertinoActivityIndicator(radius: 9),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // 器材卡片 + 拍摄参数四格等宽数字条
                  if (exif != null && !exif.isEmpty) ...<Widget>[
                    if (exif.cameraTitle != null || exif.lensModel != null)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: palette.surfaceElevated.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: palette.hairline),
                        ),
                        child: Row(
                          children: <Widget>[
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                color: palette.accentSoft,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(CupertinoIcons.camera_fill,
                                  color: palette.accent, size: 18),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    exif.cameraTitle ?? '未知相机',
                                    style: TextStyle(
                                      color: palette.textPrimary,
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (exif.lensModel != null)
                                    Text(
                                      exif.lensModel!,
                                      style: TextStyle(
                                        color: palette.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        _MetricTile(
                          label: '光圈',
                          value: exif.apertureLabel ?? '—',
                        ),
                        const SizedBox(width: 8),
                        _MetricTile(
                          label: '快门',
                          value: exif.shutterLabel ?? '—',
                        ),
                        const SizedBox(width: 8),
                        _MetricTile(
                          label: 'ISO',
                          value: exif.iso != null ? '${exif.iso}' : '—',
                        ),
                        const SizedBox(width: 8),
                        _MetricTile(
                          label: '焦距',
                          value: exif.focalLength != null
                              ? '${exif.focalLength!.toStringAsFixed(0)}mm'
                              : '—',
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ] else if (!loading) ...<Widget>[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: palette.surfaceElevated.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: palette.hairline),
                      ),
                      child: Text(
                        '该图片未包含相机 EXIF 参数（常见于截图、PNG 或二次压缩图）',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],

                  // 详细文件属性表
                  _MetaRow(
                    label: '拍摄时间',
                    value: exif?.formattedDate ??
                        MediaFormats.formatDateTime(entry.modifiedAtMs),
                  ),
                  if (exif?.resolutionLabel != null)
                    _MetaRow(label: '像素尺寸', value: exif!.resolutionLabel!),
                  if (exif?.focalLengthLabel != null)
                    _MetaRow(label: '镜头焦段', value: exif!.focalLengthLabel!),
                  if (exif?.colorProfile != null)
                    _MetaRow(label: '色彩配置', value: exif!.colorProfile!),
                  if (exif?.gpsLabel != null)
                    _MetaRow(label: '拍摄坐标', value: exif!.gpsLabel!),
                  _MetaRow(
                    label: '修改时间',
                    value: MediaFormats.formatDateTime(entry.modifiedAtMs),
                  ),
                  _MetaRow(
                    label: '共享路径',
                    value: '${source.displayAddress}/${entry.path}',
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
        decoration: BoxDecoration(
          color: palette.surfaceElevated.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: palette.hairline),
        ),
        child: Column(
          children: <Widget>[
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.tabularDigits.copyWith(
                color: palette.accent,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                color: palette.textTertiary,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 78,
            child: Text(
              label,
              style: TextStyle(
                color: palette.textTertiary,
                fontSize: 12.5,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: AppTheme.tabularDigits.copyWith(
                color: palette.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
