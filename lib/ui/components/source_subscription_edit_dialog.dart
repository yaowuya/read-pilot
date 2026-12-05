import 'package:flutter/material.dart';

import '../../data/app_repository.dart';
import '../../domain/source_subscription.dart';
import 'common.dart';

class SourceSubscriptionEditDialog extends StatefulWidget {
  const SourceSubscriptionEditDialog({
    super.key,
    required this.repository,
    required this.definition,
  });

  final AppRepository repository;
  final SourceSubscription? definition;

  @override
  State<SourceSubscriptionEditDialog> createState() =>
      _SourceSubscriptionEditDialogState();
}

class _SourceSubscriptionEditDialogState
    extends State<SourceSubscriptionEditDialog> {
  late final _name = TextEditingController(text: widget.definition?.name);
  late final _url = TextEditingController(text: widget.definition?.url);
  late int _type = widget.definition?.type ?? 0;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final id = widget.definition?.id;
      final repository = widget.repository;
      final saved = id == null
          ? await repository.addSourceSubscription(
              name: _name.text,
              url: _url.text,
              type: _type,
            )
          : await repository.editSourceSubscription(
              id,
              name: _name.text,
              url: _url.text,
              type: _type,
            );
      if (mounted) Navigator.pop(context, saved);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      showOperationError(context, errorMessage(error), title: '无法保存订阅定义');
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<List<SourceSubscription>>(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(widget.definition == null ? '新增订阅' : '编辑订阅'),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('source-subscription-edit-name'),
              controller: _name,
              enabled: !_saving,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: '名称（可选）'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('source-subscription-edit-url'),
              controller: _url,
              enabled: !_saving,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'HTTP(S) 地址'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              key: const Key('source-subscription-edit-type'),
              initialValue: _type,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '类型'),
              items: const [
                DropdownMenuItem(value: 0, child: Text('书源')),
                DropdownMenuItem(value: 1, child: Text('RSS 源')),
                DropdownMenuItem(value: 2, child: Text('替换规则')),
                DropdownMenuItem(value: 3, child: Text('自动识别')),
              ],
              onChanged: _saving
                  ? null
                  : (value) {
                      if (value != null) setState(() => _type = value);
                    },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('source-subscription-edit-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '正在保存…' : '保存'),
        ),
      ],
    ),
  );
}
