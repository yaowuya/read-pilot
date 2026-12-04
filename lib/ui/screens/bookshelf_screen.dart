import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mergeSort;
import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/batch_source_change.dart';
import '../../domain/book.dart';
import '../../domain/shelf_group.dart';
import '../components/batch_source_change_sheet.dart';
import '../components/common.dart';
import '../components/shelf_cover.dart';
import '../components/shelf_group_sheets.dart';
import '../design_icons.dart';
import '../theme.dart';

enum _ShelfStatus {
  all('全部状态'),
  reading('在读'),
  unread('未读'),
  finished('已读');

  const _ShelfStatus(this.label);
  final String label;
  bool matches(Book b) => switch (this) {
    _ShelfStatus.all => true,
    _ShelfStatus.reading => b.hasStarted && !b.finished,
    _ShelfStatus.unread => !b.hasStarted && !b.finished,
    _ShelfStatus.finished => b.finished,
  };
}

typedef _ShelfFolder = ({ShelfGroup group, List<Book> members});

int _recentFirst(DateTime? a, DateTime? b) {
  if (a == null) return b == null ? 0 : 1;
  return b == null ? -1 : b.compareTo(a);
}

/// 根书架按最近阅读混排单书和分组；进入分组或整理模式时只列书籍。
class BookshelfScreen extends StatefulWidget {
  const BookshelfScreen({
    super.key,
    required this.controller,
    required this.onOpen,
    required this.onDetails,
    required this.onImport,
    required this.onDiscover,
    required this.onSearch,
    this.onSources,
    this.onNestedChanged,
    this.active = true,
  });
  final AppController controller;
  final ValueChanged<Book> onOpen;
  final ValueChanged<Book> onDetails;
  final VoidCallback onImport, onDiscover, onSearch;
  final VoidCallback? onSources;
  final ValueChanged<bool>? onNestedChanged;
  final bool active;
  @override
  State<BookshelfScreen> createState() => _BookshelfScreenState();
}

class _BookshelfScreenState extends State<BookshelfScreen> {
  String? _groupId;
  _ShelfStatus _status = _ShelfStatus.all;
  bool _selecting = false;
  final _selected = <String>{};
  AppController get _app => widget.controller;
  ShelfGroup? get _group =>
      _app.shelfGroups.where((g) => g.id == _groupId).firstOrNull;
  bool get _nested => _group != null || _selecting;

