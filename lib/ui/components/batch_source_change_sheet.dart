import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/batch_source_change.dart';
import '../../domain/book_source.dart';
import '../theme.dart';
import 'common.dart';

/// 书架多选后的批量换源。先按选定书源查找，再沿用单本换源的迁移开关。
class BatchSourceChangeSheet extends StatefulWidget {
  const BatchSourceChangeSheet({
    super.key,
    required this.controller,
    required this.bookIds,
  });

  final AppController controller;
  final Set<String> bookIds;

  @override
  State<BatchSourceChangeSheet> createState() => _BatchSourceChangeSheetState();
}

class _BatchSourceChangeSheetState extends State<BatchSourceChangeSheet> {
  late final Set<String> _sourceIds;
  List<BatchSourceChangeItem>? _preview;
  String _progress = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _sourceIds = {
      for (final source in widget.controller.sources)
        if (source.enabled) source.id,
    };
  }

  List<BookSource> get _sources =>
      widget.controller.sources.where((source) => source.enabled).toList();

  Future<void> _search() async {
    if (_busy || _sourceIds.isEmpty) return;
    setState(() {
      _busy = true;
      _preview = null;
      _progress = '开始查找';
    });
    try {
      final preview = await widget.controller.previewBatchSourceChange(
        widget.bookIds,
        _sourceIds,
        onProgress: (done, total, title) {
          if (!mounted) return;
          setState(() => _progress = '$done / $total  $title');
        },
      );
      if (!mounted) return;
      final matched = preview
          .where((item) => item.status == BatchSourceChangeStatus.matched)
          .length;
      final skipped = preview
          .where((item) => item.status == BatchSourceChangeStatus.skipped)
          .length;
      final missing = preview.length - matched - skipped;
      setState(() {
        _preview = preview;
        _progress = '可迁移 $matched 本，未找到 $missing 本，跳过 $skipped 本';
      });
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final preview = _preview;
    if (_busy || preview == null) return;
    setState(() => _busy = true);
    try {
      final result = await widget.controller.applyBatchSourceChange(preview);
      if (!mounted) return;
      Navigator.pop(context, result);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final matched = preview
        ?.where((item) => item.status == BatchSourceChangeStatus.matched)
        .length;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('批量换源', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              '已选 ${widget.bookIds.length} 本。本地书会跳过，换过去时沿用换源面板里的保留项。',
              style: TextStyle(color: context.appColors.muted, height: 1.4),
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.45,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (preview == null)
                    for (final source in _sources)
                      CheckboxListTile(
                        key: Key('batch-source-${source.id}'),
                        contentPadding: EdgeInsets.zero,
                        value: _sourceIds.contains(source.id),
                        title: Text(source.name),
                        onChanged: _busy
                            ? null
                            : (value) => setState(() {
                                if (value ?? false) {
                                  _sourceIds.add(source.id);
                                } else {
                                  _sourceIds.remove(source.id);
                                }
                              }),
                      )
                  else
                    for (final item in preview)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(item.book.title),
                        subtitle: Text(_statusText(item)),
                      ),
                ],
              ),
            ),
            if (_progress.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(_progress, style: TextStyle(color: context.appColors.muted)),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: preview == null
                  ? FilledButton(
                      key: const Key('batch-source-search'),
                      onPressed: _busy || _sourceIds.isEmpty ? null : _search,
                      child: Text(_busy ? '查找中…' : '查找'),
                    )
                  : FilledButton(
                      key: const Key('batch-source-apply'),
                      onPressed: _busy || matched == 0 ? null : _apply,
                      child: Text(_busy ? '换源中…' : '换过去 · $matched'),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  String _statusText(BatchSourceChangeItem item) => switch (item.status) {
    BatchSourceChangeStatus.skipped => '本地书，已跳过',
    BatchSourceChangeStatus.notFound => '没有找到同名书',
    BatchSourceChangeStatus.matched =>
      '${item.candidate?.sourceLabel ?? '新源'} · ${item.candidate?.chapters.length ?? 0} 章',
  };
}
