import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/shelf_group.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'common.dart';
import 'shelf_cover.dart';

Future<String?> shelfGroupNameDialog(
  BuildContext context, {
  String? existing,
  bool moving = false,
}) {
  final form = GlobalKey<FormState>();
  var name = existing ?? '';
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      title: Text(existing == null ? '新建分组' : '重命名分组'),
      content: Form(
        key: form,
        child: TextFormField(
          key: const Key('shelf-group-name'),
          initialValue: name,
          autofocus: true,
          maxLength: 24,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: '分组名称',
            hintText: '例如：文学、想读、睡前阅读',
          ),
          validator: (value) => (value ?? '').trim().isEmpty ? '请输入分组名称' : null,
          onChanged: (value) => name = value,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('shelf-group-save'),
          onPressed: () {
            if (form.currentState!.validate()) {
              Navigator.pop(dialogContext, name.trim());
            }
          },
          child: Text(
            moving
                ? '创建并移入'
                : existing == null
                ? '创建分组'
                : '保存名称',
          ),
        ),
      ],
    ),
  );
}

/// The secondary, all-folders management entry from the root add sheet.
class ShelfGroupManagerSheet extends StatelessWidget {
  const ShelfGroupManagerSheet({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      Future<void> edit([ShelfGroup? group]) async {
        final name = await shelfGroupNameDialog(context, existing: group?.name);
        if (name == null) return;
        try {
          if (group == null) {
            await controller.createShelfGroup(name);
          } else {
            await controller.renameShelfGroup(group.id, name);
          }
        } catch (error) {
          if (context.mounted) showOperationError(context, errorMessage(error));
        }
      }

      Future<void> dissolve(ShelfGroup group) async {
        if (!await confirmRemoval(
          context,
          '解散「${group.name}」？',
          '只删除分组，书籍、阅读进度与笔记仍保留。',
        )) {
          return;
        }
        try {
          await controller.deleteShelfGroup(group.id);
        } catch (error) {
          if (context.mounted) showOperationError(context, errorMessage(error));
        }
      }

      return _SheetBody(
        children: [
          _Heading('管理分组', closeKey: const Key('shelf-group-close')),
          Text(
            '按自己的方式整理书籍。删除分组不会删除书或阅读记录。',
            style: TextStyle(color: context.appColors.muted),
          ),
          for (final group in controller.shelfGroups)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                group.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text('${group.bookIds.length} 本书'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: Key('shelf-group-rename-${group.id}'),
                    tooltip: '重命名${group.name}',
                    onPressed: () => edit(group),
                    icon: const Icon(DesignIcons.type),
                  ),
                  IconButton(
                    key: Key('shelf-group-delete-${group.id}'),
                    tooltip: '解散${group.name}',
                    onPressed: () => dissolve(group),
                    icon: const Icon(DesignIcons.folderOpen),
                  ),
                ],
              ),
            ),
          TextButton.icon(
            key: const Key('shelf-group-add'),
            onPressed: edit,
            icon: const Icon(DesignIcons.plus),
            label: const Text('新建分组'),
          ),
        ],
      );
    },
  );
}

/// A null result is cancellation; a confirmed null groupId means root.
typedef ShelfMoveTarget = ({String? groupId, String? newName});

class ShelfMoveSheet extends StatefulWidget {
  const ShelfMoveSheet({
    super.key,
    required this.controller,
    required this.bookIds,
    this.rootSelected = false,
  });
  final AppController controller;
  final Set<String> bookIds;
  final bool rootSelected;
  @override
  State<ShelfMoveSheet> createState() => _ShelfMoveSheetState();
}

