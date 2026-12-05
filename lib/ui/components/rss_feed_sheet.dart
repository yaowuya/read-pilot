import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/app_repository.dart';
import '../../domain/rss_source_definition.dart';
import '../../services/rss_feed.dart';
import '../../services/source_runtime/source_transport.dart';
import '../theme.dart';
import 'common.dart';

/// Reads a standard RSS/Atom URL or a saved source with declarative rules.
class RssFeedSheet extends StatefulWidget {
  const RssFeedSheet({super.key, this.loader, this.repository});

  final RssFeedLoader? loader;
  final AppRepository? repository;

  @override
  State<RssFeedSheet> createState() => _RssFeedSheetState();
}

class _RssFeedSheetState extends State<RssFeedSheet> {
  late final RssFeedLoader _loader = widget.loader ?? RssFeedLoader();
  final _url = TextEditingController();
  RssSourceDefinition? _source;
  List<RssFeedCategory> _categories = const [];
  RssFeedCategory? _category;
  String? _categoryError;
  RssFeed? _feed;
  RssItem? _selected;
  String? _article;
  Completer<void>? _abort;
  bool _cancelled = false;
  bool _picking = false;

  bool get _busy => _abort != null;

  @override
  void dispose() {
    _abortRequest();
    _url.dispose();
    if (widget.loader == null) _loader.close();
    super.dispose();
  }

