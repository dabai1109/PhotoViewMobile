import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../../../core/di/app_dependencies.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/smb_entry.dart';
import '../../../data/models/smb_source.dart';

/// 单页大图两阶段纯内存极速渲染器（零手机磁盘缓存）：
/// 1) 瞬时展示 L1 内存缩略图（零黑屏等待）
/// 2) 通过原生专属原图通道直读内存，完成后丝滑替换为原片；离开页面自动中止未完成的拉取
/// 3) 支持双指自由缩放、双击定点放大/还原，并自动上报缩放态以锁定外层 PageView
class InteractivePhotoPage extends StatefulWidget {
  const InteractivePhotoPage({
    super.key,
    required this.deps,
    required this.source,
    required this.entry,
    required this.heroTag,
    required this.onSingleTap,
    required this.onScaleStateChanged,
    required this.onOriginalReady,
    required this.onProgressChanged,
  });

  final AppDependencies deps;
  final SmbSource source;
  final SmbEntry entry;
  final String heroTag;
  final VoidCallback onSingleTap;
  final ValueChanged<bool> onScaleStateChanged;
  final ValueChanged<Uint8List> onOriginalReady;
  final ValueChanged<double?> onProgressChanged;

  @override
  State<InteractivePhotoPage> createState() => _InteractivePhotoPageState();
}

class _InteractivePhotoPageState extends State<InteractivePhotoPage>
    with SingleTickerProviderStateMixin {
  final TransformationController _transformController = TransformationController();
  late final AnimationController _zoomAnimController;
  Animation<Matrix4>? _zoomAnimation;

  Uint8List? _previewThumb;
  Uint8List? _originalBytes;
  String? _error;
  bool _isZoomed = false;
  bool _loadingInFlight = false;
  TapDownDetails? _doubleTapDetails;

  late final String _taskId;
  StreamSubscription<NativeDownloadProgress>? _progressSub;

  @override
  void initState() {
    super.initState();
    _taskId = widget.deps.cacheManager.buildOriginalKey(widget.source, widget.entry);
    _zoomAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_zoomAnimation != null) {
          _transformController.value = _zoomAnimation!.value;
        }
      });

    _transformController.addListener(_handleMatrixChanged);

    // 1. 若原图已在内存缓存中，0 帧直出原图；否则先瞬时展示内存缩略图占位
    final cachedOrig = widget.deps.cacheManager.getMemoryOriginal(widget.source, widget.entry);
    if (cachedOrig != null) {
      _originalBytes = cachedOrig;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.onOriginalReady(cachedOrig);
          widget.onProgressChanged(null);
        }
      });
    } else {
      final thumbKey = widget.deps.cacheManager.buildThumbKey(
        widget.source,
        widget.entry,
        widget.deps.sourceStore.settings.thumbnailMaxPixel,
      );
      _previewThumb = widget.deps.cacheManager.getMemoryThumbnail(thumbKey);

      _progressSub = widget.deps
          .repositoryFor(widget.source)
          .downloadProgressStream
          .listen((NativeDownloadProgress event) {
        if (event.taskId == _taskId && mounted && _originalBytes == null) {
          widget.onProgressChanged(event.fraction);
        }
      });

      unawaited(_loadFullOriginal());
    }
  }

  @override
  void dispose() {
    // 若用户已滑离当前页而原图尚未下完，立刻中止原生 SMB 流释放带宽给目标页
    if (_loadingInFlight && _originalBytes == null) {
      unawaited(widget.deps.repositoryFor(widget.source).cancelDownload(_taskId));
    }
    unawaited(_progressSub?.cancel());
    _transformController.removeListener(_handleMatrixChanged);
    _transformController.dispose();
    _zoomAnimController.dispose();
    super.dispose();
  }

  void _handleMatrixChanged() {
    final zoomedNow = _transformController.value.getMaxScaleOnAxis() > 1.03;
    if (zoomedNow != _isZoomed) {
      _isZoomed = zoomedNow;
      widget.onScaleStateChanged(zoomedNow);
    }
  }

  Future<void> _loadFullOriginal() async {
    _loadingInFlight = true;
    try {
      final repo = widget.deps.repositoryFor(widget.source);
      widget.onProgressChanged(0.05);
      final bytes = await widget.deps.cacheManager.loadOriginalBytes(
        repository: repo,
        source: widget.source,
        entry: widget.entry,
        taskId: _taskId,
      );
      if (!mounted) return;
      setState(() {
        _originalBytes = bytes;
        _error = null;
      });
      widget.onOriginalReady(bytes);
      widget.onProgressChanged(null);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
      widget.onProgressChanged(null);
    } finally {
      _loadingInFlight = false;
    }
  }

  void _handleDoubleTap() {
    final currentScale = _transformController.value.getMaxScaleOnAxis();
    final Matrix4 target;
    if (currentScale > 1.1) {
      target = Matrix4.identity();
    } else {
      final pos = _doubleTapDetails?.localPosition ?? Offset.zero;
      const double scale = 2.6;
      target = Matrix4.diagonal3Values(scale, scale, 1.0)
        ..setTranslationRaw(-pos.dx * (scale - 1), -pos.dy * (scale - 1), 0);
    }

    _zoomAnimation = Matrix4Tween(
      begin: _transformController.value,
      end: target,
    ).animate(CurvedAnimation(
      parent: _zoomAnimController,
      curve: Curves.easeOutCubic,
    ));
    _zoomAnimController.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final mq = MediaQuery.of(context);
    // 非放大态按屏幕物理像素 2x 限幅解码（兼顾视网膜锐度与极速解码，避免 48MP 原图卡顿）；放大态直解全分辨率
    final int? decodeWidth = _isZoomed
        ? null
        : (mq.size.width * mq.devicePixelRatio * 1.6)
            .round()
            .clamp(1440, 2880)
            .toInt();

    Widget content;
    if (_originalBytes != null) {
      content = Image.memory(
        _originalBytes!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        cacheWidth: decodeWidth,
        filterQuality: FilterQuality.medium,
        errorBuilder: (BuildContext context, Object error, StackTrace? stackTrace) {
          return _buildErrorState(palette, '图片格式暂不支持解码');
        },
      );
    } else if (_previewThumb != null) {
      content = Image.memory(
        _previewThumb!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    } else if (_error != null) {
      content = _buildErrorState(palette, '原片加载失败');
    } else {
      content = const CupertinoActivityIndicator(radius: 13, color: Colors.white);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onSingleTap,
      onDoubleTapDown: (TapDownDetails details) => _doubleTapDetails = details,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _transformController,
        minScale: 1.0,
        maxScale: 5.0,
        panEnabled: _isZoomed,
        child: Center(
          child: Hero(
            tag: widget.heroTag,
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _buildErrorState(AppPalette palette, String title) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(CupertinoIcons.exclamationmark_circle, color: palette.danger, size: 34),
        const SizedBox(height: 8),
        Text(
          title,
          style: TextStyle(color: palette.textPrimary, fontSize: 15),
        ),
        const SizedBox(height: 10),
        OutlinedButton(
          onPressed: _loadFullOriginal,
          child: const Text('重试加载'),
        ),
      ],
    );
  }
}
