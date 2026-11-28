import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/media_formats.dart';
import '../../core/di/app_dependencies.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/toast_overlay.dart';
import '../../data/models/photo_exif.dart';
import '../../data/models/smb_entry.dart';
import '../../data/models/smb_source.dart';
import 'widgets/exif_detail_sheet.dart';
import 'widgets/interactive_photo_page.dart';

/// 沉浸式纯内存原片大图查看器（零手机磁盘缓存）：
/// - 进入即暂停后台缩略图排队，让当前原图 100% 独享专属 SMB 通道与 Wi-Fi 带宽
/// - 严格先渲染当前原图，就绪后再低干扰预加载下一张至内存，杜绝预加载倒挂拖慢首图
/// - 退出查看器立刻清空全部原图内存，绝不占用手机本地存储
/// - 点击「保存原片」直接从内存无损写入系统相册（0 临时文件，完整保留 EXIF）
class PhotoViewerScreen extends StatefulWidget {
  const PhotoViewerScreen({
    super.key,
    required this.deps,
    required this.source,
    required this.photos,
    required this.initialIndex,
    required this.heroTagBuilder,
  });

  final AppDependencies deps;
  final SmbSource source;
  final List<SmbEntry> photos;
  final int initialIndex;
  final String Function(SmbEntry entry) heroTagBuilder;

  @override
  State<PhotoViewerScreen> createState() => _PhotoViewerScreenState();
}

class _PhotoViewerScreenState extends State<PhotoViewerScreen> {
  late final PageController _pageController;
  late int _currentIndex;

  bool _chromeVisible = true;
  bool _currentZoomed = false;
  bool _savingOriginal = false;

  // 下拉关闭手势状态
  double _dragOffsetY = 0;

  // 记录已就绪页（实际字节保存在 PhotoCacheManager 轻量内存 LRU 中）与加载进度
  final Set<String> _readyPaths = <String>{};
  final Map<String, double?> _loadingProgress = <String, double?>{};
  final Map<String, Future<PhotoExif>> _exifFutures = <String, Future<PhotoExif>>{};
  Timer? _preloadTimer;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(0, widget.photos.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
    // 立即暂停画廊缩略图排队，把全部网络带宽留给当前原图
    widget.deps.cacheManager.pauseThumbnails();
  }

  @override
  void dispose() {
    _preloadTimer?.cancel();
    // 退出大图查看器立刻释放所有原图内存并恢复画廊缩略图加载
    widget.deps.cacheManager.clearOriginalMemoryCache();
    widget.deps.cacheManager.resumeThumbnails();
    _pageController.dispose();
    super.dispose();
  }

  SmbEntry get _currentEntry => widget.photos[_currentIndex];

