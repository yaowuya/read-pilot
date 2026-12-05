import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/book_source.dart';
import '../../domain/search_merge.dart';
import '../components/book_cover.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../design_icons.dart';
import '../theme.dart';

/// 设计稿里搜索页用的一组中性灰，主题色板没有收录。
extension _SearchAppearance on BuildContext {
  Color get scopeInk => appTone(const Color(0xFF687484), AppPalette.dark.muted);
  Color get scopeIconInk =>
      appTone(const Color(0xFF8994A3), AppPalette.dark.muted);
  Color get exactInk => appTone(const Color(0xFF7D8692), AppPalette.dark.muted);
  Color get checkBorder =>
      appTone(const Color(0xFFBDC5D0), AppPalette.dark.muted);
  Color get headInk => appTone(const Color(0xFF657183), AppPalette.dark.muted);
  Color get headStrongInk =>
      appTone(const Color(0xFF303946), AppPalette.dark.ink);
  Color get progressInk =>
      appTone(const Color(0xFF929AA6), AppPalette.dark.muted);
  Color get completeInk =>
      appTone(const Color(0xFFA1A8B2), AppPalette.dark.muted);
  Color get titleInk => appTone(const Color(0xFF30333B), AppPalette.dark.ink);
  Color get originFill =>
      appTone(const Color(0xFFF0F4FA), AppPalette.dark.softBlue);
  Color get originInk => appTone(const Color(0xFF6F8CAF), AppPalette.dark.blue);
  Color get authorInk =>
      appTone(const Color(0xFF7C8796), AppPalette.dark.muted);
  Color get latestInk =>
      appTone(const Color(0xFF909AA7), AppPalette.dark.muted);
  Color get descriptionInk =>
      appTone(const Color(0xFF7F8997), AppPalette.dark.muted);
  Color get tagBorder => appTone(const Color(0xFFE9EDF2), AppPalette.dark.line);
  Color get tagInk => appTone(const Color(0xFFA0A8B2), AppPalette.dark.muted);
  Color get sectionTitleInk =>
      appTone(const Color(0xFF414A57), AppPalette.dark.ink);
  Color get historyInk => appTone(const Color(0xFF697483), AppPalette.dark.ink);
  Color get historyMutedInk =>
      appTone(const Color(0xFFA4ABB6), AppPalette.dark.muted);
  Color get idleIconFill =>
      appTone(const Color(0xFFF6F8FB), AppPalette.dark.panel);
  Color get idleIconInk =>
      appTone(const Color(0xFFB3C2D6), AppPalette.dark.blue);
  Color get idleTitleInk =>
      appTone(const Color(0xFF959FAA), AppPalette.dark.ink);
  Color get idleInk => appTone(const Color(0xFFABB3BE), AppPalette.dark.muted);
  Color get emptyIconInk =>
      appTone(const Color(0xFFB5C4D8), AppPalette.dark.blue);
  Color get emptyTitleInk =>
      appTone(const Color(0xFF5C6879), AppPalette.dark.ink);
  Color get emptyInk => appTone(const Color(0xFFA0A9B6), AppPalette.dark.muted);
  Color get footInk => appTone(const Color(0xFFAFB7C2), AppPalette.dark.muted);
  Color get rowBorder => appTone(const Color(0xFFEEF0F3), AppPalette.dark.line);
  Color get historyBorder =>
      appTone(const Color(0xFFF2F3F6), AppPalette.dark.line);
  Color get searchFill =>
      appTone(const Color(0xFFF4F5F7), AppPalette.dark.panel);
}

