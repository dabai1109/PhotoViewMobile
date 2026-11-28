import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../models/smb_source.dart';

/// 应用偏好设置（极速引擎与视觉主题参数）
class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.dark,
    this.gridColumns = 3,
    this.preferExifHeader = true,
    this.thumbnailMaxPixel = 420,
    this.maxConcurrency = 4,
    this.preloadAdjacentOriginals = true,
  });

  factory AppSettings.fromJson(Map<String, Object?> json) {
    final themeIndex = (json['themeMode'] as int?) ?? ThemeMode.dark.index;
    return AppSettings(
      themeMode: ThemeMode.values[themeIndex.clamp(0, ThemeMode.values.length - 1)],
      gridColumns: ((json['gridColumns'] as int?) ?? 3).clamp(3, 5),
      preferExifHeader: (json['preferExifHeader'] as bool?) ?? true,
      thumbnailMaxPixel: ((json['thumbnailMaxPixel'] as int?) ?? 420).clamp(240, 640),
      maxConcurrency: ((json['maxConcurrency'] as int?) ?? 4).clamp(2, 8),
      preloadAdjacentOriginals: (json['preloadAdjacentOriginals'] as bool?) ?? true,
    );
  }

  final ThemeMode themeMode;
  final int gridColumns;
  final bool preferExifHeader;
  final int thumbnailMaxPixel;
  final int maxConcurrency;
  final bool preloadAdjacentOriginals;

  Map<String, Object?> toJson() => <String, Object?>{
        'themeMode': themeMode.index,
        'gridColumns': gridColumns,
        'preferExifHeader': preferExifHeader,
        'thumbnailMaxPixel': thumbnailMaxPixel,
        'maxConcurrency': maxConcurrency,
        'preloadAdjacentOriginals': preloadAdjacentOriginals,
      };

  AppSettings copyWith({
    ThemeMode? themeMode,
    int? gridColumns,
    bool? preferExifHeader,
    int? thumbnailMaxPixel,
    int? maxConcurrency,
    bool? preloadAdjacentOriginals,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      gridColumns: gridColumns ?? this.gridColumns,
      preferExifHeader: preferExifHeader ?? this.preferExifHeader,
      thumbnailMaxPixel: thumbnailMaxPixel ?? this.thumbnailMaxPixel,
      maxConcurrency: maxConcurrency ?? this.maxConcurrency,
      preloadAdjacentOriginals:
          preloadAdjacentOriginals ?? this.preloadAdjacentOriginals,
    );
  }
}

/// 共享源与设置持久化中心（元数据存于 SharedPreferences，密码独立存于原生 Keychain / Keystore）
class SourceStore extends ChangeNotifier {
  SourceStore({
    SmbNativeBridge? bridge,
  }) : _bridge = bridge ?? SmbNativeBridge.instance;

  static const String _sourcesKey = 'photoview_smb_sources_v1';
  static const String _settingsKey = 'photoview_app_settings_v1';

  final SmbNativeBridge _bridge;
  final Map<String, String> _memorySecretFallback = <String, String>{};

  SharedPreferences? _prefs;
  List<SmbSource> _sources = <SmbSource>[];
  AppSettings _settings = const AppSettings();
  bool _initialized = false;

  List<SmbSource> get sources => List<SmbSource>.unmodifiable(_sources);
  AppSettings get settings => _settings;
  bool get isInitialized => _initialized;

  Future<void> init() async {
    if (_initialized) return;
    try {
      // 超时保护：防止原生持久化通道在极端异常下永久阻塞应用启动
      _prefs = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      _prefs = null;
    }

    final rawSources = _prefs?.getString(_sourcesKey);
    if (rawSources != null && rawSources.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSources) as List<Object?>;
        _sources = decoded
            .whereType<Map<String, Object?>>()
            .map(SmbSource.fromJson)
            .toList();
      } catch (_) {
        _sources = <SmbSource>[];
      }
    }

    final rawSettings = _prefs?.getString(_settingsKey);
    if (rawSettings != null && rawSettings.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSettings) as Map<String, Object?>;
        _settings = AppSettings.fromJson(decoded);
      } catch (_) {
        _settings = const AppSettings();
      }
    }

    _initialized = true;
    notifyListeners();
  }

  Future<void> upsertSource(SmbSource source, {String? password}) async {
    final idx = _sources.indexWhere((SmbSource item) => item.id == source.id);
    if (idx >= 0) {
      _sources[idx] = source;
    } else {
      _sources.insert(0, source);
    }
    await _persistSources();

    if (source.isGuest) {
      await deletePassword(source.id);
    } else if (password != null) {
      await savePassword(source.id, password);
    }
    notifyListeners();
  }

  Future<void> touchLastConnected(String sourceId) async {
    final idx = _sources.indexWhere((SmbSource item) => item.id == sourceId);
    if (idx < 0) return;
    _sources[idx] = _sources[idx].copyWith(
      lastConnectedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _persistSources();
    notifyListeners();
  }

  Future<void> removeSource(String sourceId) async {
    _sources.removeWhere((SmbSource item) => item.id == sourceId);
    await _persistSources();
    await deletePassword(sourceId);
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings next) async {
    _settings = next;
    await _prefs?.setString(_settingsKey, jsonEncode(next.toJson()));
    notifyListeners();
  }

  Future<void> savePassword(String sourceId, String password) async {
    final secretKey = _passwordKey(sourceId);
    _memorySecretFallback[secretKey] = password;
    try {
      await _bridge.writeSecret(key: secretKey, value: password);
    } on MissingPluginException {
      // 桌面测试/单元测试环境回退内存存储
    }
  }

  Future<String> readPassword(String sourceId) async {
    final secretKey = _passwordKey(sourceId);
    try {
      final value = await _bridge.readSecret(key: secretKey);
      if (value != null) {
        _memorySecretFallback[secretKey] = value;
        return value;
      }
    } on MissingPluginException {
      // 忽略
    }
    return _memorySecretFallback[secretKey] ?? '';
  }

  Future<void> deletePassword(String sourceId) async {
    final secretKey = _passwordKey(sourceId);
    _memorySecretFallback.remove(secretKey);
    try {
      await _bridge.deleteSecret(key: secretKey);
    } on MissingPluginException {
      // 忽略
    }
  }

  String _passwordKey(String sourceId) => 'smb_pwd_$sourceId';

  Future<void> _persistSources() async {
    final encoded = jsonEncode(_sources.map((SmbSource s) => s.toJson()).toList());
    await _prefs?.setString(_sourcesKey, encoded);
  }
}
