import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../core/di/app_dependencies.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/cache/photo_cache_manager.dart';
import '../../../data/models/smb_entry.dart';
import '../../../data/models/smb_source.dart';

/// 极速缩略图网格瓦片：
/// - 纯内存命中同步直出（0 帧闪烁）
/// - 滚出视口立即取消排队中的 SMB 请求
/// - 加载或解码失败自动静默重试 1 次，仍失败时提供清晰的轻触重试状态，杜绝无声灰块
class SmbThumbnailTile extends StatefulWidget {
  const SmbThumbnailTile({
    super.key,
    required this.deps,
    required this.source,
    required this.entry,
    required this.heroTag,
    required this.selectionMode,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final AppDependencies deps;
  final SmbSource source;
  final SmbEntry entry;
  final String heroTag;
  final bool selectionMode;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<SmbThumbnailTile> createState() => _SmbThumbnailTileState();
}

class _SmbThumbnailTileState extends State<SmbThumbnailTile> {
  Uint8List? _bytes;
  bool _failed = false;
  bool _didAutoRetry = false;
  ThumbnailRequestToken? _requestToken;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    _loadThumbnail();
  }

  @override
  void didUpdateWidget(covariant SmbThumbnailTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.versionSignature != widget.entry.versionSignature ||
        oldWidget.source.id != widget.source.id) {
      _cancelPending();
      _bytes = null;
      _failed = false;
      _didAutoRetry = false;
      _loadThumbnail();
    }
  }

  @override
  void dispose() {
    _cancelPending();
    super.dispose();
  }

  void _cancelPending() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _requestToken?.cancel();
    _requestToken = null;
  }

  void _loadThumbnail({bool forceFullDecode = false}) {
    final settings = widget.deps.sourceStore.settings;
    final key = widget.deps.cacheManager.buildThumbKey(
      widget.source,
      widget.entry,
      settings.thumbnailMaxPixel,
    );

    // 内存同步命中：首帧直出，无任何异步延迟
    if (!forceFullDecode) {
      final memHit = widget.deps.cacheManager.getMemoryThumbnail(key);
      if (memHit != null) {
        _bytes = memHit;
        _failed = false;
        return;
      }
    }

    final token = ThumbnailRequestToken();
    _requestToken = token;

    unawaited(
      widget.deps.cacheManager
          .loadThumbnail(
            repository: widget.deps.repositoryFor(widget.source),
            source: widget.source,
            entry: widget.entry,
            maxPixelSize: settings.thumbnailMaxPixel,
            preferExifHeader: forceFullDecode ? false : settings.preferExifHeader,
            token: token,
          )
          .then((Uint8List? data) {
        if (!mounted || token.isCancelled) return;
        if (data != null && data.isNotEmpty) {
          setState(() {
            _bytes = data;
            _failed = false;
          });
          return;
        }
        // 首次偶发失败自动延迟重试 1 次（关闭头部切片直接走主图完整硬解兜底）
        if (!_didAutoRetry) {
          _didAutoRetry = true;
          _retryTimer?.cancel();
          _retryTimer = Timer(const Duration(milliseconds: 550), () {
            if (mounted && _bytes == null) {
              _loadThumbnail(forceFullDecode: true);
            }
          });
          return;
        }
        setState(() {
          _bytes = null;
          _failed = true;
        });
      }),
    );
  }

  void _manualRetry() {
    if (!mounted) return;
    setState(() {
      _failed = false;
      _bytes = null;
    });
    _loadThumbnail(forceFullDecode: true);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final badge = widget.entry.badgeLabel;

    return GestureDetector(
      onTap: _failed && !widget.selectionMode ? _manualRetry : widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: widget.selected ? 0.92 : 1.0,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.selected ? 10 : 3),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Container(color: palette.placeholder),
              if (_bytes != null)
                Hero(
                  tag: widget.heroTag,
                  child: Image.memory(
                    _bytes!,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.low,
                    errorBuilder: (BuildContext context, Object error, StackTrace? stackTrace) {
                      return _buildFailedPlaceholder(palette);
                    },
                  ),
                )
              else if (_failed)
                _buildFailedPlaceholder(palette),

              // 格式角标（仅 HEIC / GIF / WebP / PNG 极简标注）
              if (badge != null && !widget.selectionMode)
                Positioned(
                  right: 5,
                  bottom: 5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: const Color(0xA6000000),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      badge,
                      style: const TextStyle(
                        color: Color(0xFFF5F5F7),
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                ),

              // 多选遮罩与勾选圈
              if (widget.selectionMode)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  color: widget.selected
                      ? palette.accent.withValues(alpha: 0.22)
                      : Colors.black.withValues(alpha: 0.08),
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.selected
                              ? palette.accent
                              : Colors.black.withValues(alpha: 0.45),
                          border: Border.all(
                            color: widget.selected ? palette.accent : Colors.white,
                            width: 1.6,
                          ),
                        ),
                        child: widget.selected
                            ? const Icon(
                                CupertinoIcons.check_mark,
                                size: 13,
                                color: Color(0xFF141008),
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFailedPlaceholder(AppPalette palette) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            CupertinoIcons.refresh,
            size: 18,
            color: palette.textTertiary.withValues(alpha: 0.8),
          ),
          const SizedBox(height: 3),
          Text(
            '重试',
            style: TextStyle(
              color: palette.textTertiary.withValues(alpha: 0.8),
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}
