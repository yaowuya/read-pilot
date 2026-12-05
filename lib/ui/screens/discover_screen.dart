import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/book_source.dart';
import '../../domain/explore_kind.dart';
import '../../domain/source_definition.dart';
import '../components/book_cover.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../components/discovery_edge_back.dart';
import '../components/explore_kind_row.dart';
import '../components/source_import_sheet.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'search_screen.dart';

/// 一页发现书籍列表最多展示多少本，和 legado 的榜单首页一致。
const _pageBookLimit = 60;

/// 设计稿 `.discovery-*` 用到的辅助色，只在本页出现。
extension _DiscoverAppearance on BuildContext {
  Color get hintInk => appTone(const Color(0xFFA0A6B0), AppPalette.dark.muted);
  Color get quietInk => appTone(const Color(0xFF979EAA), AppPalette.dark.muted);
  Color get helpInk => appTone(const Color(0xFFA3AAB5), AppPalette.dark.muted);
  Color get footInk => appTone(const Color(0xFFB1B7C0), AppPalette.dark.muted);
  Color get chipFill => appTone(const Color(0xFFF5F6F8), AppPalette.dark.panel);
  Color get chipInk => appTone(const Color(0xFF5B626D), AppPalette.dark.muted);
  Color get rowTitle => appTone(const Color(0xFF343942), AppPalette.dark.ink);
  Color get rowDescription =>
      appTone(const Color(0xFF959DA9), AppPalette.dark.muted);
  Color get searchOnlyFill =>
      appTone(const Color(0xFFF2F4F6), AppPalette.dark.panel);
  Color get searchOnlyInk =>
      appTone(const Color(0xFF8A929F), AppPalette.dark.muted);
  Color get rowChevron =>
      appTone(const Color(0xFFAFB6C0), AppPalette.dark.muted);
  TextStyle get sectionHeading => TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w600,
    color: appColors.ink,
  );
}

/// 发现页，按设计稿重排：大标题、搜索框、最近搜索、浏览书源。
///
/// 三种层级，逐层下钻：
///  * 根层是设计稿的书源列表：每条书源一行，标出它能不能浏览分类（`分类` /
///    `仅搜索`）。点有分类的书源进它的分类格子，点只有搜索能力的书源直接带着
///    这条书源进搜索页。
///  * 书源层排开这条书源声明的发现分类（[ExploreKindRow]），点分类进入书籍列表。
///  * 书籍列表沿用 legado 的翻页与「已在书架」标记。
///
/// 内容模式（一次只看一条书源）仍由标题区的切换按钮进入，和 legado 一致。
class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({
    super.key,
    required this.controller,
    required this.onDetails,
    required this.onSources,
    this.onOpen,
    this.onBack,
    this.onImport,
    this.active = true,
  });

  final AppController controller;
  final ValueChanged<Book> onDetails;
  final VoidCallback onSources;

  /// Opens a search hit straight into the reader; falling back to book details
  /// would add a step the discover list never needed.
  final ValueChanged<Book>? onOpen;
  final VoidCallback? onBack;

  /// 空态里的「导入本地书籍」；没有导入能力时不显示这条次链接。
  final VoidCallback? onImport;

  /// An offstage tab stays mounted, but must not handle the shell's Back.
  final bool active;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

enum ExploreMode { browse, content }

class _DiscoverScreenState extends State<DiscoverScreen> {
  ExploreMainSelection _selection = const ExploreMainSelection();
  ExploreMode _mode = ExploreMode.browse;
  String? _group;

  /// 已进入的书源（书源层），null 表示停留在根列表。
  String? _detailSourceId;

  /// 每条书源的发现分类；脚本生成的分类会有 [ExploreKindSet.unsupportedReason]。
  final _kindsBySource = <String, ExploreKindSet>{};
  int _kindToken = 0;
  final _infoBySource = <String, Map<String, String>>{};

  /// 根层的搜索框，提交后把关键词带进搜索页。
  final _searchQuery = TextEditingController();

  /// 最近搜索，来自本机历史；为空时整块不渲染（设计稿发现页首屏更干净）。
  List<String> _history = const [];

