import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/book_source.dart';
import 'common.dart';
import '../theme.dart';

/// 用现有书源规则走一遍搜索、目录和正文。
///
/// 对应 Legado 调试里的搜索 / 目录 / 正文步骤。不执行书源里的 JavaScript。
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
  List<Book> _books = const [];
  Book? _catalog;
  String? _body;
  bool _busy = false;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() => _log.add(errorMessage(error)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search() async {
    final keyword = _keyword.text.trim();
    if (keyword.isEmpty) return;
    await _run(() async {
      setState(() {
        _books = const [];
        _catalog = null;
        _body = null;
        _log.add('搜索「$keyword」');
      });
      final books = await widget.controller.engine.search(
        widget.source,
        keyword,
      );
      if (!mounted) return;
      setState(() {
        _books = books;
        _log.add('找到 ${books.length} 本');
      });
    });
  }

  Future<void> _openBook(Book book) async {
    await _run(() async {
      setState(() => _log.add('读取《${book.title}》的目录'));
      final loaded = await widget.controller.engine.loadBook(
        widget.source,
        book,
      );
      if (!mounted) return;
      setState(() {
        _catalog = loaded;
        _body = null;
        _log.add('目录 ${loaded.chapters.length} 章');
      });
    });
  }

  Future<void> _openChapter(Chapter chapter) async {
    await _run(() async {
      setState(() => _log.add('读取「${chapter.title}」'));
      final loaded = await widget.controller.engine.loadChapter(
        widget.source,
        chapter,
      );
      if (!mounted) return;
      setState(() {
        _body = loaded.paragraphs.take(6).join('\n\n');
        _log.add('正文 ${loaded.paragraphs.length} 段');
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final catalog = _catalog;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '调试 ${widget.source.name}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              '按搜索、目录、正文走一遍这条书源。不执行 JavaScript。',
              style: TextStyle(color: context.appColors.muted, height: 1.4),
            ),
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
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.45,
              ),
              child: ListView(
                shrinkWrap: true,
                children: [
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
                        title: Text(chapter.title),
                        onTap: _busy ? null : () => _openChapter(chapter),
                      ),
                  ],
                  if (_body != null && _body!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(_body!),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
