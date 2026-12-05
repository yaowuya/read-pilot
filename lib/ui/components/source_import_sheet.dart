import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/source_import.dart';
import '../../services/source_importer.dart';
import '../theme.dart';
import 'common.dart';

/// Previews the chosen sources before importing them.
class SourceImportSheet extends StatefulWidget {
  const SourceImportSheet({
    super.key,
    required this.controller,
    this.initialPreview,
  });

  /// Opens the import flow, optionally starting at a prepared preview.
  static Future<void> show(
    BuildContext context,
    AppController controller, {
    SourceImportPreview? initialPreview,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 680),
    builder: (_) => SourceImportSheet(
      controller: controller,
      initialPreview: initialPreview,
    ),
  );

  final AppController controller;
  final SourceImportPreview? initialPreview;

  @override
  State<SourceImportSheet> createState() => _SourceImportSheetState();
}

class _SourceImportSheetState extends State<SourceImportSheet> {
  final _text = TextEditingController();
  final _fileText = TextEditingController();
  final _url = TextEditingController();
  SourceImportKind _mode = SourceImportKind.url;
  SourceImportPreview? _preview;
  Set<String> _selectedSourceIds = {};
  Set<String> _duplicates = {};
  String? _fileLabel;
  String? _cancellation;

  void _reportImportFailure(Object error) {
    if (error is SourceImportException &&
        error.kind == SourceImportErrorKind.cancelled) {
      setState(() => _cancellation = error.message);
    } else {
      showOperationError(context, errorMessage(error), title: '导入书源失败');
    }
  }

  bool _busy = false;
  bool _committing = false;
  Completer<void>? _abort;

  @override
  void initState() {
    super.initState();
    if (widget.initialPreview case final preview?) _setPreview(preview);
  }

  @override
  void dispose() {
    if (!(_abort?.isCompleted ?? true)) _abort!.complete();
    _text.dispose();
    _fileText.dispose();
    _url.dispose();
    super.dispose();
  }

