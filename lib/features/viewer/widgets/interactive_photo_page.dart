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

/// 单页大图两阶段交互渲染器：
/// 1) 瞬时展示 L1 内存缩略图（零黑屏等待）
/// 2) 后台拉取原片流并实时回调进度，完成后丝滑替换为原片渲染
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
  final ValueChanged<File> onOriginalReady;
  final ValueChanged<double?> onProgressChanged;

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
        widget.onProgressChanged(event.fraction);
      }
    });

    unawaited(_loadFullOriginal());
  }

  @override
  void dispose() {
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

      widget.onProgressChanged(0.05);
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

    Widget content;
    if (_originalFile != null) {
      content = Image.file(
        _originalFile!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      );
    } else if (_previewThumb != null) {
      content = Image.memory(
        _previewThumb!,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    } else if (_error != null) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(CupertinoIcons.exclamationmark_circle,
              color: palette.danger, size: 34),
          const SizedBox(height: 8),
          Text(
            '原片加载失败',
            style: TextStyle(color: palette.textPrimary, fontSize: 15),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _loadFullOriginal,
            child: const Text('重试加载'),
          ),
        ],
      );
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
}