  Future<void> _pickSavedSource() async {
    final repository = widget.repository;
    if (repository == null || _busy || _picking) return;
    FocusScope.of(context).unfocus();
    setState(() => _picking = true);
    try {
      final sources = await repository.rssSources();
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      final picked = await showDialog<RssSourceDefinition>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('已保存的订阅'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (sources.isEmpty)
                  const Text('还没有保存的订阅。你仍可手动输入地址。')
                else ...[
                  const Text('选择订阅后，点击「读取」才会联网。'),
                  const SizedBox(height: 8),
                  for (final source in sources)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        source.sourceName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        source.sourceUrl,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(dialogContext, source),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
      if (!mounted ||
          picked == null ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      _selectSource(picked);
    } catch (error) {
      if (mounted) {
        showOperationError(context, errorMessage(error), title: '无法读取已保存的订阅');
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _selectSource(RssSourceDefinition source) {
    var categories = const <RssFeedCategory>[];
    String? categoryError;
    try {
      categories = _loader.categories(source);
    } on FormatException catch (error) {
      categoryError = error.message;
    }
    _url.text = source.sourceUrl;
    setState(() {
      _source = source;
      _categories = categories;
      _category = categories.firstOrNull;
      _categoryError = categoryError;
      _cancelled = false;
      _setFeed(null);
    });
  }

  void _selectCategory(RssFeedCategory? category) {
    if (category == _category) return;
    setState(() {
      _category = category;
      _cancelled = false;
      _setFeed(null);
    });
  }

  void _editUrl(String _) {
    _abortRequest();
    setState(() {
      _source = null;
      _categories = const [];
      _category = null;
      _categoryError = null;
      _cancelled = false;
      _setFeed(null);
    });
  }

  void _setFeed(RssFeed? feed) {
    _feed = feed;
    _selected = null;
    _article = null;
  }

  Future<void> _load() async {
    if (_busy || _picking || _categoryError != null) return;
    final source = _source;
    if (source != null) {
      final category = _category;
      await _request(
        (abort) =>
            _loader.loadSource(source, category: category, abortTrigger: abort),
        _setFeed,
      );
      return;
    }
    final uri = Uri.tryParse(_url.text.trim());
    if (uri == null) {
      showOperationError(context, '请输入完整的 HTTP(S) 订阅地址。');
      return;
    }
    await _request((abort) => _loader.load(uri, abortTrigger: abort), _setFeed);
  }

  Future<void> _loadNextPage() async {
    final source = _source;
    final feed = _feed;
    final cursor = feed?.nextPage;
    if (source == null || feed == null || cursor == null) return;
    final category = _category;
    await _request(
      (abort) => _loader.loadSource(
        source,
        category: category,
        cursor: cursor,
        abortTrigger: abort,
      ),
      (page) => _feed = RssFeed(
        title: feed.title,
        items: [...feed.items, ...page.items],
        nextPage: page.nextPage,
      ),
    );
  }

  Future<void> _loadArticle(RssItem item) async {
    final source = _source;
    if (!identical(_selected, item) ||
        source == null ||
        source.ruleContent.isEmpty ||
        item.link.isEmpty) {
      return;
    }
    await _request(
      (abort) => _loader.loadArticle(source, item, abortTrigger: abort),
      (article) => _article = article,
    );
  }

  Future<void> _request<T>(
    Future<T> Function(Future<void>) load,
    ValueChanged<T> apply,
  ) async {
    if (_busy || _picking) return;
    FocusScope.of(context).unfocus();
    final abort = Completer<void>();
    setState(() {
      _abort = abort;
      _cancelled = false;
    });
    try {
      final result = await load(abort.future);
      if (mounted && identical(_abort, abort)) setState(() => apply(result));
    } catch (error) {
      if (mounted && identical(_abort, abort)) {
        showOperationError(
          context,
          error is SourceTransportException
              ? error.message
              : errorMessage(error),
        );
      }
    } finally {
      if (mounted && identical(_abort, abort)) setState(() => _abort = null);
    }
  }

  void _abortRequest() {
    final abort = _abort;
    _abort = null;
    abort?.complete();
  }

  void _cancel() {
    setState(() {
      _abortRequest();
      _cancelled = true;
    });
  }

  Widget _buildItem(RssItem item) {
    final expanded = identical(_selected, item);
    final source = _source;
    final details = [
      if (item.published.isNotEmpty) Text(item.published),
      if (expanded) ...[
        if (item.summary.isNotEmpty) Text(item.summary),
        if (source != null &&
            source.ruleContent.isNotEmpty &&
            item.link.isNotEmpty)
          TextButton(
            onPressed: _busy ? null : () => _loadArticle(item),
            child: const Text('读取正文'),
          ),
        if (_article case final article?)
          Text(article.isEmpty ? '这篇文章没有正文。' : article),
      ],
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(item.title),
      subtitle: details.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: details,
            ),
      onTap: _busy
          ? null
          : () => setState(() {
              _selected = expanded ? null : item;
              _article = null;
            }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    final categoryError = _categoryError;
    final blocked = _busy || _picking;
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _abortRequest();
      },
      child: SafeArea(
        // Keep the controls scrollable when the keyboard or enlarged text
        // leaves less room than the error and the source picker need.
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.fromLTRB(
            20,
            4,
            20,
            20 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          children: [
            Text('订阅', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Semantics(
              liveRegion: categoryError != null,
              child: Text(
                categoryError ??
                    (_source?.usesRules == true ? '声明式规则' : '标准 RSS / Atom'),
                style: TextStyle(
                  color: categoryError == null
                      ? context.appColors.muted
                      : context.appColors.danger,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('rss-url'),
                    controller: _url,
                    decoration: const InputDecoration(
                      hintText: 'https://example.com/feed.xml',
                    ),
                    onChanged: _editUrl,
                    onSubmitted: (_) => _load(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('rss-load'),
                  onPressed: blocked || categoryError != null ? null : _load,
                  child: Text(_busy ? '读取中…' : '读取'),
                ),
              ],
            ),
            if (widget.repository != null)
              Row(
                children: [
                  TextButton.icon(
                    key: const Key('rss-saved-sources'),
                    onPressed: blocked ? null : _pickSavedSource,
                    icon: const Icon(Icons.bookmarks_outlined),
                    label: const Text('已保存的订阅'),
                  ),
                  if (_categories.isNotEmpty) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButton<RssFeedCategory>(
                        value: _category,
                        isExpanded: true,
                        onChanged: blocked ? null : _selectCategory,
                        items: [
                          for (final category in _categories)
                            DropdownMenuItem(
                              value: category,
                              child: Text(
                                category.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            if (_busy)
              TextButton(onPressed: _cancel, child: const Text('取消读取'))
            else if (_cancelled)
              Semantics(liveRegion: true, child: const Text('已取消读取。')),
            const SizedBox(height: 12),
            if (feed != null) ...[
              if (feed.title.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    feed.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              if (feed.items.isEmpty)
                const Text('这份订阅没有条目。')
              else
                for (final item in feed.items) _buildItem(item),
            ],
            if (_source != null && feed?.nextPage != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: blocked ? null : _loadNextPage,
                  child: const Text('下一页'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
