import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/book_source.dart';
import '../../services/source_runtime/source_debug_trace.dart';
import '../theme.dart';
import 'common.dart';

/// 用现有书源规则调试搜索或发现，再读取目录和正文。
class SourceDebugSheet extends StatefulWidget {
  const SourceDebugSheet({
    super.key,
    required this.controller,
    required this.source,
  });

  final AppController controller;
  final BookSource source;

  @override
  State<SourceDebugSheet> createState() => _SourceDebugSheetState();
}

class _SourceDebugSheetState extends State<SourceDebugSheet> {
  final _keyword = TextEditingController(text: '我的');
  final _log = <String>[];
  List<SourceExploreEntry> _exploreEntries = const [];
  SourceExploreEntry? _selectedEntry;
  String _exploreStatus = '正在读取发现分类…';
  List<Book> _books = const [];
  Book? _catalog;
  String? _body;
  Completer<void>? _activeRun;
  SourceDebugTrace? _trace;
  bool _closing = false;

  bool get _busy => _activeRun != null;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExploreEntries());
  }

  Future<void> _loadExploreEntries() async {
    try {
      final kinds = await widget.controller.engine.resolveExploreKinds(
        widget.source,
      );
      if (!mounted || _closing) return;
      setState(() {
        _exploreEntries = [
          for (final kind in kinds.loadableKinds)
            SourceExploreEntry(title: kind.title, url: kind.url!),
        ];
        _selectedEntry = _exploreEntries.firstOrNull;
        _exploreStatus = kinds.unsupportedReason ?? '这条书源没有可用的发现分类。';
      });
    } catch (error) {
      if (mounted && !_closing) {
        setState(() => _exploreStatus = '无法读取发现分类。${errorMessage(error)}');
      }
    }
  }

  @override
  void dispose() {
    _cancelRun();
    _keyword.dispose();
    super.dispose();
  }

  void _cancelRun() {
    final run = _activeRun;
    _activeRun = null;
    _trace?.close();
    run?.complete();
  }

  void _stop() {
    if (!_busy) return;
    setState(() {
      _cancelRun();
      _log.add('已停止调试。');
    });
  }

  Future<void> _run<T>(
    Future<T> Function(Future<void> abortTrigger) action, {
    required VoidCallback onStart,
    required ValueChanged<T> onResult,
  }) async {
    if (_busy || _closing) return;
    final run = Completer<void>();
    final trace = SourceDebugTrace();
    setState(() {
      _activeRun = run;
      _trace = trace;
      onStart();
    });
    try {
      final result = await trace.run(() => action(run.future));
      // 停止或关闭后，旧结果不能更新界面或结束新一轮调试。
      if (_activeRun != run) return;
      setState(() {
        onResult(result);
        _activeRun = null;
      });
    } catch (error) {
      if (_activeRun != run) return;
      setState(() {
        _log.add(errorMessage(error));
        _activeRun = null;
      });
    }
  }

  Future<void> _search() async {
    final keyword = _keyword.text.trim();
    if (keyword.isEmpty) return;
    await _loadResults(
      '搜索「$keyword」',
      (abortTrigger) => widget.controller.engine.search(
        widget.source,
        keyword,
        abortTrigger: abortTrigger,
      ),
    );
  }

  Future<void> _explore(SourceExploreEntry entry) => _loadResults(
    '发现「${entry.title}」',
    (abortTrigger) => widget.controller.engine.explore(
      widget.source,
      entry,
      abortTrigger: abortTrigger,
    ),
  );

  Future<void> _loadResults(
    String message,
    Future<List<Book>> Function(Future<void> abortTrigger) load,
  ) => _run(
    load,
    onStart: () {
      _books = const [];
      _catalog = null;
      _body = null;
      _log.add(message);
    },
    onResult: (books) {
      _books = books;
      _log.add('找到 ${books.length} 本');
    },
  );

  Future<void> _openBook(Book book) => _run(
    (abortTrigger) => widget.controller.engine.loadBook(
      widget.source,
      book,
      abortTrigger: abortTrigger,
    ),
    onStart: () => _log.add('读取《${book.title}》的目录'),
    onResult: (loaded) {
      _catalog = loaded;
      _body = null;
      _log.add('目录 ${loaded.chapters.length} 章');
    },
  );

  Future<void> _openChapter(Chapter chapter) {
    final catalog = _catalog;
    final index =
        catalog?.chapters.indexWhere((item) => item.id == chapter.id) ?? -1;
    return _run(
      (abortTrigger) => widget.controller.engine.loadChapter(
        widget.source,
        chapter,
        nextChapterUrl: catalog?.followingChapterUrl(index),
        abortTrigger: abortTrigger,
      ),
      onStart: () => _log.add('读取「${chapter.title}」'),
      onResult: (loaded) {
        _body = loaded.paragraphs.take(6).join('\n\n');
        _log.add('正文 ${loaded.paragraphs.length} 段');
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final catalog = _catalog;
    final selectedEntry = _selectedEntry;
    final trace = _busy ? null : _trace;
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) return;
        _closing = true;
        _cancelRun();
      },
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '调试 ${widget.source.name}',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (_busy)
                    TextButton(
                      key: const Key('source-debug-stop'),
                      onPressed: _stop,
                      child: const Text('停止'),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '按搜索、发现、目录、正文走一遍这条书源。脚本只在 Android 沙箱里执行，没有网络和 Java 接口。',
                style: TextStyle(color: context.appColors.muted, height: 1.4),
              ),
              if (!widget.source.readsText) ...[
                const SizedBox(height: 4),
                Text(
                  '这是${widget.source.typeLabel}书源，文字搜索和发现不会使用它。',
                  style: TextStyle(color: context.appColors.muted, height: 1.4),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('source-debug-keyword'),
                      controller: _keyword,
                      decoration: const InputDecoration(hintText: '书名'),
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('source-debug-search'),
                    onPressed: _busy ? null : _search,
                    child: Text(_busy ? '进行中…' : '搜索'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _exploreEntries.isEmpty
                        ? Text(
                            _exploreStatus,
                            style: TextStyle(color: context.appColors.muted),
                          )
                        : DropdownButton<SourceExploreEntry>(
                            key: const Key('source-debug-explore-category'),
                            isExpanded: true,
                            value: selectedEntry,
                            items: [
                              for (final entry in _exploreEntries)
                                DropdownMenuItem(
                                  value: entry,
                                  child: Text(
                                    entry.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _busy
                                ? null
                                : (entry) =>
                                      setState(() => _selectedEntry = entry),
                          ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const Key('source-debug-explore'),
                    onPressed: _busy || selectedEntry == null
                        ? null
                        : () => _explore(selectedEntry),
                    child: const Text('发现'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.45,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (trace != null)
                        _SourceDebugTracePanel(
                          key: ObjectKey(trace),
                          trace: trace,
                        ),
                      for (final line in _log)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            line,
                            style: TextStyle(
                              fontSize: 12,
                              color: context.appColors.muted,
                            ),
                          ),
                        ),
                      if (_body != null && _body!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(_body!),
                        const SizedBox(height: 12),
                      ],
                      if (catalog == null)
                        for (final book in _books)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(book.title),
                            subtitle: Text(book.author),
                            onTap: _busy ? null : () => _openBook(book),
                          )
                      else ...[
                        Text(
                          '《${catalog.title}》',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        for (final chapter in catalog.chapters.take(30))
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(chapter.catalogLabel),
                            onTap: _busy ? null : () => _openChapter(chapter),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceDebugTracePanel extends StatelessWidget {
  const _SourceDebugTracePanel({super.key, required this.trace});

  final SourceDebugTrace trace;

  @override
  Widget build(BuildContext context) {
    final requests = trace.requests;
    if (requests.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.fromLTRB(8, 0, 0, 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text('HTTP 请求（${requests.length}）'),
      children: [
        for (final request in requests) _requestTile(context, request),
        if (trace.omittedRequests > 0)
          Text('还有 ${trace.omittedRequests} 条请求超出记录上限。'),
      ],
    );
  }

  Widget _requestTile(BuildContext context, SourceDebugRequest request) {
    final status = request.statusCode;
    final responseSize = switch ((
      request.responseBodyBytes,
      request.declaredResponseBytes,
    )) {
      (final bytes?, _) => '$bytes B',
      (_, final bytes?) => '$bytes B（声明）',
      _ => '大小未知',
    };
    final title = Text('${request.method} ${request.target}');
    final subtitle = Text(
      [
        '${status == null ? '状态未知' : 'HTTP $status'} · ${request.elapsed.inMilliseconds} ms',
        [
          '请求体 ${request.requestBodyBytes} B',
          ?request.requestContentType,
        ].join(' · '),
        ['响应体 $responseSize', ?request.responseContentType].join(' · '),
      ].join('\n'),
    );
    final preview = request.preview;
    if (preview == null) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: title,
        subtitle: subtitle,
      );
    }
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: title,
      subtitle: subtitle,
      children: [
        Text(request.previewTruncated ? '响应正文预览（已截断）' : '响应正文预览'),
        SelectableText(
          preview,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
        ),
      ],
    );
  }
}