  /// 当前打开的分类列表（书源层点分类、内容模式下也用它）。
  _ExplorePage? _page;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_refreshSources);
    unawaited(_loadSelection());
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_refreshSources);
    if (!(_page?.abort.isCompleted ?? true)) _page!.abort.complete();
    _searchQuery.dispose();
    super.dispose();
  }

  Future<void> _loadSelection() async {
    final selection = await widget.controller.exploreSelection();
    final info = <String, Map<String, String>>{};
    for (final source in widget.controller.exploreSources) {
      info[source.id] = await widget.controller.sourceExploreInfo(source.id);
    }
    if (!mounted) return;
    setState(() {
      _selection = selection;
      _mode = selection.showContent ? ExploreMode.content : ExploreMode.browse;
      _infoBySource.addAll(info);
      _computeKinds();
    });
  }

  Future<void> _loadHistory() async {
    final items = await widget.controller.searchHistory();
    if (!mounted) return;
    setState(() => _history = items);
  }

  void _refreshSources() {
    setState(() {
      _computeKinds();
      if (_sourceFor(_detailSourceId) == null) _detailSourceId = null;
      final page = _page;
      if (page != null && _sourceFor(page.source.id) == null) {
        if (!page.abort.isCompleted) page.abort.complete();
        _page = null;
      }
      if (!_listedSources.any((source) => source.groups.contains(_group))) {
        _group = null;
      }
    });
  }

  // A real search-only source belongs in the browse list, even though it has
  // no categories in exploreSources. Respect the user's discover switch.
  List<BookSource> get _listedSources => [
    for (final source in widget.controller.sources)
      if (source.enabled &&
          source.readsText &&
          source.enabledExplore &&
          (source.hasExplore || source.searchUrl.isNotEmpty))
        source,
  ];

  void _computeKinds() {
    _kindsBySource.clear();
    for (final source in widget.controller.exploreSources) {
      _kindsBySource[source.id] = source.exploreKindSet;
    }
    final token = ++_kindToken;
    unawaited(_resolveScriptKinds(token));
  }

  Future<void> _resolveScriptKinds(int token) async {
    for (final source in widget.controller.exploreSources) {
      final url = source.definition.exploreUrl ?? '';
      final script = SourceDefinition.requestScriptOf(url);
      if (script == null || !SourceDefinition.isSandboxedLibrary(script)) {
        continue;
      }
      final resolved = await widget.controller.resolveExploreKinds(source);
      if (!mounted || token != _kindToken) return;
      setState(() => _kindsBySource[source.id] = resolved);
    }
  }

  Future<void> _persistSelection(ExploreMainSelection next) async {
    setState(() => _selection = next);
    await widget.controller.saveExploreSelection(next);
  }

  Future<void> _setMode(ExploreMode mode) async {
    setState(() => _mode = mode);
    await _persistSelection(
      _selection.withShowContent(mode == ExploreMode.content),
    );
  }

  Future<void> _setSource(String sourceUrl) async {
    setState(() => _selection = _selection.withSource(sourceUrl));
    await widget.controller.saveExploreSelection(_selection);
    final source = _sourceFor(sourceUrl);
    if (source == null) return;
    final kinds = _kindsBySource[source.id] ?? const ExploreKindSet.empty();
    final loadable = loadableExploreKinds(kinds.kinds);
    if (loadable.isEmpty) {
      setState(() => _page = null);
      return;
    }
    final saved = _selection.kindKeyFor(source.id);
    final kind = loadable.firstWhere(
      (item) => item.key == saved,
      orElse: () => loadable.first,
    );
    await _openKind(source, kind, keepMode: true);
  }

  Future<void> _setKind(String sourceUrl, ExploreKind kind) async {
    await _persistSelection(_selection.withKind(sourceUrl, kind.key));
    final source = _sourceFor(sourceUrl);
    if (source == null) return;
    await _openKind(source, kind, keepMode: true);
  }

  BookSource? _sourceFor(String? url) {
    for (final source in widget.controller.exploreSources) {
      if (source.id == url) return source;
    }
    return null;
  }

  /// 已进入的书源；分组筛选把它挡住时仍然照常显示，避免点开就消失。
  BookSource? _detailSource() {
    final id = _detailSourceId;
    if (id == null) return null;
    return _sourceFor(id);
  }

  bool _browseable(BookSource source) {
    final kinds = _kindsBySource[source.id] ?? const ExploreKindSet.empty();
    if (kinds.isUnsupported) return false;
    return loadableExploreKinds(kinds.kinds).isNotEmpty;
  }

  Future<void> _onKindValue(
    BookSource source,
    ExploreKind kind,
    String value,
  ) async {
    final values = Map<String, String>.from(
      _infoBySource[source.id] ?? const {},
    );
    values[kind.title] = value;
    setState(() => _infoBySource[source.id] = values);
    await widget.controller.saveSourceExploreInfo(source.id, values);
    // 只改取值不自动发请求：legado 也是点分类时才带上当前取值。
    if (kind.type == ExploreKindType.select ||
        kind.type == ExploreKindType.toggle) {
      final page = _page;
      if (page != null &&
          page.source.id == source.id &&
          page.kind.title == kind.title) {
        await _loadPage(page, page.page);
      }
    }
  }

  Future<void> _onKindButton(BookSource source, ExploreKind kind) async {
    if (kind.isError) {
      showOperationError(context, '这条书源的发现分类规则解析失败。');
      return;
    }
    // legado 的 button 类执行书源声明的动作；当前运行时没有脚本能力，
    // 因此明确告诉用户这条分类需要在支持脚本的客户端里执行。
    showOperationError(context, '“${kind.title}”需要在支持脚本的书源客户端里执行。');
  }

  Future<void> _openKind(
    BookSource source,
    ExploreKind kind, {
    bool keepMode = false,
  }) async {
    if (!(_page?.abort.isCompleted ?? true)) _page!.abort.complete();
    final page = _ExplorePage(source: source, kind: kind);
    setState(() => _page = page);
    await _loadPage(page, 1);
  }

  Future<void> _loadPage(_ExplorePage page, int number) async {
    if (page.loading && number == page.page) return;
    setState(() {
      page.loading = true;
      page.error = null;
      page.page = number;
    });
    final previous = page.abort;
    final abort = page.abort = Completer<void>();
    if (!previous.isCompleted) previous.complete();
    final group = await widget.controller.exploreKind(
      page.source,
      page.kind,
      page: number,
      abortTrigger: page.abort.future,
    );
    if (!mounted || _page != page || abort.isCompleted) return;
    setState(() {
      page.loading = false;
      page.error = group.error;
      page.books = number == 1
          ? group.books
          : [
              ...page.books,
              for (final book in group.books)
                if (!page.books.any((item) => item.id == book.id)) book,
            ];
      page.hasMore = group.error == null && group.books.isNotEmpty;
    });
  }

  bool get _hasInnerPage => _page != null || _detailSourceId != null;

  void _backOneLayer() {
    final page = _page;
    if (page != null) {
      if (!page.abort.isCompleted) page.abort.complete();
      setState(() => _page = null);
    } else if (_detailSourceId != null) {
      setState(() => _detailSourceId = null);
    }
  }

  /// 设计稿：搜索框提交后进搜索页，不再在发现页里内联出结果。
  Future<void> _openSearch({String? initialQuery, BookSource? only}) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SearchScreen(
          controller: widget.controller,
          onDetails: widget.onDetails,
          initialQuery: initialQuery ?? _searchQuery.text.trim(),
          source: only,
          onManageSources: widget.onSources,
        ),
      ),
    );
    if (!mounted) return;
    // 搜索页会把关键词写进历史，回来时根层的「最近搜索」要跟着更新。
    unawaited(_loadHistory());
  }

  Future<void> _clearHistory() async {
    await widget.controller.clearSearchHistory();
    if (!mounted) return;
    setState(() => _history = const []);
  }

  void _openSource(BookSource source) {
    if (_browseable(source)) {
      setState(() => _detailSourceId = source.id);
      return;
    }
    // 只有搜索能力的书源没有分类可逛，直接带着这条书源去搜。
    unawaited(
      _openSearch(initialQuery: _searchQuery.text.trim(), only: source),
    );
  }

  Widget _innerLayer(Object layer, Widget child) => DiscoveryEdgeBack(
    key: ValueKey(layer),
    onBack: () {
      if (widget.active && (_page ?? _detailSourceId) == layer) {
        _backOneLayer();
      }
    },
    child: child,
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !widget.active || !_hasInnerPage,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && widget.active && _hasInnerPage) _backOneLayer();
    },
    child: LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 650;
        final page = _page;
        if (page != null) {
          return _innerLayer(page, _buildPageView(page, compact));
        }
        final detail = _detailSource();
        if (detail != null) {
          return _innerLayer(detail.id, _buildSourceLayer(detail, compact));
        }
        final sources = widget.controller.exploreSourcesInGroup(_group);
        if (_mode == ExploreMode.content && sources.isNotEmpty) {
          return _buildContentMode(sources, compact);
        }
        return _buildBrowseRoot(_listedSources, compact);
      },
    ),
  );

  // ---------------------------------------------------------------- 根层

  Widget _buildBrowseRoot(List<BookSource> all, bool compact) {
    final sources = _group == null
        ? all
        : all.where((s) => s.groups.contains(_group)).toList();
    final availableGroups = {for (final s in all) ...s.groups};
    final groups = widget.controller.sourceGroups.where(
      availableGroups.contains,
    );
    final canSearchOnline = widget.controller.sources.any((s) => s.enabled);
    return ListView(
      key: const PageStorageKey('discover-browse-list'),
      padding: EdgeInsets.fromLTRB(
        compact ? AppSpacing.page : 32,
        compact ? 26 : 24,
        compact ? AppSpacing.page : 32,
        compact ? 22 : 28,
      ),
      children: [
        _buildTitleRow(),
        const SizedBox(height: 20),
        _buildSearchRow(),
        const SizedBox(height: 10),
        Text(
          canSearchOnline ? '搜索书架与已启用的书源' : '可以先搜索书架与本地书籍',
          style: TextStyle(fontSize: 10, height: 1.7, color: context.hintInk),
        ),
        if (_history.isNotEmpty) ...[
          const SizedBox(height: 21),
          Row(
            children: [
              Expanded(child: Text('最近搜索', style: context.sectionHeading)),
              TextButton(
                key: const Key('discover-history-clear'),
                onPressed: () => unawaited(_clearHistory()),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.only(left: 12),
                  foregroundColor: context.quietInk,
                  textStyle: const TextStyle(
                    fontFamily: 'NotoSansSC',
                    fontSize: 11,
                  ),
                ),
                child: const Text('清空'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildHistoryChips(),
          const SizedBox(height: 30),
        ] else
          const SizedBox(height: 30),
        _buildSourcesHead(sources),
        if (groups.isNotEmpty) ...[
          const SizedBox(height: 2),
          SizedBox(
            height: 36,
            child: ListView(
              key: const PageStorageKey('discover-group-list'),
              scrollDirection: Axis.horizontal,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    key: const Key('discover-group-all'),
                    label: const Text('全部分组'),
                    selected: _group == null,
                    showCheckmark: false,
                    backgroundColor: Colors.transparent,
                    selectedColor: context.appColors.softBlue,
                    side: BorderSide.none,
                    onSelected: (_) => setState(() => _group = null),
                  ),
                ),
                for (final group in groups)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: ValueKey('discover-group-$group'),
                      label: Text(group),
                      selected: _group == group,
                      showCheckmark: false,
                      backgroundColor: Colors.transparent,
                      selectedColor: context.appColors.softBlue,
                      side: BorderSide.none,
                      onSelected: (_) => setState(() => _group = group),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 12),
        if (sources.isEmpty)
          all.isEmpty
              ? _buildNoSourceEmpty()
              : const EmptyState(
                  title: '这个分组还没有发现书源',
                  description: '换一个分组，或者把书源分到这个分组里。',
                )
        else ...[
          const Divider(height: 1),
          Column(
            children: [
              for (final source in sources)
                _DiscoverSourceRow(
                  key: ValueKey('discover-source-${source.id}'),
                  source: source,
                  description: _rowDescription(source),
                  browseable: _browseable(source),
                  onTap: () => _openSource(source),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '分类由各书源提供。只有搜索功能的书源，\n也可以通过顶部搜索找到书。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 10, height: 1.9, color: context.helpInk),
          ),
        ],
        const SizedBox(height: 29),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(DesignIcons.info, size: 12, color: context.footInk),
            SizedBox(width: 5),
            Text(
              '书源与分类都由你自己维护',
              style: TextStyle(
                fontSize: 9,
                height: 1.8,
                color: context.footInk,
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
      ],
    );
  }

  Widget _buildTitleRow() {
    final actionStyle = TextButton.styleFrom(
      foregroundColor: context.appColors.blue,
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      textStyle: const TextStyle(
        fontFamily: 'NotoSansSC',
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
    );
    // 按实际文字宽度换行；大字号保留完整名称和触控区域，不把入口藏进菜单。
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      overflowAlignment: OverflowBarAlignment.start,
      spacing: 8,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.onBack != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: CircleIconButton(
                  key: const Key('discover-back'),
                  icon: DesignIcons.chevronLeft,
                  tooltip: '返回书架',
                  onPressed: widget.onBack!,
                ),
              ),
            const IntrinsicWidth(child: LargeTitle(title: '发现')),
          ],
        ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 4,
          children: [
            TextButton.icon(
              key: const Key('discover-add-source'),
              style: actionStyle,
              onPressed: () =>
                  SourceImportSheet.show(context, widget.controller),
              icon: const Icon(DesignIcons.plus, size: 16),
              label: const Text('导入书源'),
            ),
            TextButton.icon(
              key: const Key('discover-sources'),
              style: actionStyle.copyWith(
                foregroundColor: WidgetStatePropertyAll(context.appColors.ink),
              ),
              onPressed: widget.onSources,
              icon: const Icon(DesignIcons.sliders, size: 16),
              label: const Text('书源管理'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSearchRow() => Container(
    height: 52,
    decoration: BoxDecoration(
      color: context.appTone(const Color(0xFFF5F6F8), AppPalette.dark.panel),
      borderRadius: BorderRadius.circular(12),
    ),
    padding: const EdgeInsets.only(left: 14),
    child: Row(
      children: [
        Icon(
          DesignIcons.search,
          size: 19,
          color: context.appTone(
            const Color(0xFF949AA5),
            AppPalette.dark.muted,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            key: const Key('discover-search-field'),
            controller: _searchQuery,
            onSubmitted: (_) => unawaited(_openSearch()),
            textAlignVertical: TextAlignVertical.center,
            style: TextStyle(
              fontSize: 14,
              color: context.appTone(
                const Color(0xFF2B2E35),
                AppPalette.dark.ink,
              ),
            ),
            cursorColor: context.appColors.blue,
            decoration: InputDecoration(
              isDense: true,
              filled: false,
              contentPadding: EdgeInsets.zero,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: '搜索书名、作者',
              hintStyle: TextStyle(
                fontSize: 14,
                color: context.appTone(
                  const Color(0xFF9DA3AD),
                  AppPalette.dark.muted,
                ),
              ),
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: context.appTone(
                  const Color(0xFFE5E8ED),
                  AppPalette.dark.line,
                ),
              ),
            ),
          ),
          child: TextButton(
            key: const Key('discover-search-submit'),
            onPressed: () => unawaited(_openSearch()),
            style: TextButton.styleFrom(
              foregroundColor: context.appColors.blue,
              minimumSize: const Size(37, 40),
              padding: const EdgeInsets.only(left: 10, right: 14),
              textStyle: const TextStyle(
                fontFamily: 'NotoSansSC',
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            child: const Text('搜索'),
          ),
        ),
      ],
    ),
  );

  Widget _buildHistoryChips() => Wrap(
    spacing: 9,
    runSpacing: 9,
    children: [
      for (final query in _history)
        InkWell(
          key: ValueKey('discover-history-$query'),
          onTap: () => unawaited(_openSearch(initialQuery: query)),
          borderRadius: BorderRadius.circular(7),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 220),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            decoration: BoxDecoration(
              color: context.chipFill,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              query,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: context.chipInk),
            ),
          ),
        ),
    ],
  );

  Widget _buildSourcesHead(List<BookSource> sources) => Row(
    children: [
      Expanded(child: Text('浏览书源', style: context.sectionHeading)),
      if (sources.isNotEmpty)
        Text(
          '${sources.length} 个已启用',
          style: TextStyle(fontSize: 10, color: context.quietInk),
        ),
      if (widget.controller.exploreSourcesInGroup(_group).isNotEmpty) ...[
        const SizedBox(width: 6),
        CircleIconButton(
          key: const Key('discover-mode'),
          icon: DesignIcons.libraryBig,
          tooltip: '切换到分类浏览',
          size: 32,
          onPressed: () => unawaited(_setMode(ExploreMode.content)),
        ),
      ],
    ],
  );

  String _rowDescription(BookSource source) {
    final kinds = _kindsBySource[source.id] ?? const ExploreKindSet.empty();
    if (!_browseable(source)) {
      return kinds.unsupportedReason ?? '支持按书名、作者搜索';
    }
    if (source.groups.isNotEmpty) return source.groups.join(' · ');
    final loadable = loadableExploreKinds(kinds.kinds);
    return loadable.map((kind) => kind.title).join(' · ');
  }

  Widget _buildNoSourceEmpty() {
    final installed = widget.controller.sources;
    final enabled = installed.any((source) => source.enabled);
    final title = installed.isEmpty
        ? '添加书源，发现更多书'
        : enabled
        ? '暂无可浏览的书源'
        : '书源都已停用';
    final hint = installed.isEmpty
        ? '书源决定能找到哪些书。\n添加后，就可以按书名和作者搜索。'
        : enabled
        ? '可以使用顶部搜索，或到书源管理开启发现。'
        : '启用书源后即可在线找书。\n书架与本地书籍仍可搜索。';
    return Container(
      padding: const EdgeInsets.fromLTRB(23, 25, 23, 12),
      decoration: BoxDecoration(
        color: context.appTone(const Color(0xFFFAFBFC), AppPalette.dark.panel),
        border: Border.all(
          color: context.appTone(const Color(0xFFF0F2F5), AppPalette.dark.line),
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: context.appTone(
                const Color(0xFFEEF3FA),
                AppPalette.dark.softBlue,
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              DesignIcons.libraryBig,
              size: 24,
              color: context.appTone(
                const Color(0xFF8CA6CC),
                AppPalette.dark.blue,
              ),
            ),
          ),
          const SizedBox(height: 15),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              height: 1.6,
              fontWeight: FontWeight.w500,
              color: context.appTone(
                const Color(0xFF474D57),
                AppPalette.dark.ink,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              height: 1.95,
              color: context.appColors.muted,
            ),
          ),
          const SizedBox(height: 10),
          if (widget.onImport != null)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: context.appTone(
                  const Color(0xFF78869A),
                  AppPalette.dark.muted,
                ),
                textStyle: const TextStyle(
                  fontFamily: 'NotoSansSC',
                  fontSize: 11,
                ),
              ),
              onPressed: widget.onImport,
              child: const Text('导入本地书籍'),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 书源层

  Widget _buildSourceLayer(BookSource source, bool compact) {
    final kinds = _kindsBySource[source.id] ?? const ExploreKindSet.empty();
    final values = _infoBySource[source.id] ?? const {};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? AppSpacing.page : 32,
            compact ? 10 : 24,
            compact ? AppSpacing.page : 32,
            0,
          ),
          child: Row(
            children: [
              CircleIconButton(
                key: const Key('discover-detail-back'),
                icon: DesignIcons.chevronLeft,
                tooltip: '返回发现',
                onPressed: _backOneLayer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  source.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.3,
                    color: context.appColors.ink,
                  ),
                ),
              ),
              CircleIconButton(
                key: const Key('discover-detail-search'),
                icon: DesignIcons.search,
                tooltip: '搜索此书源',
                onPressed: () => unawaited(
                  _openSearch(
                    initialQuery: _searchQuery.text.trim(),
                    only: source,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            key: PageStorageKey('discover-categories-${source.id}'),
            padding: EdgeInsets.fromLTRB(
              compact ? AppSpacing.page : 32,
              18,
              compact ? AppSpacing.page : 32,
              28,
            ),
            children: [
              if (source.groups.isNotEmpty) ...[
                Text(
                  source.groups.join(' · '),
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appColors.muted,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              if (source.comment.isNotEmpty) ...[
                Text(
                  source.comment,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: context.appColors.muted,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (kinds.isUnsupported)
                Text(
                  kinds.unsupportedReason ?? '这条书源的发现分类无法加载。',
                  style: TextStyle(
                    fontSize: 13,
                    color: context.appColors.muted,
                  ),
                )
              else if (kinds.kinds.isEmpty)
                Text(
                  '这条书源没有声明发现分类。',
                  style: TextStyle(
                    fontSize: 13,
                    color: context.appColors.muted,
                  ),
                )
              else
                ExploreKindRow(
                  source: source.id,
                  kinds: kinds.kinds,
                  values: values,
                  onOpen: (kind) => unawaited(_openKind(source, kind)),
                  onButton: (kind) => unawaited(_onKindButton(source, kind)),
                  onValueChanged: (kind, value) =>
                      unawaited(_onKindValue(source, kind, value)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------- 内容模式（单源）

  Widget _buildContentMode(List<BookSource> sources, bool compact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? AppSpacing.page : 32,
            compact ? 10 : 24,
            compact ? AppSpacing.page : 32,
            0,
          ),
          child: _buildTitleRow(),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? AppSpacing.page : 32,
            14,
            compact ? AppSpacing.page : 32,
            8,
          ),
          child: Row(
            children: [
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('discover-source-select'),
                    isExpanded: true,
                    value: sources.any((s) => s.id == _selection.sourceUrl)
                        ? _selection.sourceUrl
                        : null,
                    hint: const Text('选择书源'),
                    items: [
                      for (final source in sources)
                        DropdownMenuItem(
                          value: source.id,
                          // Flutter 的下拉路由会保留打开时的文字样式；在菜单内取色，
                          // 才能让已展开的书源名称跟着菜单背景切换。
                          child: Builder(
                            builder: (context) => Text(
                              source.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: context.appColors.ink),
                            ),
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) unawaited(_setSource(value));
                    },
                  ),
                ),
              ),
              const SizedBox(width: 8),
              CircleIconButton(
                key: const Key('discover-mode'),
                icon: DesignIcons.list,
                tooltip: '切换到书源列表',
                size: 32,
                onPressed: () => unawaited(_setMode(ExploreMode.browse)),
              ),
            ],
          ),
        ),
        Expanded(child: _buildContent(sources, compact)),
      ],
    );
  }

  /// 内容模式：一次一条书源，顶部是它的分类标签，下面是当前分类的书籍列表。
  Widget _buildContent(List<BookSource> sources, bool compact) {
    final source = _sourceFor(_selection.sourceUrl) ?? sources.first;
    final kinds = loadableExploreKinds(
      (_kindsBySource[source.id] ?? const ExploreKindSet.empty()).kinds,
    );
    final selectedKindKey = _selection.kindKeyFor(source.id);
    final selected = kinds.firstWhere(
      (kind) => kind.key == selectedKindKey,
      orElse: () => kinds.isEmpty ? const ExploreKind(title: '') : kinds.first,
    );
    final page = _page;
    final showingCurrent =
        page != null &&
        page.source.id == source.id &&
        page.kind.key == selected.key;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (kinds.isNotEmpty)
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? AppSpacing.page : 32,
              ),
              children: [
                for (final kind in kinds)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: ValueKey('discover-kind-${source.id}-${kind.title}'),
                      label: Text(kind.title),
                      selected: kind.key == selected.key,
                      showCheckmark: false,
                      selectedColor: context.appColors.softBlue,
                      side: BorderSide.none,
                      onSelected: (_) => unawaited(_setKind(source.id, kind)),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: kinds.isEmpty
              ? ListView(
                  padding: EdgeInsets.all(compact ? AppSpacing.page : 32),
                  children: const [
                    EmptyState(
                      title: '这条书源没有可浏览的分类',
                      description: '它的发现规则可能由脚本生成，当前版本无法加载。',
                    ),
                  ],
                )
              : showingCurrent
              ? _buildPage(page, compact)
              : _buildKindPlaceholder(source, selected, compact),
        ),
      ],
    );
  }

  Widget _buildKindPlaceholder(
    BookSource source,
    ExploreKind kind,
    bool compact,
  ) => ListView(
    padding: EdgeInsets.fromLTRB(
      compact ? AppSpacing.page : 32,
      8,
      compact ? AppSpacing.page : 32,
      28,
    ),
    children: [
      SizedBox(
        width: double.infinity,
        child: FilledButton(
          key: const Key('discover-kind-open'),
          onPressed: kind.isLoadable
              ? () => unawaited(_openKind(source, kind, keepMode: true))
              : null,
          child: Text('浏览“${kind.title}”'),
        ),
      ),
    ],
  );

  // ------------------------------------------------------------- 书籍列表

  Widget _buildPageView(_ExplorePage page, bool compact) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? AppSpacing.page : 32,
          compact ? 10 : 24,
          compact ? AppSpacing.page : 32,
          0,
        ),
        child: Row(
          children: [
            CircleIconButton(
              key: const Key('discover-page-back'),
              icon: DesignIcons.chevronLeft,
              tooltip: '返回发现',
              onPressed: _backOneLayer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    page.source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.3,
                      color: context.appColors.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    page.kind.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appColors.muted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      Expanded(child: _buildPage(page, compact)),
    ],
  );

  Widget _buildPage(_ExplorePage page, bool compact) {
    final books = page.books;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        compact ? AppSpacing.page : 32,
        8,
        compact ? AppSpacing.page : 32,
        28,
      ),
      children: [
        if (page.loading && books.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (page.error != null && books.isEmpty)
          EmptyState(
            title: '这个分类暂时没有加载出来',
            description: page.error!,
            action: TextButton(
              key: const Key('discover-page-retry'),
              onPressed: () => unawaited(_loadPage(page, 1)),
              child: const Text('重试'),
            ),
          ),
        if (books.isNotEmpty && page.error == null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '共 ${books.length} 本',
              style: TextStyle(fontSize: 12, color: context.appColors.muted),
            ),
          ),
        for (final book in books.take(_pageBookLimit))
          _ExploreBookTile(
            key: ValueKey('discover-book-${book.id}'),
            book: book,
            controller: widget.controller,
            inShelf: widget.controller.book(book.id) != null,
            onTap: () => widget.onDetails(book),
          ),
        if (page.hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Center(
              child: OutlinedButton(
                key: const Key('discover-page-more'),
                onPressed: page.loading
                    ? null
                    : () => unawaited(_loadPage(page, page.page + 1)),
                child: Text(page.loading ? '加载中…' : '下一页'),
              ),
            ),
          ),
      ],
    );
  }
}

/// One category request and its cancellation handle.
class _ExplorePage {
  _ExplorePage({required this.source, required this.kind});

  final BookSource source;
  final ExploreKind kind;

  Completer<void> abort = Completer<void>();
  List<Book> books = const [];
  bool loading = false;
  bool hasMore = false;
  int page = 1;
  String? error;
}

/// 根层的一条书源：图标、名称、一句说明、能力标签。
class _DiscoverSourceRow extends StatelessWidget {
  const _DiscoverSourceRow({
    super.key,
    required this.source,
    required this.description,
    required this.browseable,
    required this.onTap,
  });

  final BookSource source;
  final String description;
  final bool browseable;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 94),
        padding: const EdgeInsets.symmetric(vertical: 20),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.appColors.line)),
        ),
        child: Row(
          children: [
            Container(
              width: 43,
              height: 43,
              decoration: BoxDecoration(
                color: browseable
                    ? context.appColors.softBlue
                    : context.searchOnlyFill,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                browseable ? DesignIcons.libraryBig : DesignIcons.search,
                size: 20,
                color: browseable
                    ? context.appColors.blue
                    : context.searchOnlyInk,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: context.rowTitle,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: context.rowDescription,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            PillTag(
              browseable ? '分类' : '仅搜索',
              tone: browseable ? PillTone.blue : PillTone.neutral,
            ),
            const SizedBox(width: 6),
            Icon(
              browseable ? DesignIcons.chevronRight : DesignIcons.search,
              size: 15,
              color: context.rowChevron,
            ),
          ],
        ),
      ),
    ),
  );
}

/// 发现页的书籍行：封面 + 书名 + 作者分类。
class _ExploreBookTile extends StatelessWidget {
  const _ExploreBookTile({
    super.key,
    required this.book,
    required this.controller,
    required this.inShelf,
    required this.onTap,
  });

  final Book book;
  final AppController controller;
  final bool inShelf;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final meta = [
      book.author,
      book.category,
      book.wordCount,
      book.updatedAt,
    ].where((value) => value.trim().isNotEmpty).join(' · ');
    final intro = bookIntroText(book.description);
    final latest = book.displayedLatestChapter;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: BookCover(
                  book: book,
                  imageLoader: controller.loadBookCover,
                  width: 66,
                  height: 92,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: context.appColors.ink,
                        ),
                      ),
                    ],
                    if (latest.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        '最新：$latest',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appColors.muted,
                        ),
                      ),
                    ],
                    if (intro.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        intro,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.6,
                          color: context.appColors.muted,
                        ),
                      ),
                    ],
                    if (inShelf) ...[
                      const SizedBox(height: 6),
                      Text(
                        '已在书架',
                        style: TextStyle(
                          fontSize: 12,
                          color: context.appColors.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
