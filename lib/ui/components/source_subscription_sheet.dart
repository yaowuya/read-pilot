import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/source_subscription.dart';
import '../../services/source_subscription_importer.dart';
import '../../services/source_subscription_loader.dart';
import 'common.dart';
import 'global_text_rule_import_dialog.dart';
import 'rss_source_import_dialog.dart';
import 'source_import_sheet.dart';
import 'source_subscription_edit_dialog.dart';

class SourceSubscriptionSheet extends StatefulWidget {
  const SourceSubscriptionSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<SourceSubscriptionSheet> createState() =>
      _SourceSubscriptionSheetState();
}

class _SourceSubscriptionSheetState extends State<SourceSubscriptionSheet> {
  final _text = TextEditingController();
  final _search = TextEditingController();
  final _selectedIds = <int>{};
  late Future<List<SourceSubscription>> _saved = widget.controller.repository
      .sourceSubscriptions();
  List<SourceSubscription>? _preview;
  String? _fileName;
  bool _searching = false;
  bool _restoring = false;
  bool _managing = false;
  Completer<void>? _fetchAbort;

  bool get _busy => _restoring || _managing || _fetchAbort != null;

  @override
  void dispose() {
    _cancelFetch();
    _text.dispose();
    _search.dispose();
    super.dispose();
  }

  void _setSaved(List<SourceSubscription> saved) {
    _saved = Future.value(saved);
    _selectedIds.retainAll(saved.map((definition) => definition.id));
  }

