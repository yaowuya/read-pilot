import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/change_source_settings.dart';
import '../../domain/reader_settings.dart';
import '../../domain/source_health.dart';
import '../../domain/source_switch_candidate.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'book_cover.dart';
import 'common.dart';

/// Design 10: both detail and reader use the same translucent scrim and panel.
Future<Book?> showSourceSwitcher(
  BuildContext context, {
  required AppController controller,
  required Book book,
  int? chapterIndex,
}) {
  // 只固定手动夜间。系统明暗要由路由继承，否则已打开的换源菜单会留在旧主题。
  final manualNight = controller.settings.theme == ReaderTheme.dark;
  return showModalBottomSheet<Book>(
    context: context,
    isScrollControlled: true,
    showDragHandle:
        false, // The draggable header draws the single short handle.
    barrierColor: const Color(0x3D141B26),
    backgroundColor: manualNight ? AppPalette.dark.surface : null,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    constraints: const BoxConstraints(maxWidth: 600),
    builder: (_) {
      final sheet = SourceSwitchSheet(
        controller: controller,
        book: book,
        chapterIndex: chapterIndex,
      );
      return manualNight
          ? Theme(data: appTheme(Brightness.dark), child: sheet)
          : sheet;
    },
  );
}

/// Presents bounded source-search states and delegates switching to the controller.
class SourceSwitchSheet extends StatefulWidget {
  const SourceSwitchSheet({
    super.key,
    required this.controller,
    required this.book,
    this.chapterIndex,
  });

  final AppController controller;
  final Book book;

  /// 阅读页传入当前章节后，才能只替换这一章的正文。
  final int? chapterIndex;

  @override
  State<SourceSwitchSheet> createState() => _SourceSwitchSheetState();
}

class _SourceSwitchSheetState extends State<SourceSwitchSheet> {
  Color get _paper => context.appColors.surface;
  Color get _surface =>
      context.appTone(const Color(0xFFF6F8FA), AppPalette.dark.panel);
  Color get _ink => context.appColors.ink;
  Color get _muted =>
      context.appTone(const Color(0xFF727D8E), AppPalette.dark.muted);
  Color get _line => context.appColors.line;
  Color get _accent => context.appColors.blue;
  Color get _tint => context.appColors.softBlue;
  bool _stopped = false;

  /// 打开时占屏比例：上方留出正文，用户能一边看当前页一边挑书源。
  static const _initialSize = .85;

  /// 向上拖到顶时占屏比例。
  static const _maxSize = .9;

  /// 向下拖到底时占屏比例，再往下就是关闭。
  static const _minSize = .4;

  /// 头部图标按钮收紧到 36 见方：一行里要塞下计数、选项、刷新、关闭，
  /// 默认 48 的点击区会把中间那行状态文字挤没。
  static final ButtonStyle _headerButtonStyle = IconButton.styleFrom(
    minimumSize: const Size(36, 36),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
  );

  final _sheetController = DraggableScrollableController();
  final _filter = TextEditingController();
  SourceCandidateSearchResult? _result;
  Completer<void>? _abort;
  String? _error;
  String? _switchingId;
  bool _loading = true;
  bool _manualReload = false;
  bool _sortBySource = false;
  late ChangeSourceSettings _settings;
  int _processed = 0;
  int _total = 0;
  int _pendingMetadata = 0;