  void _setMode(SourceImportKind mode) {
    if (_busy) return;
    setState(() {
      _mode = mode;
      _cancellation = null;
    });
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      );
      if (!mounted || result == null) return;
      final file = result.files.single;
      if (file.size > SourceImporter.maxBytes) {
        throw const FormatException(
          '书源文件不能超过 ${SourceImporter.maxBytesLabel}。',
        );
      }
      if (file.bytes == null) {
        throw const FormatException('无法读取文件，请重新选择。');
      }
      _fileText.text = utf8.decode(file.bytes!);
      setState(() {
        _fileLabel = file.name;
        _cancellation = null;
      });
    } catch (error) {
      if (mounted) _reportImportFailure(error);
    }
  }

  SourceImportInput _input() => switch (_mode) {
    SourceImportKind.text => SourceImportInput.text(_text.text),
    SourceImportKind.file => SourceImportInput.file(
      _fileText.text,
      label: _fileLabel ?? '书源文件.json',
    ),
    SourceImportKind.url => SourceImportInput.url(Uri.parse(_url.text.trim())),
  };

  Future<void> _prepare() async {
    if (_busy) return;
    final SourceImportInput input;
    try {
      input = _input();
    } on FormatException {
      showOperationError(context, '请输入完整的 HTTP(S) 书源 JSON 地址。');
      return;
    }

    final abort = Completer<void>();
    setState(() {
      _busy = true;
      _abort = abort;
      _cancellation = null;
    });
    try {
      final preview = await widget.controller.prepareSourceImport(
        input,
        abortTrigger: abort.future,
      );
      if (!mounted) return;
      if (abort.isCompleted) {
        throw const SourceImportException(
          SourceImportErrorKind.cancelled,
          '已取消导入书源。',
        );
      }
      setState(() {
        _setPreview(preview);
        _busy = false;
        _abort = null;
      });
    } catch (error) {
      if (mounted) {
        _reportImportFailure(error);
        setState(() {
          _busy = false;
          _committing = false;
          _abort = null;
        });
      }
    }
  }

  void _setPreview(SourceImportPreview preview) {
    final installed = {
      for (final source in widget.controller.sources) source.id,
    };
    final incoming = {for (final source in preview.sources) source.id};
    _preview = preview;
    _duplicates = incoming.intersection(installed);
    _selectedSourceIds = incoming.difference(installed);
  }

  Future<void> _commit() async {
    final preview = _preview;
    if (_busy || preview == null || _selectedSourceIds.isEmpty) return;
    setState(() {
      _busy = true;
      _committing = true;
      _cancellation = null;
    });
    try {
      final result = await widget.controller.commitSourceImport(
        preview,
        selectedSourceIds: _selectedSourceIds,
      );
      if (!mounted) return;
      showMessage(
        context,
        '已导入 ${result.total} 个书源（新增 ${result.added}，更新 ${result.updated}）'
        '${result.unchanged > 0 ? '，${result.unchanged} 个较旧的版本已保留本地。' : '。'}'
        '${preview.skippedCount == 0 ? '' : '另有 ${preview.skippedCount} 个无法解析的书源已跳过。'}',
      );
      Navigator.pop(context, result);
    } catch (error) {
      if (mounted) {
        _reportImportFailure(error);
        setState(() {
          _busy = false;
          _committing = false;
        });
      }
    }
  }

  void _cancel() {
    if (_committing) return;
    if (!(_abort?.isCompleted ?? true)) _abort!.complete();
  }

  void _backFromPreview() {
    if (_busy) return;
    if (widget.initialPreview != null) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _preview = null;
      _selectedSourceIds = {};
      _cancellation = null;
    });
  }

  void _selectAll() {
    final preview = _preview;
    if (preview == null || _busy) return;
    setState(() {
      _selectedSourceIds = {for (final source in preview.sources) source.id};
    });
  }

  void _clearSelection() {
    if (_busy) return;
    setState(() => _selectedSourceIds = {});
  }

  void _setSelected(String id, bool selected) {
    if (_busy) return;
    setState(() {
      if (selected) {
        _selectedSourceIds = {..._selectedSourceIds, id};
      } else {
        _selectedSourceIds = _selectedSourceIds
            .where((item) => item != id)
            .toSet();
      }
    });
  }

  @override
  Widget build(BuildContext context) => _preview == null
      ? _buildInput(context)
      : _buildPreview(context, _preview!);

  Widget _modeChoice(SourceImportKind kind, String label) {
    final selected = _mode == kind;
    return ChoiceChip(
      key: Key('source-mode-${kind.name}'),
      label: Text(label, maxLines: 1, softWrap: false),
      padding: const EdgeInsets.all(4),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      labelStyle: selected || _busy
          ? null
          : TextStyle(color: Theme.of(context).colorScheme.onSurface),
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      selected: selected,
      onSelected: _busy ? null : (_) => _setMode(kind),
    );
  }

  Widget _buildInput(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      24,
      0,
      24,
      28 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('导入书源', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          _mode == SourceImportKind.url
              ? '填写书源链接，先预览，再决定是否导入。'
              : '选择自己的 JSON 来源，先预览，再决定是否导入。',
          style: TextStyle(
            fontSize: 12,
            height: 1.6,
            color: context.appColors.muted,
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          key: const PageStorageKey('source-import-methods'),
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              _modeChoice(SourceImportKind.url, '网络 URL'),
              _modeChoice(SourceImportKind.text, '粘贴 JSON'),
              _modeChoice(SourceImportKind.file, '选择文件'),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (_mode == SourceImportKind.url)
          TextField(
            key: const Key('source-url'),
            controller: _url,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '书源链接',
              hintText: 'https://example.com/sources.json',
            ),
          )
        else ...[
          if (_mode == SourceImportKind.file) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _pickFile,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(_fileLabel ?? '选择 JSON 文件'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '最大 ${SourceImporter.maxBytesLabel}，仅限 JSON。',
              style: TextStyle(fontSize: 12, color: context.appColors.muted),
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            key: const Key('source-json'),
            controller: _mode == SourceImportKind.file ? _fileText : _text,
            enabled: !_busy,
            minLines: 6,
            maxLines: 12,
            style: const TextStyle(fontSize: 13, height: 1.6),
            decoration: const InputDecoration(
              labelText: '书源 JSON',
              hintText: '{"bookSourceName":"…"}',
            ),
          ),
        ],
        if (_cancellation != null) _cancellationText(),
        const SizedBox(height: 18),
        if (_busy)
          Row(
            children: [
              const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              const Expanded(child: Text('正在检查书源…')),
              TextButton(onPressed: _cancel, child: const Text('取消')),
            ],
          )
        else
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('source-import'),
              onPressed: _prepare,
              child: const Text('检查并预览'),
            ),
          ),
      ],
    ),
  );

  Widget _buildPreview(BuildContext context, SourceImportPreview preview) {
    final height = math.min(640.0, MediaQuery.sizeOf(context).height * .78);
    return SafeArea(
      child: SizedBox(
        key: const Key('source-preview'),
        height: height,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    key: const Key('source-preview-back'),
                    tooltip: widget.initialPreview == null ? '返回编辑' : '返回订阅定义',
                    onPressed: _busy ? null : _backFromPreview,
                    icon: const Icon(Icons.arrow_back),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '选择要导入的书源',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  Text(
                    '${_selectedSourceIds.length}/${preview.sources.length}',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appColors.muted,
                    ),
                  ),
                ],
              ),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              _previewCount(
                                '新增 ${preview.sources.length - _duplicates.length}',
                                context.appColors.blue,
                                context.appColors.softBlue,
                              ),
                              _previewCount(
                                '重复 ${_duplicates.length}',
                                context.appTone(
                                  const Color(0xFF80683E),
                                  AppPalette.dark.warning,
                                ),
                                context.appTone(
                                  const Color(0xFFF9F4E9),
                                  AppPalette.dark.warning.withValues(
                                    alpha: .12,
                                  ),
                                ),
                              ),
                              _previewCount(
                                '跳过 ${preview.skippedCount}',
                                context.appColors.muted,
                                context.appTone(
                                  const Color(0xFFF4F5F7),
                                  AppPalette.dark.panel,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          Text(
                            '按书源地址比对。默认保留已有书源，勾选重复项才会更新规则。',
                            style: TextStyle(
                              fontSize: 12,
                              color: context.appColors.muted,
                              height: 1.7,
                            ),
                          ),
                          if (preview.skipped.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            _skippedNotice(preview),
                          ],
                          Wrap(
                            spacing: 8,
                            children: [
                              TextButton(
                                key: const Key('source-preview-select-all'),
                                onPressed: _busy ? null : _selectAll,
                                child: const Text('全选'),
                              ),
                              TextButton(
                                key: const Key('source-preview-clear-all'),
                                onPressed: _busy ? null : _clearSelection,
                                child: const Text('清空'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    SliverList.builder(
                      itemCount: preview.sources.length,
                      itemBuilder: (context, index) {
                        final source = preview.sources[index];
                        return CheckboxListTile(
                          key: Key('source-preview-select-${source.id}'),
                          value: _selectedSourceIds.contains(source.id),
                          onChanged: _busy
                              ? null
                              : (selected) =>
                                    _setSelected(source.id, selected ?? false),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            source.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${_duplicates.contains(source.id) ? '已存在' : '新来源'} · ${source.id}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              if (_cancellation != null) _cancellationText(),
              const SizedBox(height: 12),
              if (_busy)
                Row(
                  children: [
                    const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(child: Text('正在保存书源…')),
                    TextButton(onPressed: null, child: const Text('取消')),
                  ],
                )
              else
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const Key('source-preview-import'),
                    onPressed: _selectedSourceIds.isEmpty ? null : _commit,
                    child: Text('导入选中来源（${_selectedSourceIds.length}）'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _previewCount(String label, Color ink, Color fill) => DecoratedBox(
    decoration: BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Text(
        label,
        style: TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    ),
  );

  /// Discloses rejected entries so a partially imported feed is never silent.
  ///
  /// Reasons are grouped and capped: a 1.5k-entry feed usually fails for only a
  /// handful of distinct causes, so counts read better than 66 separate lines.
  Widget _skippedNotice(SourceImportPreview preview) {
    final groups = groupSourceImportSkips(preview.skipped);
    const maxGroups = 4;
    final shown = groups.take(maxGroups).toList();
    final hidden = groups.skip(shown.length).toList();
    return Container(
      key: const Key('source-preview-skipped'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: context.appColors.softBlue,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.appColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '跳过 ${preview.skippedCount} 个无法解析的书源，'
            '其余 ${preview.sources.length} 个可导入。',
            style: TextStyle(color: context.appColors.ink, height: 1.6),
          ),
          for (final group in shown)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '· ${group.reason}（${group.count} 个）',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.appColors.muted, height: 1.5),
              ),
            ),
          if (hidden.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '· 另有 ${hidden.length} 类原因，共 '
                '${hidden.fold(0, (sum, group) => sum + group.count)} 个。',
                style: TextStyle(color: context.appColors.muted, height: 1.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _cancellationText() => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Semantics(liveRegion: true, child: Text(_cancellation!)),
  );
}