/// 搜索：按设计稿整页呈现条件、结果与历史。
///
/// 检索本身沿用 `controller.searchSources`：仅查询本次范围内启用的书源、边出结果边
/// 合并同名书。本页只负责把结果按稿排版，并在提交时把关键词写入本机历史。
class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.controller,
    required this.onDetails,
    this.onRemoteDetails,
    this.initialQuery = '',
    this.source,
    this.onManageSources,
  });

  final AppController controller;
  final ValueChanged<Book> onDetails;

  /// Shares same-book hits already available when a remote row is opened.
  final void Function(Book, List<Book>)? onRemoteDetails;
  final String initialQuery;

  /// 限定在这一个书源里搜索；为空时搜全部已启用书源。
  final BookSource? source;

  /// 范围面板底部的「管理书源」；不传则不显示这条入口。
  final VoidCallback? onManageSources;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _query = TextEditingController();
  String _submitted = '';
  int _page = 1;
  bool _loadingPage = false;
  final _remote = <String, SourceSearchGroup>{};
  Set<String> _targets = {};
  bool _searching = false;
  bool _paused = false;
  int _generation = 0;
  int get _processed => _remote.length;
  int get _total => _targets.length;
  Completer<void>? _abort;
  List<String> _history = const [];
  bool _exact = false;
  final Set<String> _scopeGroups = {};
  final Set<String> _scopeSources = {};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onSourcesChanged);
    _query.text = widget.initialQuery;
    final anchor = widget.source;
    if (anchor != null) _scopeSources.add(anchor.id);
    unawaited(_loadHistory());
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onSourcesChanged);
    _cancelDispatch();
    _query.dispose();
    super.dispose();
  }

  void _openRemoteResult(MergedBookResult result) {
    final primary = result.primary;
    final onRemoteDetails = widget.onRemoteDetails;
    if (onRemoteDetails == null) {
      widget.onDetails(primary);
      return;
    }
    final candidates = <Book>[];
    for (final source in result.sources) {
      if (source.id == primary.sourceId) continue;
      final candidate = _remote[source.id]?.books
          .where(
            (book) =>
                book.title == primary.title && book.author == primary.author,
          )
          .firstOrNull;
      if (candidate != null) candidates.add(candidate);
    }
    onRemoteDetails(primary, candidates);
  }

  // ---------------------------------------------------------------- 范围筛选

  List<BookSource> get _searchableSources => [
    for (final source in widget.controller.sources)
      if (source.enabled) source,
  ];

  /// 当前范围内真正参与搜索的书源。空范围表示全部已启用书源。
  List<BookSource> get _scopedSources {
    final all = _searchableSources;
    if (_scopeSources.isNotEmpty) {
      return [
        for (final source in all)
          if (_scopeSources.contains(source.id)) source,
      ];
    }
    if (_scopeGroups.isNotEmpty) {
      return [
        for (final source in all)
          if (source.groups.any(_scopeGroups.contains)) source,
      ];
    }
    return all;
  }

  /// 与设计稿 `scopeLabel` 一致：单个书源显示名字，多个显示计数。
  String get _scopeLabel {
    if (_scopeSources.length == 1) {
      final id = _scopeSources.first;
      for (final source in widget.controller.sources) {
        if (source.id == id) return source.name;
      }
      return '所选书源';
    }
    if (_scopeSources.isNotEmpty) return '${_scopeSources.length} 个书源';
    if (_scopeGroups.length == 1) return _scopeGroups.first;
    if (_scopeGroups.isNotEmpty) return '${_scopeGroups.length} 个分组';
    return '全部书源';
  }

  // ------------------------------------------------------------------ 历史

  Future<void> _loadHistory() async {
    final items = await widget.controller.searchHistory();
    if (!mounted) return;
    setState(() => _history = items);
  }

  Future<void> _remember(String keyword) async {
    await widget.controller.rememberSearch(keyword);
    final items = await widget.controller.searchHistory();
    if (mounted) setState(() => _history = items);
  }

  Future<void> _clearHistory() async {
    await widget.controller.clearSearchHistory();
    if (mounted) setState(() => _history = const []);
  }

  Future<void> _deleteHistory(String keyword) async {
    // 存储层只有整表读写，删一条等于写回剩下的关键词。
    final kept = [
      for (final item in _history)
        if (item != keyword) item,
    ];
    await widget.controller.clearSearchHistory();
    for (final item in kept.reversed) {
      await widget.controller.rememberSearch(item);
    }
    final items = await widget.controller.searchHistory();
    if (mounted) setState(() => _history = items);
  }

  // ------------------------------------------------------------------ 检索

  Set<String> get _scopedIds => {
    for (final source in _scopedSources) source.id,
  };

  void _search() {
    final keyword = _query.text.trim();
    if (keyword.isEmpty) return;
    unawaited(_remember(keyword));
    _startSearch(keyword);
  }

  void _startSearch(String keyword) {
    _submitted = keyword;
    _page = 1;
    _loadingPage = false;
    _remote.clear();
    _targets = _scopedIds;
    unawaited(_dispatchRemaining());
  }

  Future<void> _loadNextPage() async {
    if (_searching || _loadingPage || _submitted.isEmpty || _targets.isEmpty) {
      return;
    }
    final generation = _generation;
    final page = _page + 1;
    setState(() => _loadingPage = true);
    final abort = _abort = Completer<void>();
    try {
      await widget.controller.searchSources(
        _submitted,
        sourceIds: _targets,
        page: page,
        abortTrigger: abort.future,
        onResult: (group, _, _) {
          if (!mounted || generation != _generation) return;
          setState(() {
            final existing = _remote[group.source.id];
            if (existing == null) {
              _remote[group.source.id] = group;
              return;
            }
            final seen = {for (final book in existing.books) book.id};
            _remote[group.source.id] = SourceSearchGroup(existing.source, [
              ...existing.books,
              for (final book in group.books)
                if (seen.add(book.id)) book,
            ], error: group.error ?? existing.error);
          });
        },
      );
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loadingPage = false;
          _page = page;
          if (identical(_abort, abort)) _abort = null;
        });
      }
    }
  }

  void _cancelDispatch() {
    ++_generation;
    _abort?.complete();
    _abort = null;
  }

  /// Resume from completed source IDs, including sources that returned no books.
  /// Aborted in-flight calls are unfinished; only those and the unstarted queue
  /// may be dispatched again. A stale completion must not touch either set.
  Future<void> _dispatchRemaining() async {
    _cancelDispatch();
    final generation = _generation;
    final remaining = _targets.difference(_remote.keys.toSet());
    setState(() {
      _paused = false;
      _searching = remaining.isNotEmpty;
    });
    if (remaining.isEmpty) return;
    final abort = _abort = Completer<void>();
    await widget.controller.searchSources(
      _submitted,
      sourceIds: remaining,
      abortTrigger: abort.future,
      onResult: (group, _, _) {
        if (!mounted || generation != _generation) return;
        setState(() => _remote[group.source.id] = group);
      },
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _searching = false;
      _abort = null;
    });
  }

  /// Disabling/removing a source cuts it out immediately, including queued
  /// work. Newly enabled sources wait for the user's next submitted search.
  void _onSourcesChanged() {
    final removed = _targets.difference(_scopedIds);
    if (removed.isNotEmpty) {
      _targets.removeAll(removed);
      _remote.removeWhere((id, _) => removed.contains(id));
      if (_searching) {
        unawaited(_dispatchRemaining());
        return;
      }
      if (_processed == _total) _paused = false;
    }
    setState(() {});
  }

  void _stop() {
    _cancelDispatch();
    setState(() {
      _searching = false;
      _paused = _processed < _total;
    });
  }

  void _resume() => unawaited(_dispatchRemaining());

  bool get _hasRun => _submitted.isNotEmpty && _query.text.trim() == _submitted;

  // ------------------------------------------------------------------ 结果

  bool _matchesExact(String value, String keyword) =>
      value.trim().toLowerCase() == keyword;

  List<MergedBookResult> get _results {
    final merged = mergeSearchResults([
      for (final id in _targets)
        if (_remote[id] case final group?)
          (source: group.source, books: group.books),
    ], keyword: _submitted);
    if (!_exact) return merged;
    final keyword = _submitted.trim().toLowerCase();
    return [
      for (final result in merged)
        if (_matchesExact(result.primary.title, keyword) ||
            _matchesExact(result.primary.author, keyword))
          result,
    ];
  }

  /// 没有可搜索书源时，退回到本机书架做同样的匹配。
  List<Book> _localMatches(String query) {
    final keyword = query.trim().toLowerCase();
    if (keyword.isEmpty) return const [];
    return [
      for (final book in widget.controller.books)
        if (_exact
            ? _matchesExact(book.title, keyword) ||
                  _matchesExact(book.author, keyword)
            : book.title.toLowerCase().contains(keyword) ||
                  book.author.toLowerCase().contains(keyword))
          book,
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppTopBar(
        onBack: () => Navigator.of(context).maybePop(),
        title: '搜索',
        actions: [
          CircleIconButton(
            key: const Key('search-scope'),
            icon: DesignIcons.sliders,
            tooltip: '选择搜索范围',
            onPressed: _showScope,
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.page,
              8,
              AppSpacing.page,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: SearchPill(
                    controller: _query,
                    fieldKey: const Key('search-field'),
                    autofocus: widget.initialQuery.isEmpty,
                    hintText: '搜索书名、作者',
                    trailing: _query.text.isEmpty ? null : _clearButton(),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: 14),
                TextButton(
                  key: const Key('search-submit'),
                  onPressed: _query.text.trim().isEmpty ? null : _search,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(31, 44),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    foregroundColor: context.appTone(
                      const Color(0xFF3279DC),
                      AppPalette.dark.blue,
                    ),
                    textStyle: const TextStyle(
                      fontFamily: 'NotoSansSC',
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
          _conditions(),
          Expanded(child: _hasRun ? _resultsView() : _idleView()),
        ],
      ),
    );
  }

  Widget _clearButton() => Padding(
    padding: const EdgeInsets.only(right: 5),
    child: IconButton(
      key: const Key('search-clear'),
      tooltip: '清空搜索',
      onPressed: () {
        _query.clear();
        setState(() {});
      },
      visualDensity: VisualDensity.compact,
      iconSize: 16,
      color: context.appColors.muted,
      icon: const Icon(DesignIcons.close),
    ),
  );

  Widget _conditions() => Container(
    height: 58,
    margin: const EdgeInsets.only(top: 4),
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: context.appColors.line)),
    ),
    child: Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              key: const Key('search-scope-trigger'),
              onTap: _showScope,
              borderRadius: BorderRadius.circular(AppRadii.button),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      DesignIcons.layers,
                      size: 15,
                      color: context.scopeIconInk,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        _scopeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: context.scopeInk),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      DesignIcons.chevronDown,
                      size: 12,
                      color: context.scopeIconInk,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        InkWell(
          key: const Key('search-exact'),
          onTap: () => setState(() => _exact = !_exact),
          borderRadius: BorderRadius.circular(AppRadii.button),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: _exact ? context.appColors.blue : Colors.transparent,
                    border: Border.all(
                      color: _exact
                          ? context.appColors.blue
                          : context.checkBorder,
                    ),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: _exact
                      ? Icon(
                          DesignIcons.check,
                          size: 11,
                          color: context.appColors.onPrimary,
                        )
                      : null,
                ),
                const SizedBox(width: 6),
                Text(
                  '精确搜索',
                  style: TextStyle(
                    fontSize: 11,
                    color: _exact ? context.appColors.blue : context.exactInk,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  // -------------------------------------------------------------- 结果视图

  Widget _resultsView() {
    final results = _results;
    final searchingSources = _total;
    final showLocal = searchingSources == 0;
    final local = showLocal ? _localMatches(_submitted) : const <Book>[];
    final count = showLocal ? local.length : results.length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        0,
        AppSpacing.page,
        22,
      ),
      children: [
        _resultsHead(count, searchingSources),
        if (_searching)
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: _total == 0
                  ? null
                  : (_processed / _total).clamp(0.0, 1.0).toDouble(),
              minHeight: 2,
              backgroundColor: context.appTone(
                const Color(0xFFEDF2F8),
                AppPalette.dark.softBlue,
              ),
              valueColor: AlwaysStoppedAnimation(
                context.appTone(const Color(0xFF7EAfea), AppPalette.dark.blue),
              ),
            ),
          ),
        if (count == 0)
          _emptyBlock(searchingSources)
        else if (showLocal)
          for (final book in local)
            _LocalRow(
              book: book,
              controller: widget.controller,
              onDetails: () => widget.onDetails(book),
            )
        else
          for (final result in results)
            _ResultRow(
              key: ValueKey('search-result-${result.primary.id}'),
              book: result.primary,
              controller: widget.controller,
              sourceCount: result.sourceCount,
              inShelf: widget.controller.book(result.primary.id) != null,
              onDetails: () => _openRemoteResult(result),
            ),
        if (local.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 22),
            child: Center(
              child: Text.rich(
                TextSpan(
                  text: '没有启用的书源，以上为本地匹配。',
                  children: [
                    if (widget.onManageSources != null)
                      WidgetSpan(
                        alignment: PlaceholderAlignment.baseline,
                        baseline: TextBaseline.alphabetic,
                        child: InkWell(
                          key: const Key('search-manage-sources'),
                          onTap: widget.onManageSources,
                          child: Text(
                            ' 管理书源',
                            style: TextStyle(
                              fontSize: 12,
                              color: context.appTone(
                                const Color(0xFF7C9DCA),
                                AppPalette.dark.blue,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  height: 1.8,
                  color: context.appTone(
                    const Color(0xFF9AA4B1),
                    AppPalette.dark.muted,
                  ),
                ),
              ),
            ),
          ),
        if (!_searching && !showLocal && results.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Center(
              child: TextButton(
                key: const Key('search-next-page'),
                onPressed: _loadingPage ? null : _loadNextPage,
                child: Text(_loadingPage ? '正在加载下一页…' : '下一页'),
              ),
            ),
          ),
        if (_paused && !_searching)
          Container(
            margin: const EdgeInsets.only(top: 18),
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: context.appTone(
                const Color(0xFFF7F9FC),
                AppPalette.dark.panel,
              ),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              '搜索已停止，已找到的结果会保留。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: context.appTone(
                  const Color(0xFF98A3B1),
                  AppPalette.dark.muted,
                ),
              ),
            ),
          ),
        _demoNote(),
      ],
    );
  }

  Widget _resultsHead(int count, int searchingSources) {
    final String status;
    if (searchingSources == 0) {
      status = ' · 书架与本地';
    } else {
      status = ' · 已搜索 $_processed/$_total 个源';
    }
    final Widget trailing;
    if (_searching) {
      trailing = TextButton(
        key: const Key('search-stop'),
        onPressed: _stop,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.only(left: 12),
          foregroundColor: context.appTone(
            const Color(0xFF979EAA),
            AppPalette.dark.muted,
          ),
          textStyle: const TextStyle(fontFamily: 'NotoSansSC', fontSize: 11),
        ),
        child: const Text('停止'),
      );
    } else if (_paused) {
      trailing = TextButton(
        key: const Key('search-resume'),
        onPressed: _resume,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.only(left: 12),
          foregroundColor: context.appTone(
            const Color(0xFF979EAA),
            AppPalette.dark.muted,
          ),
          textStyle: const TextStyle(fontFamily: 'NotoSansSC', fontSize: 11),
        ),
        child: const Text('继续'),
      );
    } else {
      trailing = Text(
        searchingSources == 0 ? '仅搜索本地' : '搜索完成',
        style: TextStyle(fontSize: 10, color: context.completeInk),
      );
    }
    return Container(
      key: const Key('search-results-head'),
      constraints: const BoxConstraints(minHeight: 54),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$count',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: context.headStrongInk,
                    ),
                  ),
                  const TextSpan(text: ' 本书'),
                  TextSpan(
                    text: status,
                    style: TextStyle(fontSize: 10, color: context.progressInk),
                  ),
                ],
              ),
              style: TextStyle(fontSize: 11, color: context.headInk),
            ),
          ),
          trailing,
        ],
      ),
    );
  }

  Widget _emptyBlock(int searchingSources) {
    final String title;
    final String help;
    if (_searching) {
      title = '正在查找这本书';
      help = '已返回的结果会陆续显示在这里。';
    } else if (searchingSources == 0) {
      title = '当前没有可搜索的书源';
      help = '书架与本地书籍仍然可以查找。';
    } else if (_exact) {
      title = '没有完全匹配的书名或作者';
      help = '试试关闭精确搜索，扩大匹配范围。';
    } else {
      title = '没有找到相关书籍';
      help = '可以换个关键词，或调整书源范围。';
    }
    return Padding(
      padding: const EdgeInsets.only(top: 47, bottom: 27),
      child: Column(
        children: [
          Icon(
            _searching ? DesignIcons.search : DesignIcons.bookOpen,
            size: 34,
            color: context.emptyIconInk,
          ),
          const SizedBox(height: 22),
          Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: context.emptyTitleInk,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            help,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.9,
              color: context.emptyInk,
            ),
          ),
          const SizedBox(height: 25),
          if (!_searching) ...[
            if (searchingSources == 0 && widget.onManageSources != null)
              OutlinedButton(
                key: const Key('search-manage-sources-empty'),
                onPressed: widget.onManageSources,
                child: const Text('管理书源'),
              )
            else if (_exact)
              OutlinedButton(
                key: const Key('search-exact-off'),
                onPressed: () => setState(() => _exact = false),
                child: const Text('关闭精确搜索'),
              )
            else
              OutlinedButton(
                key: const Key('search-adjust-scope'),
                onPressed: _showScope,
                child: const Text('调整搜索范围'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _demoNote() => Padding(
    padding: const EdgeInsets.only(top: 29, bottom: 10),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(DesignIcons.info, size: 12, color: context.footInk),
        SizedBox(width: 5),
        Text(
          '搜索进度与来源数来自各书源',
          style: TextStyle(fontSize: 9, height: 1.8, color: context.footInk),
        ),
      ],
    ),
  );

  // -------------------------------------------------------------- 未提交态

  Widget _idleView() {
    final sources = _scopedSources;
    final draft = _query.text.trim().toLowerCase();
    final local = _localMatches(draft);
    final history = _history.where((q) => q.toLowerCase().contains(draft));
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        0,
        AppSpacing.page,
        22,
      ),
      children: [
        if (local.isNotEmpty) ...[
          SectionLabel('书架与本地'),
          for (final book in local)
            _LocalRow(
              book: book,
              controller: widget.controller,
              onDetails: () => widget.onDetails(book),
            ),
        ],
        const SizedBox(height: 23),
        Row(
          children: [
            Expanded(
              child: Text(
                '搜索历史',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: context.sectionTitleInk,
                ),
              ),
            ),
            if (_history.isNotEmpty)
              TextButton(
                key: const Key('search-history-clear'),
                onPressed: _clearHistory,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.only(left: 12),
                  foregroundColor: context.appTone(
                    const Color(0xFF979EAA),
                    AppPalette.dark.muted,
                  ),
                  textStyle: const TextStyle(
                    fontFamily: 'NotoSansSC',
                    fontSize: 11,
                  ),
                ),
                child: const Text('清空'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (history.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 15),
            child: Text(
              draft.isEmpty ? '暂无搜索记录' : '没有匹配的历史记录',
              style: TextStyle(fontSize: 12, color: context.historyMutedInk),
            ),
          )
        else
          for (final keyword in history) _historyRow(keyword),
        const SizedBox(height: 20),
        Column(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                color: context.idleIconFill,
                shape: BoxShape.circle,
              ),
              child: Icon(
                DesignIcons.search,
                size: 22,
                color: context.idleIconInk,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              '从一本想读的书开始',
              style: TextStyle(fontSize: 14, color: context.idleTitleInk),
            ),
            const SizedBox(height: 12),
            Text(
              sources.isEmpty
                  ? '输入书名或作者，点击搜索。\n也可以查找书架与本地书籍。'
                  : '输入书名或作者，点击搜索。\n在 ${sources.length} 个已启用书源中查找。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                height: 1.9,
                color: context.idleInk,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _historyRow(String keyword) => Container(
    constraints: const BoxConstraints(minHeight: 53),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: context.historyBorder)),
    ),
    child: Row(
      children: [
        Expanded(
          child: InkWell(
            key: ValueKey('search-history-$keyword'),
            onTap: () {
              _query.text = keyword;
              _search();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  Icon(
                    DesignIcons.rotateCcw,
                    size: 16,
                    color: context.appTone(
                      const Color(0xFFB2BBC7),
                      AppPalette.dark.muted,
                    ),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Text(
                      keyword,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: context.historyInk),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        IconButton(
          key: ValueKey('search-history-delete-$keyword'),
          tooltip: '删除搜索记录：$keyword',
          onPressed: () => _deleteHistory(keyword),
          iconSize: 15,
          color: context.appTone(
            const Color(0xFFBAC1CB),
            AppPalette.dark.muted,
          ),
          icon: const Icon(DesignIcons.close),
        ),
      ],
    ),
  );

  // -------------------------------------------------------------- 范围面板

  Future<void> _showScope() async {
    final sources = _searchableSources;
    final groupCounts = <String, int>{};
    for (final source in sources) {
      for (final group in source.groups) {
        groupCounts.update(group, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final groups = widget.controller.sourceGroups.where(
      groupCounts.containsKey,
    );
    final chosenGroups = {..._scopeGroups};
    final chosenSources = {..._scopeSources};
    var tab = chosenSources.isNotEmpty ? 'sources' : 'groups';
    var keyword = '';

    final choice = await showModalBottomSheet<_ScopeAction>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadii.sheet),
        ),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final all = chosenGroups.isEmpty && chosenSources.isEmpty;
          final rows = <Widget>[];
          if (tab == 'sources') {
            for (final source in sources) {
              if (keyword.isNotEmpty &&
                  !'${source.name} ${source.groups.join(' ')}'
                      .toLowerCase()
                      .contains(keyword)) {
                continue;
              }
              rows.add(
                _ScopeOption(
                  key: ValueKey('search-scope-source-${source.id}'),
                  title: source.name,
                  subtitle: source.groups.join(' · '),
                  selected: chosenSources.contains(source.id),
                  onTap: () => setSheetState(() {
                    if (!chosenSources.remove(source.id)) {
                      chosenSources.add(source.id);
                      chosenGroups.clear();
                    }
                  }),
                ),
              );
            }
          } else {
            for (final group in groups) {
              if (keyword.isNotEmpty &&
                  !group.toLowerCase().contains(keyword)) {
                continue;
              }
              final members = groupCounts[group];
              rows.add(
                _ScopeOption(
                  key: ValueKey('search-scope-group-$group'),
                  title: group,
                  subtitle: '$members 个书源',
                  selected: chosenGroups.contains(group),
                  onTap: () => setSheetState(() {
                    if (!chosenGroups.remove(group)) {
                      chosenGroups.add(group);
                      chosenSources.clear();
                    }
                  }),
                ),
              );
            }
          }
          return SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetContext).size.height * .86,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(15, 0, 15, 10),
                    child: Row(
                      children: [
                        IconButton(
                          key: const Key('search-scope-cancel'),
                          tooltip: '取消范围选择',
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          color: sheetContext.appTone(
                            const Color(0xFF8F99A7),
                            AppPalette.dark.muted,
                          ),
                          icon: const Icon(DesignIcons.close, size: 20),
                        ),
                        const Expanded(
                          child: Text(
                            '搜索范围',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        TextButton(
                          key: const Key('search-scope-done'),
                          onPressed: () => Navigator.of(
                            sheetContext,
                          ).pop(_ScopeAction.apply),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            foregroundColor: sheetContext.appColors.blue,
                            textStyle: const TextStyle(
                              fontFamily: 'NotoSansSC',
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          child: const Text('完成'),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.page,
                      ),
                      child: Column(
                        children: [
                          Container(
                            height: 40,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: sheetContext.searchFill,
                              borderRadius: BorderRadius.circular(
                                AppRadii.pill,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  DesignIcons.search,
                                  size: 17,
                                  color: sheetContext.appColors.muted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    key: const Key('search-scope-field'),
                                    onChanged: (value) => setSheetState(
                                      () =>
                                          keyword = value.trim().toLowerCase(),
                                    ),
                                    style: const TextStyle(fontSize: 13),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      border: InputBorder.none,
                                      hintText: '筛选分组或书源',
                                      hintStyle: TextStyle(
                                        fontSize: 13,
                                        color: sheetContext.appColors.muted,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          _ScopeOption(
                            key: const Key('search-scope-all'),
                            title: '全部书源',
                            subtitle: '${sources.length} 个已启用',
                            selected: all,
                            onTap: () => setSheetState(() {
                              chosenGroups.clear();
                              chosenSources.clear();
                            }),
                          ),
                          Row(
                            children: [
                              for (final entry in const [
                                ('groups', '分组'),
                                ('sources', '书源'),
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(
                                    right: 8,
                                    top: 6,
                                  ),
                                  child: TextButton(
                                    key: ValueKey(
                                      'search-scope-tab-${entry.$1}',
                                    ),
                                    onPressed: () =>
                                        setSheetState(() => tab = entry.$1),
                                    style: TextButton.styleFrom(
                                      minimumSize: const Size(0, 34),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      backgroundColor: tab == entry.$1
                                          ? sheetContext.appColors.softBlue
                                          : Colors.transparent,
                                      foregroundColor: tab == entry.$1
                                          ? sheetContext.appColors.blue
                                          : sheetContext.appColors.muted,
                                      textStyle: const TextStyle(
                                        fontFamily: 'NotoSansSC',
                                        fontSize: 12,
                                      ),
                                    ),
                                    child: Text(entry.$2),
                                  ),
                                ),
                            ],
                          ),
                          Expanded(
                            child: ListView(
                              padding: EdgeInsets.zero,
                              children: rows.isEmpty
                                  ? [
                                      Padding(
                                        padding: EdgeInsets.symmetric(
                                          vertical: 22,
                                        ),
                                        child: Text(
                                          '没有符合条件的书源或分组',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: sheetContext.historyMutedInk,
                                          ),
                                        ),
                                      ),
                                    ]
                                  : rows,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 8, bottom: 14),
                            child: Column(
                              children: [
                                Text(
                                  '可多选分组或书源，点击完成后生效。',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: sheetContext.historyMutedInk,
                                  ),
                                ),
                                if (widget.onManageSources != null)
                                  TextButton(
                                    key: const Key('search-scope-manage'),
                                    onPressed: () => Navigator.of(
                                      sheetContext,
                                    ).pop(_ScopeAction.manage),
                                    style: TextButton.styleFrom(
                                      foregroundColor: sheetContext.appTone(
                                        const Color(0xFF7C9DCA),
                                        AppPalette.dark.blue,
                                      ),
                                      textStyle: const TextStyle(
                                        fontFamily: 'NotoSansSC',
                                        fontSize: 12,
                                      ),
                                    ),
                                    child: const Text('管理书源'),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (!mounted || choice == null) return;
    if (choice == _ScopeAction.manage) {
      widget.onManageSources?.call();
      return;
    }
    if (setEquals(chosenGroups, _scopeGroups) &&
        setEquals(chosenSources, _scopeSources)) {
      return;
    }
    setState(() {
      _scopeGroups
        ..clear()
        ..addAll(chosenGroups);
      _scopeSources
        ..clear()
        ..addAll(chosenSources);
    });
    if (_hasRun) {
      _startSearch(_submitted);
    } else {
      // The user edited the query. Do not dispatch its draft (or keep the old
      // request running outside the freshly confirmed scope).
      _cancelDispatch();
      _submitted = '';
      _remote.clear();
      _targets.clear();
      _paused = _searching = false;
    }
  }
}

enum _ScopeAction { apply, manage }

class _ScopeOption extends StatelessWidget {
  const _ScopeOption({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 68),
      padding: const EdgeInsets.symmetric(vertical: 13),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: context.appTone(
              const Color(0xFFEEF1F5),
              AppPalette.dark.line,
            ),
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  style: TextStyle(
                    fontSize: 13,
                    color: context.appTone(
                      const Color(0xFF535E6D),
                      AppPalette.dark.ink,
                    ),
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: context.appTone(
                        const Color(0xFFA0A9B5),
                        AppPalette.dark.muted,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 18),
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: selected ? context.appColors.blue : Colors.transparent,
              border: Border.all(
                color: selected
                    ? context.appColors.blue
                    : context.appTone(
                        const Color(0xFFD6DDE6),
                        AppPalette.dark.muted,
                      ),
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: selected
                ? Icon(
                    DesignIcons.check,
                    size: 13,
                    color: context.appColors.onPrimary,
                  )
                : null,
          ),
        ],
      ),
    ),
  );
}

/// 结果行：设计稿 `catalog-book`。
class _ResultRow extends StatelessWidget {
  const _ResultRow({
    super.key,
    required this.book,
    required this.controller,
    required this.sourceCount,
    required this.inShelf,
    required this.onDetails,
  });

  final Book book;
  final AppController controller;
  final int sourceCount;
  final bool inShelf;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final latest = book.displayedLatestChapter;
    final intro = bookIntroText(book.description);
    final tags = <String>[
      if (book.category.trim().isNotEmpty) book.category,
      if (book.wordCount.trim().isNotEmpty) book.wordCount,
      if (book.updatedAt.trim().isNotEmpty) book.updatedAt,
      if (book.chapters.isNotEmpty) '${book.chapters.length} 章',
    ];
    return InkWell(
      onTap: onDetails,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 19),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.rowBorder)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 72,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: BookCover(
                      book: book,
                      imageLoader: controller.loadBookCover,
                      width: 72,
                      height: 101,
                    ),
                  ),
                  if (inShelf)
                    Positioned(
                      right: -4,
                      top: -5,
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: context.appTone(
                            const Color(0xFF6C95CB),
                            AppPalette.dark.blue,
                          ),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: context.appColors.surface,
                            width: 2,
                          ),
                        ),
                        child: Icon(
                          DesignIcons.check,
                          size: 10,
                          color: context.appColors.onPrimary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.5,
                            fontWeight: FontWeight.w600,
                            color: context.titleInk,
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      if (sourceCount > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: context.originFill,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '$sourceCount 个源',
                            style: TextStyle(
                              fontSize: 10,
                              color: context.originInk,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  if (book.author.trim().isNotEmpty)
                    Text(
                      book.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.7,
                        color: context.authorInk,
                      ),
                    ),
                  if (latest.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      '最新：$latest',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.7,
                        color: context.latestInk,
                      ),
                    ),
                  ],
                  const SizedBox(height: 9),
                  Text(
                    intro.isEmpty ? '暂无简介' : intro,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.8,
                      color: context.descriptionInk,
                    ),
                  ),
                  if (tags.isNotEmpty) ...[
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        for (final tag in tags)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: context.tagBorder),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              tag,
                              style: TextStyle(
                                fontSize: 10,
                                color: context.tagInk,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 没有可用书源时的本地匹配行。
class _LocalRow extends StatelessWidget {
  const _LocalRow({
    required this.book,
    required this.controller,
    required this.onDetails,
  });

  final Book book;
  final AppController controller;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onDetails,
    child: Container(
      constraints: const BoxConstraints(minHeight: 54),
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: context.appTone(
              const Color(0xFFF1F3F5),
              AppPalette.dark.line,
            ),
          ),
        ),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: BookCover(
              book: book,
              imageLoader: controller.loadBookCover,
              width: 30,
              height: 42,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: context.appTone(
                      const Color(0xFF576170),
                      AppPalette.dark.ink,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  book.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: context.tagInk),
                ),
              ],
            ),
          ),
          Icon(
            DesignIcons.chevronRight,
            size: 15,
            color: context.appTone(
              const Color(0xFFB4BDC8),
              AppPalette.dark.muted,
            ),
          ),
        ],
      ),
    ),
  );
}
