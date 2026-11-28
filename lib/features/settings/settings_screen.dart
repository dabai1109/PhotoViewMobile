import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/constants/media_formats.dart';
import '../../core/di/app_dependencies.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/toast_overlay.dart';
import '../../data/cache/photo_cache_manager.dart';

/// 极速引擎调优、磁盘/内存缓存管理、主题切换与 Windows 共享配置指南
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.deps,
  });

  final AppDependencies deps;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  CacheStats? _stats;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshStats());
  }

  Future<void> _refreshStats() async {
    final stats = await widget.deps.cacheManager.computeStats();
    if (mounted) {
      setState(() => _stats = stats);
    }
  }

  Future<void> _clearAllCache() async {
    setState(() => _clearing = true);
    await widget.deps.cacheManager.clearAllCaches();
    await _refreshStats();
    if (!mounted) return;
    setState(() => _clearing = false);
    ToastOverlay.show(context, '已清空全部缩略图与原片缓存', tone: ToastTone.success);
  }

  Future<void> _clearOriginalCache() async {
    setState(() => _clearing = true);
    await widget.deps.cacheManager.clearOriginalCacheOnly();
    await _refreshStats();
    if (!mounted) return;
    setState(() => _clearing = false);
    ToastOverlay.show(context, '已释放原片临时缓存（保留缩略图秒开缓存）', tone: ToastTone.success);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('引擎与缓存设置'),
      ),
      body: AnimatedBuilder(
        animation: widget.deps.sourceStore,
        builder: (BuildContext context, _) {
          final settings = widget.deps.sourceStore.settings;
          final stats = _stats;

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 36),
            children: <Widget>[
              // 1. 极速缓存状态面板
              const _SettingsSectionTitle(title: '缓存与流量节省'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: palette.hairline),
                ),
                child: Column(
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        _StatCell(
                          label: '缩略图盘缓存',
                          value: stats == null
                              ? '—'
                              : MediaFormats.formatBytes(stats.diskThumbBytes),
                          sub: stats == null ? '' : '${stats.diskThumbCount} 张',
                        ),
                        _StatCell(
                          label: '原片临时缓存',
                          value: stats == null
                              ? '—'
                              : MediaFormats.formatBytes(stats.diskOriginalBytes),
                          sub: stats == null ? '' : '${stats.diskOriginalCount} 张',
                        ),
                        _StatCell(
                          label: 'EXIF 切片省流',
                          value: stats == null
                              ? '—'
                              : MediaFormats.formatBytes(stats.estimatedBytesSaved),
                          sub: stats == null
                              ? ''
                              : '命中 ${(stats.exifFastHitRate * 100).toStringAsFixed(0)}%',
                          accent: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _clearing ? null : _clearOriginalCache,
                            child: const Text('仅清原片缓存'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _clearing ? null : _clearAllCache,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: palette.danger,
                            ),
                            child: const Text('清空全部缓存'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // 2. 极速加载引擎调优
              const _SettingsSectionTitle(title: '极速加载引擎'),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: palette.hairline),
                ),
                child: Column(
                  children: <Widget>[
                    _SwitchRow(
                      title: 'EXIF 头部切片极速加载',
                      subtitle: '优先仅读照片前 128KB 提取内嵌缩略图，省流 95%+',
                      value: settings.preferExifHeader,
                      onChanged: (bool val) {
                        unawaited(
                          widget.deps.sourceStore.updateSettings(
                            settings.copyWith(preferExifHeader: val),
                          ),
                        );
                      },
                    ),
                    const Divider(indent: 16),
                    _SwitchRow(
                      title: '大图前后原片自动预加载',
                      subtitle: '浏览大图时后台预取相邻 2 张原片，滑动与保存秒级完成',
                      value: settings.preloadAdjacentOriginals,
                      onChanged: (bool val) {
                        unawaited(
                          widget.deps.sourceStore.updateSettings(
                            settings.copyWith(preloadAdjacentOriginals: val),
                          ),
                        );
                      },
                    ),
                    const Divider(indent: 16),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Text(
                                '缩略图并发线程数',
                                style: TextStyle(
                                  color: palette.textPrimary,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '${settings.maxConcurrency} 路并发',
                                style: AppTheme.tabularDigits.copyWith(
                                  color: palette.accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          CupertinoSegmentedControl<int>(
                            groupValue: settings.maxConcurrency,
                            selectedColor: palette.accent,
                            unselectedColor: palette.surfaceElevated,
                            borderColor: palette.hairline,
                            children: const <int, Widget>{
                              4: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                child: Text('省电 4'),
                              ),
                              6: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                child: Text('均衡 6'),
                              ),
                              8: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                child: Text('极速 8'),
                              ),
                            },
                            onValueChanged: (int v) {
                              widget.deps.cacheManager.updateConcurrency(v);
                              unawaited(
                                widget.deps.sourceStore.updateSettings(
                                  settings.copyWith(maxConcurrency: v),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 22),

              // 3. 外观主题
              const _SettingsSectionTitle(title: '外观质感'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: palette.hairline),
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: CupertinoSegmentedControl<ThemeMode>(
                    groupValue: settings.themeMode,
                    selectedColor: palette.accent,
                    unselectedColor: palette.surfaceElevated,
                    borderColor: palette.hairline,
                    children: const <ThemeMode, Widget>{
                      ThemeMode.dark: Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('暗房深黑'),
                      ),
                      ThemeMode.light: Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('相纸浅色'),
                      ),
                      ThemeMode.system: Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('跟随系统'),
                      ),
                    },
                    onValueChanged: (ThemeMode mode) {
                      unawaited(
                        widget.deps.sourceStore.updateSettings(
                          settings.copyWith(themeMode: mode),
                        ),
                      );
                    },
                  ),
                ),
              ),

              const SizedBox(height: 22),

              // 4. Windows 共享文件夹快速配置指南
              const _SettingsSectionTitle(title: 'Windows 共享开启速查'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: palette.hairline),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _GuideStep(
                      step: '01',
                      title: '共享照片文件夹',
                      desc: '在 Windows 右键照片文件夹 → 属性 → 共享 → 高级共享 → 勾选「共享此文件夹」，记住共享名（如 Photos）。',
                    ),
                    SizedBox(height: 12),
                    _GuideStep(
                      step: '02',
                      title: '确认网络配置文件为「专用」',
                      desc: '在 Windows 设置 → 网络和 Internet → WLAN 中，将当前家庭 Wi-Fi 改为「专用网络」以放行 SMB 445 端口。',
                    ),
                    SizedBox(height: 12),
                    _GuideStep(
                      step: '03',
                      title: '填写局域网 IP 与 Windows 账户',
                      desc: '使用开机登录 Windows 的用户名与密码（Microsoft 账号请使用完整邮箱与账号密码，而非 PIN 码）。',
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SettingsSectionTitle extends StatelessWidget {
  const _SettingsSectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Text(
      title,
      style: TextStyle(
        color: palette.textSecondary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({
    required this.label,
    required this.value,
    required this.sub,
    this.accent = false,
  });

  final String label;
  final String value;
  final String sub;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            style: AppTheme.tabularDigits.copyWith(
              color: accent ? palette.accent : palette.textPrimary,
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            style: TextStyle(color: palette.textSecondary, fontSize: 11.5),
          ),
          if (sub.isNotEmpty)
            Text(
              sub,
              style: AppTheme.tabularDigits.copyWith(
                color: palette.textTertiary,
                fontSize: 10.5,
              ),
            ),
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: palette.textTertiary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          CupertinoSwitch(
            value: value,
            activeTrackColor: palette.accent,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _GuideStep extends StatelessWidget {
  const _GuideStep({
    required this.step,
    required this.title,
    required this.desc,
  });

  final String step;
  final String title;
  final String desc;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: palette.accentSoft,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            step,
            style: AppTheme.tabularDigits.copyWith(
              color: palette.accent,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                desc,
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 12.2,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