  /// Scrolling the candidate list pauses catalog/chapter decoration so parsing
  /// does not compete with the frame being scrolled.
  final _metadataPaused = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _settings = widget.controller.changeSourceSettings;
    unawaited(_restoreOrLoad());
  }

  @override
  void dispose() {
    if (!(_abort?.isCompleted ?? true)) _abort!.complete();
    _metadataPaused.dispose();
    _sheetController.dispose();
    _filter.dispose();
    super.dispose();
  }

  Future<void> _restoreOrLoad() async {
    try {
      final cached = await widget.controller.sourceCandidateCacheFor(
        widget.book,
      );
      if (!mounted ||
          !_loading ||
          _abort != null ||
          _scope != _SourceScope.all) {
        return;
      }
      if (cached != null) {
        setState(() {
          _result = cached;
          _loading = false;
          _processed = 0;
          _total = 0;
          _pendingMetadata = 0;
        });
        return;
      }
    } catch (_) {
      // A corrupted or unavailable cache must not prevent a live source search.
    }
    if (mounted && _loading && _abort == null && _scope == _SourceScope.all) {
      await _reload();
    }
  }

  /// Start a fresh search. Manual refreshes intentionally clear the displayed
  /// snapshot first: every row that returns afterwards belongs to this run.
  Future<void> _reload({bool manual = false}) async {
    if (!(_abort?.isCompleted ?? true)) _abort!.complete();
    _metadataPaused.value = false;
    final abort = Completer<void>();
    setState(() {
      _stopped = false;
      _abort = abort;
      _loading = true;
      _manualReload = manual;
      _result = null;
      _error = null;
      _processed = 0;
      _total = 0;
      _pendingMetadata = 0;
    });
    try {
      final result = await widget.controller.reloadSourceCandidatesFor(
        widget.book,
        sourceIds: _scopeSourceIds,
        abortTrigger: abort.future,
        pauseMetadata: _metadataPaused,
        // 上千个书源要搜几分钟：每完成一个就把已找到的候选画出来。
        // 手动刷新已清空旧卡片，下面出现的都是本轮新结果。
        onUpdate: (partial, processed, total) {
          if (!mounted || _abort != abort) return;
          setState(() {
            _result = partial;
            _processed = processed;
            _total = total;
            _pendingMetadata = partial.pendingMetadata;
          });
        },
      );
      if (!mounted || _abort != abort) return;
      setState(() {
        _result = result;
        _loading = false;
        _manualReload = false;
        _pendingMetadata = 0;
        _abort = null;
      });
    } catch (error) {
      if (!mounted || _abort != abort) return;
      setState(() {
        _error = errorMessage(error);
        _loading = false;
        _manualReload = false;
        _pendingMetadata = 0;
        _abort = null;
      });
    }
  }

  void _stopSearch() {
    final abort = _abort;
    if (abort == null || abort.isCompleted) return;
    abort.complete();
    setState(() {
      _abort = null; // Late updates belong to the cancelled run.
      _stopped = true;
      _loading = false;
      _manualReload = false;
      _pendingMetadata = 0;
    });
  }

  Future<void> _switch(Book candidate) async {
    if (_switchingId != null) return;
    setState(() {
      _switchingId = candidate.id;
      _error = null;
    });
    try {
      final switched = await widget.controller.switchBookSource(
        widget.book.id,
        candidate,
        discoveredCandidates: _result,
      );
      if (mounted) Navigator.pop(context, switched);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = errorMessage(error);
        _switchingId = null;
      });
    }
  }

  /// 当前筛选胶囊选中的取景范围。
  _SourceScope _scope = _SourceScope.all;

  /// 当前书所在书源的分组（已剔除健康校验标签），用于「同分组」胶囊。
  Set<String> get _currentGroups {
    final sourceId = widget.book.sourceId;
    if (sourceId == null) return const <String>{};
    for (final source in widget.controller.sources) {
      if (source.id == sourceId) {
        return SourceHealthTag.contentGroups(source.groups);
      }
    }
    return const <String>{};
  }

  /// 与当前书源同组的书源 id；为空表示这份书架里算不出分组。
  Set<String> get _sameGroupSourceIds {
    final groups = _currentGroups;
    if (groups.isEmpty) return const <String>{};
    return {
      for (final source in widget.controller.sources)
        if (source.groups.any(groups.contains)) source.id,
    };
  }

  /// 最近一次校验通过的文字书源。失败也会写下响应时间，不能单靠它判断在线。
  Set<String> get _onlineSourceIds => {
    for (final source in widget.controller.sources)
      if (source.checkedOnline) source.id,
  };

  /// 当前搜索范围的白名单。空集合不扩大为全部书源。
  Set<String>? get _scopeSourceIds => switch (_scope) {
    _SourceScope.all => null,
    _SourceScope.sameGroup => _sameGroupSourceIds,
    _SourceScope.online => _onlineSourceIds,
  };

  void _changeScope(_SourceScope value) {
    if (_scope == value || _switchingId != null) return;
    setState(() => _scope = value);
    unawaited(_reload());
  }

  String get _scopeLabel {
    switch (_scope) {
      case _SourceScope.all:
        return '全部书源';
      case _SourceScope.sameGroup:
        return '同分组';
      case _SourceScope.online:
        return '仅在线';
    }
  }

  List<Book> get _visibleCandidates {
    final query = _filter.text.trim().toLowerCase();
    final result = _result;
    final scopeIds = _scopeSourceIds;
    // A row is listed as soon as a source returned this title: the mapped
    // chapter and word count are extra detail that streams in afterwards, so
    // they must never gate the list itself.
    final ranked = (result?.candidates ?? const <Book>[]).indexed.where((
      entry,
    ) {
      final book = entry.$2;
      final info = result?.infoFor(book);
      final matchesQuery =
          book.sourceLabel.toLowerCase().contains(query) ||
          book.author.toLowerCase().contains(query) ||
          (info?.mappedChapterTitle?.toLowerCase().contains(query) ?? false) ||
          (info?.latestChapterTitle?.toLowerCase().contains(query) ?? false);
      if (!matchesQuery) return false;
      if (scopeIds == null) return true;
      final sourceId = book.sourceId;
      return sourceId != null && scopeIds.contains(sourceId);
    }).toList();
    if (_sortBySource) {
      ranked.sort((left, right) {
        final name = left.$2.sourceLabel.toLowerCase().compareTo(
          right.$2.sourceLabel.toLowerCase(),
        );
        return name != 0 ? name : left.$1.compareTo(right.$1);
      });
    } else if (_settings.sortByWordCount && result != null) {
      // Cached snapshots may pre-date this default or a pin operation.
      final order = {
        for (final entry in widget.controller.sources.indexed)
          entry.$2.id: entry.$1,
      };
      ranked.sort((a, b) {
        final words = SourceCandidateInfo.compareWords(
          result.infoFor(a.$2),
          result.infoFor(b.$2),
        );
        if (words != 0) return words;
        final source = (order[a.$2.sourceId] ?? order.length).compareTo(
          order[b.$2.sourceId] ?? order.length,
        );
        return source != 0 ? source : a.$1.compareTo(b.$1);
      });
    }
    return ranked.map((entry) => entry.$2).toList();
  }

  String _statusText(
    SourceCandidateSearchResult? result,
    List<Book> candidates,
    int sourceCount,
    bool filtering,
  ) {
    if (_loading) {
      final metadataPending =
          _pendingMetadata > 0 && _total > 0 && _processed >= _total;
      if (metadataPending) {
        return _manualReload
            ? '正在加载本次刷新候选的章节与字数…（剩余 $_pendingMetadata）'
            : '正在加载候选章节与字数…（剩余 $_pendingMetadata）';
      }
      if (_manualReload) {
        return _total > 0 ? '正在重新加载书源…（$_processed/$_total）' : '正在重新加载书源…';
      }
      return _total > 0 ? '正在查找其他同名书源…（$_processed/$_total）' : '正在查找其他同名书源…';
    }
    if (_stopped && !filtering) return '已停止 · ${candidates.length} 个候选';
    if (result == null) return '候选搜索未完成';
    return filtering
        ? '匹配 ${candidates.length} / ${result.candidates.length} · $sourceCount 个书源'
        : '候选 ${candidates.length} · $sourceCount 个书源';
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final candidates = _visibleCandidates;
    final sourceCount = candidates
        .map((book) => book.sourceId ?? book.sourceLabel)
        .toSet()
        .length;
    final filtering = _filter.text.trim().isNotEmpty;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // 换源面板是可拖拽的半屏：默认 85% 屏，往上滑铺开到 90% 方便一次看更多候选，
    // 往下滑逐渐收矮，一直滑到底就关掉。键盘弹出时在面板外让出高度，
    // 这样比例始终按可用高度算，不会把内容挤没。
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: DraggableScrollableSheet(
        controller: _sheetController,
        initialChildSize: _initialSize,
        minChildSize: _minSize,
        maxChildSize: _maxSize,
        expand: false,
        builder: (context, scrollController) => ColoredBox(
          color: _paper,
          child: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Reserve a usable first candidate row. Errors and larger type
                // need extra space; expanding the sheet restores the book header.
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                final compact =
                    keyboard > 0 ||
                    constraints.maxHeight <
                        (_error == null ? 380 : 452) * scale.clamp(1, 1.6);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _header(
                      context,
                      result,
                      candidates,
                      sourceCount,
                      filtering,
                      compact: compact,
                    ),
                    if (_error != null) _errorPanel(),
                    Expanded(
                      child: _results(
                        scrollController,
                        result,
                        candidates,
                        compact: compact,
                      ),
                    ),
                    if (!compact) _footNote(),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 标题行 + 书上下文 + 当前来源 + 筛选框 + 筛选胶囊 + 候选计数 + 进度。
  ///
  /// 整块头部都接受拖拽：用户上手第一反应是抓最上面那条，而不是去够下面的列表。
  Widget _header(
    BuildContext context,
    SourceCandidateSearchResult? result,
    List<Book> candidates,
    int sourceCount,
    bool filtering, {
    required bool compact,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: _resizeSheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              key: const Key('source-switch-handle'),
              margin: EdgeInsets.only(
                top: compact ? 5 : 10,
                bottom: compact ? 4 : 10,
              ),
              width: 33,
              height: 4,
              decoration: BoxDecoration(
                color: context.appTone(
                  const Color(0xFFDFE3E9),
                  AppPalette.dark.muted,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          // 搜索进度与候选数留在面板标题旁；列表排序跟随候选书源标题。
          Padding(
            key: const Key('source-switch-status'),
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
            child: Row(
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    '换源',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _statusText(result, candidates, sourceCount, filtering),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: _muted),
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('source-switch-options'),
                  tooltip: _settings.checkAuthor ? '已限定作者' : '搜索选项',
                  style: _headerButtonStyle,
                  onPressed: _switchingId == null ? _openOptions : null,
                  icon: Icon(DesignIcons.sliders, size: 20, color: _muted),
                ),
                IconButton(
                  tooltip: _loading ? '停止搜索' : '刷新候选',
                  style: _headerButtonStyle,
                  onPressed: _switchingId != null
                      ? null
                      : _loading
                      ? _stopSearch
                      : () => _reload(manual: true),
                  icon: Icon(
                    _loading ? Icons.stop_circle_outlined : DesignIcons.refresh,
                    size: 20,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  style: _headerButtonStyle,
                  onPressed: _switchingId == null
                      ? () => Navigator.pop(context)
                      : null,
                  icon: const Icon(DesignIcons.close, size: 20),
                ),
              ],
            ),
          ),
          if (!compact) ...[_bookContext(), _currentSource()],
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: TextField(
              key: const Key('source-switch-filter'),
              controller: _filter,
              enabled: _switchingId == null,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: '筛选书源或章节',
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
                // 主题里的 contentPadding 是给整页表单用的，
                // 这里压扁它，多留几行候选。
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                prefixIcon: const Icon(DesignIcons.search, size: 20),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 34,
                  minHeight: 0,
                ),
                fillColor: _surface,
                isDense: true,
                suffixIcon: _filter.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除筛选',
                        onPressed: _clearFilter,
                        icon: const Icon(DesignIcons.close, size: 18),
                      ),
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 34,
                  minHeight: 0,
                ),
              ),
            ),
          ),
          if (!compact) _resultsHead(sourceCount),
          if (!compact || _loading || _switchingId != null)
            _progressLine(result, candidates),
        ],
      ),
    );
  }

  /// 书上下文块：换源时先确认「换的是哪本书」，再挑源。
  Widget _bookContext() {
    final book = widget.book;
    final index = book.position.chapterIndex;
    final chapters = book.chapters;
    final title = index >= 0 && index < chapters.length
        ? chapters[index].catalogLabel
        : null;
    final readTo = title == null ? '尚未加载当前章节' : '读到：第 ${index + 1} 章 · $title';
    return Padding(
      key: const Key('source-switch-book'),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: Row(
        children: [
          // The thumbnail is artwork; the adjacent book title uses the reader’s text scale.
          MediaQuery.withNoTextScaling(
            child: BookCover(
              book: book,
              imageLoader: widget.controller.loadBookCover,
              width: 42,
              height: 59,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '作者：${book.author}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: _muted),
                ),
                const SizedBox(height: 2),
                Text(
                  readTo,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: _muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 当前来源行：让用户随时看到自己现在读的是哪个源。
  Widget _currentSource() {
    return Padding(
      key: const Key('source-switch-current'),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: Row(
        children: [
          Text('当前来源', style: TextStyle(fontSize: 10, color: _muted)),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              widget.book.sourceLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: _muted),
            ),
          ),
        ],
      ),
    );
  }

  /// Keep the real source count visible even when larger type needs a second run.
  Widget _resultsHead(int count) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 1),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            PopupMenuButton<_SourceScope>(
              key: const Key('source-switch-filters'),
              tooltip: '筛选范围',
              enabled: _switchingId == null,
              onSelected: _changeScope,
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  value: _SourceScope.all,
                  checked: _scope == _SourceScope.all,
                  child: const Text('全部书源'),
                ),
                CheckedPopupMenuItem(
                  value: _SourceScope.sameGroup,
                  enabled: _sameGroupSourceIds.isNotEmpty,
                  checked: _scope == _SourceScope.sameGroup,
                  child: const Text('同分组'),
                ),
                CheckedPopupMenuItem(
                  value: _SourceScope.online,
                  enabled: _onlineSourceIds.isNotEmpty,
                  checked: _scope == _SourceScope.online,
                  child: const Text('仅在线'),
                ),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _surface,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.layers_outlined, size: 15, color: _muted),
                    const SizedBox(width: 6),
                    Text(
                      _scopeLabel,
                      style: TextStyle(fontSize: 12, color: _ink),
                    ),
                    Icon(DesignIcons.chevronDown, size: 14, color: _muted),
                  ],
                ),
              ),
            ),
            Text(
              '$count 个候选来源',
              key: const Key('source-switch-count'),
              style: TextStyle(fontSize: 10, color: _muted),
            ),
          ],
        ),
        if (!_sortBySource && _settings.sortByWordCount)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              '本章字数 ↓　同字数时置顶优先',
              style: TextStyle(fontSize: 10, color: _muted),
            ),
          ),
      ],
    ),
  );

  /// 进度行：搜索或换源时显示进度，结束后说明当前状态。
  Widget _progressLine(
    SourceCandidateSearchResult? result,
    List<Book> candidates,
  ) {
    final switching = _switchingId != null;
    final total = _total;
    final label = switching
        ? '正在切换书源'
        : _loading
        ? (_manualReload ? '正在重新加载书源' : '正在查找同名书籍')
        : _stopped
        ? '已停止，保留已有结果'
        : _error != null
        ? '搜索已中止'
        : result?.fromCache == true
        ? '上次搜索结果；刷新可重新比对本章'
        : _settings.checkAuthor
        ? '按书名与作者匹配'
        : '按书名匹配';
    final fraction = switching || (_loading && total <= 0)
        ? null
        : total > 0
        ? (_processed / total).clamp(0.0, 1.0)
        : _stopped || _error != null
        ? 0.0
        : 1.0;
    return Padding(
      key: const Key('source-switch-progress'),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9, color: _muted),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                !switching && _loading && total > 0
                    ? '$_processed / $total'
                    : '${candidates.length} 个候选',
                maxLines: 1,
                style: TextStyle(fontSize: 9, color: _muted),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 2,
              backgroundColor: _line,
              color: context.appTone(
                const Color(0xFF7EAFEA),
                AppPalette.dark.blue,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 页脚声明：换源不动阅读进度，这句话比任何提示条都让人放心。
  Widget _footNote() {
    return Padding(
      key: const Key('source-switch-note'),
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(DesignIcons.bookmarkCheck, size: 13, color: _muted),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  '切换后自动保留阅读进度、书签与笔记',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: _muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '若章节匹配有偏差，切换后可从目录修正进度',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 9, color: _muted),
          ),
        ],
      ),
    );
  }

  Widget _errorPanel() {
    return Padding(
      key: const Key('source-switch-error'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: QuietPanel(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.appColors.danger),
              ),
            ),
            TextButton.icon(
              onPressed: _switchingId == null
                  ? () => _reload(manual: true)
                  : null,
              icon: const Icon(DesignIcons.refresh, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _results(
    ScrollController scrollController,
    SourceCandidateSearchResult? result,
    List<Book> candidates, {
    required bool compact,
  }) {
    // 搜索中的空列表由顶部进度说明，结束后再显示空态。
    if (_loading && candidates.isEmpty) return const SizedBox.shrink();
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if ((notification is ScrollStartNotification &&
                notification.dragDetails != null) ||
            (notification is ScrollUpdateNotification &&
                notification.dragDetails != null)) {
          _metadataPaused.value = true;
        } else if (notification is ScrollEndNotification) {
          _metadataPaused.value = false;
        }
        return false;
      },
      child: ListView.builder(
        controller: scrollController,
        padding: EdgeInsets.fromLTRB(16, compact ? 0 : 8, 16, 16),
        itemCount: candidates.length + 1,
        itemBuilder: (context, index) => index == 0
            ? _listHeader(result, candidates)
            : Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: _candidateRow(candidates[index - 1]),
              ),
      ),
    );
  }

  /// 标题随候选列表滚动，键盘弹出时不额外占用固定头部的高度。
  Widget _candidateHeading() {
    final defaultOrder = _settings.sortByWordCount ? '字数降序' : '相关度';
    final enabled = !_loading && _switchingId == null;
    final color = enabled ? _ink : _muted;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Semantics(
            header: true,
            child: Text(
              '候选书源',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: _ink,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: PopupMenuButton<bool>(
            key: const Key('source-switch-sort'),
            tooltip: '排序',
            enabled: enabled,
            onSelected: (value) => setState(() => _sortBySource = value),
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: false,
                checked: !_sortBySource,
                child: Text(defaultOrder),
              ),
              CheckedPopupMenuItem(
                value: true,
                checked: _sortBySource,
                child: const Text('书源名称'),
              ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: kMinInteractiveDimension,
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(DesignIcons.arrowUpDown, size: 18, color: color),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        _sortBySource ? '书源名称' : defaultOrder,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: color),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 列表头、部分书源失败时的说明，以及空态。
  Widget _listHeader(
    SourceCandidateSearchResult? result,
    List<Book> candidates,
  ) {
    // 范围搜索可能没有候选，仍给出返回全部书源的途径。
    final filteredOut =
        (result?.candidates.isNotEmpty ?? false) ||
        (_scope != _SourceScope.all && !_loading);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _candidateHeading(),
        if (result != null && result.failedSources > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              '${result.failedSources} 个书源暂时不可用，搜索结果可能不完整。',
              key: const Key('source-switch-partial-error'),
              style: TextStyle(
                color: context.appTone(
                  const Color(0xFF765B25),
                  AppPalette.dark.warning,
                ),
              ),
            ),
          ),
        if (result != null &&
            candidates.isEmpty &&
            (filteredOut || (!_stopped && _error == null)))
          Padding(
            key: Key(
              filteredOut
                  ? 'source-switch-filter-empty'
                  : 'source-switch-empty',
            ),
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              children: [
                Icon(
                  DesignIcons.searchX,
                  size: 28,
                  color: context.appTone(
                    const Color(0xFFB4BFCD),
                    AppPalette.dark.muted,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  filteredOut
                      ? '没有匹配的书源或章节'
                      : result.failedSources > 0
                      ? '暂未找到候选'
                      : '没有找到其他同名书源',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: _muted),
                ),
                const SizedBox(height: 8),
                if (filteredOut) ...[
                  Text(
                    '调整关键词或范围，或清除筛选查看全部候选。',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 10, height: 1.9, color: _muted),
                  ),
                  TextButton(
                    onPressed: _clearFilter,
                    child: const Text('清除筛选'),
                  ),
                ] else ...[
                  Text(
                    '当前书源：${widget.book.sourceLabel}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: _ink),
                  ),
                  TextButton(
                    onPressed: _switchingId == null
                        ? () => _reload(manual: true)
                        : null,
                    child: const Text('刷新重试'),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  /// 拖动头部区改变面板高度。换算成占屏比例后再交给 sheet 控制器，
  /// 这样滑动手感和直接拖列表一致。
  void _resizeSheet(DragUpdateDetails details) {
    if (!_sheetController.isAttached) return;
    final height = MediaQuery.sizeOf(context).height;
    if (height <= 0) return;
    final next = (_sheetController.size - details.delta.dy / height).clamp(
      _minSize,
      _maxSize,
    );
    _sheetController.jumpTo(next);
  }

  void _clearFilter() {
    _filter.clear();
    if (_scope == _SourceScope.all) {
      setState(() {});
    } else {
      _changeScope(_SourceScope.all);
    }
  }

  /// 换源的搜索选项。Legado 把「限定作者」「加载字数」做成面板里的开关，
  /// 这里只保留真正影响结果的两个：作者过滤和按字数排序。
  Future<void> _openOptions() async {
    // 草稿副本：直接改 [_settings] 会让关闭面板时也留下未保存的勾选状态。
    var draft = _settings;
    final updated = await showModalBottomSheet<ChangeSourceSettings>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('搜索选项', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const Key('source-options-check-author'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.checkAuthor,
                  title: const Text('只保留同一作者'),
                  subtitle: const Text('作者写法不同的书源会被排除'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(checkAuthor: value),
                  ),
                ),
                SwitchListTile(
                  key: const Key('source-options-sort-word-count'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.sortByWordCount,
                  title: const Text('按字数排序'),
                  subtitle: const Text('本章字数降序；未知字数排在最后'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(sortByWordCount: value),
                  ),
                ),
                const SizedBox(height: 12),
                Text('换过去时保留', style: Theme.of(context).textTheme.titleMedium),
                SwitchListTile(
                  key: const Key('source-options-migrate-progress'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.migrateReadingProgress,
                  title: const Text('阅读进度'),
                  subtitle: const Text('关闭后从新目录第一章开始'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(migrateReadingProgress: value),
                  ),
                ),
                SwitchListTile(
                  key: const Key('source-options-migrate-author'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.migrateAuthor,
                  title: const Text('作者'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(migrateAuthor: value),
                  ),
                ),
                SwitchListTile(
                  key: const Key('source-options-migrate-cover'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.migrateCover,
                  title: const Text('封面'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(migrateCover: value),
                  ),
                ),
                SwitchListTile(
                  key: const Key('source-options-migrate-category'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.migrateCategory,
                  title: const Text('分类'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(migrateCategory: value),
                  ),
                ),
                SwitchListTile(
                  key: const Key('source-options-migrate-remark'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.migrateRemark,
                  title: const Text('简介'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(migrateRemark: value),
                  ),
                ),
                SwitchListTile(
                  key: const Key('source-options-delete-cache'),
                  contentPadding: EdgeInsets.zero,
                  value: draft.deleteCachedChapters,
                  title: const Text('删除已缓存章节'),
                  subtitle: const Text('只清正文，目录仍换成新源'),
                  onChanged: (value) => setSheetState(
                    () => draft = draft.copyWith(deleteCachedChapters: value),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    key: const Key('source-options-done'),
                    onPressed: () => Navigator.pop(context, draft),
                    child: const Text('完成'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (updated == null || !mounted) return;
    try {
      await widget.controller.updateChangeSourceSettings(updated);
    } catch (error) {
      if (mounted) setState(() => _error = errorMessage(error));
      return;
    }
    if (!mounted) return;
    setState(() => _settings = updated);
    // 过滤条件变了就必须重搜：作者过滤发生在收集候选时，不能只重排现有列表。
    await _reload();
  }

  String _candidateChapterDescription(SourceCandidateInfo? info) {
    final mappedIndex = info?.mappedChapterIndex;
    if (mappedIndex == null) {
      return _loading && info?.errorMessage == null ? '章节：正在加载信息…' : '章节：暂未获取';
    }
    final chapterLabel = info?.chapterCount == null
        ? '第 ${mappedIndex + 1} 章'
        : '第 ${mappedIndex + 1}/${info!.chapterCount} 章';
    final title = info?.mappedChapterTitle?.trim() ?? '';
    return title.isEmpty ? '章节：$chapterLabel' : '章节：$chapterLabel · $title';
  }

  String _candidateWordCountDescription(SourceCandidateInfo? info) {
    final wordCount = info?.wordCount;
    if (wordCount != null) return '字数：$wordCount';
    return _loading && info?.errorMessage == null ? '字数：正在加载…' : '字数：暂未获取';
  }

  /// Measured catalog title wins; the search rule fills the row before that.
  String _candidateLatestChapter(Book candidate, SourceCandidateInfo? info) {
    final measured = info?.latestChapterTitle?.trim() ?? '';
    if (measured.isNotEmpty) return measured;
    return candidate.latestChapter.trim();
  }

  Widget _candidateRow(Book candidate) {
    final info = _result?.infoFor(candidate);
    final sourceId = candidate.sourceId;
    final isCurrent = sourceId != null && sourceId == widget.book.sourceId;
    final ready = info?.isReadyForDisplay ?? false;
    final accent = isCurrent ? _accent : _ink;
    final radius = BorderRadius.circular(9);
    return Container(
      decoration: BoxDecoration(
        color: isCurrent ? _tint : _paper,
        borderRadius: radius,
        border: Border.all(
          color: isCurrent ? _accent.withValues(alpha: .4) : _line,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: Key('source-candidate-${candidate.id}'),
                borderRadius: radius,
                onTap: _switchingId == null && !isCurrent
                    ? () => _switch(candidate)
                    : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              candidate.sourceLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: accent,
                              ),
                            ),
                          ),
                          if (isCurrent) ...[
                            const SizedBox(width: 6),
                            _SourceRowTag(
                              text: '当前',
                              background: _tint,
                              color: _accent,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '作者：${candidate.author}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: _muted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _candidateChapterDescription(info),
                        key: Key('source-candidate-chapter-${candidate.id}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: _muted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _candidateWordCountDescription(info),
                        key: Key('source-candidate-word-count-${candidate.id}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: ready ? FontWeight.w500 : FontWeight.w400,
                          color: ready ? _ink : _muted,
                        ),
                      ),
                      if (_candidateLatestChapter(candidate, info).isNotEmpty)
                        Text(
                          '最新：${_candidateLatestChapter(candidate, info)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: _muted),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: _candidateSourceMenu(candidate),
          ),
        ],
      ),
    );
  }

  /// 源级操作：换源时发现某个源不可用，就地置顶/置底/停用/删除，
  /// 不必退出面板再去书源页找它（Legado 的换源列表同样提供这四项）。
  Widget _candidateSourceMenu(Book candidate) {
    final sourceId = candidate.sourceId;
    if (sourceId == null) return const SizedBox.shrink();
    final installed = widget.controller.sources.any(
      (source) => source.id == sourceId,
    );
    if (!installed) return const SizedBox.shrink();
    final isCurrent = sourceId == widget.book.sourceId;
    return PopupMenuButton<CandidateSourceAction>(
      key: Key('source-candidate-menu-${candidate.id}'),
      tooltip: '书源操作',
      enabled: _switchingId == null,
      padding: EdgeInsets.zero,
      icon: Icon(
        DesignIcons.ellipsis,
        size: 20,
        color: context.appColors.muted,
      ),
      onSelected: (action) {
        if (action == CandidateSourceAction.replaceChapter) {
          unawaited(_replaceChapter(candidate));
          return;
        }
        if (action == CandidateSourceAction.coexist) {
          unawaited(_keepAlongside(candidate));
          return;
        }
        unawaited(_sourceAction(candidate, action));
      },
      itemBuilder: (_) => [
        if (widget.chapterIndex != null && !isCurrent)
          const PopupMenuItem(
            value: CandidateSourceAction.replaceChapter,
            child: Text('只换本章'),
          ),
        if (!isCurrent)
          const PopupMenuItem(
            value: CandidateSourceAction.coexist,
            child: Text('共存到书架'),
          ),
        const PopupMenuItem(
          value: CandidateSourceAction.top,
          child: Text('置顶书源'),
        ),
        const PopupMenuItem(
          value: CandidateSourceAction.bottom,
          child: Text('置底书源'),
        ),
        const PopupMenuItem(
          value: CandidateSourceAction.disable,
          child: Text('停用书源'),
        ),
        const PopupMenuItem(
          value: CandidateSourceAction.delete,
          child: Text('删除书源'),
        ),
      ],
    );
  }

  Future<void> _replaceChapter(Book candidate) async {
    final chapterIndex = widget.chapterIndex;
    if (chapterIndex == null || _switchingId != null) return;
    setState(() {
      _switchingId = candidate.id;
      _error = null;
    });
    try {
      final updated = await widget.controller.replaceChapterFromSource(
        bookId: widget.book.id,
        chapterIndex: chapterIndex,
        candidate: candidate,
      );
      if (mounted) Navigator.pop(context, updated);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = errorMessage(error));
    } finally {
      if (mounted) setState(() => _switchingId = null);
    }
  }

  Future<void> _keepAlongside(Book candidate) async {
    if (_switchingId != null) return;
    setState(() {
      _switchingId = candidate.id;
      _error = null;
    });
    try {
      final added = await widget.controller.addAlongsideFromSource(
        widget.book.id,
        candidate,
      );
      if (!mounted) return;
      showMessage(context, '已把《${added.title}》另存到书架。');
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = errorMessage(error));
    } finally {
      if (mounted) setState(() => _switchingId = null);
    }
  }

  Future<void> _sourceAction(
    Book candidate,
    CandidateSourceAction action,
  ) async {
    final sourceId = candidate.sourceId;
    if (sourceId == null) return;
    if (action == CandidateSourceAction.delete) {
      final name = candidate.sourceLabel;
      final confirmed = await confirmRemoval(
        context,
        '移除“$name”？',
        '已缓存的书籍仍可阅读，新的章节需要重新导入书源才能获取。',
      );
      if (!confirmed || !mounted) return;
    }
    final kept = await widget.controller.applyCandidateSourceAction(
      sourceId,
      action,
    );
    if (!mounted) return;
    if (!kept) {
      setState(() {
        _result = _result?.withoutSource(sourceId);
        _error = null;
      });
      showMessage(context, '已删除该书源。');
      return;
    }
    if (action == CandidateSourceAction.disable) {
      // 停用的书源不再参与换源，行必须立刻消失，否则用户会以为操作没生效。
      setState(() => _result = _result?.withoutSource(sourceId));
      showMessage(context, '已停用该书源。');
      return;
    }
    setState(() {});
    showMessage(
      context,
      action == CandidateSourceAction.top ? '已置顶该书源。' : '已置底该书源。',
    );
  }
}

/// 候选行里的小标签（「当前」「同字数优先」），对应设计稿的
/// `.source-current-label` 与 `.source-pin-label`。
class _SourceRowTag extends StatelessWidget {
  const _SourceRowTag({
    required this.text,
    required this.background,
    required this.color,
  });

  final String text;
  final Color background;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(text, style: TextStyle(fontSize: 9, color: color)),
    );
  }
}

/// 换源面板的取景范围，对应筛选胶囊。
enum _SourceScope { all, sameGroup, online }
