import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../application/app_controller.dart';
import '../../domain/book_source.dart';
import '../../domain/source_health.dart';
import '../../domain/source_list_sort.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../components/source_debug_sheet.dart';
import '../components/source_edit_sheet.dart';
import '../components/source_health_management_sheet.dart';
import '../components/source_health_sheet.dart';
import '../components/rss_feed_sheet.dart';
import '../components/source_import_sheet.dart';
import '../components/source_subscription_sheet.dart';
import '../design_icons.dart';
import '../theme.dart';

/// 书源管理：一个可搜索、可筛选、可批量操作的书源清单。
///
/// 与阅读（legado）一致，一个书源就是一条 JSON 声明；这里负责它们的启用状态、
/// 分组、发现开关与排序，不负责执行规则本身。
class SourcesScreen extends StatefulWidget {
  const SourcesScreen({super.key, required this.controller});
  final AppController controller;
  @override
  State<SourcesScreen> createState() => _SourcesScreenState();
}

enum _SourceStatusFilter {
  all('全部'),
  enabled('启用'),
  disabled('停用'),
  invalid('失效'),
  media('非文字');

  const _SourceStatusFilter(this.label);
  final String label;
}

class _SourcesScreenState extends State<SourcesScreen> {
  final _search = TextEditingController();
  final _pending = <String>{};
  final _selected = <String>{};
  String? _group;
  _SourceStatusFilter _status = _SourceStatusFilter.all;
  String? _expandedId;
  bool _toolsOpen = false;
  bool _selecting = false;
  bool _searching = false;
  bool _reordering = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant SourcesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _search.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    // 书源被删掉后，选中集合里不能留下幽灵 id。
    final ids = {for (final source in widget.controller.sources) source.id};
    setState(() {
      _selected.removeWhere((id) => !ids.contains(id));
      if (_selected.isEmpty) _selecting = false;
      final groups = widget.controller.sourceGroups;
      if (_group != null && !groups.contains(_group)) _group = null;
    });
  }

  List<BookSource> get _visible {
    final query = _search.text.trim().toLowerCase();
    final group = _group;
    final matched = <(int, BookSource)>[];
    final sources = widget.controller.sources;
    for (var index = 0; index < sources.length; index++) {
      final source = sources[index];
      if (group != null && !source.groups.contains(group)) continue;
      if (_status == _SourceStatusFilter.enabled && !source.enabled) continue;
      if (_status == _SourceStatusFilter.disabled && source.enabled) continue;
      if (_status == _SourceStatusFilter.invalid &&
          source.invalidGroups.isEmpty) {
        continue;
      }
      if (_status == _SourceStatusFilter.media && source.readsText) continue;
      if (query.isNotEmpty &&
          !source.name.toLowerCase().contains(query) &&
          !source.id.toLowerCase().contains(query) &&
          !source.comment.toLowerCase().contains(query) &&
          !source.groups.any((name) => name.toLowerCase().contains(query))) {
        continue;
      }
      matched.add((index, source));
    }
    // 同键时保持控制器里的原次序，避免每次刷新把并列书源对调。
    matched.sort((a, b) {
      final bySort = compareBookSources(
        widget.controller.sourceListSort,
        a.$2,
        b.$2,
      );
      return bySort != 0 ? bySort : a.$1.compareTo(b.$1);
    });
    return [for (final entry in matched) entry.$2];
  }

  List<Widget> _sourceRows(List<BookSource> visible, {required bool compact}) {
    if (!widget.controller.sourceListGroupByDomain) {
      return [
        for (final source in visible) _buildRow(source, compact: compact),
      ];
    }
    final grouped = <String, List<BookSource>>{};
    for (final source in visible) {
      final host = Uri.tryParse(source.id)?.host;
      final label = host == null || host.isEmpty ? source.id : host;
      grouped.putIfAbsent(label, () => []).add(source);
    }
    final hosts = grouped.keys.toList()..sort();
    return [
      for (final host in hosts) ...[
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(
            host,
            key: Key('source-domain-$host'),
            style: TextStyle(fontSize: 12, color: context.appColors.muted),
          ),
        ),
        for (final source in grouped[host]!)
          _buildRow(source, compact: compact),
      ],
    ];
  }

  bool get _filtering =>
      _search.text.trim().isNotEmpty ||
      _group != null ||
      _status != _SourceStatusFilter.all;

  bool get _checkingSelection => _selecting && _selected.isNotEmpty;

  /// Enabled sources the 校验 button will probe.
  ///
  /// A multi-selection limits the run to those rows, matching Legado's
  /// `check(sourceIds)`. With no selection, every visible enabled source is
  /// included.
  List<BookSource> get _checkTargets => [
    for (final source in _visible)
      if (source.enabled &&
          (!_checkingSelection || _selected.contains(source.id)))
        source,
  ];

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 650;
      final horizontal = compact ? AppSpacing.page : AppSpacing.pageWide;
      final sources = widget.controller.sources;
      final visible = _visible;
      final canReorder =
          visible.length > 1 &&
          !_filtering &&
          !_selecting &&
          widget.controller.sourceListSort == SourceListSort.manual &&
          !widget.controller.sourceListGroupByDomain;
      return Scaffold(
        appBar: AppTopBar(
          onBack: () => Navigator.of(context).maybePop(),
          title: '书源管理',
          actions: [
            if (compact)
              CircleIconButton(
                key: const Key('source-tools-toggle'),
                icon: DesignIcons.sliders,
                selected: _toolsOpen || _filtering,
                tooltip: _toolsOpen
                    ? '收起工具'
                    : _filtering
                    ? '筛选与管理，已筛选 ${visible.length}/${sources.length}'
                    : '筛选与管理',
                onPressed: () => setState(() => _toolsOpen = !_toolsOpen),
              ),
            CircleIconButton(
              key: const Key('source-health-management'),
              tooltip: '校验计划与记录',
              icon: DesignIcons.timer,
              onPressed: _healthManagement,
            ),
            CircleIconButton(
              key: const Key('import-source'),
              tooltip: '添加书源',
              icon: DesignIcons.plus,
              onPressed: _import,
            ),
          ],
        ),
        body: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(horizontal, 15, horizontal, 32),
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverList.list(
                    children: [
                      _buildSummary(
                        sources,
                        canValidate: _checkTargets.isNotEmpty,
                      ),
                      SizedBox(height: compact && !_toolsOpen ? 22 : 10),
                      if (!compact || _toolsOpen)
                        _buildToolbar(sources: sources),
                      if (_selecting) ...[
                        const SizedBox(height: 12),
                        _buildSelectionBar(),
                      ],
                      if (!compact || _toolsOpen)
                        SectionLabel(
                          '导入的书源',
                          trailing: Text(
                            _filtering
                                ? '${visible.length} / ${sources.length} 个'
                                : '${sources.length} 个',
                            style: TextStyle(
                              fontSize: 12,
                              color: context.appColors.muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (canReorder)
                    SliverReorderableList(
                      // The dragged row moves into the overlay, outside the Scaffold.
                      proxyDecorator: (child, _, _) => Material(
                        color: context.appColors.surface,
                        elevation: 3,
                        child: child,
                      ),
                      itemCount: visible.length,
                      itemBuilder: (_, index) => _buildRow(
                        visible[index],
                        compact: compact,
                        reorderIndex: index,
                      ),
                      onReorderItem: (from, to) =>
                          _saveDragOrder(visible, from, to),
                    )
                  else
                    SliverList.list(
                      children: [
                        if (sources.isEmpty)
                          EmptyState(
                            title: '阅读，也可以有自己的来源',
                            description:
                                '导入 Legado 风格的声明式书源。Android 仅在受限沙箱中执行规则脚本，Web 不执行脚本。',
                            action: OutlinedButton.icon(
                              onPressed: _import,
                              icon: const Icon(DesignIcons.fileJson, size: 19),
                              label: const Text('导入 JSON 书源'),
                            ),
                          )
                        else if (visible.isEmpty)
                          _buildEmptyFilter()
                        else
                          ..._sourceRows(visible, compact: compact),
                      ],
                    ),
                  SliverList.list(
                    children: [
                      const SizedBox(height: 22),
                      _buildNoticeBar(),
                      const SizedBox(height: 16),
                      _buildAddButton(),
                      SectionLabel('需要帮助'),
                      RowCard(
                        children: [
                          ListRow(
                            key: const Key('sources-help-what'),
                            icon: DesignIcons.circleHelp,
                            title: '什么是书源？',
                            onTap: _showHelp,
                          ),
                          ListRow(
                            key: const Key('sources-help-import'),
                            icon: DesignIcons.fileJson,
                            title: '从 JSON 文件导入',
                            onTap: _import,
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      _buildCatalogNote(),
                      const SizedBox(height: 10),
                      Text(
                        '校验会向书源地址发起真实请求；失败只影响该来源，不会动到已有书架。',
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.8,
                          color: context.appTone(
                            const Color(0xFFA7ADB7),
                            AppPalette.dark.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  // ---------------------------------------------------------------- 摘要卡

  Widget _buildSummary(List<BookSource> sources, {required bool canValidate}) {
    final enabled = sources.where((source) => source.enabled).length;
    final batch = widget.controller.sourceHealthBatch;
    return Container(
      key: const Key('sources-summary'),
      padding: const EdgeInsets.fromLTRB(19, 14, 12, 14),
      decoration: BoxDecoration(
        color: context.appTone(const Color(0xFFFAFCFF), AppPalette.dark.panel),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: context.appTone(const Color(0xFFE5EBF3), AppPalette.dark.line),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: [
                    Text(
                      '$enabled',
                      style: TextStyle(
                        fontSize: 26,
                        height: 1.1,
                        color: context.appTone(
                          const Color(0xFF476F9D),
                          AppPalette.dark.blue,
                        ),
                      ),
                    ),
                    Text(
                      '个书源已启用',
                      style: TextStyle(
                        fontSize: 11,
                        color: context.appTone(
                          const Color(0xFF9EAABA),
                          AppPalette.dark.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (sources.any(
                (source) => source.enabled && source.invalidGroups.isNotEmpty,
              ))
                TextButton(
                  key: const Key('sources-disable-invalid'),
                  onPressed: _disableInvalid,
                  style: TextButton.styleFrom(
                    foregroundColor: context.appColors.blue,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: const Size(44, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontFamily: 'NotoSansSC',
                      fontSize: 13,
                    ),
                  ),
                  child: const Text('停用失效'),
                ),
              if (sources.any((source) => source.enabled && !source.readsText))
                TextButton(
                  key: const Key('sources-disable-non-text'),
                  onPressed: _disableNonText,
                  style: TextButton.styleFrom(
                    foregroundColor: context.appColors.blue,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: const Size(44, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontFamily: 'NotoSansSC',
                      fontSize: 13,
                    ),
                  ),
                  child: const Text('停用非文字'),
                ),
              TextButton(
                key: const Key('sources-validate'),
                onPressed: batch != null
                    ? widget.controller.cancelSourceHealthBatch
                    : canValidate
                    ? _validateAll
                    : null,
                style: TextButton.styleFrom(
                  foregroundColor: context.appColors.blue,
                  disabledForegroundColor: context.appColors.muted,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: const Size(44, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontFamily: 'NotoSansSC',
                    fontSize: 13,
                  ),
                ),
                child: Text(
                  batch != null
                      ? '停止校验'
                      : _checkingSelection
                      ? '校验选中'
                      : '校验',
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            batch != null
                ? '${batch.trigger.label}校验 ${batch.completed}/${batch.total}'
                : sources.isEmpty
                ? '添加自己的书源后，就可以在线搜索。'
                : enabled == 0
                ? '已停用所有书源，书架与本地搜索不受影响。'
                : '只保留常用来源，找书也可以很简单。',
            style: TextStyle(
              fontSize: 11,
              height: 1.7,
              color: context.appTone(
                const Color(0xFF97A5B7),
                AppPalette.dark.muted,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- 工具栏

  Widget _buildToolbar({required List<BookSource> sources}) {
    final groups = widget.controller.sourceGroups;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 与 legado 一致：搜索框默认收起，点工具栏的搜索按钮再展开。
        if (_searching) ...[
          SearchPill(
            hintText: '搜索书名、地址或分组',
            controller: _search,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            fieldKey: const Key('source-search'),
            trailing: IconButton(
              key: const Key('source-search-clear'),
              tooltip: '清除搜索',
              onPressed: () => setState(_search.clear),
              icon: Icon(
                DesignIcons.close,
                size: 16,
                color: context.appColors.muted,
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in _SourceStatusFilter.values)
              ChoiceChip(
                key: Key('source-status-${filter.name}'),
                label: Text(filter.label),
                selected: _status == filter,
                onSelected: (_) => setState(() => _status = filter),
              ),
            FilterChip(
              key: const Key('source-group-domain'),
              label: const Text('按域名'),
              selected: widget.controller.sourceListGroupByDomain,
              onSelected: widget.controller.setSourceListGroupByDomain,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (groups.isNotEmpty) ...[
          // 与 legado 一致：分组筛选是工具栏上的一个按钮，不是把每个分组摊在
          // 页面上。真实书源集合动辄七八十个分组，平铺会占掉十行屏幕，把书源
          // 列表挤到折叠线以下 —— 筛选器比被筛选的内容还占地方。
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              key: const Key('source-group-filter'),
              avatar: const Icon(DesignIcons.sliders, size: 18),
              label: Text(_group == null ? '全部分组' : _group!),
              onPressed: () => _openGroupFilter(groups),
            ),
          ),
          const SizedBox(height: 4),
        ],
        Align(
          alignment: Alignment.centerRight,
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            alignment: WrapAlignment.end,
            children: [
              PopupMenuButton<SourceListSort>(
                key: const Key('source-sort'),
                tooltip: '排序',
                initialValue: widget.controller.sourceListSort,
                onSelected: widget.controller.setSourceListSort,
                itemBuilder: (context) => [
                  for (final sort in SourceListSort.values)
                    PopupMenuItem(
                      key: Key('source-sort-${sort.name}'),
                      value: sort,
                      child: Text(sort.label),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(DesignIcons.arrowUpDown, size: 18),
                      const SizedBox(width: 8),
                      Text(widget.controller.sourceListSort.label),
                    ],
                  ),
                ),
              ),
              TextButton.icon(
                key: const Key('source-search-toggle'),
                onPressed: () => setState(() {
                  _searching = !_searching;
                  if (!_searching) _search.clear();
                }),
                icon: Icon(
                  _searching ? DesignIcons.close : DesignIcons.search,
                  size: 18,
                ),
                label: const Text('搜索'),
              ),
              TextButton.icon(
                key: const Key('source-select-mode'),
                onPressed: sources.isEmpty
                    ? null
                    : () => setState(() {
                        _selecting = !_selecting;
                        if (!_selecting) _selected.clear();
                      }),
                icon: Icon(
                  _selecting ? DesignIcons.close : DesignIcons.listChecks,
                  size: 18,
                ),
                label: Text(_selecting ? '退出多选' : '选择'),
              ),
              TextButton.icon(
                key: const Key('source-export'),
                onPressed: sources.isEmpty ? null : _export,
                icon: const Icon(DesignIcons.copy, size: 18),
                label: const Text('导出'),
              ),
              TextButton.icon(
                onPressed: _import,
                icon: const Icon(DesignIcons.fileJson, size: 18),
                label: const Text('导入'),
              ),
              TextButton.icon(
                key: const Key('source-rss'),
                onPressed: _openRss,
                icon: const Icon(DesignIcons.globe, size: 18),
                label: const Text('订阅'),
              ),
              TextButton.icon(
                key: const Key('source-subscription-definitions'),
                onPressed: _openSubscriptionDefinitions,
                icon: const Icon(DesignIcons.fileText, size: 18),
                label: const Text('订阅定义'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- 多选条

  Widget _buildSelectionBar() => QuietPanel(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '已选 ${_selected.length} 个书源',
          key: const Key('source-selection-count'),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              key: const Key('source-select-all'),
              onPressed: () => setState(
                () => _selected.addAll(_visible.map((source) => source.id)),
              ),
              child: const Text('全选'),
            ),
            TextButton(
              key: const Key('source-select-invert'),
              onPressed: () => setState(() {
                // 先把结果算完再改 _selected：where 是惰性的，边迭代边改会算错。
                final visible = _visible.map((source) => source.id).toList();
                final outside = [
                  for (final id in _selected)
                    if (!visible.contains(id)) id,
                ];
                final inside = [
                  for (final id in visible)
                    if (!_selected.contains(id)) id,
                ];
                _selected
                  ..clear()
                  ..addAll(outside)
                  ..addAll(inside);
              }),
              child: const Text('反选'),
            ),
            TextButton(
              key: const Key('source-batch-enable'),
              onPressed: _selected.isEmpty ? null : () => _setEnabled(true),
              child: const Text('启用'),
            ),
            TextButton(
              key: const Key('source-batch-disable'),
              onPressed: _selected.isEmpty ? null : () => _setEnabled(false),
              child: const Text('停用'),
            ),
            TextButton(
              key: const Key('source-batch-clear-invalid'),
              onPressed: _selected.isEmpty ? null : _clearInvalid,
              child: const Text('清除失效'),
            ),
            TextButton(
              key: const Key('source-batch-group'),
              onPressed: _selected.isEmpty ? null : _addGroup,
              child: const Text('加入分组'),
            ),
            TextButton(
              key: const Key('source-batch-ungroup'),
              onPressed: _selected.isEmpty ? null : _removeGroup,
              child: const Text('移出分组'),
            ),
            TextButton(
              key: const Key('source-batch-delete'),
              onPressed: _selected.isEmpty ? null : _deleteSelected,
              child: Text(
                '删除',
                style: TextStyle(color: context.appColors.danger),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _buildEmptyFilter() => QuietPanel(
    child: Column(
      children: [
        const Text('没有匹配的书源', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Text(
          '换个关键词，或者把分组切回「全部」。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: context.appColors.muted),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('source-clear-filter'),
          onPressed: _clearFilter,
          child: const Text('清除筛选'),
        ),
      ],
    ),
  );

  // ------------------------------------------------------------ 底部区块

  Widget _buildNoticeBar() => Container(
    key: const Key('sources-notice'),
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
    decoration: BoxDecoration(
      color: context.appTone(
        const Color(0xFFFBF7EF),
        AppPalette.dark.warning.withValues(alpha: .12),
      ),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: 2),
          child: Icon(
            DesignIcons.info,
            size: 15,
            color: context.appTone(
              const Color(0xFFAC9874),
              AppPalette.dark.warning,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '书源决定可以搜索到的内容。失效时，先校验或换个来源即可。',
            style: TextStyle(
              fontSize: 10,
              height: 1.8,
              color: context.appTone(
                const Color(0xFFAC9874),
                AppPalette.dark.warning,
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _buildAddButton() => SizedBox(
    width: double.infinity,
    child: TextButton.icon(
      key: const Key('sources-add'),
      onPressed: _import,
      style: TextButton.styleFrom(
        backgroundColor: context.appTone(
          const Color(0xFFF2F5FA),
          AppPalette.dark.softBlue,
        ),
        foregroundColor: context.appTone(
          const Color(0xFF54749D),
          AppPalette.dark.blue,
        ),
        minimumSize: const Size.fromHeight(46),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontFamily: 'NotoSansSC', fontSize: 14),
      ),
      icon: const Icon(DesignIcons.plus, size: 18),
      label: const Text('添加书源'),
    ),
  );

  Widget _buildCatalogNote() => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: EdgeInsets.only(top: 1),
        child: Icon(
          DesignIcons.bookOpen,
          size: 14,
          color: context.appTone(
            const Color(0xFFA7ADB7),
            AppPalette.dark.muted,
          ),
        ),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          '阅读 · 公版书库：内置经典节选，离线可用。',
          style: TextStyle(
            fontSize: 10,
            height: 1.8,
            color: context.appTone(
              const Color(0xFFA7ADB7),
              AppPalette.dark.muted,
            ),
          ),
        ),
      ),
    ],
  );

  // ------------------------------------------------------------------ 行

  Widget _buildRow(
    BookSource source, {
    required bool compact,
    int? reorderIndex,
  }) {
    final expanded = !compact || _expandedId == source.id;
    final selected = _selected.contains(source.id);
    // 行内次级信息与名称左对齐：选择图标 + 图标块 + 间距。
    final indent = (_selecting ? 28.0 : 0.0) + 51;
    return GestureDetector(
      key: ValueKey(source.id),
      behavior: HitTestBehavior.opaque,
      onLongPress: () => setState(() {
        _selecting = true;
        _selected.add(source.id);
      }),
      onTap: _selecting
          ? () => setState(() {
              if (!_selected.remove(source.id)) _selected.add(source.id);
              if (_selected.isEmpty) _selecting = false;
            })
          : compact
          ? () => setState(() => _expandedId = expanded ? null : source.id)
          : null,
      child: Container(
        constraints: const BoxConstraints(minHeight: 78),
        padding: EdgeInsets.symmetric(vertical: compact ? 12 : 19),
        decoration: BoxDecoration(
          color: selected ? context.appColors.softBlue : null,
          border: Border(
            bottom: BorderSide(
              color: context.appTone(
                const Color(0xFFEDF0F5),
                AppPalette.dark.line,
              ),
            ),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_selecting)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Icon(
                      selected ? DesignIcons.circleCheck : DesignIcons.circle,
                      size: 20,
                      color: selected
                          ? context.appColors.blue
                          : context.appColors.muted,
                    ),
                  ),
                Container(
                  width: 39,
                  height: 39,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.appTone(
                      const Color(0xFFF2F5FA),
                      AppPalette.dark.softBlue,
                    ),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    DesignIcons.globe,
                    size: 19,
                    color: context.appTone(
                      const Color(0xFF8CA1BD),
                      AppPalette.dark.blue,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              source.name,
                              key: Key('source-name-${source.id}'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                height: 1.3,
                                fontWeight: FontWeight.w500,
                                color: context.appColors.ink,
                              ),
                            ),
                          ),
                          if (compact && !_selecting)
                            Padding(
                              padding: const EdgeInsets.only(left: 5),
                              child: Icon(
                                expanded
                                    ? DesignIcons.chevronUp
                                    : DesignIcons.chevronDown,
                                size: 13,
                                color: context.appColors.muted,
                                semanticLabel: expanded ? '收起详情' : '展开详情',
                              ),
                            ),
                        ],
                      ),
                      SizedBox(height: compact ? 3 : 7),
                      Row(
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: _statusDotColor(source),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              _statusLine(source),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                height: 1.5,
                                color: context.appTone(
                                  const Color(0xFF939DAA),
                                  AppPalette.dark.muted,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (reorderIndex != null)
                  ReorderableDragStartListener(
                    key: Key('source-reorder-${source.id}'),
                    index: reorderIndex,
                    enabled: !_reordering,
                    child: Tooltip(
                      message: '拖拽排序',
                      child: SizedBox.square(
                        dimension: 44,
                        child: Icon(
                          Icons.drag_indicator,
                          color: context.appColors.muted,
                        ),
                      ),
                    ),
                  ),
                Semantics(
                  key: Key('source-switch-${source.id}'),
                  toggled: source.enabled,
                  label: '${source.name}启用状态',
                  child: InkWell(
                    onTap: _pending.contains(source.id)
                        ? null
                        : () => _toggle(source, !source.enabled),
                    borderRadius: BorderRadius.circular(22),
                    child: SizedBox.square(
                      dimension: 44,
                      child: Center(
                        child: ExcludeSemantics(
                          child: IgnorePointer(
                            child: SwitchDot(
                              value: source.enabled,
                              semanticLabel: '',
                              onChanged: null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (expanded)
              Padding(
                padding: EdgeInsets.only(left: indent, top: 8, right: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      source.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        color: context.appTone(
                          const Color(0xFFA7B0BE),
                          AppPalette.dark.muted,
                        ),
                      ),
                    ),
                    if (source.groups.any(
                      (group) => !SourceHealthTag.isInvalid(group),
                    )) ...[
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          // Health verdicts live in the group field too, but they
                          // are reported by the status line above; showing them as
                          // neutral chips would read like user-chosen groups.
                          for (final group in source.groups)
                            if (!SourceHealthTag.isInvalid(group))
                              _GroupTag(label: group),
                        ],
                      ),
                    ],
                    if (source.comment.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      Text(
                        source.comment,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.6,
                          color: context.appTone(
                            const Color(0xFFA7B0BE),
                            AppPalette.dark.muted,
                          ),
                        ),
                      ),
                    ],
                    Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 2,
                      children: [
                        TextButton(
                          key: Key('source-edit-${source.id}'),
                          onPressed: () => _edit(source),
                          child: const Text('编辑'),
                        ),
                        TextButton(
                          onPressed: () => _health(source),
                          child: const Text('检查书源'),
                        ),
                        TextButton(
                          key: Key('source-debug-${source.id}'),
                          onPressed: () => _debug(source),
                          child: const Text('调试'),
                        ),
                        PopupMenuButton<String>(
                          key: Key('source-menu-${source.id}'),
                          tooltip: '${source.name}的更多操作',
                          icon: Icon(
                            DesignIcons.ellipsis,
                            size: 20,
                            color: context.appColors.muted,
                          ),
                          onSelected: (value) => _onMenu(source, value),
                          itemBuilder: (context) => [
                            const PopupMenuItem(
                              value: 'top',
                              child: Text('置顶'),
                            ),
                            const PopupMenuItem(
                              value: 'bottom',
                              child: Text('置底'),
                            ),
                            const PopupMenuItem(value: 'up', child: Text('上移')),
                            const PopupMenuItem(
                              value: 'down',
                              child: Text('下移'),
                            ),
                            if (source.hasExplore)
                              PopupMenuItem(
                                value: 'explore',
                                child: Text(
                                  source.enabledExplore ? '关闭发现' : '开启发现',
                                ),
                              ),
                            const PopupMenuItem(
                              value: 'view',
                              child: Text('查看规则'),
                            ),
                            const PopupMenuItem(
                              value: 'copy',
                              child: Text('复制 JSON'),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Builder(
                                builder: (context) => Text(
                                  '删除',
                                  style: TextStyle(
                                    color: context.appColors.danger,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 状态点沿用设计稿的三种语义色：正常 / 需注意 / 已停用。
  Color _statusDotColor(BookSource source) {
    if (source.invalidGroups.isNotEmpty) {
      return context.appTone(const Color(0xFFC7AA70), AppPalette.dark.warning);
    }
    if (!source.enabled) {
      return context.appTone(const Color(0xFFA6AFBD), AppPalette.dark.muted);
    }
    return context.appTone(const Color(0xFF74AA92), AppPalette.dark.positive);
  }

  // ---------------------------------------------------------- 校验与说明

  Future<void> _disableNonText() async {
    try {
      final count = await widget.controller.disableNonTextSources();
      if (!mounted) return;
      showMessage(context, count == 0 ? '没有需要停用的非文字书源。' : '已停用 $count 个非文字书源。');
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _disableInvalid() async {
    try {
      final count = await widget.controller.disableInvalidSources();
      if (!mounted) return;
      showMessage(context, count == 0 ? '没有需要停用的失效书源。' : '已停用 $count 个失效书源。');
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _validateAll() async {
    final ids = _checkTargets.map((source) => source.id).toList();
    if (ids.isEmpty) {
      showOperationError(context, '没有可校验的书源。');
      return;
    }
    try {
      final result = await widget.controller.runSourceHealthBatch(ids);
      if (!mounted) return;
      final state = result.cancelled ? '已停止校验' : '校验完成';
      final skipped = result.skipped == 0 ? '' : '，${result.skipped} 个跳过';
      final message =
          '$state，${result.passed} 个可用，${result.failed} 个需要处理$skipped。';
      if (result.failed == 0 || result.cancelled) {
        showMessage(context, message);
      } else {
        showOperationError(context, message);
      }
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  void _showHelp() => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('什么是书源？'),
      content: const Text(
        '书源是一份 JSON 声明：它告诉应用去哪个站点搜索，目录与正文怎么解析。'
        '导入后会加入搜索与换源；停用只是不再参与，删除也不会影响已经缓存的书。',
        style: TextStyle(fontSize: 13, height: 1.8),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('知道了'),
        ),
      ],
    ),
  );

  String _statusLine(BookSource source) {
    final buffer = StringBuffer(source.enabled ? '已启用' : '已停用');
    if (!source.readsText) buffer.write(' · ${source.typeLabel}');
    if (source.bookUrlPattern.isNotEmpty) buffer.write(' · 限定书籍链接');
    if (!source.enabled) {
      buffer.write(' · 不参与搜索与换源');
    } else if (!source.hasExplore) {
      buffer.write(' · 无发现规则');
    } else {
      buffer.write(source.enabledExplore ? ' · 参与发现' : ' · 不参与发现');
    }
    if (source.customOrder != 0) buffer.write(' · 手动排序');
    // respondTime is written by every health check, so it doubles as "how long
    // this source last took" — the same thing Legado shows and sorts by.
    if (source.respondTime > 0) {
      buffer.write(' · 响应 ${(source.respondTime / 1000).toStringAsFixed(1)} 秒');
    }
    final invalid = source.invalidGroups;
    if (invalid.isNotEmpty) buffer.write(' · ${invalid.join('、')}');
    return buffer.toString();
  }

  // --------------------------------------------------------------- 行为

  void _clearFilter() => setState(() {
    _search.clear();
    _group = null;
    _status = _SourceStatusFilter.all;
  });

  /// 分组筛选放在面板里，和 legado 的 `showGroupFilterSheet` 一致。
  ///
  /// 每组带上它包含的源数，用户才知道「点下去会剩几条」；计数与工具栏用的是
  /// 同一份 `widget.controller.sources`，不会和列表打架。
  Future<void> _openGroupFilter(List<String> groups) async {
    final sources = widget.controller.sources;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (context) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  '按分组筛选',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              Flexible(
                child: ListView(
                  key: const Key('source-group-list'),
                  shrinkWrap: true,
                  children: [
                    ListTile(
                      key: const Key('source-group-all'),
                      title: const Text('全部'),
                      trailing: Text(
                        '${sources.length}',
                        style: TextStyle(color: context.appColors.muted),
                      ),
                      selected: _group == null,
                      onTap: () => Navigator.pop(context, ''),
                    ),
                    for (final group in groups)
                      ListTile(
                        key: Key('source-group-$group'),
                        title: Text(group),
                        trailing: Text(
                          '${sources.where((source) => source.groups.contains(group)).length}',
                          style: TextStyle(color: context.appColors.muted),
                        ),
                        selected: _group == group,
                        onTap: () => Navigator.pop(context, group),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _group = picked.isEmpty ? null : picked);
  }

  Future<void> _toggle(BookSource source, bool enabled) async {
    setState(() => _pending.add(source.id));
    try {
      await widget.controller.setSourceEnabled(source, enabled);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _pending.remove(source.id));
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    final targets = [
      for (final source in widget.controller.sources)
        if (_selected.contains(source.id)) source,
    ];
    for (final source in targets) {
      try {
        await widget.controller.setSourceEnabled(source, enabled);
      } catch (error) {
        if (mounted) showOperationError(context, errorMessage(error));
        break;
      }
    }
    if (mounted) {
      showMessage(context, enabled ? '已启用选中的书源。' : '已停用选中的书源。');
    }
  }

  Future<void> _deleteSelected() async {
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    if (!await confirmRemoval(
      context,
      '移除选中的 ${ids.length} 个书源？',
      '已缓存的书籍仍可阅读，新的章节需要重新导入书源才能获取。',
    )) {
      return;
    }
    try {
      await widget.controller.deleteSources(ids);
      if (!mounted) return;
      setState(() {
        _selected.clear();
        _selecting = false;
      });
      showMessage(context, '已移除 ${ids.length} 个书源。');
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _openRss() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => RssFeedSheet(repository: widget.controller.repository),
  );

  Future<void> _export() async {
    final selected = _selected.isEmpty ? null : _selected;
    final String text;
    final int count;
    if (selected == null) {
      text = widget.controller.exportSourcesJson();
      count = widget.controller.sources.length;
    } else {
      final sources = [
        for (final source in widget.controller.sources)
          if (selected.contains(source.id)) source,
      ];
      text = const JsonEncoder.withIndent(
        '  ',
      ).convert([for (final source in sources) source.toJson()]);
      count = sources.length;
    }
    if (count == 0) {
      showOperationError(context, '没有可导出的书源。');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
      return;
    }
    if (mounted) {
      showMessage(context, '已复制 $count 个书源的 JSON，可粘贴到其他阅读客户端。');
    }
  }

  void _onMenu(BookSource source, String value) {
    switch (value) {
      case 'top':
        _moveToTop(source);
      case 'bottom':
        _moveToBottom(source);
      case 'up':
        _moveBy(source, -1);
      case 'down':
        _moveBy(source, 1);
      case 'explore':
        _toggleExplore(source);
      case 'view':
        _view(source);
      case 'copy':
        _copy(source);
      case 'delete':
        _delete(source);
    }
  }

  Future<void> _removeGroup() async {
    final name = await _askGroupName(
      title: '移出分组',
      action: '移出',
      fieldKey: 'source-batch-ungroup-field',
      saveKey: 'source-batch-ungroup-save',
    );
    if (!mounted || name == null) return;
    try {
      await widget.controller.removeSourceGroup(_selected, name);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<String?> _askGroupName({
    required String title,
    required String action,
    required String fieldKey,
    required String saveKey,
  }) async {
    final field = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: Key(fieldKey),
          controller: field,
          autofocus: true,
          decoration: const InputDecoration(hintText: '分组名称'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            key: Key(saveKey),
            onPressed: () => Navigator.pop(dialogContext, field.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
    if (name == null || name.isEmpty) return null;
    return name;
  }

  Future<void> _addGroup() async {
    final name = await _askGroupName(
      title: '加入分组',
      action: '加入',
      fieldKey: 'source-batch-group-field',
      saveKey: 'source-batch-group-save',
    );
    if (!mounted || name == null) return;
    try {
      await widget.controller.addSourceGroup(_selected, name);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _clearInvalid() async {
    try {
      final count = await widget.controller.clearInvalidSourceMarks(_selected);
      if (!mounted) return;
      showMessage(context, count == 0 ? '没有可清除的失效标记。' : '已清除 $count 个书源的失效标记。');
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _moveToTop(BookSource source) async {
    try {
      await widget.controller.moveSourceToTop(source.id);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _moveToBottom(BookSource source) async {
    try {
      await widget.controller.moveSourceToBottom(source.id);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _saveDragOrder(List<BookSource> rows, int from, int to) async {
    if (_reordering ||
        from == to ||
        from < 0 ||
        to < 0 ||
        from >= rows.length ||
        to >= rows.length) {
      return;
    }
    setState(() => _reordering = true);
    try {
      await widget.controller.moveSourceRelative(
        rows[from].id,
        rows[to].id,
        after: from < to,
      );
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _reordering = false);
    }
  }

  Future<void> _moveBy(BookSource source, int steps) async {
    try {
      if (widget.controller.sourceListSort != SourceListSort.manual) {
        await widget.controller.setSourceListSort(SourceListSort.manual);
      }
      await widget.controller.moveSource(source.id, steps: steps);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _toggleExplore(BookSource source) async {
    try {
      await widget.controller.setSourceEnabledExplore(
        source,
        !source.enabledExplore,
      );
      if (!mounted) return;
      showMessage(
        context,
        source.enabledExplore
            ? '“${source.name}”已关闭发现。'
            : '“${source.name}”已开启发现。',
      );
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _copy(BookSource source) async {
    final json = const JsonEncoder.withIndent('  ').convert(source.toJson());
    try {
      await Clipboard.setData(ClipboardData(text: json));
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
      return;
    }
    if (mounted) showMessage(context, '书源 JSON 已复制。');
  }

  Future<void> _delete(BookSource source) async {
    if (!await confirmRemoval(
      context,
      '移除“${source.name}”？',
      '已缓存的书籍仍可阅读，新的章节需要重新导入书源才能获取。',
    )) {
      return;
    }
    try {
      await widget.controller.deleteSources([source.id]);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _edit(BookSource source) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 680),
      builder: (_) =>
          SourceEditSheet(controller: widget.controller, source: source),
    );
    if (saved == true && mounted) showMessage(context, '书源已保存。');
  }

  void _import() => SourceImportSheet.show(context, widget.controller);

  void _debug(BookSource source) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) =>
        SourceDebugSheet(controller: widget.controller, source: source),
  );

  void _openSubscriptionDefinitions() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => SourceSubscriptionSheet(
      key: const Key('source-subscription-sheet'),
      controller: widget.controller,
    ),
  );

  void _healthManagement() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => SourceHealthManagementSheet(controller: widget.controller),
  );

  void _health(BookSource source) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) =>
        SourceHealthSheet(controller: widget.controller, source: source),
  );

  void _view(BookSource source) {
    final json = const JsonEncoder.withIndent('  ').convert(source.toJson());
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(source.name),
        content: SizedBox(
          width: 560,
          height: 400,
          child: SingleChildScrollView(
            child: SelectableText(
              json,
              style: const TextStyle(fontSize: 12, height: 1.6),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => _copy(source),
            child: const Text('复制 JSON'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

class _GroupTag extends StatelessWidget {
  const _GroupTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: context.appColors.softBlue,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 11, color: context.appColors.blue),
    ),
  );
}
