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
/// - L1 内存命中同步直出（0 帧闪烁）
/// - 滚出视口立即取消排队中的 SMB 请求
/// - 多选状态平滑微缩放与高对比琥珀勾选环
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
  ThumbnailRequestToken? _requestToken;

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
      _requestToken?.cancel();
      _bytes = null;
      _failed = false;
      _loadThumbnail();
    }
  }

  @override
  void dispose() {
    _requestToken?.cancel();
    super.dispose();
  }

  void _loadThumbnail() {
    final settings = widget.deps.sourceStore.settings;
    final key = widget.deps.cacheManager.buildThumbKey(
      widget.source,
      widget.entry,
      settings.thumbnailMaxPixel,
    );

    // L1 内存同步命中：首帧直出，无任何异步延迟
    final memHit = widget.deps.cacheManager.getMemoryThumbnail(key);
    if (memHit != null) {
      _bytes = memHit;
      return;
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
            preferExifHeader: settings.preferExifHeader,
            token: token,
          )
          .then((Uint8List? data) {
        if (!mounted || token.isCancelled) return;
        setState(() {
          _bytes = data;
          _failed = data == null;
        });
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final badge = widget.entry.badgeLabel;

    return GestureDetector(
      onTap: widget.onTap,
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
                  ),
                )
              else if (_failed)
                Center(
                  child: Icon(
                    CupertinoIcons.photo,
                    size: 22,
                    color: palette.textTertiary.withValues(alpha: 0.6),
                  ),
                ),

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
}