  Future<void> _changeSaved(
    Future<List<SourceSubscription>?> Function() change,
  ) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _managing = true);
    try {
      final saved = await change();
      if (mounted && saved != null) setState(() => _setSaved(saved));
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _managing = false);
    }
  }

  Future<void> _editDefinition([SourceSubscription? definition]) =>
      _changeSaved(() {
        final repository = widget.controller.repository;
        return showDialog<List<SourceSubscription>>(
          context: context,
          barrierDismissible: false,
          builder: (_) => SourceSubscriptionEditDialog(
            repository: repository,
            definition: definition,
          ),
        );
      });

  Future<void> _deleteSelected(Set<int> visibleSelection) =>
      _changeSaved(() async {
        if (visibleSelection.isEmpty ||
            !await confirmRemoval(
              context,
              '删除订阅定义',
              '移除当前列表选中的 ${visibleSelection.length} 条订阅定义？',
            ) ||
            !mounted) {
          return null;
        }
        final saved = await widget.controller.repository
            .deleteSourceSubscriptions(visibleSelection);
        if (mounted) _selectedIds.clear();
        return saved;
      });

  void _toggleSearch() {
    if (_searching) {
      FocusScope.of(context).unfocus();
      _search.clear();
    }
    setState(() => _searching = !_searching);
  }

  void _previewText() {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    try {
      final definitions = SourceSubscriptionImporter.parse(_text.text);
      setState(() {
        _preview = definitions;
        _fileName = null;
      });
    } on FormatException catch (error) {
      showOperationError(context, error.message, title: '无法预览订阅定义');
    }
  }

  Future<void> _pickFile() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _restoring = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: false,
        withReadStream: true,
      );
      if (!mounted || result == null) return;
      final file = result.files.single;
      final definitions = await SourceSubscriptionImporter.readFile(
        file.readStream,
        declaredSize: file.size,
      );
      if (!mounted) return;
      setState(() {
        _preview = definitions;
        _fileName = file.name;
      });
    } catch (error) {
      if (mounted) {
        showOperationError(context, errorMessage(error), title: '无法预览订阅定义');
      }
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _import() async {
    final definitions = _preview;
    if (_busy || definitions == null || definitions.isEmpty) return;
    setState(() => _restoring = true);
    try {
      final saved = await widget.controller.repository
          .importSourceSubscriptions(definitions);
      if (!mounted) return;
      if (_fileName == null) _text.clear();
      setState(() {
        _setSaved(saved);
        _preview = null;
      });
    } catch (error) {
      if (mounted) {
        showOperationError(context, errorMessage(error), title: '导入订阅定义失败');
      }
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _fetch(SourceSubscription definition) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final route = ModalRoute.of(context);
    final controller = widget.controller;
    final abort = Completer<void>();
    setState(() => _fetchAbort = abort);
    final SourceSubscriptionPayload payload;
    try {
      payload = await SourceSubscriptionLoader(
        controller.sourceImportService,
      ).prepare(definition, abortTrigger: abort.future);
    } catch (error) {
      if (mounted && !abort.isCompleted && route?.isCurrent != false) {
        showOperationError(context, errorMessage(error), title: '无法获取订阅内容');
      }
      return;
    } finally {
      if (mounted) {
        setState(() => _fetchAbort = null);
      }
    }
    if (!mounted || abort.isCompleted || route?.isCurrent == false) return;

    switch (payload) {
      case BookSourceSubscriptionPayload(:final preview):
        await SourceImportSheet.show(
          context,
          controller,
          initialPreview: preview,
        );
      case RssSourceSubscriptionPayload(:final sources):
        final count = await showDialog<int>(
          context: context,
          barrierDismissible: false,
          builder: (_) =>
              RssSourceImportDialog(controller: controller, sources: sources),
        );
        if (mounted && count != null) {
          showMessage(context, '已导入 $count 个 RSS 书源。');
        }
      case TextRuleSubscriptionPayload(:final json):
        final count = await showDialog<int>(
          context: context,
          barrierDismissible: false,
          builder: (_) => GlobalTextRuleImportDialog(
            controller: controller,
            initialJson: json,
          ),
        );
        if (mounted && count != null) {
          showMessage(context, '已导入 $count 条替换规则。');
        }
    }
  }

  void _cancelFetch() {
    final abort = _fetchAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancelFetch();
      },
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .78,
          child: Column(
            children: [
              Expanded(
                child: preview == null
                    ? FutureBuilder<List<SourceSubscription>>(
                        future: _saved,
                        builder: _savedList,
                      )
                    : _list(preview, _previewHeader(context, preview.length)),
              ),
              if (_fetchAbort != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Column(
                    children: [
                      const LinearProgressIndicator(),
                      Row(
                        children: [
                          const Expanded(child: Text('正在获取订阅内容…')),
                          TextButton(
                            onPressed: _cancelFetch,
                            child: const Text('取消获取'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _savedList(
    BuildContext context,
    AsyncSnapshot<List<SourceSubscription>> snapshot,
  ) {
    final saved = snapshot.data ?? const [];
    final query = _search.text.trim().toLowerCase();
    final visible = query.isEmpty
        ? saved
        : [
            for (final definition in saved)
              if (definition.name.toLowerCase().contains(query) ||
                  definition.url.toLowerCase().contains(query))
                definition,
          ];
    // As in Legado, a search limits deletion to the selected rows it shows.
    final visibleSelection = {
      for (final definition in visible)
        if (_selectedIds.contains(definition.id)) definition.id,
    };
    return _list(
      visible,
      _inputHeader(context, snapshot, visible.length, visibleSelection),
      manageable: true,
    );
  }

  Widget _list(
    List<SourceSubscription> definitions,
    Widget header, {
    bool manageable = false,
  }) => ListView.builder(
    padding: EdgeInsets.fromLTRB(
      24,
      0,
      24,
      24 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    itemCount: definitions.length + 1,
    itemBuilder: (context, index) => index == 0
        ? header
        : _definition(context, definitions[index - 1], manageable: manageable),
  );

  Widget _inputHeader(
    BuildContext context,
    AsyncSnapshot<List<SourceSubscription>> snapshot,
    int visibleCount,
    Set<int> visibleSelection,
  ) {
    final theme = Theme.of(context);
    final count = snapshot.data?.length;
    final canManage = !_busy && count != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text('订阅定义', style: theme.textTheme.titleLarge)),
            IconButton(
              key: const Key('source-subscription-search-toggle'),
              tooltip: _searching ? '关闭搜索' : '搜索订阅',
              onPressed: canManage ? _toggleSearch : null,
              icon: Icon(_searching ? Icons.close : Icons.search),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            FilledButton.tonalIcon(
              key: const Key('source-subscription-add'),
              onPressed: canManage ? _editDefinition : null,
              icon: const Icon(Icons.add),
              label: const Text('新增订阅'),
            ),
            OutlinedButton(
              key: const Key('source-subscription-reset-order'),
              onPressed: canManage && count > 0
                  ? () => _changeSaved(
                      widget.controller.repository.resetSourceSubscriptionOrder,
                    )
                  : null,
              child: const Text('重置顺序'),
            ),
            if (visibleSelection.isNotEmpty)
              TextButton(
                key: const Key('source-subscription-delete'),
                onPressed: canManage
                    ? () => _deleteSelected(visibleSelection)
                    : null,
                child: Text('删除选中 (${visibleSelection.length})'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_searching)
          TextField(
            key: const Key('source-subscription-search'),
            controller: _search,
            enabled: !_busy,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '搜索名称或地址'),
          )
        else ...[
          const Text('保存定义后可手动获取内容。自动更新标记仅作记录。'),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            enabled: !_busy,
            minLines: 3,
            maxLines: 6,
            maxLength: SourceSubscriptionImporter.maxBytes,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '订阅定义 JSON',
              hintText: '粘贴 sourceSub.json 内容',
              counterText: '',
              helperText:
                  'UTF-8 JSON，最大 ${SourceSubscriptionImporter.maxBytesLabel}',
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton(
                onPressed: _busy ? null : _previewText,
                child: const Text('检查并预览'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _pickFile,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('选择 JSON 文件'),
              ),
            ],
          ),
        ],
        if (_restoring) const LinearProgressIndicator(),
        const SizedBox(height: 16),
        Text(
          count == null ? '本机订阅定义' : '本机订阅定义 · $count 条',
          style: theme.textTheme.titleMedium,
        ),
        if (snapshot.hasError)
          const Text('无法读取本机订阅定义。')
        else if (count == null)
          const Text('正在读取…')
        else if (count == 0)
          const Text('本机尚未保存订阅定义。')
        else if (visibleCount == 0)
          const Text('没有匹配的订阅定义。'),
      ],
    );
  }

  Widget _previewHeader(BuildContext context, int count) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('预览订阅定义 · $count 条', style: Theme.of(context).textTheme.titleLarge),
      if (_fileName case final name?) Text(name),
      if (count == 0)
        const Text('这份 JSON 没有订阅定义。')
      else
        const Text('相同 ID 的定义按此文件更新。'),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          TextButton(
            onPressed: _busy ? null : () => setState(() => _preview = null),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: _busy || count == 0 ? null : _import,
            child: Text(_busy ? '正在保存…' : '保存到本机'),
          ),
        ],
      ),
    ],
  );

  Widget _definition(
    BuildContext context,
    SourceSubscription definition, {
    required bool manageable,
  }) {
    const types = ['书源', 'RSS', '替换规则', '自动'];
    final textTheme = Theme.of(context).textTheme;
    final id = definition.id;
    final name = definition.name.isEmpty ? '未命名' : definition.name;
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: textTheme.titleSmall),
        Text(definition.url.isEmpty ? '地址为空' : definition.url),
        Text(
          '${types[definition.type]} · 自动更新标记 ${definition.autoUpdate ? '是' : '否'}',
          style: textTheme.bodySmall,
        ),
        Text(
          'ID $id · 排序 ${definition.customOrder} · 更新值 ${definition.update}',
          style: textTheme.bodySmall,
        ),
        if (manageable)
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy ? null : () => _fetch(definition),
                child: const Text('手动获取'),
              ),
              TextButton(
                key: ValueKey('source-subscription-edit-$id'),
                onPressed: _busy ? null : () => _editDefinition(definition),
                child: const Text('编辑'),
              ),
            ],
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 22),
        if (manageable)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                key: ValueKey('source-subscription-select-$id'),
                semanticLabel: '选择 $name',
                value: _selectedIds.contains(id),
                onChanged: _busy
                    ? null
                    : (checked) => setState(() {
                        if (checked == true) {
                          _selectedIds.add(id);
                        } else {
                          _selectedIds.remove(id);
                        }
                      }),
              ),
              Expanded(child: details),
            ],
          )
        else
          details,
      ],
    );
  }
}
