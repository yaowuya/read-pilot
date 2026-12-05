import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/rss_source_definition.dart';
import 'common.dart';

/// Reviews RSS source definitions without fetching them. Returns the number
/// saved when the user confirms, or null when dismissed without saving.
class RssSourceImportDialog extends StatefulWidget {
  const RssSourceImportDialog({
    super.key,
    required this.controller,
    required this.sources,
  });

  final AppController controller;
  final List<RssSourceDefinition> sources;

  @override
  State<RssSourceImportDialog> createState() => _RssSourceImportDialogState();
}

class _RssSourceImportDialogState extends State<RssSourceImportDialog> {
  late final _sources = List<RssSourceDefinition>.unmodifiable(widget.sources);
  late final _selected = {for (final source in _sources) source.sourceUrl};
  bool _saving = false;

  Future<void> _save() async {
    if (_saving || _selected.isEmpty) return;
    final chosen = [
      for (final source in _sources)
        if (_selected.contains(source.sourceUrl)) source,
    ];
    setState(() => _saving = true);
    try {
      final count = await widget.controller.repository.saveRssSources(chosen);
      if (mounted) Navigator.pop(context, count);
    } catch (error) {
      if (mounted) {
        showOperationError(context, errorMessage(error), title: '无法保存 RSS 书源');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<int>(
    canPop: !_saving,
    child: AlertDialog(
      title: const Text('确认导入 RSS 书源'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_sources.isEmpty)
              const Text('这份 JSON 没有 RSS 书源。')
            else ...[
              const Text('仅保存选中的条目，相同地址会更新。'),
              const SizedBox(height: 12),
              Text('已选 ${_selected.length} / ${_sources.length} 条'),
              for (final source in _sources)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    source.sourceName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        source.sourceUrl,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(source.usesRules ? '声明式规则' : '标准 RSS / Atom'),
                      if (source.sourceGroup.isNotEmpty)
                        Text(
                          '分组：${source.sourceGroup}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (source.sourceComment.isNotEmpty)
                        Text(
                          source.sourceComment,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                  value: _selected.contains(source.sourceUrl),
                  onChanged: _saving
                      ? null
                      : (checked) => setState(() {
                          if (checked == true) {
                            _selected.add(source.sourceUrl);
                          } else {
                            _selected.remove(source.sourceUrl);
                          }
                        }),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('rss-source-import-confirm'),
          onPressed: _saving || _selected.isEmpty ? null : _save,
          child: Text(_saving ? '正在保存…' : '导入选中'),
        ),
      ],
    ),
  );
}
