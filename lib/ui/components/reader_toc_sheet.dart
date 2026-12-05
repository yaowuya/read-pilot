import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../application/app_controller.dart';
import '../../application/local_reading_notes.dart';
import '../../domain/book.dart';
import '../../domain/reader_settings.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'book_cover.dart';
import 'book_page_theme.dart';
import 'common.dart';

/// Both entry points use this route. Browsing, locating, sorting and leaving it
/// never add a book or move a reading anchor. Only an actual row returns one.
Future<ReadingPosition?> openBookDirectory(
  BuildContext context, {
  required AppController controller,
  required Book book,
  int? currentChapterIndex,
  String? selectionHint,
  bool confirmStart = false,
}) {
  final shelved = controller.book(book.id) != null;
  return Navigator.of(context).push<ReadingPosition>(
    MaterialPageRoute(
      settings: const RouteSettings(name: '/book/directory'),
      builder: (routeContext) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final current = controller.book(book.id) ?? (shelved ? null : book);
          final night = controller.settings.theme == ReaderTheme.dark;
          if (current == null) {
            return Scaffold(
              appBar: AppBar(),
              body: const Center(child: Text('此书已移出书架')),
            );
          }
          Future<void> select(int index, [int paragraph = 0]) async {
            if (index < 0 || index >= current.chapters.length) return;
            if (ModalRoute.of(routeContext)?.isCurrent != true) return;
            if (confirmStart && controller.book(book.id) == null) {
              final chapterTitle = controller.chapterTitleFormatter(current)(
                current.chapters[index].title,
              );
              final confirmed = await showDialog<bool>(
                context: routeContext,
                builder: (ctx) => Theme(
                  data: bookPageTheme(ctx, night: night),
                  child: AlertDialog(
                    title: const Text('开始阅读？'),
                    content: Text(
                      '将《${current.title}》加入书架，从「$chapterTitle」开始阅读。',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('继续浏览'),
                      ),
                      FilledButton(
                        key: const Key('toc-start-reading'),
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('开始阅读'),
                      ),
                    ],
                  ),
                ),
              );
              if (!routeContext.mounted ||
                  confirmed != true ||
                  ModalRoute.of(routeContext)?.isCurrent != true) {
                return;
              }
            }
            Navigator.pop(
              routeContext,
              ReadingPosition(chapterIndex: index, paragraphIndex: paragraph),
            );
          }

          return Theme(
            data: bookPageTheme(context, night: night),
            child: ReaderTocSheet(
              key: ValueKey((current.sourceId, current.url)),
              book: current,
              controller: controller,
              currentChapterIndex:
                  currentChapterIndex ?? current.position.chapterIndex,
              descending: controller.settings.tocDescending,
              bookmarks: controller.bookmarks,
              selectionHint: selectionHint,
              onOrderChanged: (descending) => controller.updateSettings(
                controller.settings.copyWith(tocDescending: descending),
              ),
              onChapterSelected: select,
              onBookmarkSelected: (bookmark) =>
                  select(bookmark.chapterIndex, bookmark.paragraphIndex),
            ),
          );
        },
      ),
    ),
  );
}

/// Full-screen directory. Display indices never leak into Book.chapters.
class ReaderTocSheet extends StatefulWidget {
  const ReaderTocSheet({
    super.key,
    required this.book,
    required this.currentChapterIndex,
    required this.descending,
    required this.onOrderChanged,
    required this.onChapterSelected,
    this.bookmarks = const [],
    this.onBookmarkSelected,
    this.controller,
    this.selectionHint,
  });
  final Book book;
  final int currentChapterIndex;
  final bool descending;
  final Future<void> Function(bool) onOrderChanged;
  final ValueChanged<int> onChapterSelected;
  final List<Bookmark> bookmarks;
  final ValueChanged<Bookmark>? onBookmarkSelected;
  final AppController? controller;
  final String? selectionHint;