  // The shell owns the tab bar; notify after layout, never from its rebuild.
  bool _lastNested = false;
  void _syncNavigation() {
    final nested = _nested;
    if (nested == _lastNested) return;
    _lastNested = nested;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _lastNested == nested) {
        widget.onNestedChanged?.call(nested);
      }
    });
  }

  void _openFolder(String? id, {bool resetFilter = false}) => setState(() {
    _groupId = id;
    _selecting = false;
    _selected.clear();
    if (resetFilter) _status = _ShelfStatus.all;
  });
  void _beginSelection([String? id]) {
    // A just-completed move can still have its toast above the batch buttons.
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    setState(() {
      _selecting = true;
      if (id != null) _selected.add(id);
    });
  }

  void _back() {
    if (_selecting) {
      setState(() {
        _selecting = false;
        _selected.clear();
      });
    } else {
      _openFolder(null);
    }
  }

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });
  Future<T?> _sheet<T>(Widget child) => showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 600),
    builder: (_) => child,
  );
  ListTile _action(
    Key key,
    IconData icon,
    String label,
    String result, {
    bool enabled = true,
  }) => ListTile(
    key: key,
    enabled: enabled,
    leading: Icon(icon),
    title: Text(label),
    onTap: enabled ? () => Navigator.pop(context, result) : null,
  );
  Widget _actions(List<Widget> actions) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, children: actions),
    ),
  );

  Future<void> _add() async {
    final choice = await _sheet<String>(
      _actions([
        _action(
          const Key('shelf-add-import'),
          DesignIcons.fileUp,
          '导入书籍',
          'import',
        ),
        _action(
          const Key('shelf-add-search'),
          DesignIcons.search,
          '搜索书籍',
          'search',
        ),
        _action(const Key('shelf-add-new'), DesignIcons.plus, '新建分组', 'new'),
        _action(
          const Key('shelf-add-groups'),
          DesignIcons.folderOpen,
          '管理分组',
          'manage',
        ),
      ]),
    );
    if (!mounted) return;
    switch (choice) {
      case 'import':
        widget.onImport();
      case 'search':
        widget.onSearch();
      case 'new':
        await _editGroup();
      case 'manage':
        await _sheet<void>(ShelfGroupManagerSheet(controller: _app));
    }
  }

  Future<void> _editGroup([ShelfGroup? group]) async {
    final name = await shelfGroupNameDialog(context, existing: group?.name);
    if (name == null || !mounted) return;
    try {
      if (group != null) {
        await _app.renameShelfGroup(group.id, name);
      } else {
        final created = await _app.createShelfGroup(name);
        if (mounted) _openFolder(created.id, resetFilter: true);
      }
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _groupMenu(ShelfGroup group) async {
    final groups = _app.shelfGroups;
    final index = groups.indexWhere((g) => g.id == group.id);
    final choice = await _sheet<String>(
      _actions([
        ListTile(
          title: Text(
            group.name,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          subtitle: Text('${group.bookIds.length} 本书'),
        ),
        _action(
          const Key('shelf-group-menu-add'),
          DesignIcons.plus,
          '添加书籍',
          'pick',
        ),
        _action(
          Key('shelf-group-rename-${group.id}'),
          DesignIcons.type,
          '重命名分组',
          'rename',
        ),
        Row(
          children: [
            Expanded(
              child: _action(
                const Key('shelf-group-up'),
                DesignIcons.arrowUp,
                '上移',
                'up',
                enabled: index > 0,
              ),
            ),
            Expanded(
              child: _action(
                const Key('shelf-group-down'),
                DesignIcons.arrowDown,
                '下移',
                'down',
                enabled: index < groups.length - 1,
              ),
            ),
          ],
        ),
        _action(
          Key('shelf-group-delete-${group.id}'),
          DesignIcons.folderOpen,
          '解散分组',
          'remove',
        ),
      ]),
    );
    if (!mounted) return;
    try {
      switch (choice) {
        case 'pick':
          await _pick(group);
        case 'rename':
          await _editGroup(group);
        case 'up' || 'down':
          await _app.shiftShelfGroup(group.id, choice == 'up' ? -1 : 1);
        case 'remove':
          if (!await confirmRemoval(
            context,
            '解散「${group.name}」？',
            '只删除分组，书籍、阅读进度与笔记仍保留。',
          )) {
            return;
          }
          await _app.deleteShelfGroup(group.id);
          if (mounted && _groupId == group.id) {
            _openFolder(null, resetFilter: true);
          }
      }
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _pick(ShelfGroup group) async {
    final ids = await _sheet<Set<String>>(
      ShelfBookPicker(controller: _app, group: group),
    );
    if (!mounted || ids == null || ids.isEmpty) return;
    await _commitMove(ids, group.id);
  }

  Future<void> _move(Set<String> ids, {bool rootSelected = false}) async {
    final choice = await _sheet<ShelfMoveTarget>(
      ShelfMoveSheet(
        controller: _app,
        bookIds: ids,
        rootSelected: rootSelected,
      ),
    );
    if (!mounted || choice == null) return;
    await _commitMove(ids, choice.groupId, newName: choice.newName);
  }

  Future<void> _commitMove(
    Set<String> ids,
    String? target, {
    String? newName,
  }) async {
    try {
      if (newName != null) {
        target = (await _app.createShelfGroup(newName, moveBooks: ids)).id;
      } else {
        await _app.moveShelfBooks(ids, target: target);
      }
      if (!mounted) return;
      _openFolder(target, resetFilter: true);
      showMessage(
        context,
        target == null
            ? '已将 ${ids.length} 本书移回书架'
            : '已将 ${ids.length} 本书移入「${_group!.name}」',
      );
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _changeSources(Set<String> ids) async {
    final result = await showModalBottomSheet<BatchSourceChangeResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => BatchSourceChangeSheet(controller: _app, bookIds: ids),
    );
    if (!mounted || result == null) return;
    showMessage(
      context,
      '已换 ${result.changed} 本，失败 ${result.failed} 本，跳过 ${result.skipped} 本',
    );
    if (_selecting && result.changed > 0) _back();
  }

  Future<void> _remove(Set<String> ids) async {
    if (!await confirmRemoval(
      context,
      '把 ${ids.length} 本书移出书架？',
      '将删除这些书的本地正文、阅读进度和笔记。原始文件不会被删除。',
    )) {
      return;
    }
    try {
      for (final id in ids) {
        await _app.removeBook(id);
      }
      if (mounted && _selecting) _back();
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  Future<void> _filter() async {
    final status = await _sheet<_ShelfStatus>(
      _actions([
        const ListTile(
          title: Text(
            '阅读状态',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
        ),
        for (final s in _ShelfStatus.values)
          ListTile(
            key: Key('shelf-status-${s.name}'),
            title: Text(s.label),
            trailing: s == _status
                ? Builder(
                    builder: (context) =>
                        Icon(DesignIcons.check, color: context.appColors.blue),
                  )
                : null,
            onTap: () => Navigator.pop(context, s),
          ),
      ]),
    );
    if (mounted && status != null) setState(() => _status = status);
  }

  List<Object> _rootItems(List<Book> books, List<Book> scoped) {
    final groups = _app.shelfGroups;
    if (groups.isEmpty) return scoped;
    final folders = [for (final g in groups) (group: g, members: <Book>[])];
    // 一本书可能属于多个历史分组。按书架阅读顺序一次分发，首位成员即该组最近阅读。
    final byBook = <String, List<_ShelfFolder>>{};
    for (final folder in folders) {
      for (final id in folder.group.bookIds) {
        (byBook[id] ??= []).add(folder);
      }
    }
    for (final book in books) {
      for (final folder in byBook[book.id] ?? const <_ShelfFolder>[]) {
        folder.members.add(book);
      }
    }
    final items = <Object>[
      for (final folder in folders)
        if (_status == _ShelfStatus.all || folder.members.any(_status.matches))
          folder,
      for (final book in scoped)
        if (!byBook.containsKey(book.id)) book,
    ];
    DateTime? latest(Object item) => item is Book
        ? item.lastOpenedAt
        : (item as _ShelfFolder).members.firstOrNull?.lastOpenedAt;
    // 同时阅读或都无记录时，保持原有的手动分组顺序，再沿用书架的单书顺序。
    mergeSort(items, compare: (a, b) => _recentFirst(latest(a), latest(b)));
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final group = _group;
    _syncNavigation();
    final books = [..._app.books];
    mergeSort(
      books,
      compare: (a, b) => _recentFirst(a.lastOpenedAt, b.lastOpenedAt),
    );
    final recent = books.where((b) => b.hasStarted && !b.finished).firstOrNull;
    final scoped = books
        .where((b) => group == null || group.containsBook(b.id))
        .where(_status.matches)
        .toList();
    final items = group != null || _selecting
        ? scoped
        : _rootItems(books, scoped);
    final emptyShelf = books.isEmpty && _app.shelfGroups.isEmpty;
    final emptyResults = items.isEmpty;
    return PopScope(
      canPop: !widget.active || !_nested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.active && _nested) _back();
      },
      child: LayoutBuilder(
        builder: (context, c) {
          final tight = c.maxWidth <= 370;
          final compact = c.maxWidth < 650;
          final pad = compact ? (tight ? 20.0 : 25.0) : AppSpacing.pageWide;
          final columns = c.maxWidth < 950 ? 3 : 4;
          final gap = compact ? (tight ? 18.0 : 22.0) : 28.0;
          final width = math.min(
            (c.maxWidth - 2 * pad - (columns - 1) * gap) / columns,
            compact ? 160.0 : 156.0,
          );
          final showAdd =
              !_selecting &&
              !emptyShelf &&
              !emptyResults &&
              (_status == _ShelfStatus.all || group != null);
          final itemCount = items.length + (showAdd ? 1 : 0);
          Widget tile(int index) {
            if (index == items.length) return _addTile(width, group);
            final item = items[index];
            if (item is _ShelfFolder) {
              return _folderTile(width, item.group, item.members);
            }
            return _bookTile(width, item as Book);
          }

          return Material(
            color: context.appColors.surface,
            child: Column(
              children: [
                if (_selecting || group != null) _nestedBar(group),
                Expanded(
                  child: CustomScrollView(
                    key: PageStorageKey(
                      'shelf-${group?.id ?? 'root'}-$_selecting',
                    ),
                    slivers: [
                      if (!_selecting && group == null)
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            pad,
                            // Keep the 48px Material hit areas in the draft's
                            // 44px action row by sharing 2px of each margin.
                            compact ? 15 : 26,
                            compact ? 19 : pad,
                            compact ? 1 : 3,
                          ),
                          sliver: SliverToBoxAdapter(child: _titleRow()),
                        ),
                      if (!emptyShelf)
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: pad),
                          sliver: SliverToBoxAdapter(
                            child: _selecting
                                ? _selectionLine(scoped, group)
                                : SizedBox(
                                    height: group == null ? 56 : 73,
                                    child: _filterLine(scoped.length),
                                  ),
                          ),
                        ),
                      if (group == null &&
                          !_selecting &&
                          _status == _ShelfStatus.all &&
                          recent != null)
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(pad, 0, pad, 23),
                          sliver: SliverToBoxAdapter(child: _continue(recent)),
                        ),
                      if (emptyShelf)
                        SliverToBoxAdapter(child: _emptyShelf())
                      else if (emptyResults)
                        SliverToBoxAdapter(child: _emptyResults(group))
                      else
                        SliverPadding(
                          padding: EdgeInsets.symmetric(horizontal: pad),
                          // Like CSS grid, each row follows its tallest card.
                          // A book menu or enlarged text only sizes its own row.
                          sliver: SliverList.separated(
                            itemCount: (itemCount / columns).ceil(),
                            separatorBuilder: (_, _) =>
                                SizedBox(height: tight ? 22 : 25),
                            itemBuilder: (context, row) => Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (int col = 0; col < columns; col++) ...[
                                  if (col != 0) SizedBox(width: gap),
                                  Expanded(
                                    child: row * columns + col < itemCount
                                        ? tile(row * columns + col)
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      if (!emptyShelf && !emptyResults && !_selecting)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(pad, 27, pad, 22),
                            child: Text(
                              group != null
                                  ? '${group.bookIds.length} 本书 · ${group.name}'
                                  : _app.shelfGroups.isEmpty
                                  ? '每一本书，都有自己的位置'
                                  : '长按书籍或分组，即可整理书架',
                              key: const Key('shelf-foot'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 10,
                                color: context.appTone(
                                  const Color(0xFFA5ACB7),
                                  context.appColors.muted,
                                ),
                                letterSpacing: .5,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_selecting) SafeArea(top: false, child: _batchBar()),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _titleRow() => Row(
    key: const Key('shelf-title-row'),
    children: [
      const Expanded(
        child: Text(
          '书架',
          key: Key('shelf-title'),
          style: TextStyle(
            fontSize: 28,
            height: 37 / 28,
            fontWeight: FontWeight.w600,
            letterSpacing: .5,
          ),
        ),
      ),
      IconButton(
        key: const Key('shelf-search-action'),
        tooltip: '搜索书籍',
        icon: const Icon(DesignIcons.search),
        onPressed: widget.onSearch,
      ),
      IconButton(
        key: const Key('shelf-add'),
        tooltip: '添加书籍或分组',
        icon: const Icon(DesignIcons.plus),
        onPressed: _add,
      ),
    ],
  );
  Widget _nestedBar(ShelfGroup? g) => SizedBox(
    height: 55,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 13),
      child: Row(
        key: Key(_selecting ? 'shelf-selection-title' : 'shelf-group-row'),
        children: [
          SizedBox(
            width: 48,
            child: IconButton(
              key: const Key('shelf-scope-back'),
              onPressed: _back,
              tooltip: _selecting ? '结束整理' : '返回书架',
              icon: const Icon(DesignIcons.chevronLeft),
            ),
          ),
          Expanded(
            child: Text(
              _selecting ? '整理书架' : g!.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          SizedBox(
            width: 48,
            child: _selecting
                ? TextButton(
                    key: const Key('shelf-select-done'),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: _back,
                    child: const Text('完成'),
                  )
                : IconButton(
                    key: const Key('shelf-group-manage'),
                    tooltip: '分组更多操作',
                    onPressed: () => _groupMenu(g!),
                    icon: const Icon(DesignIcons.ellipsis),
                  ),
          ),
        ],
      ),
    ),
  );
  Widget _selectionLine(List<Book> visible, ShelfGroup? g) {
    final all =
        visible.isNotEmpty && visible.every((b) => _selected.contains(b.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 57),
          child: Row(
            children: [
              Text.rich(
                TextSpan(
                  text: '已选 ',
                  children: [
                    TextSpan(
                      text: '${_selected.length}',
                      style: TextStyle(
                        fontSize: 15,
                        color: context.appTone(
                          const Color(0xFF4A78B8),
                          context.appColors.blue,
                        ),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const TextSpan(text: ' 本'),
                  ],
                ),
                style: TextStyle(
                  fontSize: 12,
                  color: context.appTone(
                    const Color(0xFF95A2B3),
                    context.appColors.muted,
                  ),
                ),
              ),
              const Spacer(),
              TextButton(
                key: const Key('shelf-select-all'),
                onPressed: () => setState(() {
                  _selected.clear();
                  if (!all) _selected.addAll(visible.map((b) => b.id));
                }),
                child: Text(all ? '取消全选' : '全选'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 23),
          child: Text(
            '${g?.name ?? '书架 · 包含分组内书籍'}${_status == _ShelfStatus.all ? '' : ' · ${_status.label}'}',
            style: TextStyle(fontSize: 11, color: context.appColors.muted),
          ),
        ),
      ],
    );
  }

  Widget _filterLine(int count) => Row(
    children: [
      TextButton(
        key: const Key('shelf-status-filter'),
        style: TextButton.styleFrom(
          foregroundColor: context.appColors.ink,
          padding: EdgeInsets.zero,
        ),
        onPressed: _filter,
        child: Row(
          children: [
            Text(_status.label, style: const TextStyle(fontSize: 13)),
            const Icon(DesignIcons.chevronDown, size: 16),
          ],
        ),
      ),
      const Spacer(),
      Text(
        '$count 本书',
        key: const Key('shelf-count'),
        style: TextStyle(fontSize: 11, color: context.appColors.muted),
      ),
      const SizedBox(width: 8),
      TextButton(
        key: const Key('shelf-select'),
        onPressed: count > 0 ? _beginSelection : null,
        child: const Text('选择'),
      ),
    ],
  );
  Widget _batchBar() {
    final tight = MediaQuery.sizeOf(context).width <= 370;
    return Container(
      key: const Key('shelf-batch-bar'),
      constraints: const BoxConstraints(minHeight: 76),
      decoration: BoxDecoration(
        color: context.appColors.surface,
        border: Border(
          top: BorderSide(
            color: context.appTone(
              const Color(0xFFEAF0F6),
              context.appColors.line,
            ),
          ),
        ),
      ),
      padding: EdgeInsets.symmetric(horizontal: tight ? 20 : 23, vertical: 12),
      child: Row(
        children: [
          TextButton.icon(
            key: const Key('shelf-batch-remove'),
            style: TextButton.styleFrom(
              minimumSize: const Size(85, 44),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              foregroundColor: context.appTone(
                const Color(0xFFA18F8B),
                context.appColors.danger,
              ),
              textStyle: const TextStyle(
                fontFamily: 'NotoSansSC',
                fontSize: 11,
              ),
            ),
            onPressed: _selected.isEmpty
                ? null
                : () => _remove(Set.of(_selected)),
            icon: const Icon(DesignIcons.trash, size: 16),
            label: const Text('移出书架'),
          ),
          TextButton(
            key: const Key('shelf-batch-change-source'),
            onPressed: _selected.isEmpty
                ? null
                : () => _changeSources(Set.of(_selected)),
            child: const Text('换源'),
          ),
          SizedBox(width: tight ? 11 : 16),
          Expanded(
            child: FilledButton.icon(
              key: const Key('shelf-batch-group'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                textStyle: const TextStyle(
                  fontFamily: 'NotoSansSC',
                  fontSize: 12,
                ),
              ),
              onPressed: _selected.isEmpty
                  ? null
                  : () => _move(Set.of(_selected)),
              icon: const Icon(DesignIcons.folderOpen, size: 17),
              label: Text(
                _selected.isEmpty ? '分组到' : '分组到 · ${_selected.length}',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyShelf() => Padding(
    padding: const EdgeInsets.fromLTRB(25, 80, 25, 35),
    child: Column(
      children: [
        Container(
          key: const Key('shelf-empty-symbol'),
          width: 92,
          height: 92,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: context.appTone(
              const Color(0xFFF5F8FC),
              context.appColors.panel,
            ),
          ),
          child: Icon(
            DesignIcons.bookOpen,
            size: 37,
            color: context.appTone(
              const Color(0xFFA0B5D0),
              context.appColors.blue,
            ),
          ),
        ),
        const SizedBox(height: 26),
        const Text(
          '你的故事，从这里开始',
          style: TextStyle(fontSize: 21, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 14),
        Text(
          '把想读的书放进来\n为自己留一点阅读的时间',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            height: 2,
            color: context.appColors.muted,
          ),
        ),
        const SizedBox(height: 28),
        SizedBox(
          width: 205,
          height: 48,
          child: FilledButton.icon(
            key: const Key('shelf-empty-import'),
            onPressed: widget.onImport,
            icon: const Icon(DesignIcons.plus, size: 18),
            label: const Text('导入一本书'),
          ),
        ),
        const SizedBox(height: 10),
        TextButton(
          key: const Key('shelf-empty-sources'),
          onPressed: widget.onSources ?? widget.onDiscover,
          child: const Text('添加书源'),
        ),
        TextButton(
          key: const Key('shelf-empty-new'),
          onPressed: _editGroup,
          child: const Text('新建分组'),
        ),
      ],
    ),
  );
  Widget _emptyResults(ShelfGroup? group) {
    final emptyGroup = group != null && group.bookIds.isEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(25, 72, 25, 24),
      child: Column(
        children: [
          Icon(
            emptyGroup ? DesignIcons.folderOpen : DesignIcons.bookOpen,
            size: 36,
            color: context.appColors.muted,
          ),
          const SizedBox(height: 16),
          Text(
            emptyGroup ? '这个分组还没有书' : '暂时没有${_status.label}的书',
            style: const TextStyle(fontSize: 18),
          ),
          const SizedBox(height: 8),
          Text(
            emptyGroup ? '把想一起阅读的书，放在这里。' : '试试其他阅读状态。',
            style: TextStyle(fontSize: 12, color: context.appColors.muted),
          ),
          const SizedBox(height: 20),
          OutlinedButton(
            key: emptyGroup ? const Key('shelf-group-add-books') : null,
            onPressed: emptyGroup
                ? () => _pick(group)
                : () => setState(() => _status = _ShelfStatus.all),
            child: Text(emptyGroup ? '添加书籍到分组' : '查看全部状态'),
          ),
        ],
      ),
    );
  }

  Widget _cover(Book b, double w, double h) => ShelfCover(b, _app, w, h);
  Widget _continue(Book b) {
    final chapter = b.chapters.isEmpty
        ? ''
        : b
              .chapters[b.position.chapterIndex.clamp(0, b.chapters.length - 1)]
              .title;
    return Container(
      key: const Key('shelf-continue-card'),
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 16),
      decoration: BoxDecoration(
        color: context.appColors.panel,
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          _cover(b, 47, 68),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '接着上次，继续读',
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.4,
                    color: context.appColors.muted,
                    letterSpacing: .5,
                  ),
                ),
                const SizedBox(height: 6),
                _label(b.title, 14, height: 19 / 14),
                const SizedBox(height: 8),
                _label(
                  [
                    if (chapter.isNotEmpty) chapter,
                    b.progressLabel,
                  ].join(' · '),
                  10,
                  color: context.appColors.muted,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            key: const Key('shelf-continue'),
            tooltip: '继续阅读${b.title}',
            onPressed: () => widget.onOpen(b),
            style: IconButton.styleFrom(
              backgroundColor: context.appColors.surface,
              fixedSize: const Size.square(35),
              minimumSize: const Size.square(35),
              padding: EdgeInsets.zero,
            ),
            icon: Icon(
              DesignIcons.play,
              size: 17,
              color: context.appColors.blue,
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(
    String text,
    double size, {
    Color? color,
    FontWeight weight = FontWeight.w500,
    double height = 1.4,
  }) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: size,
      height: height,
      color: color ?? context.appColors.ink,
      fontWeight: weight,
    ),
  );
  Widget _tileBody(
    Widget cover,
    String title,
    String note, {
    Widget? trailing,
    bool add = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      cover,
      const SizedBox(height: 11),
      _label(
        title,
        12,
        height: 16 / 12,
        color: add
            ? context.appTone(const Color(0xFF939CA8), context.appColors.muted)
            : context.appColors.ink,
      ),
      const SizedBox(height: 5),
      Row(
        children: [
          Expanded(
            child: _label(
              note,
              10,
              color: context.appColors.muted,
              weight: FontWeight.normal,
            ),
          ),
          ?trailing,
        ],
      ),
    ],
  );
  Widget _addTile(double width, ShelfGroup? group) => InkWell(
    key: Key(group == null ? 'shelf-add-card' : 'shelf-group-add-books'),
    onTap: group == null ? _add : () => _pick(group),
    child: _tileBody(
      Container(
        width: width,
        height: width * 1.45,
        decoration: BoxDecoration(
          color: context.appTone(
            const Color(0xFFFCFCFD),
            context.appColors.panel,
          ),
          border: Border.all(
            color: context.appTone(
              const Color(0xFFECEEF2),
              context.appColors.line,
            ),
          ),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Icon(
          DesignIcons.plus,
          size: 30,
          color: context.appTone(
            const Color(0xFFC6CDD5),
            context.appColors.muted,
          ),
        ),
      ),
      '添加书籍',
      group == null ? '导入 · 搜索' : '从书架选择',
      add: true,
    ),
  );
  Widget _folderTile(double width, ShelfGroup group, List<Book> members) {
    final count = _status == _ShelfStatus.all
        ? '${members.length} 本'
        : '${members.where(_status.matches).length} 本${_status.label}';
    final tight = MediaQuery.sizeOf(context).width <= 370;
    final gap = tight ? 6.0 : 7.0;
    Widget cell(int i) => Expanded(
      child: i >= members.length
          ? const SizedBox.shrink()
          : LayoutBuilder(
              builder: (_, c) => _cover(members[i], c.maxWidth, c.maxHeight),
            ),
    );
    final collage = Container(
      width: width,
      height: width * 1.45,
      padding: EdgeInsets.symmetric(
        horizontal: tight ? 6 : 7,
        vertical: tight ? 8 : 9,
      ),
      decoration: BoxDecoration(
        color: context.appTone(
          const Color(0xFFF7F8FA),
          context.appColors.panel,
        ),
        border: Border.all(
          color: context.appTone(
            const Color(0xFFE8EBEF),
            context.appColors.line,
          ),
        ),
        borderRadius: BorderRadius.circular(3),
      ),
      child: members.isEmpty
          ? Icon(
              DesignIcons.folderOpen,
              size: 29,
              color: context.appTone(
                const Color(0xFFC4CCD6),
                context.appColors.muted,
              ),
            )
          : Column(
              children: [
                for (int row = 0; row < 2; row++) ...[
                  if (row > 0) SizedBox(height: gap),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        cell(row * 2),
                        SizedBox(width: gap),
                        cell(row * 2 + 1),
                      ],
                    ),
                  ),
                ],
              ],
            ),
    );
    return InkWell(
      key: Key('shelf-group-${group.id}'),
      onTap: () => _openFolder(group.id),
      onLongPress: () => _groupMenu(group),
      child: _tileBody(collage, group.name, count),
    );
  }

  String _location(String id) {
    final labels = _app.shelfGroups
        .where((g) => g.containsBook(id))
        .map((g) => g.name);
    return labels.isEmpty ? '书架' : labels.join('、');
  }

  Widget _bookTile(double width, Book b) {
    final selected = _selected.contains(b.id);
    final cover = Stack(
      key: Key('book-${b.id}'),
      clipBehavior: Clip.none,
      children: [
        _cover(b, width, width * 1.45),
        if (_selecting) ...[
          if (selected)
            Positioned.fill(
              left: -5,
              right: -5,
              top: -5,
              bottom: -5,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: context.appTone(
                      const Color(0xFF87B0E5),
                      context.appColors.blue,
                    ),
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          Positioned(
            right: -7,
            top: -7,
            child: Container(
              key: Key('shelf-select-${b.id}'),
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected
                    ? context.appTone(
                        const Color(0xFF5B94DF),
                        context.appColors.blue,
                      )
                    : context.appColors.surface,
                border: Border.all(
                  color: selected
                      ? context.appColors.surface
                      : context.appTone(
                          const Color(0xFFD8E0EB),
                          context.appColors.line,
                        ),
                  width: selected ? 2 : 1,
                ),
              ),
              child: selected
                  ? Icon(
                      DesignIcons.check,
                      color: context.appColors.onPrimary,
                      size: 13,
                    )
                  : null,
            ),
          ),
        ],
      ],
    );
    return Semantics(
      button: true,
      selected: _selecting ? selected : null,
      child: InkWell(
        onTap: _selecting ? () => _toggle(b.id) : () => widget.onOpen(b),
        onLongPress: _selecting ? null : () => _beginSelection(b.id),
        child: _tileBody(
          cover,
          b.title,
          _selecting ? _location(b.id) : b.progressLabel,
          trailing: _selecting
              ? null
              : SizedBox(
                  width: 24,
                  height: 20,
                  child: PopupMenuButton<String>(
                    tooltip: '${b.title}的更多操作',
                    padding: EdgeInsets.zero,
                    icon: const Icon(DesignIcons.ellipsis, size: 15),
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'detail', child: Text('书籍信息')),
                      const PopupMenuItem(value: 'move', child: Text('分组到')),
                      if (_group != null)
                        const PopupMenuItem(value: 'root', child: Text('移出分组')),
                      const PopupMenuItem(value: 'delete', child: Text('移出书架')),
                    ],
                    onSelected: (choice) {
                      switch (choice) {
                        case 'detail':
                          widget.onDetails(b);
                        case 'move':
                          _move({b.id});
                        case 'root':
                          _move({b.id}, rootSelected: true);
                        case 'delete':
                          _remove({b.id});
                      }
                    },
                  ),
                ),
        ),
      ),
    );
  }
}
