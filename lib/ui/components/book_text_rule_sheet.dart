import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../services/book_text_rules.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'common.dart';
import 'global_text_rule_import_dialog.dart';

typedef _RuleInput = ({
  String needle,
  String replacement,
  String name,
  String scope,
  String scopeExclude,
  String group,
  bool scopeTitle,
  bool scopeContent,
  GlobalTextScopeMatch scopeMatch,
});

Future<_RuleInput?> _ruleDialog(
  BuildContext context, {
  BookTextRule? rule,
  required bool global,
}) {
  final form = GlobalKey<FormState>();
  var needle = rule?.needle ?? '';
  var replacement = rule?.replacement ?? '';
  final scoped = rule is GlobalTextRule ? rule : null;
  final isRegex = scoped?.isRegex ?? false;
  var name = scoped?.name ?? '';
  var scope = scoped?.scope ?? '';
  var scopeExclude = scoped?.scopeExclude ?? '';
  var group = scoped?.group ?? '';
  var scopeTitle = scoped?.scopeTitle ?? false;
  var scopeContent = scoped?.scopeContent ?? true;
  var scopeMatch = scoped?.scopeMatch ?? GlobalTextScopeMatch.exact;
  String? validateScope(String? value) {
    try {
      GlobalTextRule.validateScope(value ?? '', scopeMatch: scopeMatch);
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  return showDialog<_RuleInput>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        title: Text(rule == null ? '新增替换规则' : '编辑替换规则'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const Key('text-rule-needle'),
                initialValue: needle,
                autofocus: true,
                maxLength: BookTextRules.maxNeedleCharacters,
                decoration: InputDecoration(
                  labelText: isRegex ? '查找模式（正则表达式）' : '查找原文（字面文本）',
                ),
                onChanged: (value) => needle = value,
                validator: (value) {
                  try {
                    BookTextRules.validate(
                      value ?? '',
                      replacement,
                      isRegex: isRegex,
                    );
                    return null;
                  } on FormatException catch (error) {
                    return error.message;
                  }
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('text-rule-replacement'),
                initialValue: replacement,
                maxLength: BookTextRules.maxReplacementCharacters,
                decoration: const InputDecoration(labelText: '替换为（可留空）'),
                onChanged: (value) => replacement = value,
                validator: (value) {
                  try {
                    BookTextRules.validate(
                      needle,
                      value ?? '',
                      isRegex: isRegex,
                    );
                    return null;
                  } on FormatException catch (error) {
                    return error.message;
                  }
                },
              ),
              if (global) ...[
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('global-text-rule-name'),
                  initialValue: name,
                  maxLength: GlobalTextRule.maxNameCharacters,
                  decoration: const InputDecoration(labelText: '规则名称（可留空）'),
                  onChanged: (value) => name = value,
                ),
                SwitchListTile(
                  key: const Key('global-text-rule-title'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('替换章名'),
                  value: scopeTitle,
                  onChanged: (value) =>
                      setDialogState(() => scopeTitle = value),
                ),
                SwitchListTile(
                  key: const Key('global-text-rule-content'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('替换正文'),
                  value: scopeContent,
                  onChanged: (value) =>
                      setDialogState(() => scopeContent = value),
                ),
                if (!scopeTitle && !scopeContent) const Text('至少选择章名或正文之一。'),
                const SizedBox(height: 12),
                DropdownButtonFormField<GlobalTextScopeMatch>(
                  key: const Key('global-text-rule-match'),
                  initialValue: scopeMatch,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '范围匹配'),
                  items: const [
                    DropdownMenuItem(
                      value: GlobalTextScopeMatch.exact,
                      child: Text('完整匹配'),
                    ),
                    DropdownMenuItem(
                      value: GlobalTextScopeMatch.legado,
                      child: Text(
                        'Legado 兼容（LIKE）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => scopeMatch = value);
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('global-text-rule-scope'),
                  initialValue: scope,
                  maxLength: GlobalTextRule.maxScopeCharacters,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: '适用书名或书源地址',
                    hintText: scopeMatch == GlobalTextScopeMatch.exact
                        ? '逗号分隔；留空适用所有书籍'
                        : '可填 Legado 原始范围；留空适用所有书籍',
                    counterText: '',
                  ),
                  onChanged: (value) => scope = value,
                  validator: validateScope,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('global-text-rule-scope-exclude'),
                  initialValue: scopeExclude,
                  maxLength: GlobalTextRule.maxScopeCharacters,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: '排除书名或书源地址',
                    hintText: scopeMatch == GlobalTextScopeMatch.exact
                        ? '排除优先，逗号分隔'
                        : '排除优先，可填 Legado 原始范围',
                    counterText: '',
                  ),
                  onChanged: (value) => scopeExclude = value,
                  validator: validateScope,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('global-text-rule-group'),
                  initialValue: group,
                  maxLength: GlobalTextRule.maxGroupCharacters,
                  decoration: const InputDecoration(labelText: '规则分组（可留空）'),
                  onChanged: (value) => group = value,
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('text-rule-save'),
            onPressed: (!scopeTitle && !scopeContent)
                ? null
                : () {
                    if (form.currentState!.validate()) {
                      Navigator.pop(dialogContext, (
                        needle: needle,
                        replacement: replacement,
                        name: name,
                        scope: scope,
                        scopeExclude: scopeExclude,
                        group: group,
                        scopeTitle: scopeTitle,
                        scopeContent: scopeContent,
                        scopeMatch: scopeMatch,
                      ));
                    }
                  },
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
}

class BookTextRuleSheet extends StatefulWidget {
  const BookTextRuleSheet({
    super.key,
    required this.controller,
    required Book this.book,
  });

  const BookTextRuleSheet.global({super.key, required this.controller})
    : book = null;

  final AppController controller;
  final Book? book;

  @override
  State<BookTextRuleSheet> createState() => _BookTextRuleSheetState();
}

class _BookTextRuleSheetState extends State<BookTextRuleSheet> {
  bool _busy = false;
  String _previewText = '';
  String? _group;

  AppController get _controller => widget.controller;
  bool get _global => widget.book == null;

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([BookTextRule? rule]) async {
    if (_busy) return;
    final input = await _ruleDialog(context, rule: rule, global: _global);
    if (!mounted || input == null) return;
    await _perform(() async {
      final book = widget.book;
      if (book == null) {
        await _controller.saveGlobalTextRule(
          id: rule?.id,
          needle: input.needle,
          replacement: input.replacement,
          name: input.name,
          scope: input.scope,
          scopeExclude: input.scopeExclude,
          group: input.group,
          scopeTitle: input.scopeTitle,
          scopeContent: input.scopeContent,
          scopeMatch: input.scopeMatch,
        );
      } else if (rule == null) {
        await _controller.addTextRule(book.id, input.needle, input.replacement);
      } else {
        await _controller.updateTextRule(
          book.id,
          rule.id,
          input.needle,
          input.replacement,
        );
      }
    });
  }

  Future<void> _importRules() async {
    if (_busy) return;
    final count = await showDialog<int>(
      context: context,
      barrierDismissible: false,
      builder: (_) => GlobalTextRuleImportDialog(controller: _controller),
    );
    if (mounted && count != null) {
      showMessage(context, '已导入 $count 条替换规则。');
    }
  }

  Future<void> _toggle(BookTextRule rule, bool enabled) => _perform(
    () => _global
        ? _controller.setGlobalTextRuleEnabled(rule.id, enabled)
        : _controller.setTextRuleEnabled(widget.book!.id, rule.id, enabled),
  );

  Future<void> _move(BookTextRule rule, int delta) => _perform(
    () => _global
        ? _controller.moveGlobalTextRule(rule.id, delta)
        : _controller.moveTextRule(widget.book!.id, rule.id, delta),
  );

  Future<void> _delete(BookTextRule rule) async {
    if (_busy ||
        !await confirmRemoval(context, '删除这条正文替换规则？', '仅移除自定义显示规则，原始正文不会改变。')) {
      return;
    }
    if (!mounted) return;
    await _perform(
      () => _global
          ? _controller.deleteGlobalTextRule(rule.id)
          : _controller.deleteTextRule(widget.book!.id, rule.id),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) {
      final book = widget.book;
      final all = book == null
          ? _controller.globalTextRules
          : _controller.textRules(book.id);
      final groups = {
        for (final rule in all.whereType<GlobalTextRule>())
          if (rule.group.isNotEmpty) rule.group,
      };
      final selectedGroup = groups.contains(_group) ? _group : null;
      final rules = selectedGroup == null
          ? all
          : all
                .whereType<GlobalTextRule>()
                .where((rule) => rule.group == selectedGroup)
                .toList();
      final available = book == null || _controller.book(book.id) != null;
      return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            0,
            24,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.max(
                0.0,
                MediaQuery.sizeOf(context).height * .8 -
                    MediaQuery.viewInsetsOf(context).bottom,
              ),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _global ? '全局替换规则' : '正文替换 · 仅显示',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        key: const Key('text-rule-close'),
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(DesignIcons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _global
                        ? '替换仅用于显示章名和正文。手动新增规则使用字面文本。'
                        : '只影响显示，不修改原始正文、进度和书签。查找按字面文本处理，不执行正则或脚本。',
                    style: TextStyle(color: context.appColors.muted),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _global
                        ? '全局规则先于本书规则，排除范围优先。可选完整匹配或 Legado 兼容匹配；书内查找仍检索原文。'
                        : '按顺序执行；过长段落或超出预算的规则会跳过。书内查找仍检索原文。',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appColors.muted,
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (groups.isNotEmpty)
                    DropdownButton<String>(
                      key: const Key('global-text-rule-filter'),
                      isExpanded: true,
                      value: selectedGroup ?? '',
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _group = value),
                      items: [
                        const DropdownMenuItem(value: '', child: Text('全部分组')),
                        for (final group in groups)
                          DropdownMenuItem(
                            value: group,
                            child: Text(
                              group,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
                  if (rules.isEmpty) ...[
                    Text(
                      _global ? '尚未添加全局替换规则。' : '尚未添加正文替换。',
                      style: TextStyle(color: context.appColors.muted),
                    ),
                    const SizedBox(height: 14),
                  ],
                  for (var index = 0; index < rules.length; index++) ...[
                    QuietPanel(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${rules[index].needle} → ${rules[index].replacement.isEmpty ? '（删除）' : rules[index].replacement}',
                            key: Key('text-rule-${rules[index].id}'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (rules[index] case final GlobalTextRule scoped)
                            Text(
                              [
                                if (scoped.isRegex) '正则表达式',
                                if (scoped.name.isNotEmpty) scoped.name,
                                if (scoped.scopeTitle) '章名',
                                if (scoped.scopeContent) '正文',
                                if (scoped.scopeMatch ==
                                    GlobalTextScopeMatch.legado)
                                  'Legado 范围',
                                if (scoped.group.isNotEmpty)
                                  '分组：${scoped.group}',
                                scoped.scope.isEmpty
                                    ? '适用：全部书籍'
                                    : '适用：${scoped.scope}',
                                if (scoped.scopeExclude.isNotEmpty)
                                  '排除：${scoped.scopeExclude}',
                              ].join(' · '),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: context.appColors.muted,
                              ),
                            ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Semantics(
                                label: '启用替换：${rules[index].needle}',
                                child: Switch(
                                  key: Key(
                                    'text-rule-enabled-${rules[index].id}',
                                  ),
                                  value: rules[index].enabled,
                                  onChanged: _busy || !available
                                      ? null
                                      : (value) => _toggle(rules[index], value),
                                ),
                              ),
                              Text(rules[index].enabled ? '已启用' : '已停用'),
                            ],
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Wrap(
                              children: [
                                IconButton(
                                  key: Key('text-rule-up-${rules[index].id}'),
                                  tooltip: '上移规则',
                                  onPressed:
                                      _busy ||
                                          !available ||
                                          selectedGroup != null ||
                                          index == 0
                                      ? null
                                      : () => _move(rules[index], -1),
                                  icon: const Icon(
                                    DesignIcons.arrowUp,
                                    size: 18,
                                  ),
                                ),
                                IconButton(
                                  key: Key('text-rule-down-${rules[index].id}'),
                                  tooltip: '下移规则',
                                  onPressed:
                                      _busy ||
                                          !available ||
                                          selectedGroup != null ||
                                          index == rules.length - 1
                                      ? null
                                      : () => _move(rules[index], 1),
                                  icon: const Icon(
                                    DesignIcons.arrowDown,
                                    size: 18,
                                  ),
                                ),
                                IconButton(
                                  key: Key('text-rule-edit-${rules[index].id}'),
                                  tooltip: '编辑规则',
                                  onPressed: _busy || !available
                                      ? null
                                      : () => _edit(rules[index]),
                                  icon: const Icon(DesignIcons.type, size: 18),
                                ),
                                IconButton(
                                  key: Key(
                                    'text-rule-delete-${rules[index].id}',
                                  ),
                                  tooltip: '删除规则',
                                  onPressed: _busy || !available
                                      ? null
                                      : () => _delete(rules[index]),
                                  icon: const Icon(DesignIcons.trash, size: 18),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const Key('text-rule-add'),
                        onPressed:
                            _busy ||
                                !available ||
                                all.length >=
                                    (_global
                                        ? BookTextRules.maxGlobalRules
                                        : BookTextRules.maxRulesPerBook)
                            ? null
                            : () => _edit(),
                        icon: const Icon(DesignIcons.plus, size: 18),
                        label: const Text('新增规则'),
                      ),
                      if (_global)
                        OutlinedButton.icon(
                          key: const Key('global-text-rule-import'),
                          onPressed: _busy ? null : _importRules,
                          icon: const Icon(DesignIcons.fileUp, size: 18),
                          label: const Text('导入规则'),
                        ),
                    ],
                  ),
                  if (book != null) ...[
                    const SizedBox(height: 20),
                    TextField(
                      key: const Key('text-rule-preview-input'),
                      maxLength: 256,
                      maxLines: 2,
                      onChanged: (value) =>
                          setState(() => _previewText = value),
                      decoration: const InputDecoration(hintText: '输入一小段原文试试看'),
                    ),
                    if (_previewText.isNotEmpty)
                      Text(
                        '预览：${_controller.displayParagraph(book.id, _previewText)}',
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
