import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/reader_settings.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'book_cover.dart';
import 'book_page_theme.dart';
import 'reader_toc_sheet.dart';
import 'book_text_rule_sheet.dart';
import 'common.dart';
import 'design.dart';
import 'reader_cache_cleanup_sheet.dart';
import 'reader_cache_sheet.dart';
import 'reading_assistant_sheet.dart';
import 'source_switch_sheet.dart';

enum _DetailAction { switchSource, refreshCover, cache, manageCache, textRules }

class BookDetails extends StatefulWidget {
  const BookDetails({
    super.key,
    required this.book,
    required this.controller,
    required this.onRead,
    this.onOpenNotes,
    this.onReadAt,
    this.searchCandidates = const [],
  });

  final Book book;
  final AppController controller;
  final ValueChanged<Book> onRead;
  final void Function(Book, ReadingPosition)? onReadAt;

  /// Alternatives already returned by the search that opened this page.
  final List<Book> searchCandidates;

  /// Receives the displayed book, including after a source change.
  final ValueChanged<Book>? onOpenNotes;

  @override
  State<BookDetails> createState() => _BookDetailsState();
}

class _BookDetailsState extends State<BookDetails> {
  final _pageKey = GlobalKey();
  String? _busyAction;
  Completer<void>? _bookActionAbort;
  bool _findingSource = false;
  bool _introExpanded = false;
  Book? _replacement;