class _ShelfMoveSheetState extends State<ShelfMoveSheet> {
  // Empty selects root; null means the reader hasn't picked a destination.
  late String? _choice = widget.rootSelected ? '' : null;
  @override
  Widget build(BuildContext context) {
    final groups = widget.controller.shelfGroups;
    final selectedName = groups.where((g) => g.id == _choice).firstOrNull?.name;
    final books = widget.controller.books
        .where((b) => widget.bookIds.contains(b.id))
        .take(4)
        .toList();
    final header = <Widget>[
      const _Heading('分组到', closeKey: Key('shelf-move-cancel')),
      Padding(
        padding: const EdgeInsets.only(top: 1, bottom: 20),
        child: Row(
          children: [
            if (books.isNotEmpty)
              SizedBox(
                width: 27 + 24.0 * (books.length - 1),
                height: 38,
                child: Stack(
                  children: [
                    for (var i = 0; i < books.length; i++)
                      Positioned(
                        left: i * 24,
                        child: ShelfCover(books[i], widget.controller, 27, 38),
                      ),
                  ],
                ),
              ),
            const SizedBox(width: 17),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '已选择 ${widget.bookIds.length} 本书',
                    style: TextStyle(
                      fontSize: 11,
                      color: context.appTone(
                        const Color(0xFF8494A9),
                        context.appColors.muted,
                      ),
                    ),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    '选择一个分组，完成后移动',
                    style: TextStyle(
                      fontSize: 9,
                      color: context.appColors.muted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ];
    final options = Column(
      children: [
        for (final group in groups)
          _option(group.id, group.name, '${group.bookIds.length} 本书'),
        _option('', '书架', '移出分组，直接放在书架'),
      ],
    );
    final footer = <Widget>[
      const SizedBox(height: 14),
      OutlinedButton.icon(
        key: const Key('shelf-move-new'),
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
        icon: const Icon(DesignIcons.plus, size: 16),
        label: const Text('新建分组'),
        onPressed: () async {
          final name = await shelfGroupNameDialog(context, moving: true);
          if (name != null && context.mounted) {
            Navigator.pop(context, (groupId: null, newName: name));
          }
        },
      ),
      const SizedBox(height: 18),
      FilledButton(
        key: const Key('shelf-move-confirm'),
        onPressed: _choice == null
            ? null
            : () => Navigator.pop(context, (
                groupId: _choice == '' ? null : _choice,
                newName: null,
              )),
        child: Text(
          _choice == null
              ? '请选择分组'
              : _choice == ''
              ? '移回书架'
              : '移入「$selectedName」',
        ),
      ),
    ];
    return LayoutBuilder(
      builder: (_, c) {
        // Keep controls reachable even in landscape or when accessibility text
        // leaves too little room for a separately scrolling target list.
        if (c.maxHeight < 420 ||
            MediaQuery.textScalerOf(context).scale(12) > 24) {
          return _SheetBody(children: [...header, options, ...footer]);
        }
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: c.maxHeight * .86),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...header,
                  Flexible(child: SingleChildScrollView(child: options)),
                  ...footer,
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _option(String id, String name, String note) => Semantics(
    inMutuallyExclusiveGroup: true,
    checked: _choice == id,
    child: ListTile(
      key: Key('shelf-group-target-${id.isEmpty ? 'root' : id}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(id.isEmpty ? DesignIcons.layers : DesignIcons.folderOpen),
      title: Text(name),
      subtitle: Text(note),
      trailing: Icon(
        _choice == id ? DesignIcons.circleCheck : DesignIcons.circle,
        size: 20,
        color: _choice == id ? context.appColors.blue : context.appColors.muted,
      ),
      onTap: () => setState(() => _choice = id),
    ),
  );
}

class ShelfBookPicker extends StatefulWidget {
  const ShelfBookPicker({
    super.key,
    required this.controller,
    required this.group,
  });
  final AppController controller;
  final ShelfGroup group;
  @override
  State<ShelfBookPicker> createState() => _ShelfBookPickerState();
}

class _ShelfBookPickerState extends State<ShelfBookPicker> {
  String _query = '';
  final _selected = <String>{};
  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final books = widget.controller.books.where(
      (b) =>
          !widget.group.containsBook(b.id) &&
          '${b.title} ${b.author}'.toLowerCase().contains(q),
    );
    return _SheetBody(
      children: [
        const _Heading('添加书籍'),
        Text(
          '选中的书会移入「${widget.group.name}」。',
          style: TextStyle(color: context.appColors.muted),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('shelf-picker-search'),
          decoration: const InputDecoration(
            hintText: '搜索书架中的书',
            prefixIcon: Icon(DesignIcons.search),
          ),
          onChanged: (v) => setState(() => _query = v),
        ),
        if (books.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(q.isEmpty ? '其他书籍都已在这个分组中' : '没有匹配的书籍'),
          ),
        for (final b in books) _row(b),
        FilledButton(
          key: const Key('shelf-picker-confirm'),
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, Set<String>.of(_selected)),
          child: Text(
            _selected.isEmpty ? '请选择书籍' : '移入 ${_selected.length} 本书',
          ),
        ),
      ],
    );
  }

  Widget _row(Book b) {
    final names = widget.controller.shelfGroups
        .where((g) => g.containsBook(b.id))
        .map((g) => g.name)
        .join('、');
    return CheckboxListTile(
      key: Key('shelf-group-pick-${b.id}'),
      contentPadding: EdgeInsets.zero,
      secondary: ShelfCover(b, widget.controller, 32, 46),
      title: Text(b.title),
      subtitle: Text('${b.author} · 来自：${names.isEmpty ? '书架' : names}'),
      value: _selected.contains(b.id),
      onChanged: (v) => setState(() {
        if (v == true) {
          _selected.add(b.id);
        } else {
          _selected.remove(b.id);
        }
      }),
    );
  }
}

class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: inset),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(
              0,
              MediaQuery.sizeOf(context).height * .78 - inset,
            ),
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
            children: children,
          ),
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, {this.closeKey});
  final String title;
  final Key? closeKey;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      IconButton(
        key: closeKey,
        tooltip: '取消',
        onPressed: () => Navigator.pop(context),
        icon: const Icon(DesignIcons.close),
      ),
    ],
  );
}
