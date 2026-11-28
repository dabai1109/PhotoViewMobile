import 'dart:async';
import 'dart:io';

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

/// 沉浸式原片大图查看器：
/// - Hero 平滑过渡 + 单击隐藏/显示毛玻璃栏
/// - 双指缩放 / 双击定点放大 / 单指下拉渐隐关闭
/// - 自动预加载前后 2 张原片至本地盘缓存（滑动秒开）
/// - 头部切片秒出 EXIF + 一键无损保存原片到系统相册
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

  // 缓存每页已就绪的原片与加载进度
  final Map<String, File> _readyOriginals = <String, File>{};
  final Map<String, double?> _loadingProgress = <String, double?>{};
  final Map<String, Future<PhotoExif>> _exifFutures = <String, Future<PhotoExif>>{};

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(0, widget.photos.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
    _schedulePreloadForIndex(_currentIndex);
    unawaited(_warmExifForIndex(_currentIndex));
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  SmbEntry get _currentEntry => widget.photos[_currentIndex];

  void _schedulePreloadForIndex(int index) {
    if (!widget.deps.sourceStore.settings.preloadAdjacentOriginals) return;
    widget.deps.cacheManager.preloadAdjacentOriginals(
      repository: widget.deps.repositoryFor(widget.source),
      source: widget.source,
      photos: widget.photos,
      currentIndex: index,
      radius: 2,
    );
  }

  Future<PhotoExif> _warmExifForIndex(int index) {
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
      final file = _readyOriginals[entry.path] ??
          await widget.deps.cacheManager.loadOriginalFile(
            repository: repo,
            source: widget.source,
            entry: entry,
          );
      _readyOriginals[entry.path] = file;

      await repo.saveOriginalToGallery(
        localFilePath: file.path,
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
        exifFuture: _warmExifForIndex(_currentIndex),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final entry = _currentEntry;
    final isOriginalReady = _readyOriginals.containsKey(entry.path);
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
                    setState(() {
                      _currentIndex = idx;
                      _currentZoomed = false;
                    });
                    _schedulePreloadForIndex(idx);
                    unawaited(_warmExifForIndex(idx));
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
                      onOriginalReady: (File file) {
                        if (mounted) {
                          setState(() => _readyOriginals[item.path] = file);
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
                                    isOriginalReady ? '原片已就绪' : '原片高速加载中',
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