  @override
  State<ReaderTocSheet> createState() => _ReaderTocSheetState();
}

class _ReaderTocSheetState extends State<ReaderTocSheet> {
  late bool _descending = widget.descending;
  final _search = TextEditingController();
  final _focus = FocusNode();
  ScrollController? _scroll;
  bool _saving = false;
  bool _catalog = true;
  String _query = '';
  List<int>? _matches;
  int? _searchRulesRevision;
  ({int? revision, String Function(Chapter) format})? _titleFormatCache;
  late int _cached = widget.book.cachedChapters;
  bool get _night => Theme.of(context).brightness == Brightness.dark;
  Color get _ink =>
      _night ? Theme.of(context).colorScheme.onSurface : AppColors.ink;
  Color get _muted => _night ? const Color(0xFFADB6C2) : AppColors.muted;
  Color get _line => _night ? Colors.white12 : AppColors.line;
  Color get _accent => _night ? const Color(0xFF8FB9FF) : AppColors.blue;
  double get _extent => (MediaQuery.textScalerOf(context).scale(14) * 1.5 + 26)
      .clamp(54.0, double.infinity);

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ReaderTocSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final book = widget.book;
    final oldBook = oldWidget.book;
    final chaptersChanged = !identical(book.chapters, oldBook.chapters);
    final titleScopeChanged =
        book.id != oldBook.id ||
        book.title != oldBook.title ||
        book.sourceId != oldBook.sourceId ||
        widget.controller != oldWidget.controller;
    if (titleScopeChanged) _titleFormatCache = null;
    if (chaptersChanged) _cached = book.cachedChapters;
    if (_query.isNotEmpty &&
        (chaptersChanged ||
            titleScopeChanged ||
            _searchRulesRevision !=
                widget.controller?.textRulesRevision(book.id))) {
      _matches = _matching(_query);
    }
    if (!_saving && widget.descending != oldWidget.descending) {
      _descending = widget.descending;
    }
  }

  String Function(Chapter)? _titleFormatter(int? revision) {
    final controller = widget.controller;
    if (controller == null) return null;
    final cached = _titleFormatCache;
    if (cached != null && cached.revision == revision) return cached.format;

    final formatTitle = controller.chapterTitleFormatter(widget.book);
    // Replaced chapters miss the cache and can be collected with their titles.
    final cleanedTitles = Expando<String>();
    String formatChapter(Chapter chapter) =>
        cleanedTitles[chapter] ??= formatTitle(chapter.title);
    _titleFormatCache = (revision: revision, format: formatChapter);
    return formatChapter;
  }

  List<int>? _matching(String query) {
    if (query.isEmpty) return null;
    final book = widget.book;
    _searchRulesRevision = widget.controller?.textRulesRevision(book.id);
    final formatTitle = _titleFormatter(_searchRulesRevision);

    bool matches(Chapter chapter) {
      if (chapter.catalogLabel.toLowerCase().contains(query)) return true;
      if (formatTitle == null) return false;
      final title = formatTitle(chapter);
      return title != chapter.title &&
          chapter.catalogLabelWithTitle(title).toLowerCase().contains(query);
    }

    return [
      for (var i = 0; i < book.chapters.length; i++)
        if (matches(book.chapters[i])) i,
    ];
  }

  void _changeQuery(String value) {
    final query = value.trim().toLowerCase();
    if (query == _query && _catalog) return;
    if (_scroll?.hasClients == true) _scroll!.jumpTo(0);
    setState(() {
      _catalog = true;
      _query = query;
      _matches = _matching(query);
    });
  }

  int get _firstRow {
    final count = widget.book.chapters.length;
    if (count == 0 || _matches != null) return 0;
    final index = widget.currentChapterIndex.clamp(0, count - 1);
    return ((_descending ? count - 1 - index : index) - 2).clamp(0, count - 1);
  }

  void _locate() {
    _focus.unfocus();
    _search.clear();
    setState(() {
      _query = '';
      _matches = null;
      _catalog = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scroll?.hasClients != true) return;
      _scroll!.jumpTo(
        (_firstRow * _extent).clamp(0, _scroll!.position.maxScrollExtent),
      );
    });
  }

  Future<void> _toggleOrder() async {
    if (_saving) return;
    final previous = _descending;
    setState(() {
      _descending = !previous;
      _saving = true;
    });
    try {
      await widget.onOrderChanged(_descending);
    } catch (error) {
      if (mounted) {
        setState(() => _descending = previous);
        showOperationError(context, errorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.controller?.settings.theme == ReaderTheme.dark
        ? AppColors.night
        : Theme.of(context).scaffoldBackgroundColor;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: appSystemBars(
        Theme.of(context).brightness,
      ).copyWith(systemNavigationBarColor: background),
      child: Scaffold(
        key: const Key('book-directory-page'),
        backgroundColor: background,
        appBar: AppBar(
          backgroundColor: background,
          foregroundColor: _ink,
          centerTitle: true,
          toolbarHeight: 55,
          elevation: 0,
          scrolledUnderElevation: 0,
          leading: BackButton(onPressed: () => Navigator.maybePop(context)),
          title: const Text('目录'),
          actions: [
            IconButton(
              tooltip: '搜索章节',
              onPressed: () {
                setState(() => _catalog = true);
                _focus.requestFocus();
              },
              icon: const Icon(DesignIcons.search, size: 21),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxHeight < 375;
              final gutter = constraints.maxWidth < 350 ? 16.0 : 25.0;
              if (constraints.maxHeight < 110) return _chapterList(gutter);
              return Column(
                children: [
                  if (!compact)
                    Padding(
                      padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 16),
                      child: _intro(),
                    ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: _searchBox(),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: _tabs(),
                  ),
                  Expanded(
                    child: _catalog
                        ? _chapterList(gutter)
                        : _bookmarkList(gutter),
                  ),
                  if (!compact)
                    Padding(
                      key: const Key('toc-note'),
                      padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 14),
                      child: Row(
                        children: [
                          Icon(DesignIcons.download, size: 13, color: _muted),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              widget.selectionHint ?? '勾选标记表示本章已缓存，可离线阅读。',
                              style: TextStyle(
                                fontSize: 10,
                                height: 1.7,
                                color: _muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _intro() => Row(
    children: [
      BookCover(
        book: widget.book,
        width: 45,
        height: 65,
        imageLoader: widget.controller?.loadBookCover,
      ),
      const SizedBox(width: 13),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.book.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: _ink,
              ),
            ),
            const SizedBox(height: 7),
            Text(
              '共 ${widget.book.chapters.length} 章 · $_cached 章已缓存',
              style: TextStyle(fontSize: 11, color: _muted),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _searchBox() => TextField(
    key: const Key('toc-search-field'),
    focusNode: _focus,
    controller: _search,
    onChanged: _changeQuery,
    style: TextStyle(fontSize: 14, color: _ink),
    textAlignVertical: TextAlignVertical.center,
    decoration: InputDecoration(
      hintText: '搜索章节名称',
      hintStyle: TextStyle(fontSize: 14, color: _muted),
      filled: true,
      fillColor: _night ? Colors.white10 : const Color(0xFFF4F5F7),
      contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      isDense: true,
      prefixIcon: Icon(DesignIcons.search, size: 18, color: _muted),
      prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 42),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(11),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(11),
        borderSide: BorderSide.none,
      ),
    ),
  );

  Widget _tabs() => Row(
    children: [
      _tab('目录', 'catalog', true),
      const SizedBox(width: 18),
      _tab('书签', 'bookmarks', false),
      const Spacer(),
      InkWell(
        key: const Key('toc-current'),
        onTap:
            !_saving &&
                widget.currentChapterIndex >= 0 &&
                widget.currentChapterIndex < widget.book.chapters.length
            ? _locate
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('当前章节', style: TextStyle(fontSize: 12, color: _muted)),
              const SizedBox(width: 4),
              Icon(DesignIcons.locateFixed, size: 14, color: _muted),
            ],
          ),
        ),
      ),
      IconButton(
        key: const Key('reader-toc-order'),
        tooltip: _descending ? '改为正序' : '改为倒序',
        isSelected: _descending,
        onPressed: _saving ? null : _toggleOrder,
        icon: Icon(DesignIcons.arrowUpDown, size: 17, color: _muted),
      ),
    ],
  );
  Widget _tab(String label, String key, bool catalog) => InkWell(
    key: Key('toc-tab-$key'),
    onTap: () {
      _focus.unfocus();
      setState(() => _catalog = catalog);
    },
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: _catalog == catalog ? _accent : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          color: _catalog == catalog ? _ink : _muted,
          fontWeight: _catalog == catalog ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    ),
  );

  Widget _chapterList(double gutter) {
    final book = widget.book;
    final chapters = book.chapters;
    final count = _matches?.length ?? chapters.length;
    if (count == 0) {
      return Center(
        child: Text(
          chapters.isEmpty ? '还没有章节' : '没有找到这个章节',
          style: TextStyle(color: _muted, fontSize: 13),
        ),
      );
    }
    final formatTitle = _titleFormatter(
      widget.controller?.textRulesRevision(book.id),
    );
    return ListView.builder(
      key: const Key('toc-chapter-list'),
      controller: _scroll ??= ScrollController(
        initialScrollOffset: _firstRow * _extent,
      ),
      itemExtent: _extent,
      itemCount: count,
      padding: EdgeInsets.symmetric(horizontal: gutter),
      itemBuilder: (context, display) {
        final offset = _descending ? count - 1 - display : display;
        final i = _matches?[offset] ?? offset;
        final chapter = chapters[i];
        final current = i == widget.currentChapterIndex;
        return DecoratedBox(
          key: ValueKey('toc-row-$i'),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: _line)),
          ),
          child: InkWell(
            key: ValueKey('toc-chapter-$i'),
            onTap: _saving ? null : () => widget.onChapterSelected(i),
            child: Row(
              children: [
                SizedBox(
                  width: MediaQuery.textScalerOf(
                    context,
                  ).scale(chapters.length >= 1000 ? 36 : 22),
                  child: Text(
                    (i + 1).toString().padLeft(2, '0'),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 10,
                      color: current ? _accent : _muted,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    chapter.catalogLabelWithTitle(
                      formatTitle?.call(chapter) ?? chapter.title,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                      color: current ? _accent : _ink,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  current
                      ? DesignIcons.audioLines
                      : chapter.isCached
                      ? DesignIcons.circleCheck
                      : DesignIcons.circle,
                  size: 17,
                  color: current ? _accent : _muted,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _bookmarkList(double gutter) {
    final items = widget.bookmarks
        .where((b) => b.bookId == widget.book.id)
        .toList();
    if (items.isEmpty) {
      return Center(
        child: Text('还没有书签', style: TextStyle(color: _muted, fontSize: 13)),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final entry = LocalNoteEntry.forBookmark(items[i], widget.book);
        final b = entry.note;
        final enabled = entry.canLocate && !_saving;
        return ListTile(
          key: ValueKey('toc-bookmark-${b.id}'),
          enabled: enabled,
          contentPadding: EdgeInsets.zero,
          leading: Icon(DesignIcons.bookmark, color: _accent, size: 17),
          title: Text(
            entry.chapterTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            b.note.isEmpty ? (b.quote.isEmpty ? '书签' : b.quote) : b.note,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: !enabled
              ? null
              : () => widget.onBookmarkSelected != null
                    ? widget.onBookmarkSelected!(b)
                    : widget.onChapterSelected(b.chapterIndex),
        );
      },
    );
  }
}
