import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:smb_native_bridge/smb_native_bridge.dart';

import '../../core/constants/media_formats.dart';
import '../../core/di/app_dependencies.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/toast_overlay.dart';
import '../../data/models/smb_entry.dart';
import '../../data/models/smb_source.dart';
import '../viewer/photo_viewer_screen.dart';
import 'widgets/batch_save_bar.dart';
import 'widgets/smb_thumbnail_tile.dart';

/// 极速画廊与多级 Windows 共享目录浏览页
class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
    super.key,
    required this.deps,
    required this.source,
    this.initialPath = '',
  });

  final AppDependencies deps;
  final SmbSource source;
  final String initialPath;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late String _currentPath;
  bool _loading = true;
  String? _error;

  List<SmbEntry> _folders = const <SmbEntry>[];
  List<SmbEntry> _rawPhotos = const <SmbEntry>[];
  List<SmbEntry> _visiblePhotos = const <SmbEntry>[];

  GallerySortMode _sortMode = GallerySortMode.dateDesc;
  PhotoFormatFilter _formatFilter = PhotoFormatFilter.all;

  // 批量多选与无损保存状态
  bool _selectionMode = false;
  final Set<String> _selectedPaths = <String>{};
  bool _batchSaving = false;
  bool _batchCancelRequested = false;
  int _batchCompleted = 0;
  int _batchTotal = 0;
  double _currentItemProgress = 0;
  String? _activeDownloadTaskId;
  StreamSubscription<NativeDownloadProgress>? _progressSub;

  @override
  void initState() {
    super.initState();
    _currentPath = widget.initialPath;
    _progressSub = widget.deps
        .repositoryFor(widget.source)
        .downloadProgressStream
        .listen(_handleDownloadProgress);
    unawaited(_loadDirectory());
  }

  @override
  void dispose() {
    unawaited(_progressSub?.cancel());
    super.dispose();
  }

  void _handleDownloadProgress(NativeDownloadProgress event) {
    if (_activeDownloadTaskId == null || event.taskId != _activeDownloadTaskId) {
      return;
    }
    if (mounted) {
      setState(() => _currentItemProgress = event.fraction);
    }
  }

  Future<void> _loadDirectory({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final repo = widget.deps.repositoryFor(widget.source);
      final entries = await repo.listDirectory(widget.source, path: _currentPath);
      final dirs = entries.where((SmbEntry e) => e.isDirectory).toList()
        ..sort((SmbEntry a, SmbEntry b) =>
            a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      final photos = entries.where((SmbEntry e) => !e.isDirectory).toList();

      if (!mounted) return;
      setState(() {
        _folders = dirs;
        _rawPhotos = photos;
        _loading = false;
        _error = null;
        _selectedPaths.clear();
        _selectionMode = false;
        _applySortAndFilter();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  void _applySortAndFilter() {
    final filtered = _rawPhotos.where((SmbEntry item) {
      return _formatFilter.matchesExtension(item.extension);
    }).toList();
    filtered.sort((SmbEntry a, SmbEntry b) => SmbEntry.comparePhotos(a, b, _sortMode));
    _visiblePhotos = filtered;
  }

  void _navigateToPath(String nextPath) {
    if (nextPath == _currentPath) return;
    setState(() => _currentPath = nextPath);
    unawaited(_loadDirectory());
  }

  Future<void> _cycleGridColumns() async {
    final current = widget.deps.sourceStore.settings.gridColumns;
    final next = current >= 5 ? 3 : current + 1;
    await widget.deps.sourceStore.updateSettings(
      widget.deps.sourceStore.settings.copyWith(gridColumns: next),
    );
    if (mounted) {
      ToastOverlay.show(context, '网格密度已切换为 $next 列');
    }
  }

  void _toggleSelectionMode({String? initialPath}) {
    setState(() {
      _selectionMode = !_selectionMode;
      _selectedPaths.clear();
      if (_selectionMode && initialPath != null) {
        _selectedPaths.add(initialPath);
      }
    });
  }

  void _toggleItemSelection(SmbEntry entry) {
    setState(() {
      if (_selectedPaths.contains(entry.path)) {
        _selectedPaths.remove(entry.path);
      } else {
        _selectedPaths.add(entry.path);
      }
    });
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectedPaths.length == _visiblePhotos.length) {
        _selectedPaths.clear();
      } else {
        _selectedPaths
          ..clear()
          ..addAll(_visiblePhotos.map((SmbEntry e) => e.path));
      }
    });
  }

  Future<void> _startBatchSave() async {
    final targets = _visiblePhotos
        .where((SmbEntry e) => _selectedPaths.contains(e.path))
        .toList();
    if (targets.isEmpty) return;

    setState(() {
      _batchSaving = true;
      _batchCancelRequested = false;
      _batchCompleted = 0;
      _batchTotal = targets.length;
      _currentItemProgress = 0;
    });

    final repo = widget.deps.repositoryFor(widget.source);
    int successCount = 0;
    int failCount = 0;

    for (final entry in targets) {
      if (_batchCancelRequested) break;

      final taskId = 'batch_${DateTime.now().microsecondsSinceEpoch}_${entry.name}';
      _activeDownloadTaskId = taskId;
      if (mounted) {
        setState(() => _currentItemProgress = 0);
      }

      try {
        // 若本地原片缓存已命中则 0 秒直存，未命中则流式下载原片
        final localFile = await widget.deps.cacheManager.loadOriginalFile(
          repository: repo,
          source: widget.source,
          entry: entry,
          taskId: taskId,
        );
        if (_batchCancelRequested) break;
        await repo.saveOriginalToGallery(
          localFilePath: localFile.path,
          fileName: entry.name,
          creationTimestampMs:
              entry.createdAtMs > 0 ? entry.createdAtMs : entry.modifiedAtMs,
        );
        successCount++;
      } catch (_) {
        if (!_batchCancelRequested) {
          failCount++;
        }
      } finally {
        _activeDownloadTaskId = null;
        if (mounted) {
          setState(() {
            _batchCompleted++;
            _currentItemProgress = 0;
          });
        }
      }
    }

    if (!mounted) return;
    setState(() {
      _batchSaving = false;
      if (!_batchCancelRequested && failCount == 0) {
        _selectionMode = false;
        _selectedPaths.clear();
      }
    });

    if (_batchCancelRequested) {
      ToastOverlay.show(
        context,
        '已取消批量保存（已完成 $successCount 张原片）',
        tone: ToastTone.info,
      );
    } else if (failCount == 0) {
      ToastOverlay.show(
        context,
        '已无损保存 $successCount 张原片至相册（保留 EXIF）',
        tone: ToastTone.success,
      );
    } else {
      ToastOverlay.show(
        context,
        '成功 $successCount 张，失败 $failCount 张，请检查网络或相册权限',
        tone: ToastTone.error,
      );
    }
  }

  Future<void> _cancelBatchSave() async {
    _batchCancelRequested = true;
    final taskId = _activeDownloadTaskId;
    if (taskId != null) {
      await widget.deps.repositoryFor(widget.source).cancelDownload(taskId);
    }
  }

  void _openViewer(int index) {
    unawaited(
      Navigator.of(context).push(
        PageRouteBuilder<void>(
          opaque: false,
          transitionDuration: const Duration(milliseconds: 260),
          reverseTransitionDuration: const Duration(milliseconds: 220),
          pageBuilder: (
            BuildContext context,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) {
            return FadeTransition(
              opacity: animation,
              child: PhotoViewerScreen(
                deps: widget.deps,
                source: widget.source,
                photos: _visiblePhotos,
                initialIndex: index,
                heroTagBuilder: _heroTagFor,
              ),
            );
          },
        ),
      ),
    );
  }

  String _heroTagFor(SmbEntry entry) => 'photo_${widget.source.id}_${entry.path}';

  Future<void> _showSortAndFilterSheet() async {
    final palette = AppPalette.of(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext _, StateSetter setSheetState) {
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: palette.textTertiary.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '排序方式',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: GallerySortMode.values.map((GallerySortMode mode) {
                        final selected = _sortMode == mode;
                        return ChoiceChip(
                          label: Text(mode.label),
                          selected: selected,
                          selectedColor: palette.accentSoft,
                          labelStyle: TextStyle(
                            color: selected ? palette.accent : palette.textPrimary,
                            fontSize: 13,
                          ),
                          onSelected: (_) {
                            setSheetState(() {});
                            setState(() {
                              _sortMode = mode;
                              _applySortAndFilter();
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      '按图片格式筛选',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: PhotoFormatFilter.values.map((PhotoFormatFilter f) {
                        final selected = _formatFilter == f;
                        return ChoiceChip(
                          label: Text(f.label),
                          selected: selected,
                          selectedColor: palette.accentSoft,
                          labelStyle: TextStyle(
                            color: selected ? palette.accent : palette.textPrimary,
                            fontSize: 13,
                          ),
                          onSelected: (_) {
                            setSheetState(() {});
                            setState(() {
                              _formatFilter = f;
                              _applySortAndFilter();
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  List<String> get _pathSegments =>
      _currentPath.isEmpty ? const <String>[] : _currentPath.split('/');

  int get _selectedTotalBytes {
    int sum = 0;
    for (final p in _visiblePhotos) {
      if (_selectedPaths.contains(p.path)) sum += p.size;
    }
    return sum;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final columns = widget.deps.sourceStore.settings.gridColumns;

    return PopScope(
      canPop: _currentPath.isEmpty && !_selectionMode,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) return;
        if (_selectionMode && !_batchSaving) {
          setState(() {
            _selectionMode = false;
            _selectedPaths.clear();
          });
          return;
        }
        if (_currentPath.isNotEmpty) {
          final segs = _pathSegments;
          final parent = segs.length <= 1 ? '' : segs.sublist(0, segs.length - 1).join('/');
          _navigateToPath(parent);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: palette.canvas.withValues(alpha: 0.92),
          leading: IconButton(
            icon: const Icon(CupertinoIcons.back),
            onPressed: () {
              if (_currentPath.isNotEmpty) {
                final segs = _pathSegments;
                final parent = segs.length <= 1
                    ? ''
                    : segs.sublist(0, segs.length - 1).join('/');
                _navigateToPath(parent);
              } else {
                Navigator.of(context).pop();
              }
            },
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                _pathSegments.isEmpty ? widget.source.name : _pathSegments.last,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                _loading
                    ? '正在读取局域网目录...'
                    : '${_visiblePhotos.length} 张照片${_folders.isEmpty ? '' : ' · ${_folders.length} 个文件夹'}',
                style: AppTheme.tabularDigits.copyWith(
                  color: palette.textSecondary,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
          actions: <Widget>[
            if (!_selectionMode) ...<Widget>[
              IconButton(
                tooltip: '切换网格列数',
                onPressed: _cycleGridColumns,
                icon: Icon(
                  columns == 3
                      ? CupertinoIcons.square_grid_3x2
                      : CupertinoIcons.square_grid_4x3_fill,
                  size: 19,
                  color: palette.textSecondary,
                ),
              ),
              IconButton(
                tooltip: '排序与格式筛选',
                onPressed: _showSortAndFilterSheet,
                icon: Icon(
                  CupertinoIcons.arrow_up_arrow_down,
                  size: 19,
                  color: _formatFilter != PhotoFormatFilter.all
                      ? palette.accent
                      : palette.textSecondary,
                ),
              ),
            ],
            TextButton(
              onPressed: _visiblePhotos.isEmpty || _batchSaving
                  ? null
                  : () => _toggleSelectionMode(),
              child: Text(
                _selectionMode ? '完成' : '选择',
                style: TextStyle(
                  color: palette.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: Stack(
          children: <Widget>[
            RefreshIndicator(
              color: palette.accent,
              onRefresh: () => _loadDirectory(silent: true),
              child: CustomScrollView(
                cacheExtent: 680,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: <Widget>[
                  // 面包屑路径导航条
                  SliverToBoxAdapter(
                    child: _BreadcrumbBar(
                      rootLabel: widget.source.shareName,
                      segments: _pathSegments,
                      onSelectDepth: (int depth) {
                        if (depth < 0) {
                          _navigateToPath('');
                        } else {
                          _navigateToPath(
                            _pathSegments.sublist(0, depth + 1).join('/'),
                          );
                        }
                      },
                    ),
                  ),

                  if (_loading)
                    const SliverFillRemaining(
                      child: Center(child: CupertinoActivityIndicator(radius: 13)),
                    )
                  else if (_error != null)
                    SliverFillRemaining(
                      child: _GalleryErrorView(
                        message: _error!,
                        onRetry: () => unawaited(_loadDirectory()),
                      ),
                    )
                  else ...<Widget>[
                    // 子文件夹紧凑卡片区
                    if (_folders.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                        sliver: SliverToBoxAdapter(
                          child: SizedBox(
                            height: 54,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: _folders.length,
                              separatorBuilder: (BuildContext context, int index) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (BuildContext _, int index) {
                                final folder = _folders[index];
                                return _FolderChip(
                                  name: folder.name,
                                  onTap: () => _navigateToPath(folder.path),
                                );
                              },
                            ),
                          ),
                        ),
                      ),

                    // 照片瀑布流网格
                    if (_visiblePhotos.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(CupertinoIcons.photo_on_rectangle,
                                  size: 40, color: palette.textTertiary),
                              const SizedBox(height: 10),
                              Text(
                                _formatFilter == PhotoFormatFilter.all
                                    ? '当前目录暂无图片文件'
                                    : '当前目录下没有 ${_formatFilter.label} 格式图片',
                                style: TextStyle(
                                  color: palette.textSecondary,
                                  fontSize: 14,
                                ),
                              ),
                              if (_formatFilter != PhotoFormatFilter.all) ...<Widget>[
                                const SizedBox(height: 10),
                                TextButton(
                                  onPressed: () {
                                    setState(() {
                                      _formatFilter = PhotoFormatFilter.all;
                                      _applySortAndFilter();
                                    });
                                  },
                                  child: const Text('重置格式筛选'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          2,
                          2,
                          2,
                          _selectionMode ? 110 : 28,
                        ),
                        sliver: SliverGrid(
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: columns,
                            mainAxisSpacing: 2,
                            crossAxisSpacing: 2,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (BuildContext _, int index) {
                              final entry = _visiblePhotos[index];
                              return SmbThumbnailTile(
                                key: ValueKey<String>(entry.versionSignature),
                                deps: widget.deps,
                                source: widget.source,
                                entry: entry,
                                heroTag: _heroTagFor(entry),
                                selectionMode: _selectionMode,
                                selected: _selectedPaths.contains(entry.path),
                                onTap: () {
                                  if (_selectionMode) {
                                    _toggleItemSelection(entry);
                                  } else {
                                    _openViewer(index);
                                  }
                                },
                                onLongPress: () {
                                  if (!_selectionMode) {
                                    _toggleSelectionMode(initialPath: entry.path);
                                  }
                                },
                              );
                            },
                            childCount: _visiblePhotos.length,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),

            // 底部批量保存原片浮栏
            if (_selectionMode)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: BatchSaveBar(
                  selectedCount: _selectedPaths.length,
                  totalSelectedBytes: _selectedTotalBytes,
                  allSelected: _visiblePhotos.isNotEmpty &&
                      _selectedPaths.length == _visiblePhotos.length,
                  isSaving: _batchSaving,
                  completedCount: _batchCompleted,
                  totalCount: _batchTotal,
                  currentFileProgress: _currentItemProgress,
                  onToggleSelectAll: _toggleSelectAll,
                  onStartSave: _startBatchSave,
                  onCancelSave: _cancelBatchSave,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BreadcrumbBar extends StatelessWidget {
  const _BreadcrumbBar({
    required this.rootLabel,
    required this.segments,
    required this.onSelectDepth,
  });

  final String rootLabel;
  final List<String> segments;
  final ValueChanged<int> onSelectDepth;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        children: <Widget>[
          _CrumbItem(
            label: rootLabel,
            isCurrent: segments.isEmpty,
            onTap: () => onSelectDepth(-1),
          ),
          for (int i = 0; i < segments.length; i++) ...<Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Icon(CupertinoIcons.chevron_right,
                  size: 12, color: palette.textTertiary),
            ),
            _CrumbItem(
              label: segments[i],
              isCurrent: i == segments.length - 1,
              onTap: () => onSelectDepth(i),
            ),
          ],
        ],
      ),
    );
  }
}

class _CrumbItem extends StatelessWidget {
  const _CrumbItem({
    required this.label,
    required this.isCurrent,
    required this.onTap,
  });

  final String label;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Center(
      child: InkWell(
        onTap: isCurrent ? null : onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Text(
            label,
            style: TextStyle(
              color: isCurrent ? palette.accent : palette.textSecondary,
              fontSize: 12.5,
              fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderChip extends StatelessWidget {
  const _FolderChip({
    required this.name,
    required this.onTap,
  });

  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(CupertinoIcons.folder_fill, color: palette.accent, size: 18),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(CupertinoIcons.chevron_right,
                  size: 13, color: palette.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

class _GalleryErrorView extends StatelessWidget {
  const _GalleryErrorView({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(CupertinoIcons.wifi_exclamationmark,
                size: 40, color: palette.danger),
            const SizedBox(height: 12),
            Text(
              '无法访问该共享目录',
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: palette.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(CupertinoIcons.refresh, size: 16),
              label: const Text('重试连接'),
            ),
          ],
        ),
      ),
    );
  }
}