  void _cancelBookAction() {
    final abort = _bookActionAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  @override
  void dispose() {
    _cancelBookAction();
    super.dispose();
  }

  /// 未加入书架的书换源后只存在于内存里，父级仍持有旧对象，因此这里自己记住
  /// 换源结果，否则抽屉关掉后又显示回旧书源。
  Book _resolveBook(Book? shelfBook) =>
      shelfBook ?? _replacement ?? widget.book;

  // Resolve after the async operation: the page may have left, and its local
  // night theme is below the State's own context.
  void _showError(Object error, {String title = '操作失败'}) {
    final page = _pageKey.currentContext;
    if (page == null) return;
    showOperationError(page, errorMessage(error), title: title);
  }

  Future<void> _refreshCover(Book book) async {
    if (_busyAction != null) return;
    setState(() {
      _busyAction = 'cover';
    });
    try {
      await widget.controller.refreshBookCover(book.id);
      if (mounted) showMessage(context, '封面已刷新。');
    } catch (error) {
      _showError(error, title: '刷新封面失败');
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  Future<void> _changeSource(Book book) async {
    if (_busyAction != null) return;
    final switched = await showSourceSwitcher(
      context,
      controller: widget.controller,
      book: book,
    );
    if (mounted && switched != null) {
      setState(() => _replacement = switched);
      showSourceSwitchSuccess(
        context,
        switched.sourceLabel,
        onCorrect: () => _showToc(switched, correct: true),
      );
    }
  }

  void _cacheChapters(BuildContext context, Book book) {
    if (_busyAction != null || book.chapters.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (_) =>
          ReaderCacheSheet(controller: widget.controller, book: book),
    );
  }

  void _manageCache(BuildContext context, Book book) {
    if (_busyAction != null || book.cachedChapters == 0) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (_) =>
          ReaderCacheCleanupSheet(controller: widget.controller, book: book),
    );
  }

  void _manageTextRules(BuildContext context, Book book) {
    if (_busyAction != null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (_) =>
          BookTextRuleSheet(controller: widget.controller, book: book),
    );
  }

  Future<void> _showToc(Book book, {bool correct = false}) async {
    if (_busyAction != null) return;
    setState(() {
      _busyAction = 'directory';
    });
    try {
      final preview = await widget.controller.previewBook(book);
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
      final shelved = widget.controller.book(preview.id) != null;
      if (!shelved) _replacement = preview;
      final position = await openBookDirectory(
        context,
        controller: widget.controller,
        book: preview,
        confirmStart: !shelved && !correct,
        selectionHint: correct
            ? '选择章节或书签以修正进度。'
            : shelved
            ? null
            : '仅预览目录。选择章节后加入书架并开始阅读。',
      );
      if (!mounted || position == null) return;
      final live = widget.controller.book(preview.id) ?? preview;
      if (correct) {
        if (shelved) {
          await widget.controller.savePosition(
            live.id,
            position,
            finished: false,
          );
        } else {
          _replacement = live.copyWith(position: position);
        }
        if (mounted) showMessage(context, '阅读位置已修正。');
      } else {
        _busyAction = null;
        await _read(live, position: position);
      }
    } catch (error) {
      _showError(error);
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  Future<void> _read(Book book, {ReadingPosition? position}) =>
      _openOrAdd(book, read: true, position: position);

  Future<void> _openOrAdd(
    Book book, {
    required bool read,
    ReadingPosition? position,
  }) async {
    if (_busyAction != null) return;
    final abort = _bookActionAbort = Completer<void>();
    setState(() => _busyAction = read ? 'read' : 'shelf');
    bool active() =>
        mounted &&
        !abort.isCompleted &&
        ModalRoute.of(context)?.isCurrent != false;
    try {
      final result = await widget.controller.addBookFromDetails(
        book,
        read: read,
        position: position,
        searchCandidates: widget.searchCandidates,
        abortTrigger: abort.future,
        onFindingSource: () {
          if (active()) setState(() => _findingSource = true);
        },
        onSavingSource: () {
          // Once a verified replacement is being saved, Stop no longer guards
          // the write; the controller rolls the write back if it is cancelled.
          if (active()) setState(() => _findingSource = false);
        },
      );
      if (!active() || result == null) return;
      final (book: added, position: anchor) = result;
      if (read) {
        await _enterReader(added, anchor);
      } else {
        setState(() => _replacement = added);
        final page = _pageKey.currentContext;
        if (page != null && page.mounted) {
          showMessage(page, '《${added.title}》已加入书架。');
        }
      }
    } on NoReadableSourceException catch (error) {
      if (active()) _offerManualSwitch(book, error.message);
    } catch (error) {
      if (active()) _showError(error, title: read ? '操作失败' : '加入书架失败');
    } finally {
      _bookActionAbort = null;
      if (mounted) {
        setState(() {
          _busyAction = null;
          _findingSource = false;
        });
      }
    }
  }

  Future<void> _enterReader(Book added, ReadingPosition? position) async {
    final readAt = widget.onReadAt;
    if (position != null && readAt == null) {
      await widget.controller.savePosition(added.id, position, finished: false);
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    Navigator.pop(context);
    if (position != null && readAt != null) {
      readAt(added, position);
    } else {
      widget.onRead(widget.controller.book(added.id) ?? added);
    }
  }

  void _offerManualSwitch(Book book, String message) {
    final page = _pageKey.currentContext;
    if (page == null) return;
    ScaffoldMessenger.of(page).showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: '手动换源',
          onPressed: () {
            if (mounted && ModalRoute.of(context)?.isCurrent != false) {
              unawaited(_changeSource(book));
            }
          },
        ),
      ),
    );
  }

  /// 设计稿把换源、刷新封面、缓存与正文替换收进「更多」，书封旁不再堆按钮。
  Widget _moreMenu(BuildContext context, Book book, Book? shelfBook) {
    final entries = <_DetailAction>[
      // 换源对网络书一律可用：还没加入书架的搜索结果也能先换源再决定是否上架。
      if (book.isRemote) _DetailAction.switchSource,
      if (shelfBook != null) ...[
        if (book.isRemote) ...[
          _DetailAction.refreshCover,
          // 本地书的段落就是正文本身，清缓存等于删正文，所以只对网络书开放。
          if (book.chapters.isNotEmpty) _DetailAction.cache,
          if (book.cachedChapters > 0) _DetailAction.manageCache,
        ],
        _DetailAction.textRules,
      ],
    ];
    if (entries.isEmpty) return const SizedBox.shrink();
    return PopupMenuButton<_DetailAction>(
      key: const Key('book-more'),
      tooltip: '更多操作',
      enabled: _busyAction == null,
      onSelected: (action) => switch (action) {
        _DetailAction.switchSource => _changeSource(book),
        _DetailAction.refreshCover => _refreshCover(book),
        _DetailAction.cache => _cacheChapters(context, book),
        _DetailAction.manageCache => _manageCache(context, book),
        _DetailAction.textRules => _manageTextRules(context, book),
      },
      itemBuilder: (_) => [
        for (final action in entries)
          PopupMenuItem<_DetailAction>(
            key: Key(_actionKey(action)),
            value: action,
            child: Row(
              children: [
                Builder(
                  builder: (context) => Icon(
                    _actionIcon(action),
                    size: 18,
                    color: context.appColors.muted,
                  ),
                ),
                const SizedBox(width: 10),
                Text(_actionLabel(action)),
              ],
            ),
          ),
      ],
      icon: Icon(DesignIcons.ellipsis, color: context.appColors.ink, size: 22),
    );
  }

  String _actionKey(_DetailAction action) => switch (action) {
    _DetailAction.switchSource => 'book-change-source',
    _DetailAction.refreshCover => 'book-refresh-cover',
    _DetailAction.cache => 'book-cache-chapters',
    _DetailAction.manageCache => 'book-manage-cache',
    _DetailAction.textRules => 'book-text-rules',
  };

  IconData _actionIcon(_DetailAction action) => switch (action) {
    _DetailAction.switchSource => DesignIcons.refresh,
    _DetailAction.refreshCover => DesignIcons.scanSearch,
    _DetailAction.cache => DesignIcons.download,
    _DetailAction.manageCache => DesignIcons.hardDrive,
    _DetailAction.textRules => DesignIcons.eraser,
  };

  String _actionLabel(_DetailAction action) => switch (action) {
    _DetailAction.switchSource => '换源',
    _DetailAction.refreshCover => '刷新封面',
    _DetailAction.cache => '缓存章节',
    _DetailAction.manageCache => '管理缓存',
    _DetailAction.textRules => '正文替换',
  };

  Widget _hero(BuildContext context, Book book) => Row(
    children: [
      BookCover(
        book: book,
        imageLoader: widget.controller.loadBookCover,
        width: 107,
        height: 157,
      ),
      const SizedBox(width: 23),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              book.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 23,
                height: 1.4,
                fontWeight: FontWeight.w600,
                color: context.appColors.ink,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              book.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: context.appTone(
                  const Color(0xFF777F8C),
                  context.appColors.muted,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${book.category} · ${book.isExcerpt ? '公版节选' : '文字阅读'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                color: context.appTone(
                  const Color(0xFF9CA4AF),
                  context.appColors.muted,
                ),
              ),
            ),
            if (book.updatedAt.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '更新：${book.updatedAt}',
                key: const Key('book-updated-at'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: context.appTone(
                    const Color(0xFF777F8C),
                    context.appColors.muted,
                  ),
                ),
              ),
            ],
            if (book.wordCount.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '字数：${book.wordCount}',
                key: const Key('book-word-count'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: context.appTone(
                    const Color(0xFF777F8C),
                    context.appColors.muted,
                  ),
                ),
              ),
            ],
            if (book.displayedLatestChapter.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '最新：${book.displayedLatestChapter}',
                key: const Key('book-latest-chapter'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: context.appTone(
                    const Color(0xFF777F8C),
                    context.appColors.muted,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 13),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: context.appTone(
                  const Color(0xFFF1F2F5),
                  context.appColors.panel,
                ),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    book.isRemote ? DesignIcons.globe : DesignIcons.fileText,
                    size: 12,
                    color: context.appTone(
                      const Color(0xFF777F8C),
                      context.appColors.muted,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      book.sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: context.appTone(
                          const Color(0xFF777F8C),
                          context.appColors.muted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _metrics(BuildContext context, Book book) => Container(
    margin: const EdgeInsets.only(top: 23),
    padding: const EdgeInsets.symmetric(vertical: 18),
    decoration: BoxDecoration(
      border: Border(
        top: BorderSide(color: context.appColors.line),
        bottom: BorderSide(color: context.appColors.line),
      ),
    ),
    child: Row(
      children: [
        _DetailMetric(
          value: book.chapters.isEmpty ? '待加载' : '${book.chapters.length} 章',
          label: book.isRemote ? '在线目录' : '本地正文',
        ),
        _DetailMetric(
          value: '${(book.progress * 100).round()}%',
          label: '阅读进度',
        ),
        _DetailMetric(
          value: book.chapters.isEmpty
              ? '待加载'
              : book
                    .chapters[book.position.chapterIndex.clamp(
                      0,
                      book.chapters.length - 1,
                    )]
                    .isCached
              ? '已就绪'
              : '待缓存',
          label: '正文状态',
        ),
      ],
    ),
  );

  Widget _intro(BuildContext context, Book book) {
    final intro = bookIntroText(book.description);
    final text = intro.isEmpty ? '书源未提供简介。添加后会按需加载目录与正文。' : intro;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 10),
          child: Text(
            '关于这本书',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: context.appColors.ink,
            ),
          ),
        ),
        Text(
          text,
          key: const Key('book-intro'),
          maxLines: _introExpanded ? null : 4,
          overflow: _introExpanded ? null : TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            height: 2,
            color: context.appTone(
              const Color(0xFF777F8C),
              context.appColors.muted,
            ),
          ),
        ),
        TextButton(
          key: const Key('book-intro-toggle'),
          onPressed: () => setState(() => _introExpanded = !_introExpanded),
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: const Size(0, 36),
            foregroundColor: context.appTone(
              const Color(0xFF99A2B0),
              context.appColors.muted,
            ),
            textStyle: const TextStyle(fontFamily: 'NotoSansSC', fontSize: 11),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_introExpanded ? '收起' : '展开简介'),
              Icon(
                _introExpanded
                    ? DesignIcons.chevronUp
                    : DesignIcons.chevronDown,
                size: 15,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _rows(Book book) {
    final notes = widget.controller.bookmarks
        .where((note) => note.bookId == book.id)
        .length;
    return Column(
      children: [
        ListRow(
          key: const Key('book-toc-row'),
          icon: DesignIcons.list,
          title: '目录',
          onTap: _busyAction == null ? () => _showToc(book) : null,
          subtitle: _busyAction == 'directory'
              ? '正在加载目录…'
              : book.chapters.isEmpty
              ? '查看章节目录'
              : '共 ${book.chapters.length} 章 · ${book.cachedChapters} 章已缓存',
        ),
        ListRow(
          key: const Key('book-notes-row'),
          icon: DesignIcons.notebookPen,
          title: '我的笔记',
          subtitle: '$notes 条想法与划线',
          onTap: _busyAction != null || widget.onOpenNotes == null
              ? null
              : () => widget.onOpenNotes!(book),
        ),
      ],
    );
  }

  /// 设计稿的「读之前，先认识这本书」入口。导读只用本机已有信息——简介、章数、
  /// 已读章数与笔记条数——所以打开的是一个本地回顾面板，不连模型。
  Widget _assistantEntry(BuildContext context, Book book, Book? shelfBook) {
    final live = shelfBook ?? book;
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Material(
        color: context.appTone(
          const Color(0xFFF0F5FD),
          context.appColors.softBlue,
        ),
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          key: const Key('book-ai-entry'),
          borderRadius: BorderRadius.circular(9),
          onTap: () => _openAssistant(context, live),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
            child: Row(
              children: [
                Icon(
                  DesignIcons.sparkles,
                  size: 20,
                  color: context.appTone(
                    const Color(0xFF6A93CC),
                    context.appColors.blue,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '读之前，先认识这本书',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: context.appTone(
                            const Color(0xFF4872AB),
                            context.appColors.blue,
                          ),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        '从已缓存的正文出发，回顾阅读位置',
                        style: TextStyle(
                          fontSize: 10,
                          color: context.appTone(
                            const Color(0xFF91A4C0),
                            context.appColors.muted,
                          ),
                          height: 1.7,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  DesignIcons.chevronRight,
                  size: 17,
                  color: context.appTone(
                    const Color(0xFFB0BECE),
                    context.appColors.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openAssistant(BuildContext context, Book book) async {
    if (_busyAction != null || !widget.controller.settings.assistantEnabled) {
      return;
    }
    final position = book.position;
    var openReference = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      barrierColor: const Color(0x3D141B26),
      constraints: const BoxConstraints(maxWidth: 620),
      builder: (_) => ReadingAssistantSheet.forAnchor(
        controller: widget.controller,
        book: book,
        chapterIndex: position.chapterIndex,
        paragraphIndex: position.paragraphIndex,
        recap: true,
        onOpenReference: () => openReference = true,
      ),
    );
    if (mounted && openReference) await _read(book, position: position);
  }

  Widget _sourceNote(BuildContext context, Book book) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          DesignIcons.info,
          size: 13,
          color: context.appTone(
            const Color(0xFFA7ADB7),
            context.appColors.muted,
          ),
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            book.provenance,
            style: TextStyle(
              fontSize: 10,
              height: 1.7,
              color: context.appTone(
                const Color(0xFFA7ADB7),
                context.appColors.muted,
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _sourceRecoveryProgress() => Padding(
    padding: const EdgeInsets.fromLTRB(24, 8, 12, 0),
    child: Row(
      children: [
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('正在查找可用书源…'),
              SizedBox(height: 4),
              LinearProgressIndicator(minHeight: 2),
            ],
          ),
        ),
        TextButton(
          key: const Key('book-cancel-source-search'),
          onPressed: _cancelBookAction,
          child: const Text('停止'),
        ),
      ],
    ),
  );

  Widget _bottomBar(BuildContext context, Book book, Book? shelfBook) =>
      Container(
        padding: EdgeInsets.fromLTRB(
          MediaQuery.sizeOf(context).width < 360 ? 12 : 24,
          12,
          MediaQuery.sizeOf(context).width < 360 ? 12 : 24,
          16,
        ),
        decoration: BoxDecoration(
          color: context.appColors.surface,
          border: Border(top: BorderSide(color: context.appColors.line)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: (MediaQuery.sizeOf(context).width * .34).clamp(94, 126),
              height: 48,
              child: OutlinedButton.icon(
                key: const Key('book-add-shelf'),
                onPressed: _busyAction == null && shelfBook == null
                    ? () => _openOrAdd(book, read: false)
                    : null,
                icon: Icon(
                  shelfBook == null ? DesignIcons.plus : DesignIcons.check,
                  size: 17,
                ),
                label: Text(shelfBook == null ? '加入书架' : '已在书架'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  foregroundColor: context.appTone(
                    const Color(0xFF54749D),
                    context.appColors.blue,
                  ),
                  side: BorderSide.none,
                  backgroundColor: context.appTone(
                    const Color(0xFFF2F5FA),
                    context.appColors.panel,
                  ),
                  textStyle: const TextStyle(
                    fontFamily: 'NotoSansSC',
                    fontSize: 13,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.button),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 48,
                child: FilledButton.icon(
                  key: const Key('book-read'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  onPressed: _busyAction == null ? () => _read(book) : null,
                  icon: _busyAction == 'read' && !_findingSource
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(DesignIcons.bookOpen, size: 18),
                  label: Text(
                    _busyAction == 'read' && !_findingSource
                        ? '正在打开…'
                        : book.hasStarted && !book.finished
                        ? '继续阅读'
                        : '开始阅读',
                  ),
                ),
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final shelfBook = widget.controller.book(
        (_replacement ?? widget.book).id,
      );
      final book = _resolveBook(shelfBook);
      final page = Builder(
        key: _pageKey,
        builder: (context) => Scaffold(
          key: const Key('book-details-page'),
          backgroundColor: context.appColors.surface,
          appBar: AppTopBar(
            onBack: () => Navigator.maybePop(context),
            actions: [_moreMenu(context, book, shelfBook)],
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(25, 14, 25, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _hero(context, book),
                  _metrics(context, book),
                  if (widget.controller.settings.assistantEnabled)
                    _assistantEntry(context, book, shelfBook),
                  _intro(context, book),
                  _rows(book),
                  if (book.provenance.isNotEmpty) _sourceNote(context, book),
                ],
              ),
            ),
          ),
          bottomNavigationBar: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_findingSource) _sourceRecoveryProgress(),
                _bottomBar(context, book, shelfBook),
              ],
            ),
          ),
        ),
      );
      // Avoid capturing a snapshot of the system theme in sheets and menus.
      // Only an explicit night reader preference needs a local theme.
      return PopScope<void>(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) _cancelBookAction();
        },
        child: widget.controller.settings.theme == ReaderTheme.dark
            ? Theme(data: bookPageTheme(context, night: true), child: page)
            : page,
      );
    },
  );
}

class _DetailMetric extends StatelessWidget {
  const _DetailMetric({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w500,
            color: context.appColors.ink,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 10,
            color: context.appTone(
              const Color(0xFF929AA5),
              context.appColors.muted,
            ),
          ),
        ),
      ],
    ),
  );
}