  /// 仅在当前原图渲染完成后，延迟 180ms 低干扰预加载下一张至内存
  void _scheduleNextPreloadAfterCurrentReady(int readyIndex) {
    if (!widget.deps.sourceStore.settings.preloadAdjacentOriginals) return;
    if (readyIndex != _currentIndex) return;
    _preloadTimer?.cancel();
    _preloadTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || readyIndex != _currentIndex) return;
      widget.deps.cacheManager.preloadNextOriginalInMemory(
        repository: widget.deps.repositoryFor(widget.source),
        source: widget.source,
        photos: widget.photos,
        currentIndex: readyIndex,
      );
    });
  }

  Future<PhotoExif> _loadExifOnDemand(int index) {
    final entry = widget.photos[index];
    return _exifFutures.putIfAbsent(
      entry.path,
      () => widget.deps.cacheManager.loadExif(
        repository: widget.deps.repositoryFor(widget.source),
        source: widget.source,
        entry: entry,
      ),
    );
  }

  Future<void> _saveCurrentOriginal() async {
    if (_savingOriginal) return;
    final entry = _currentEntry;
    setState(() => _savingOriginal = true);

    try {
      final repo = widget.deps.repositoryFor(widget.source);
      final Uint8List bytes = widget.deps.cacheManager.getMemoryOriginal(widget.source, entry) ??
          await widget.deps.cacheManager.loadOriginalBytes(
            repository: repo,
            source: widget.source,
            entry: entry,
          );

      // 零临时文件直接从内存无损写入系统相册
      await repo.saveOriginalBytesToGallery(
        bytes: bytes,
        fileName: entry.name,
        creationTimestampMs:
            entry.createdAtMs > 0 ? entry.createdAtMs : entry.modifiedAtMs,
      );
      unawaited(HapticFeedback.mediumImpact());
      if (mounted) {
        ToastOverlay.show(
          context,
          '原片「${entry.name}」已无损保存到系统相册',
          tone: ToastTone.success,
        );
      }
    } catch (e) {
      if (mounted) {
        ToastOverlay.show(context, '保存失败：$e', tone: ToastTone.error);
      }
    } finally {
      if (mounted) setState(() => _savingOriginal = false);
    }
  }

  void _openExifSheet() {
    final entry = _currentEntry;
    unawaited(
      ExifDetailSheet.show(
        context,
        source: widget.source,
        entry: entry,
        exifFuture: _loadExifOnDemand(_currentIndex),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final entry = _currentEntry;
    final isOriginalReady = _readyPaths.contains(entry.path) ||
        widget.deps.cacheManager.getMemoryOriginal(widget.source, entry) != null;
    final progress = _loadingProgress[entry.path];

    final dismissFraction = (_dragOffsetY.abs() / 240).clamp(0.0, 1.0);
    final bgOpacity = (1.0 - dismissFraction * 0.65).clamp(0.2, 1.0);

    return Scaffold(
      backgroundColor: Colors.black.withValues(alpha: bgOpacity),
      body: GestureDetector(
        onVerticalDragUpdate: _currentZoomed
            ? null
            : (DragUpdateDetails details) {
                setState(() {
                  _dragOffsetY += details.delta.dy;
                });
              },
        onVerticalDragEnd: _currentZoomed
            ? null
            : (DragEndDetails details) {
                final velocityY = details.primaryVelocity ?? 0;
                if (_dragOffsetY > 110 || velocityY > 750) {
                  Navigator.of(context).pop();
                  return;
                }
                // 上滑手势快捷唤起 EXIF 拍摄详情面板
                if (_dragOffsetY < -85 || velocityY < -750) {
                  setState(() => _dragOffsetY = 0);
                  _openExifSheet();
                  return;
                }
                setState(() => _dragOffsetY = 0);
              },
        child: Stack(
          children: <Widget>[
            // 大图水平滑动区（带下拉随动缩放）
            Transform.translate(
              offset: Offset(0, _dragOffsetY > 0 ? _dragOffsetY : _dragOffsetY * 0.25),
              child: Transform.scale(
                scale: _dragOffsetY > 0 ? (1.0 - dismissFraction * 0.16) : 1.0,
                child: PageView.builder(
                  controller: _pageController,
                  physics: _currentZoomed
                      ? const NeverScrollableScrollPhysics()
                      : const BouncingScrollPhysics(),
                  itemCount: widget.photos.length,
                  onPageChanged: (int idx) {
                    _preloadTimer?.cancel();
                    setState(() {
                      _currentIndex = idx;
                      _currentZoomed = false;
                    });
                    final item = widget.photos[idx];
                    if (_readyPaths.contains(item.path) ||
                        widget.deps.cacheManager.getMemoryOriginal(widget.source, item) != null) {
                      _scheduleNextPreloadAfterCurrentReady(idx);
                    }
                  },
                  itemBuilder: (BuildContext _, int index) {
                    final item = widget.photos[index];
                    return InteractivePhotoPage(
                      key: ValueKey<String>(item.versionSignature),
                      deps: widget.deps,
                      source: widget.source,
                      entry: item,
                      heroTag: widget.heroTagBuilder(item),
                      onSingleTap: () =>
                          setState(() => _chromeVisible = !_chromeVisible),
                      onScaleStateChanged: (bool zoomed) {
                        if (index == _currentIndex && mounted) {
                          setState(() => _currentZoomed = zoomed);
                        }
                      },
                      onOriginalReady: (Uint8List _) {
                        if (mounted) {
                          setState(() => _readyPaths.add(item.path));
                          _scheduleNextPreloadAfterCurrentReady(index);
                        }
                      },
                      onProgressChanged: (double? fraction) {
                        if (mounted) {
                          setState(() => _loadingProgress[item.path] = fraction);
                        }
                      },
                    );
                  },
                ),
              ),
            ),

            // 顶部极细原片加载进度线（不遮挡主体）
            if (progress != null && !isOriginalReady)
              Positioned(
                top: MediaQuery.of(context).padding.top,
                left: 0,
                right: 0,
                child: LinearProgressIndicator(
                  value: progress > 0.06 ? progress : null,
                  minHeight: 2.2,
                  backgroundColor: Colors.transparent,
                  valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
                ),
              ),

            // 顶部悬浮毛玻璃导航条
            AnimatedPositioned(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              top: _chromeVisible ? 0 : -120,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                  child: Row(
                    children: <Widget>[
                      GlassSurface(
                        borderRadius: BorderRadius.circular(999),
                        color: const Color(0x99121318),
                        child: IconButton(
                          tooltip: '返回画廊',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(CupertinoIcons.chevron_left,
                              color: Colors.white, size: 20),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: GlassSurface(
                          borderRadius: BorderRadius.circular(999),
                          color: const Color(0x99121318),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 9),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  entry.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${_currentIndex + 1} / ${widget.photos.length}',
                                style: AppTheme.tabularDigits.copyWith(
                                  color: const Color(0xB3FFFFFF),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 底部悬浮玻璃工具栏（原片状态 + 一键无损存原片 + EXIF 拍摄详情）
            AnimatedPositioned(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              bottom: _chromeVisible ? 0 : -140,
              left: 0,
              right: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: GlassSurface(
                    borderRadius: BorderRadius.circular(22),
                    color: const Color(0xB3121318),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 11),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: isOriginalReady
                                          ? palette.success
                                          : palette.accent,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    isOriginalReady ? '原片已就绪（零缓存）' : '专属通道高速直读中',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${entry.extension.toUpperCase()} · ${MediaFormats.formatBytes(entry.size)} · 上滑看 EXIF',
                                style: AppTheme.tabularDigits.copyWith(
                                  color: const Color(0xA6FFFFFF),
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '查看 EXIF 拍摄参数',
                          onPressed: _openExifSheet,
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0x1FFFFFFF),
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(CupertinoIcons.info, size: 19),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: _savingOriginal ? null : _saveCurrentOriginal,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 40),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          icon: _savingOriginal
                              ? const CupertinoActivityIndicator(
                                  radius: 8,
                                  color: Color(0xFF141008),
                                )
                              : const Icon(CupertinoIcons.arrow_down_to_line,
                                  size: 16),
                          label: const Text('保存原片'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
