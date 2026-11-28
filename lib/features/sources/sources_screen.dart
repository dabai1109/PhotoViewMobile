import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/constants/media_formats.dart';
import '../../core/di/app_dependencies.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/toast_overlay.dart';
import '../../data/models/discovered_host.dart';
import '../../data/models/smb_source.dart';
import '../gallery/gallery_screen.dart';
import '../settings/settings_screen.dart';
import 'add_source_sheet.dart';
import 'host_shares_sheet.dart';

/// 首页：局域网自动发现 + 多 Windows 共享源收藏管理 + 暗房演示图库入口
class SourcesScreen extends StatefulWidget {
  const SourcesScreen({
    super.key,
    required this.deps,
  });

  final AppDependencies deps;

  @override
  State<SourcesScreen> createState() => _SourcesScreenState();
}

class _SourcesScreenState extends State<SourcesScreen> {
  List<DiscoveredHost> _discoveredHosts = const <DiscoveredHost>[];
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    // 仅当用户尚未收藏任何共享源时，在首帧绘制完成后按需自动探测局域网主机；
    // 已有收藏源的二次打开零后台端口扫描，立即直出图库列表，避免占用本地网络与线程资源
    if (widget.deps.sourceStore.sources.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.deps.sourceStore.sources.isEmpty) {
          unawaited(_scanLanHosts());
        }
      });
    }
  }

  Future<void> _scanLanHosts() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      final hosts = await widget.deps.nativeRepository.discoverHosts(timeoutMs: 2600);
      if (!mounted) return;
      setState(() => _discoveredHosts = hosts);
    } catch (_) {
      // 局域网未连接或权限未授时不阻断界面
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _openSource(SmbSource source) async {
    if (!source.isDemo) {
      unawaited(widget.deps.sourceStore.touchLastConnected(source.id));
    }
    await Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (BuildContext _) => GalleryScreen(
          deps: widget.deps,
          source: source,
        ),
      ),
    );
  }

  Future<void> _addSource({String? prefillHost, String? prefillName}) async {
    final created = await AddSourceSheet.show(
      context,
      deps: widget.deps,
      prefillHost: prefillHost,
      prefillName: prefillName,
    );
    if (created != null && mounted) {
      ToastOverlay.show(context, '已收藏共享源「${created.name}」', tone: ToastTone.success);
    }
  }

  Future<void> _editSource(SmbSource source) async {
    final updated = await AddSourceSheet.show(
      context,
      deps: widget.deps,
      initialSource: source,
    );
    if (updated != null && mounted) {
      ToastOverlay.show(context, '已更新「${updated.name}」配置', tone: ToastTone.success);
    }
  }

  Future<void> _confirmRemoveSource(SmbSource source) async {
    final confirmed = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (BuildContext ctx) => CupertinoActionSheet(
        title: Text('移除共享源「${source.name}」？'),
        message: const Text('此操作仅删除本地收藏和 Keychain 凭据，不会影响 Windows 电脑上的任何文件。'),
        actions: <CupertinoActionSheetAction>[
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认移除'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('取消'),
        ),
      ),
    );
    if (confirmed == true) {
      await widget.deps.sourceStore.removeSource(source.id);
      if (mounted) {
        ToastOverlay.show(context, '已移除「${source.name}」');
      }
    }
  }

  Future<void> _onTapDiscoveredHost(DiscoveredHost host) async {
    final chosenSource = await HostSharesSheet.show(
      context,
      deps: widget.deps,
      host: host,
    );
    if (chosenSource != null && mounted) {
      await _openSource(chosenSource);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Scaffold(
      body: AnimatedBuilder(
        animation: widget.deps.sourceStore,
        builder: (BuildContext context, _) {
          final sources = widget.deps.sourceStore.sources;
          return CustomScrollView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: <Widget>[
              SliverAppBar(
                pinned: true,
                expandedHeight: 112,
                backgroundColor: palette.canvas.withValues(alpha: 0.88),
                flexibleSpace: FlexibleSpaceBar(
                  titlePadding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                  title: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '光匣',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 23,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.5,
                            ),
                          ),
                          Text(
                            'LAN SMB2 PHOTO VIEWER',
                            style: TextStyle(
                              color: palette.accent,
                              fontSize: 9,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                actions: <Widget>[
                  IconButton(
                    tooltip: '缓存与引擎设置',
                    onPressed: () {
                      unawaited(
                        Navigator.of(context).push(
                          CupertinoPageRoute<void>(
                            builder: (BuildContext _) =>
                                SettingsScreen(deps: widget.deps),
                          ),
                        ),
                      );
                    },
                    icon: Icon(CupertinoIcons.slider_horizontal_3,
                        color: palette.textSecondary, size: 21),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 14),
                    child: IconButton.filled(
                      tooltip: '手动添加 Windows 共享',
                      style: IconButton.styleFrom(
                        backgroundColor: palette.accentSoft,
                        foregroundColor: palette.accent,
                      ),
                      onPressed: () => _addSource(),
                      icon: const Icon(CupertinoIcons.plus, size: 20),
                    ),
                  ),
                ],
              ),
              CupertinoSliverRefreshControl(
                onRefresh: _scanLanHosts,
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                sliver: SliverList(
                  delegate: SliverChildListDelegate(<Widget>[
                    // 1. 已收藏共享源区
                    _SectionHeader(
                      title: '已收藏共享文件夹',
                      trailing: Text(
                        '${sources.length} 个图库',
                        style: AppTheme.tabularDigits.copyWith(
                          color: palette.textTertiary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (sources.isEmpty)
                      _EmptySourcesCard(
                        onAddTap: () => _addSource(),
                        onDemoTap: () => _openSource(SmbSource.demo()),
                      )
                    else
                      ...sources.map((SmbSource src) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _SourceCard(
                              source: src,
                              onTap: () => _openSource(src),
                              onEdit: () => _editSource(src),
                              onDelete: () => _confirmRemoveSource(src),
                            ),
                          )),

                    const SizedBox(height: 24),

                    // 2. 局域网自动发现区
                    _SectionHeader(
                      title: '局域网发现',
                      trailing: InkWell(
                        onTap: _scanning ? null : _scanLanHosts,
                        borderRadius: BorderRadius.circular(999),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              if (_scanning)
                                const CupertinoActivityIndicator(radius: 7)
                              else
                                Icon(CupertinoIcons.wifi, size: 14, color: palette.accent),
                              const SizedBox(width: 6),
                              Text(
                                _scanning ? '扫描局域网...' : '重新扫描',
                                style: TextStyle(
                                  color: palette.accent,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (_discoveredHosts.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: palette.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: palette.hairline),
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(CupertinoIcons.dot_radiowaves_left_right,
                                color: palette.textTertiary, size: 22),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _scanning
                                    ? '正在通过 Bonjour 与 445 端口并发探测同一 Wi-Fi 下的 Windows 共享主机...'
                                    : (sources.isNotEmpty
                                        ? '点击右上角「重新扫描」可发现局域网内新增的 Windows 共享主机，或点「+」手动输入 IP。'
                                        : '暂未发现局域网主机，请确保手机与 Windows 电脑在同一 Wi-Fi，或点击右上角「+」手动输入 IP。'),
                                style: TextStyle(
                                  color: palette.textSecondary,
                                  fontSize: 13,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      ..._discoveredHosts.map((DiscoveredHost host) => Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _DiscoveredHostTile(
                              host: host,
                              onTap: () => _onTapDiscoveredHost(host),
                            ),
                          )),

                    const SizedBox(height: 24),

                    // 3. 本地演示图库（随时零配置预览）
                    _SectionHeader(
                      title: '离线体验',
                      trailing: Text(
                        '零配置试看',
                        style: TextStyle(color: palette.textTertiary, fontSize: 12),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _DemoBannerCard(
                      onTap: () => _openSource(SmbSource.demo()),
                    ),
                  ]),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    this.trailing,
  });

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      children: <Widget>[
        Text(
          title,
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ),
        ),
        const Spacer(),
        if (trailing != null) trailing!,
      ],
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.source,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final SmbSource source;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: palette.hairline),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(CupertinoIcons.photo_on_rectangle,
                    color: palette.accent, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      source.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      source.displayAddress,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.tabularDigits.copyWith(
                        color: palette.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: <Widget>[
                        _MiniTag(
                          icon: source.isGuest
                              ? CupertinoIcons.person
                              : CupertinoIcons.lock_fill,
                          label: source.isGuest
                              ? '访客'
                              : (source.username.isEmpty ? '已存凭据' : source.username),
                          color: source.isGuest ? palette.textSecondary : palette.success,
                        ),
                        if (source.lastConnectedAtMs > 0) ...<Widget>[
                          const SizedBox(width: 8),
                          Text(
                            '上次 ${MediaFormats.formatShortDate(source.lastConnectedAtMs)}',
                            style: AppTheme.tabularDigits.copyWith(
                              color: palette.textTertiary,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                icon: Icon(CupertinoIcons.ellipsis_vertical,
                    size: 18, color: palette.textTertiary),
                color: palette.surfaceElevated,
                onSelected: (String value) {
                  if (value == 'edit') onEdit();
                  if (value == 'delete') onDelete();
                },
                itemBuilder: (BuildContext _) => <PopupMenuEntry<String>>[
                  const PopupMenuItem<String>(value: 'edit', child: Text('编辑连接')),
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Text('移除收藏', style: TextStyle(color: palette.danger)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DiscoveredHostTile extends StatelessWidget {
  const _DiscoveredHostTile({
    required this.host,
    required this.onTap,
  });

  final DiscoveredHost host;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: palette.hairline),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: palette.surfaceElevated,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(CupertinoIcons.desktopcomputer,
                    color: palette.textPrimary, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      host.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      host.host,
                      style: AppTheme.tabularDigits.copyWith(
                        color: palette.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  host.sourceLabel,
                  style: TextStyle(
                    color: palette.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Icon(CupertinoIcons.chevron_right,
                  size: 15, color: palette.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptySourcesCard extends StatelessWidget {
  const _EmptySourcesCard({
    required this.onAddTap,
    required this.onDemoTap,
  });

  final VoidCallback onAddTap;
  final VoidCallback onDemoTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return GlassSurface(
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(20),
      color: palette.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(CupertinoIcons.folder_badge_person_crop,
                    color: palette.accent, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '直连 Windows 共享图库',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'SMB2/3 零部署直连 · EXIF 切片秒开 · 无损存原片',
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
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.icon(
                  onPressed: onAddTap,
                  icon: const Icon(CupertinoIcons.plus, size: 16),
                  label: const Text('添加 Windows 共享'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: onDemoTap,
              child: const Text('先体验内置演示图库'),
            ),
          ),
        ],
      ),
    );
  }
}

class _DemoBannerCard extends StatelessWidget {
  const _DemoBannerCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: palette.hairline),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: <Color>[
                      palette.accent.withValues(alpha: 0.9),
                      palette.accent.withValues(alpha: 0.35),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(CupertinoIcons.camera_viewfinder,
                    color: Color(0xFF141008), size: 21),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '暗房演示图库（11 张多格式样片）',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '内置多级目录、HEIC/JPG/PNG/WebP/GIF 与完整相机 EXIF 参数',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(CupertinoIcons.chevron_right,
                  size: 16, color: palette.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(icon, size: 11, color: color),
        const SizedBox(width: 3),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
