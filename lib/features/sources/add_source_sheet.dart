import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/di/app_dependencies.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/toast_overlay.dart';
import '../../data/models/discovered_host.dart';
import '../../data/models/smb_source.dart';

/// 新增或编辑 Windows SMB 共享源的底部毛玻璃表单
class AddSourceSheet extends StatefulWidget {
  const AddSourceSheet({
    super.key,
    required this.deps,
    this.initialSource,
    this.prefillHost,
    this.prefillName,
  });

  final AppDependencies deps;
  final SmbSource? initialSource;
  final String? prefillHost;
  final String? prefillName;

  static Future<SmbSource?> show(
    BuildContext context, {
    required AppDependencies deps,
    SmbSource? initialSource,
    String? prefillHost,
    String? prefillName,
  }) {
    return showModalBottomSheet<SmbSource>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext _) => AddSourceSheet(
        deps: deps,
        initialSource: initialSource,
        prefillHost: prefillHost,
        prefillName: prefillName,
      ),
    );
  }

  @override
  State<AddSourceSheet> createState() => _AddSourceSheetState();
}

class _AddSourceSheetState extends State<AddSourceSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _shareController;
  late final TextEditingController _userController;
  late final TextEditingController _passwordController;
  late final TextEditingController _domainController;

  bool _isGuest = false;
  bool _obscurePassword = true;
  bool _testing = false;
  bool _loadingShares = false;
  bool _saving = false;
  List<SmbShareInfo> _fetchedShares = const <SmbShareInfo>[];

  @override
  void initState() {
    super.initState();
    final src = widget.initialSource;
    _nameController = TextEditingController(
      text: src?.name ?? widget.prefillName ?? '',
    );
    _hostController = TextEditingController(
      text: src?.host ?? widget.prefillHost ?? '',
    );
    _portController = TextEditingController(text: '${src?.port ?? 445}');
    _shareController = TextEditingController(text: src?.shareName ?? '');
    _userController = TextEditingController(text: src?.username ?? '');
    _passwordController = TextEditingController();
    _domainController = TextEditingController(text: src?.domain ?? '');
    _isGuest = src?.isGuest ?? false;

    if (src != null && !src.isGuest) {
      unawaited(_loadExistingPassword(src.id));
    }
  }

  Future<void> _loadExistingPassword(String sourceId) async {
    final pwd = await widget.deps.sourceStore.readPassword(sourceId);
    if (mounted && _passwordController.text.isEmpty) {
      _passwordController.text = pwd;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _shareController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _domainController.dispose();
    super.dispose();
  }

  SmbSource _buildDraftSource() {
    final host = _hostController.text.trim();
    final share = _shareController.text.trim();
    final alias = _nameController.text.trim().isEmpty
        ? (share.isEmpty ? host : '$host / $share')
        : _nameController.text.trim();
    return SmbSource(
      id: widget.initialSource?.id ??
          'smb_${DateTime.now().microsecondsSinceEpoch}',
      name: alias,
      host: host,
      port: int.tryParse(_portController.text.trim()) ?? 445,
      shareName: share,
      username: _isGuest ? '' : _userController.text.trim(),
      domain: _domainController.text.trim(),
      isGuest: _isGuest,
      lastConnectedAtMs: widget.initialSource?.lastConnectedAtMs ?? 0,
    );
  }

  Future<void> _fetchRemoteShares() async {
    final host = _hostController.text.trim();
    if (host.isEmpty) {
      ToastOverlay.show(context, '请先输入 Windows 主机 IP 或名称', tone: ToastTone.error);
      return;
    }
    setState(() => _loadingShares = true);
    try {
      final shares = await widget.deps.nativeRepository.listShares(
        host: host,
        port: int.tryParse(_portController.text.trim()) ?? 445,
        username: _isGuest ? '' : _userController.text.trim(),
        password: _isGuest ? '' : _passwordController.text,
        domain: _domainController.text.trim(),
        isGuest: _isGuest,
      );
      if (!mounted) return;
      setState(() => _fetchedShares = shares);
      if (shares.isEmpty) {
        ToastOverlay.show(
          context,
          '未枚举到共享目录，可直接手动填写共享文件夹名',
          tone: ToastTone.info,
        );
      } else {
        ToastOverlay.show(
          context,
          '已发现 ${shares.length} 个可用共享文件夹',
          tone: ToastTone.success,
        );
      }
    } catch (e) {
      if (!mounted) return;
      ToastOverlay.show(context, '读取共享列表失败：$e', tone: ToastTone.error);
    } finally {
      if (mounted) setState(() => _loadingShares = false);
    }
  }

  Future<void> _testConnection() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _testing = true);
    try {
      final draft = _buildDraftSource();
      final ok = await widget.deps.nativeRepository.testConnection(
        draft,
        overridePassword: _passwordController.text,
      );
      if (!mounted) return;
      ToastOverlay.show(
        context,
        ok ? '连接成功！可正常访问 ${draft.displayAddress}' : '连接未通过验证',
        tone: ok ? ToastTone.success : ToastTone.error,
      );
    } catch (e) {
      if (!mounted) return;
      ToastOverlay.show(context, '连接失败：$e', tone: ToastTone.error);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    try {
      final draft = _buildDraftSource();
      await widget.deps.sourceStore.upsertSource(
        draft,
        password: _isGuest ? null : _passwordController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(draft);
    } catch (e) {
      if (!mounted) return;
      ToastOverlay.show(context, '保存失败：$e', tone: ToastTone.error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
            child: Form(
              key: _formKey,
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
                      Text(
                        widget.initialSource == null ? '添加 Windows 共享' : '编辑共享连接',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(CupertinoIcons.xmark_circle_fill,
                            color: palette.textTertiary),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _nameController,
                    decoration: const InputDecoration(
                      labelText: '图库名称（选填）',
                      hintText: '例如：书房台式机 · 照片库',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      Expanded(
                        flex: 3,
                        child: TextFormField(
                          controller: _hostController,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: '主机 IP 或计算机名 *',
                            hintText: '192.168.1.25',
                          ),
                          validator: (String? v) =>
                              (v == null || v.trim().isEmpty) ? '请输入主机地址' : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _portController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '端口',
                            hintText: '445',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: palette.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.hairline),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(CupertinoIcons.person_badge_minus,
                            size: 18, color: palette.textSecondary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '访客模式（无密码共享）',
                                style: TextStyle(
                                  color: palette.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                '适用于开启了匿名共享的 Windows 文件夹',
                                style: TextStyle(
                                  color: palette.textTertiary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        CupertinoSwitch(
                          value: _isGuest,
                          activeTrackColor: palette.accent,
                          onChanged: (bool val) => setState(() => _isGuest = val),
                        ),
                      ],
                    ),
                  ),
                  if (!_isGuest) ...<Widget>[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _userController,
                      decoration: const InputDecoration(
                        labelText: 'Windows 用户名',
                        hintText: '本地账户名或 Microsoft 邮箱',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _passwordController,
                      obscureText: _obscurePassword,
                      decoration: InputDecoration(
                        labelText: '密码',
                        hintText: '将加密存入系统 Keychain',
                        suffixIcon: IconButton(
                          onPressed: () =>
                              setState(() => _obscurePassword = !_obscurePassword),
                          icon: Icon(
                            _obscurePassword
                                ? CupertinoIcons.eye
                                : CupertinoIcons.eye_slash,
                            size: 18,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Icon(CupertinoIcons.lock_shield_fill,
                            size: 13, color: palette.success),
                        const SizedBox(width: 5),
                        Text(
                          '密码仅加密存储在 iOS Keychain / Android Keystore，不写入明文',
                          style: TextStyle(
                            color: palette.textTertiary,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: TextFormField(
                          controller: _shareController,
                          decoration: const InputDecoration(
                            labelText: '共享文件夹名称 *',
                            hintText: '例如：Photos',
                          ),
                          validator: (String? v) =>
                              (v == null || v.trim().isEmpty) ? '请填写共享目录名' : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 48,
                        child: OutlinedButton.icon(
                          onPressed: _loadingShares ? null : _fetchRemoteShares,
                          icon: _loadingShares
                              ? const CupertinoActivityIndicator(radius: 8)
                              : const Icon(CupertinoIcons.folder_badge_plus, size: 16),
                          label: const Text('扫描共享'),
                        ),
                      ),
                    ],
                  ),
                  if (_fetchedShares.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _fetchedShares.map((SmbShareInfo share) {
                        final selected = _shareController.text.trim() == share.name;
                        return ChoiceChip(
                          label: Text(share.name),
                          selected: selected,
                          selectedColor: palette.accentSoft,
                          labelStyle: TextStyle(
                            color: selected ? palette.accent : palette.textPrimary,
                            fontSize: 13,
                          ),
                          onSelected: (_) {
                            setState(() => _shareController.text = share.name);
                          },
                        );
                      }).toList(),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _testing ? null : _testConnection,
                          child: _testing
                              ? const CupertinoActivityIndicator(radius: 9)
                              : const Text('测试连接'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          onPressed: _saving ? null : _save,
                          child: _saving
                              ? const CupertinoActivityIndicator(radius: 9)
                              : const Text('保存共享源'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
