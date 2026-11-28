import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/di/app_dependencies.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/toast_overlay.dart';
import '../../data/models/discovered_host.dart';
import '../../data/models/smb_source.dart';

/// 点击局域网发现的 Windows 主机后：输入凭据并快速选取其上的共享目录
class HostSharesSheet extends StatefulWidget {
  const HostSharesSheet({
    super.key,
    required this.deps,
    required this.host,
  });

  final AppDependencies deps;
  final DiscoveredHost host;

  static Future<SmbSource?> show(
    BuildContext context, {
    required AppDependencies deps,
    required DiscoveredHost host,
  }) {
    return showModalBottomSheet<SmbSource>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext _) => HostSharesSheet(deps: deps, host: host),
    );
  }

  @override
  State<HostSharesSheet> createState() => _HostSharesSheetState();
}

class _HostSharesSheetState extends State<HostSharesSheet> {
  final _userController = TextEditingController();
  final _pwdController = TextEditingController();
  final _manualShareController = TextEditingController();

  bool _isGuest = false;
  bool _loading = false;
  bool _hasQueried = false;
  List<SmbShareInfo> _shares = const <SmbShareInfo>[];

  @override
  void dispose() {
    _userController.dispose();
    _pwdController.dispose();
    _manualShareController.dispose();
    super.dispose();
  }

  Future<void> _loadShares() async {
    setState(() => _loading = true);
    try {
      final repo = widget.host.source == 'demo'
          ? widget.deps.demoRepository
          : widget.deps.nativeRepository;
      final shares = await repo.listShares(
        host: widget.host.host,
        port: widget.host.port,
        username: _isGuest ? '' : _userController.text.trim(),
        password: _isGuest ? '' : _pwdController.text,
        isGuest: _isGuest,
      );
      if (!mounted) return;
      setState(() {
        _shares = shares;
        _hasQueried = true;
      });
      if (shares.isEmpty) {
        ToastOverlay.show(
          context,
          '主机未返回共享列表，请在下方直接填写共享名连接',
          tone: ToastTone.info,
        );
      }
    } catch (e) {
      if (!mounted) return;
      ToastOverlay.show(context, '验证失败，请核对 Windows 账号密码：$e', tone: ToastTone.error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _connectShare(String shareName) async {
    final trimmed = shareName.trim();
    if (trimmed.isEmpty) {
      ToastOverlay.show(context, '请输入共享文件夹名', tone: ToastTone.error);
      return;
    }

    final source = SmbSource(
      id: 'smb_${DateTime.now().microsecondsSinceEpoch}',
      name: '${widget.host.displayName} · $trimmed',
      host: widget.host.host,
      port: widget.host.port,
      shareName: trimmed,
      username: _isGuest ? '' : _userController.text.trim(),
      isGuest: _isGuest,
      isDemo: widget.host.source == 'demo',
      lastConnectedAtMs: DateTime.now().millisecondsSinceEpoch,
    );

    if (!source.isDemo) {
      await widget.deps.sourceStore.upsertSource(
        source,
        password: _isGuest ? null : _pwdController.text,
      );
    }

    if (!mounted) return;
    Navigator.of(context).pop(source);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: GlassSurface(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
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
                  children: <Widget>[
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(CupertinoIcons.desktopcomputer,
                          color: palette.accent, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            widget.host.displayName,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            'smb://${widget.host.host}:${widget.host.port}',
                            style: AppTheme.tabularDigits.copyWith(
                              fontSize: 12.5,
                              color: palette.textSecondary,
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
                    Text(
                      '访客登录',
                      style: TextStyle(color: palette.textPrimary, fontSize: 14),
                    ),
                    const Spacer(),
                    CupertinoSwitch(
                      value: _isGuest,
                      activeTrackColor: palette.accent,
                      onChanged: (bool v) => setState(() => _isGuest = v),
                    ),
                  ],
                ),
                if (!_isGuest) ...<Widget>[
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _userController,
                          decoration: const InputDecoration(
                            labelText: 'Windows 用户名',
                            hintText: 'Administrator',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _pwdController,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: '密码',
                            hintText: '存 Keychain',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _loading ? null : _loadShares,
                  icon: _loading
                      ? const CupertinoActivityIndicator(radius: 8)
                      : const Icon(CupertinoIcons.folder_open, size: 17),
                  label: const Text('连接并读取共享文件夹'),
                ),
                if (_shares.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 18),
                  Text(
                    '选择要收藏并浏览的共享目录',
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ..._shares.map((SmbShareInfo share) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        onTap: () => _connectShare(share.name),
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: palette.surfaceElevated,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: palette.hairline),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(CupertinoIcons.folder_fill,
                                  color: palette.accent, size: 20),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      share.name,
                                      style: TextStyle(
                                        color: palette.textPrimary,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15,
                                      ),
                                    ),
                                    if (share.comment.isNotEmpty)
                                      Text(
                                        share.comment,
                                        style: TextStyle(
                                          color: palette.textTertiary,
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
                  }),
                ],
                if (_hasQueried && _shares.isEmpty) ...<Widget>[
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _manualShareController,
                          decoration: const InputDecoration(
                            labelText: '直接输入共享文件夹名',
                            hintText: '例如：Photos',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: () =>
                              _connectShare(_manualShareController.text),
                          child: const Text('进入'),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
