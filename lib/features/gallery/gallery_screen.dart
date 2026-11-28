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

/// 极速画廊与多级 Windows 共享目录浏览页：
/// - 文件夹采用多列卡片网格直接平铺（纯目录全展开、混排可一键展开），告别费力的单行横向滑动
/// - 内置目录快速搜索弹窗，几十上百个文件夹一秒定位直达
/// - 批量保存直走原生零残留通道，不在手机本地留存任何缓存图片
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
  static const int _collapsedFolderLimit = 6;

  final ScrollController _scrollController = ScrollController();

  late String _currentPath;
  bool _loading = true;
  String? _error;

  List<SmbEntry> _folders = const <SmbEntry>[];
  List<SmbEntry> _rawPhotos = const <SmbEntry>[];
  List<SmbEntry> _visiblePhotos = const <SmbEntry>[];
  bool _foldersExpanded = false;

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
    _scrollController.dispose();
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
        _foldersExpanded = false;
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
    setState(() {
      _currentPath = nextPath;
      _foldersExpanded = false;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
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
        // 若内存中刚好有原片直接无损写入相册；否则由原生层流式拉取写相册并立即删临时文件，零缓存残留
        final memBytes = widget.deps.cacheManager.getMemoryOriginal(widget.source, entry);
        if (memBytes != null) {
          await repo.saveOriginalBytesToGallery(
            bytes: memBytes,
            fileName: entry.name,
            creationTimestampMs:
                entry.createdAtMs > 0 ? entry.createdAtMs : entry.modifiedAtMs,
          );
        } else {
          await repo.saveRemoteOriginalToGallery(
            widget.source,
            entry: entry,
            taskId: taskId,
          );
        }
        if (_batchCancelRequested) break;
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
        '已无损保存 $successCount 张原片至相册（零缓存残留）',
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
          transitionDuration: const Duration(milliseconds: 240),
          reverseTransitionDuration: const Duration(milliseconds: 200),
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

  /// 底部快速目录选择器（带关键词实时筛选，解决多文件夹查找痛点）
  Future<void> _showFolderPickerSheet() async {
    if (_folders.isEmpty) return;
    final selectedPath = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext ctx) => _FolderSearchSheet(
        title: _pathSegments.isEmpty ? widget.source.shareName : _pathSegments.last,
        folders: _folders,
      ),
    );
    if (selectedPath != null && mounted) {
      _navigateToPath(selectedPath);
    }
  }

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
    return AnimatedBuilder(
      animation: widget.deps.sourceStore,
      builder: (BuildContext context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final palette = AppPalette.of(context);
    final columns = widget.deps.sourceStore.settings.gridColumns;
    final screenWidth = MediaQuery.of(context).size.width;
    final folderColumns = screenWidth >= 600 ? 3 : 2;
    final isFolderOnlyDir = _folders.isNotEmpty && _rawPhotos.isEmpty;
    final bool canCollapseFolders =
        !isFolderOnlyDir && _folders.length > _collapsedFolderLimit;
    final List<SmbEntry> displayedFolders =
        (isFolderOnlyDir || _foldersExpanded || !canCollapseFolders)
            ? _folders
            : _folders.take(_collapsedFolderLimit).toList(growable: false);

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
              if (_folders.length > 3)
                IconButton(
                  tooltip: '搜索并跳转文件夹',
                  onPressed: _showFolderPickerSheet,
                  icon: Icon(
                    CupertinoIcons.folder_open,
                    size: 19,
                    color: palette.accent,
                  ),
                ),
              if (_visiblePhotos.isNotEmpty) ...<Widget>[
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
            ],
            if (_visiblePhotos.isNotEmpty)
              TextButton(
                onPressed: _batchSaving ? null : () => _toggleSelectionMode(),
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
                controller: _scrollController,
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
                    // 多列平铺文件夹卡片网格（无需横向滑动，一眼总览全部目录）
                    if (_folders.isNotEmpty) ...<Widget>[
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                        sliver: SliverToBoxAdapter(
                          child: Row(
                            children: <Widget>[
                              Text(
                                '文件夹 (${_folders.length})',
                                style: TextStyle(
                                  color: palette.textSecondary,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const Spacer(),
                              if (_folders.length > 4)
                                InkWell(
                                  onTap: _showFolderPickerSheet,
                                  borderRadius: BorderRadius.circular(999),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Icon(CupertinoIcons.search,
                                            size: 13, color: palette.accent),
                                        const SizedBox(width: 4),
                                        Text(
                                          '快速查找',
                                          style: TextStyle(
                                            color: palette.accent,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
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
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          14,
                          2,
                          14,
                          canCollapseFolders ? 4 : (isFolderOnlyDir ? 28 : 12),
                        ),
                        sliver: SliverGrid(
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: folderColumns,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            mainAxisExtent: 58,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (BuildContext _, int index) {
                              final folder = displayedFolders[index];
                              return _FolderGridCard(
                                name: folder.name,
                                onTap: () => _navigateToPath(folder.path),
                              );
                            },
                            childCount: displayedFolders.length,
                          ),
                        ),
                      ),
                      if (canCollapseFolders)
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                          sliver: SliverToBoxAdapter(
                            child: Center(
                              child: InkWell(
                                onTap: () => setState(
                                    () => _foldersExpanded = !_foldersExpanded),
                                borderRadius: BorderRadius.circular(999),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: palette.surface,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: palette.hairline),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        _foldersExpanded
                                            ? '收起部分文件夹'
                                            : '展开全部 ${_folders.length} 个文件夹',
                                        style: TextStyle(
                                          color: palette.accent,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        _foldersExpanded
                                            ? CupertinoIcons.chevron_up
                                            : CupertinoIcons.chevron_down,
                                        size: 13,
                                        color: palette.accent,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],

                    // 照片瀑布流网格（纯文件夹目录不再显示空图占位打扰视觉）
                    if (_visiblePhotos.isEmpty && !isFolderOnlyDir)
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
                    else if (_visiblePhotos.isNotEmpty)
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

/// 多列平铺文件夹卡片（支持 2 行完整名称展示，点击面积大，无需左右滑动）
class _FolderGridCard extends StatelessWidget {
  const _FolderGridCard({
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
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.hairline),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: palette.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(CupertinoIcons.folder_fill,
                    color: palette.accent, size: 18),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 13,
                    height: 1.22,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(CupertinoIcons.chevron_right,
                  size: 13, color: palette.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部文件夹快速搜索与直达抽屉
class _FolderSearchSheet extends StatefulWidget {
  const _FolderSearchSheet({
    required this.title,
    required this.folders,
  });

  final String title;
  final List<SmbEntry> folders;

  @override
  State<_FolderSearchSheet> createState() => _FolderSearchSheetState();
}

class _FolderSearchSheetState extends State<_FolderSearchSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _keyword = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final query = _keyword.trim().toLowerCase();
    final filtered = query.isEmpty
        ? widget.folders
        : widget.folders
            .where((SmbEntry f) => f.name.toLowerCase().contains(query))
            .toList(growable: false);

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72,
        ),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(top: BorderSide(color: palette.hairline)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(height: 10),
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.textTertiary.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '选择文件夹 · ${widget.title} (${widget.folders.length})',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(CupertinoIcons.xmark_circle_fill,
                          color: palette.textTertiary),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: TextField(
                  controller: _searchController,
                  onChanged: (String v) => setState(() => _keyword = v),
                  decoration: InputDecoration(
                    hintText: '输入关键词筛选文件夹...',
                    prefixIcon: Icon(CupertinoIcons.search,
                        size: 18, color: palette.textSecondary),
                    suffixIcon: _keyword.isNotEmpty
                        ? IconButton(
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _keyword = '');
                            },
                            icon: Icon(CupertinoIcons.clear_circled_solid,
                                size: 17, color: palette.textTertiary),
                          )
                        : null,
                  ),
                ),
              ),
              Flexible(
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Text(
                          '没有匹配「$_keyword」的文件夹',
                          style: TextStyle(
                              color: palette.textSecondary, fontSize: 13.5),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(16, 2, 16, 18),
                        itemCount: filtered.length,
                        separatorBuilder: (BuildContext context, int index) =>
                            const SizedBox(height: 6),
                        itemBuilder: (BuildContext _, int index) {
                          final folder = filtered[index];
                          return _FolderGridCard(
                            name: folder.name,
                            onTap: () => Navigator.of(context).pop(folder.path),
                          );
                        },
                      ),
              ),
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
