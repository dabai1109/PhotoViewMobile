import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../../../core/di/app_dependencies.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/smb_entry.dart';
import '../../../data/models/smb_source.dart';

/// 单页大图原片加载进度快照
class PhotoLoadProgress {
  const PhotoLoadProgress({
    required this.bytesReceived,
    required this.totalBytes,
    required this.bytesPerSecond,
  });

  final int bytesReceived;
  final int totalBytes;
  final double bytesPerSecond;

  double get fraction {
    if (totalBytes <= 0) return 0;
    return (bytesReceived / totalBytes).clamp(0.0, 1.0);
  }
}

/// 单页大图两阶段交互渲染器（复用稳定 SMB 主会话 + 视网膜分级解码加速）：
/// 1) 命中本地 1 GB 缓存时 0 延迟秒出；未命中先瞬时展示 L1 内存缩略图过渡
/// 2) 实时上报下载字节与速率；滑离未加载完页面自动中止旧下载释放连接
/// 3) 未缩放态按屏幕物理分辨率 1.5x 硬解（解码快 4~6 倍），双指放大自动切全像素原图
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
  final ValueChanged<File> onOriginalReady;
  final ValueChanged<PhotoLoadProgress?> onProgressChanged;

  @override
  State<InteractivePhotoPage> createState() => _InteractivePhotoPageState();
}

class _InteractivePhotoPageState extends State<InteractivePhotoPage>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  final TransformationController _transformController = TransformationController();
  late final AnimationController _zoomAnimController;
  Animation<Matrix4>? _zoomAnimation;

  Uint8List? _previewThumb;
  File? _originalFile;
  String? _error;
  bool _isZoomed = false;
  bool _loadingInFlight = false;
  DateTime? _loadStartedAt;
  TapDownDetails? _doubleTapDetails;

  late final String _taskId;
  StreamSubscription<NativeDownloadProgress>? _progressSub;

  @override
  bool get wantKeepAlive => true;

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

    // 1. 瞬时取内存缩略图首帧展示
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
      if (event.taskId == _taskId && mounted && _originalFile == null) {
        final started = _loadStartedAt ?? DateTime.now();
        final elapsedSec =
            DateTime.now().difference(started).inMilliseconds / 1000.0;
        final speed = elapsedSec > 0.05 ? event.bytesReceived / elapsedSec : 0.0;
        widget.onProgressChanged(
          PhotoLoadProgress(
            bytesReceived: event.bytesReceived,
            totalBytes: event.totalBytes > 0 ? event.totalBytes : widget.entry.size,
            bytesPerSecond: speed,
          ),
        );
      }
    });

    unawaited(_loadFullOriginal());
  }

  @override
  void dispose() {
    if (_loadingInFlight && _originalFile == null) {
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
      setState(() => _isZoomed = zoomedNow);
      widget.onScaleStateChanged(zoomedNow);
    }
  }

  Future<void> _loadFullOriginal() async {
    _loadingInFlight = true;
    _loadStartedAt = DateTime.now();
    try {
      final repo = widget.deps.repositoryFor(widget.source);
      final cached =
          await widget.deps.cacheManager.getCachedOriginalFile(widget.source, widget.entry);
      if (cached != null) {
        if (!mounted) return;
        setState(() {
          _originalFile = cached;
          _error = null;
        });
        widget.onOriginalReady(cached);
        widget.onProgressChanged(null);
        return;
      }

      widget.onProgressChanged(
        PhotoLoadProgress(
          bytesReceived: 0,
          totalBytes: widget.entry.size,
          bytesPerSecond: 0,
        ),
      );
      final downloaded = await widget.deps.cacheManager.loadOriginalFile(
        repository: repo,
        source: widget.source,
        entry: widget.entry,
        taskId: _taskId,
      );
      if (!mounted) return;
      setState(() {
        _originalFile = downloaded;
        _error = null;
      });
      widget.onOriginalReady(downloaded);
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
    super.build(context);
    final palette = AppPalette.of(context);
    final mq = MediaQuery.of(context);
    // 非缩放态按屏幕物理像素 1.5x 加速解码（48MP 相机原图解码提速 4~6 倍），放大时切换无损全分辨率
    final int? decodeWidth = _isZoomed
        ? null
        : (mq.size.width * mq.devicePixelRatio * 1.5)
            .round()
            .clamp(1440, 2560)
            .toInt();

    Widget content;
    if (_originalFile != null) {
      content = Image.file(
        _originalFile!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        cacheWidth: decodeWidth,
        filterQuality: FilterQuality.medium,
        errorBuilder: (BuildContext context, Object error, StackTrace? stackTrace) {
          return _buildErrorState(palette, '图片解码失败', error.toString());
        },
      );
    } else if (_previewThumb != null) {
      content = Image.memory(
        _previewThumb!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    } else if (_error != null) {
      content = _buildErrorState(palette, '原片加载失败', _error!);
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

  Widget _buildErrorState(AppPalette palette, String title, String detail) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(CupertinoIcons.exclamationmark_circle, color: palette.danger, size: 34),
          const SizedBox(height: 8),
          Text(
            title,
            style: TextStyle(color: palette.textPrimary, fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            detail,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _loadFullOriginal,
            child: const Text('重试加载'),
          ),
        ],
      ),
    );
  }
}
