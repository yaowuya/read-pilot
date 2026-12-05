import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../services/book_text_rules.dart';
import '../../services/global_text_rule_import.dart';
import 'common.dart';

/// Reviews replacement rule JSON before adding any rules.
class GlobalTextRuleImportDialog extends StatefulWidget {
  const GlobalTextRuleImportDialog({
    super.key,
    required this.controller,
    this.initialJson,
  });

  final AppController controller;
  final String? initialJson;

  @override
  State<GlobalTextRuleImportDialog> createState() =>
      _GlobalTextRuleImportDialogState();
}

class _GlobalTextRuleImportDialogState
    extends State<GlobalTextRuleImportDialog> {
  final _input = TextEditingController();
  GlobalTextRuleImportPreview? _preview;
  Set<String> _selected = {};
  String? _error;
  bool _busy = false;
  bool _includeRegex = false;

  int get _remaining =>
      BookTextRules.maxGlobalRules - widget.controller.globalTextRules.length;

  @override
  void initState() {
    super.initState();
    if (widget.initialJson case final json?) _prepare(json);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _toggleRegex(bool includeRegex) {
    if (widget.initialJson case final json?) {
      _prepare(json, includeRegex: includeRegex);
    } else {
      setState(() => _includeRegex = includeRegex);
    }
  }

  void _prepare(String raw, {bool? includeRegex}) {
    final regex = includeRegex ?? _includeRegex;
    try {
      final preview = const GlobalTextRuleImporter().parse(
        raw,
        includeRegex: regex,
      );
      final selected = {
        for (final rule in preview.rules)
          if (_preview == null ? !rule.isRegex : _selected.contains(rule.id))
            rule.id,
      };
      setState(() {
        _includeRegex = regex;
        _preview = preview;
        _selected = selected.length <= _remaining ? selected : {};
        _error = null;
      });
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: false,
        withReadStream: true,
      );
      if (!mounted || selection == null) return;
      final file = selection.files.single;
      final stream = file.readStream;
      if (file.size > GlobalTextRuleImporter.maxBytes) {
        throw const FormatException('替换规则 JSON 不能超过 128 KiB。');
      }
      if (stream == null) {
        throw const FormatException('无法读取所选文件，可以改为粘贴 JSON。');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        if (!mounted) return;
        if (bytes.length + chunk.length > GlobalTextRuleImporter.maxBytes) {
          throw const FormatException('替换规则 JSON 不能超过 128 KiB。');
        }
        bytes.add(chunk);
      }
      if (!mounted) return;
      final String text;
      try {
        text = utf8.decode(bytes.takeBytes());
      } on FormatException {
        throw const FormatException('替换规则文件必须是 UTF-8 JSON。');
      }
      _prepare(text);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取所选的 JSON 文件。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final preview = _preview;
    if (_busy ||
        preview == null ||
        _selected.isEmpty ||
        _selected.length > _remaining) {
      return;
    }
    final rules = [
      for (final rule in preview.rules)
        if (_selected.contains(rule.id)) rule,
    ];
    setState(() => _busy = true);
    try {
      await widget.controller.importGlobalTextRules(rules);
      if (mounted) Navigator.pop(context, rules.length);
    } catch (error) {
      if (mounted) setState(() => _error = errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final fromSubscription = widget.initialJson != null;
    final showInput = preview == null && !fromSubscription;
    return PopScope<int>(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(preview == null ? '导入替换规则' : '确认要导入的规则'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showInput) const Text('选择本地 Legado 替换规则 JSON，或粘贴 JSON。'),
            if (showInput || (fromSubscription && preview != null))
              SwitchListTile(
                key: const Key('global-rule-import-include-regex'),
                contentPadding: EdgeInsets.zero,
                title: const Text('包含正则规则'),
                subtitle: const Text('仅支持部分正则语法，需在预览中逐条勾选。'),
                value: _includeRegex,
                onChanged: _busy ? null : _toggleRegex,
              ),
            if (showInput) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                key: const Key('global-rule-import-file'),
                onPressed: _busy ? null : _pick,
                child: Text(_busy ? '正在读取文件…' : '选择 JSON 文件'),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('global-rule-import-input'),
                controller: _input,
                enabled: !_busy,
                minLines: 3,
                maxLines: 7,
                maxLength: GlobalTextRuleImporter.maxBytes,
                decoration: const InputDecoration(
                  labelText: '粘贴规则 JSON（最多 128 KiB）',
                ),
              ),
            ],
            if (preview != null) ...[
              Text(
                '可导入 ${preview.rules.length} 条 · 已选 ${_selected.length} 条 · 余 $_remaining 条',
              ),
              if (preview.skipped > 0)
                Text('已跳过 ${preview.skipped} 条（正则 ${preview.skippedRegex} 条）。'),
              if (preview.rules.isEmpty)
                const Text('没有可导入的替换规则。')
              else if (_remaining == 0)
                const Text('全局规则已满，移除规则后可导入。')
              else if (preview.rules.length > _remaining)
                const Text('请在剩余名额内选择要导入的规则。'),
              for (final (index, rule) in preview.rules.indexed)
                CheckboxListTile(
                  key: Key('global-rule-import-row-$index'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    rule.name.trim().isEmpty ? rule.needle : rule.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (rule.isRegex) '正则表达式',
                      if (rule.scopeTitle) '章名',
                      if (rule.scopeContent) '正文',
                      if (!rule.enabled) '已停用',
                      if (rule.group.isNotEmpty) '分组：${rule.group}',
                      '${rule.needle} → ${rule.replacement.isEmpty ? '（删除）' : rule.replacement}',
                      rule.scope.isEmpty ? '全部书籍' : '适用：${rule.scope}',
                      if (rule.scopeExclude.isNotEmpty)
                        '排除：${rule.scopeExclude}',
                    ].join(' · '),
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: _selected.contains(rule.id),
                  onChanged:
                      _busy ||
                          (!_selected.contains(rule.id) &&
                              _selected.length >= _remaining)
                      ? null
                      : (checked) => setState(() {
                          if (checked == true) {
                            _selected.add(rule.id);
                          } else {
                            _selected.remove(rule.id);
                          }
                        }),
                ),
            ],
            if (_error case final message?)
              Text(
                message,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (showInput)
            FilledButton(
              key: const Key('global-rule-import-preview'),
              onPressed: _busy ? null : () => _prepare(_input.text),
              child: const Text('检查并预览'),
            ),
          if (preview != null) ...[
            if (!fromSubscription)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _preview = null;
                        _error = null;
                      }),
                child: const Text('返回编辑'),
              ),
            FilledButton(
              key: const Key('global-rule-import-save'),
              onPressed:
                  _busy || _selected.isEmpty || _selected.length > _remaining
                  ? null
                  : _save,
              child: const Text('导入选中'),
            ),
          ],
        ],
      ),
    );
  }
}
