import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/app_repository.dart';
import '../data/sample_catalog.dart';
import '../domain/batch_source_change.dart';
import '../domain/book.dart';
import '../domain/book_source.dart';
import '../domain/change_source_settings.dart';
import '../domain/explore_kind.dart';
import '../domain/reader_settings.dart';
import '../domain/reader_style_preset.dart';
import '../domain/reader_mark.dart';
import '../domain/reading_activity.dart';
import '../domain/shelf_group.dart';
import '../domain/source_check_settings.dart';
import '../domain/source_list_sort.dart';
import '../domain/source_health.dart';
import '../domain/source_health_history.dart';
import '../domain/source_import.dart';
import '../domain/source_switch.dart';
import '../domain/source_switch_candidate.dart';
import '../services/book_text_rules.dart';
import '../services/epub_importer.dart';
import '../services/download_network.dart';
import '../services/local_backup.dart';
import '../services/source_engine.dart';
import '../services/source_health_check.dart';
import '../services/source_import_service.dart';
import '../services/source_runtime/source_search_scheduler.dart';
import '../services/txt_importer.dart';

typedef LocalImportFile = ({Uint8List bytes, String fileName});
typedef _ChapterLoadKey = (
  Object binding,
  int index,
  String chapterId,
  String? url,
);

/// New-book source recovery exhausted its available candidates.
final class NoReadableSourceException extends SourceException {
  const NoReadableSourceException() : super('没有找到可用书源。');
}

class AppController extends ChangeNotifier {
  AppController(
    this.repository,
    this.engine, {
    SourceImportService? sourceImportService,
    SourceSearchScheduler? sourceSearchScheduler,
    DateTime Function()? sourceCheckClock,
  }) : sourceImportService = sourceImportService ?? SourceImportService(),
       _sourceSearchScheduler =
           sourceSearchScheduler ?? const SourceSearchScheduler(),
       _sourceCheckClock = sourceCheckClock ?? DateTime.now;

  final AppRepository repository;
  final SourceEngine engine;
  final SourceImportService sourceImportService;
  final SourceSearchScheduler _sourceSearchScheduler;
  final DateTime Function() _sourceCheckClock;

  static const maxScheduledSourceChecks = 16;
  static const _healthScheduler = SourceSearchScheduler(maxConcurrent: 4);
  // Catalog + first-chapter reads decorate an already-visible row. They parse
  // on the UI isolate, so only a few run at once while the list is being
  // scrolled; a busy search must not queue a thousand throttled catalog reads.
  static const _sourceCandidateMetadataConcurrency = 3;

  /// Coalesces a burst of streamed candidate snapshots into one sheet rebuild.
  static const _candidateUpdateInterval = Duration(milliseconds: 150);
  List<Book> _books = [];
  List<ShelfGroup> _shelfGroups = [];
  List<BookSource> _sources = [];
  List<Bookmark> _bookmarks = [];
  List<ReaderMark> _readerMarks = [];
  List<ReaderStylePreset> _readerStylePresets = [];
  List<ReadingActivity> _readingActivities = [];
  Map<String, List<BookTextRule>> _textRules = {};
  List<GlobalTextRule> _globalTextRules = const [];
  int _globalTextRulesRevision = 0;
  final _textRulesRevisions = <String, int>{};
  ReaderSettings _settings = const ReaderSettings();
  ChangeSourceSettings _changeSourceSettings = const ChangeSourceSettings();
  SourceListSort _sourceListSort = SourceListSort.manual;
  bool _sourceListGroupByDomain = false;
  SourceCheckSettings _sourceCheckSettings = const SourceCheckSettings();
  List<SourceHealthHistoryEntry> _sourceHealthHistory = const [];
  final _activeSourceChecks = <String, Completer<void>>{};
  SourceHealthBatchProgress? _sourceHealthBatch;
  Completer<void>? _sourceHealthBatchAbort;
  SourceCheckSchedule? _sourceCheckSchedule;
  Timer? _sourceCheckTimer;
  // A shelf ID/TOC may be reused after deletion or a round-trip source switch.
  // Its old in-flight loads must neither be joined nor committed to the new book.
  final _chapterBindings = <String, Object>{};
  final _chapterLoads = <_ChapterLoadKey, Future<Chapter>>{};
  final _cacheClears = <String>{};
  bool _disposed = false;

  List<Book> get books => List.unmodifiable(_books);
  List<ShelfGroup> get shelfGroups => List.unmodifiable(_shelfGroups);
  List<BookSource> get sources => List.unmodifiable(_sources);
  List<SourceExploreCategory> get exploreCategories {
    final categories = <SourceExploreCategory>[];
    final seenIds = <String>{};
    for (final source in _sources.where((source) => source.enabled)) {
      for (final entry in source.exploreEntries) {
        // The discover page keys each category chip by [SourceExploreCategory.id];
        // duplicate ids would crash its Wrap with "Duplicate keys found".
        if (!seenIds.add('${source.id}::${entry.title}::${entry.url}')) {
          continue;
        }
        categories.add(SourceExploreCategory(source, entry));
        if (categories.length == 500) return List.unmodifiable(categories);
      }
    }
    return List.unmodifiable(categories);
  }

  List<Bookmark> get bookmarks => List.unmodifiable(_bookmarks);

  /// Statistics count the same two local record types as the notes list,
  /// without resolving every annotation against a potentially long chapter.
  Iterable<DateTime> get noteDates sync* {
    yield* _bookmarks.map((note) => note.createdAt);
    final ids = _books.map((book) => book.id).toSet();
    for (final mark in _readerMarks) {
      if (ids.contains(mark.bookId)) yield mark.createdAt;
    }
  }

  List<ReadingActivity> get readingActivities =>
      List.unmodifiable(_readingActivities);
  ReaderSettings get settings => _settings;
  List<ReaderStylePreset> get readerStylePresets =>
      List.unmodifiable(_readerStylePresets);

  List<ReaderMark> readerMarks(String bookId) =>
      List.unmodifiable(_readerMarks.where((mark) => mark.bookId == bookId));

  ReaderMarkLocation? readerMarkLocation(ReaderMark mark) {
    final current = book(mark.bookId);
    if (current == null || current.sourceId != mark.sourceId) return null;
    final chapterIndex = current.chapters.indexWhere(
      (chapter) => chapter.id == mark.chapterId,
    );
    if (chapterIndex < 0) return null;
    final chapter = current.chapters[chapterIndex];
    if (mark.paragraphIndex < 0 ||
        mark.paragraphIndex >= chapter.paragraphs.length) {
      return null;
    }
    final paragraph = chapter.paragraphs[mark.paragraphIndex];
    if (ReaderMark.fingerprint(paragraph) != mark.paragraphFingerprint) {
      return null;
    }
    final selectedText = mark.selectedText;
    if (selectedText != null &&
        !ReaderMark.hasUniqueOccurrence(paragraph, selectedText)) {
      return null;
    }
    return ReaderMarkLocation(
      chapterIndex: chapterIndex,
      chapterTitle: chapter.title,
      paragraphIndex: mark.paragraphIndex,
      paragraph: paragraph,
    );
  }

  ReaderMark? readerMarkAt(
    String bookId,
    int chapterIndex,
    int paragraphIndex,
    String rawParagraph,
  ) {
    final current = book(bookId);
    if (current == null ||
        chapterIndex < 0 ||
        chapterIndex >= current.chapters.length ||
        paragraphIndex < 0 ||
        paragraphIndex >= current.chapters[chapterIndex].paragraphs.length) {
      return null;
    }
    final chapter = current.chapters[chapterIndex];
    final fingerprint = ReaderMark.fingerprint(rawParagraph);
    for (final mark in _readerMarks) {
      if (mark.bookId == bookId &&
          mark.sourceId == current.sourceId &&
          mark.chapterId == chapter.id &&
          mark.paragraphIndex == paragraphIndex &&
          mark.paragraphFingerprint == fingerprint &&
          mark.selectedText == null) {
        return mark;
      }
    }
    return null;
  }

  List<ReaderMark> readerRangeMarksAt(
    String bookId,
    int chapterIndex,
    int paragraphIndex,
    String rawParagraph,
  ) {
    final current = book(bookId);
    if (current == null ||
        chapterIndex < 0 ||
        chapterIndex >= current.chapters.length ||
        paragraphIndex < 0 ||
        paragraphIndex >= current.chapters[chapterIndex].paragraphs.length) {
      return const [];
    }
    final chapter = current.chapters[chapterIndex];
    final paragraph = chapter.paragraphs[paragraphIndex];
    if (paragraph != rawParagraph) return const [];
    final fingerprint = ReaderMark.fingerprint(paragraph);
    return List.unmodifiable(
      _readerMarks.where(
        (mark) =>
            mark.bookId == bookId &&
            mark.sourceId == current.sourceId &&
            mark.chapterId == chapter.id &&
            mark.paragraphIndex == paragraphIndex &&
            mark.paragraphFingerprint == fingerprint &&
            mark.selectedText != null &&
            ReaderMark.hasUniqueOccurrence(paragraph, mark.selectedText!),
      ),
    );
  }

  List<BookTextRule> textRules(String bookId) =>
      List<BookTextRule>.unmodifiable(_textRules[bookId] ?? const []);

  List<GlobalTextRule> get globalTextRules => _globalTextRules;

  /// The global list runs first, then book-specific rules. Neither layer
  /// modifies the original chapters or the saved reading anchors.
  List<BookTextRule> effectiveTextRules(String bookId) {
    if (!_settings.cleanText) return const [];
    final current = _globalTextRules.isEmpty ? null : book(bookId);
    final local = _textRules[bookId] ?? const <BookTextRule>[];
    return List.unmodifiable([
      if (current != null)
        for (final rule in _globalTextRules)
          if (rule.enabled && rule.scopeContent && rule.appliesTo(current))
            rule,
      ...local.where((rule) => rule.enabled),
    ]);
  }

  /// Resolve scope once for a book. The formatter transforms only display
  /// titles, so it never changes catalog identity or reading anchors.
  String Function(String) chapterTitleFormatter(Book book) {
    final rules = _settings.cleanText
        ? _globalTextRules
              .where(
                (rule) =>
                    rule.enabled && rule.scopeTitle && rule.appliesTo(book),
              )
              .toList()
        : const <GlobalTextRule>[];
    if (rules.isEmpty) return (title) => title;
    return (title) => BookTextRules.apply(
      title,
      rules,
      outputLimit: 4096,
      keepNonBlank: true,
    );
  }

  /// 净化关闭时布局来自原文，不可重用净化版的分页结果。
  int textRulesRevision(String bookId) => _settings.cleanText
      ? (_textRulesRevisions[bookId] ?? 0) + _globalTextRulesRevision
      : -1;

  /// 仅改变显示结果，保留原始段落、标注锚点与已保存的规则。
  String displayParagraph(String bookId, String raw) =>
      BookTextRules.apply(raw, effectiveTextRules(bookId));

  Book? book(String id) {
    for (final item in _books) {
      if (item.id == id) return item;
    }
    return null;
  }

  Book? get recentBook {
    final opened = _books.where((book) => book.hasStarted).toList()
      ..sort((a, b) => b.lastOpenedAt!.compareTo(a.lastOpenedAt!));
    return opened.isNotEmpty ? opened.first : _books.firstOrNull;
  }

  /// Loads the bundled offline books only for an explicit sample action.
  Future<List<Book>> loadCatalog() => loadSampleCatalog();

  bool _firstInitialization = true;
  bool _needsLibraryChoice = false;
  bool _restReady = false;
  Future<void>? _restInFlight;
  bool get needsLibraryChoice => _needsLibraryChoice;

  Future<void> chooseInitialLibrary({required bool withExamples}) async {
    if (!_needsLibraryChoice) return;
    await repository.chooseInitialLibrary(
      withExamples ? (await loadCatalog()).take(3) : const <Book>[],
    );
    _books = await repository.books();
    _needsLibraryChoice = false;
    _notify();
  }

  /// 装完书架数据和其余本地数据后才返回。启动路径用 [initializeShelf]。
  Future<void> initialize({bool deferLibraryChoice = false}) async {
    await initializeShelf(deferLibraryChoice: deferLibraryChoice);
    await ensureLibraryRest();
  }

  /// 只装入书架首屏要用的库选择、书籍、分组和阅读设置。
  ///
  /// 书源、净化规则、书签、标注、足迹和预设留在 [ensureLibraryRest]。
  /// 书架阶段仍会读完整本书记录，包括已缓存的章节正文。
  ///
  /// fp-debt: 正文仍放在书籍记录里，打开数据库时就会进内存。本次只把书架
  /// 用不到的数据移出首屏。上限：书籍记录仍含章节正文。触发：这样改完后
  /// 启动仍然明显变长，且库里已有缓存章节。升级：正文另存，书架只保留
  /// 章节标题和段落数。
  Future<void> initializeShelf({bool deferLibraryChoice = false}) async {
    final firstOpen = _firstInitialization;
    _firstInitialization = false;
    await repository.initialize(deferLibraryChoice: deferLibraryChoice);
    _needsLibraryChoice = !await repository.hasLibraryChoice();
    // A new controller already has the empty-store defaults. Do not use the
    // absence of a seed alone: restored/legacy records still need hydration.
    if (firstOpen && _needsLibraryChoice && repository.isEmpty) {
      _restReady = true;
      _notify();
      return;
    }
    _books = await repository.books();
    _chapterBindings.clear();
    _shelfGroups = await repository.shelfGroups();
    _settings = await repository.settings();
    _notify();
  }

  Completer<void>? _previewGate;

  /// 用上次写下的书架摘要先显示首屏。本地库还在打开时，阅读入口会等待 [finishShelfPreview]。
  void adoptShelfPreview(List<Book> books) {
    _books = books;
    _needsLibraryChoice = false;
    _previewGate = Completer<void>();
    _notify();
  }

  /// 本地库已经换上之后，再装入真实书架。
  Future<void> finishShelfPreview() async {
    final gate = _previewGate;
    try {
      await initializeShelf(deferLibraryChoice: true);
      if (gate != null && !gate.isCompleted) gate.complete();
    } catch (error, stack) {
      if (gate != null && !gate.isCompleted) gate.completeError(error, stack);
      rethrow;
    }
  }

  void failShelfPreview(Object error, StackTrace stack) {
    final gate = _previewGate;
    if (gate != null && !gate.isCompleted) gate.completeError(error, stack);
  }

  /// 装入书架首屏不需要的本地数据。重复调用等待同一次加载，失败后可以再试。
  ///
  /// 完成前，书源、规则、书签、标注和足迹仍是空的，不能当成用户没有这些数据。
  Future<void> ensureLibraryRest() {
    final gate = _previewGate;
    if (gate != null) return gate.future.then((_) => _startLibraryRest());
    return _startLibraryRest();
  }

  Future<void> _startLibraryRest() {
    if (_restReady) return Future<void>.value();
    final current = _restInFlight;
    if (current != null) return current;
    final run = _loadLibraryRest();
    _restInFlight = run;
    return run;
  }

  Future<void> _loadLibraryRest() async {
    try {
      final loadedRules = Map.of(await repository.allTextRules());
      _textRulesRevisions.updateAll((_, revision) => revision + 1);
      for (final id in loadedRules.keys) {
        _textRulesRevisions.putIfAbsent(id, () => 1);
      }
      _textRules = loadedRules;
      _sources = await repository.sources();
      _globalTextRules = await repository.globalTextRules();
      _globalTextRulesRevision++;
      _bookmarks = await repository.bookmarks();
      _readerMarks = await repository.readerMarks();
      _readingActivities = await repository.readingActivities();
      _changeSourceSettings = await repository.changeSourceSettings();
      _sourceListSort = await repository.sourceListSort();
      _sourceListGroupByDomain = await repository.sourceListGroupByDomain();
      _sourceCheckSettings = await repository.sourceCheckSettings();
      _sourceCheckSchedule = await repository.sourceCheckSchedule();
      _sourceHealthHistory = await repository.sourceHealthHistory();
      _readerStylePresets = await repository.readerStylePresets();
      if (_disposed) return;
      _restReady = true;
      _armSourceCheckTimer();
      _notify();
    } catch (error) {
      _restInFlight = null;
      rethrow;
    }
  }

  /// Resolves a directory without adding the book or moving reading progress.
  Future<Book> previewBook(Book candidate) async {
    final existing = book(candidate.id);
    if (existing != null) return existing;
    if (candidate.isRemote && candidate.chapters.isEmpty) {
      await ensureLibraryRest();
      return engine.loadBook(_source(candidate.sourceId!), candidate);
    }
    return candidate;
  }

  Future<Book> addBook(Book candidate) async {
    final loaded = await previewBook(candidate);
    final existing = book(loaded.id);
    if (existing != null) return existing;
    final added = loaded.copyWith(addedAt: DateTime.now());
    await repository.saveBook(added);
    _books = [..._books.where((book) => book.id != added.id), added];
    _notify();
    return added;
  }

  /// Prepares a new remote book before saving it from Details. On a source
  /// rule failure, try other verified editions of the same title and author.
  /// Cancellation before the shelf write leaves the shelf untouched; a write
  /// already in flight is rolled back if it created the record.
  Future<({Book book, ReadingPosition? position})?> addBookFromDetails(
    Book candidate, {
    required bool read,
    ReadingPosition? position,
    List<Book> searchCandidates = const [],
    Future<void>? abortTrigger,
    VoidCallback? onFindingSource,
    VoidCallback? onSavingSource,
  }) async {
    if (!candidate.isRemote || book(candidate.id) != null) {
      return (book: await addBook(candidate), position: position);
    }
    var cancelled = false;
    abortTrigger?.then(
      (_) => cancelled = true,
      onError: (_) => cancelled = true,
    );
    await ensureLibraryRest();
    if (cancelled || _disposed) return null;

    var catalog = candidate;
    Book? selected;
    Future<void> recover() async {
      onFindingSource?.call();
      final alternative = await _findReadableAlternative(
        catalog.copyWith(title: candidate.title, author: candidate.author),
        position ?? catalog.position,
        searchCandidates,
        abortTrigger: abortTrigger,
      );
      if (cancelled || _disposed) return;
      if (alternative == null) throw const NoReadableSourceException();
      selected = alternative;
    }

    try {
      catalog = await _initialCatalog(candidate, abortTrigger: abortTrigger);
      selected = read
          ? await _loadInitialChapter(
              catalog,
              position ?? catalog.position,
              abortTrigger: abortTrigger,
            )
          : catalog;
    } on SourceException catch (error) {
      if (cancelled || _disposed) return null;
      if (error.kind != SourceFailureKind.unreadable) rethrow;
      await recover();
    } on FormatException {
      // Source rule parsing that the engine did not wrap still means this
      // edition cannot be read; try the same-book alternatives.
      if (cancelled || _disposed) return null;
      await recover();
    }

    if (cancelled || _disposed) return null;
    final chosen = selected;
    if (chosen == null) return null;
    // A second action may have shelved the original while we were reading.
    final existing = book(candidate.id);
    if (existing != null) return (book: existing, position: position);
    final switched = chosen.sourceId != candidate.sourceId;
    if (switched && !_isEnabledTextSource(chosen.sourceId)) {
      throw const NoReadableSourceException();
    }
    final created = book(chosen.id) == null;
    onSavingSource?.call();
    final added = await addBook(chosen);
    if (cancelled || _disposed) {
      if (created) {
        try {
          await removeBook(added.id);
        } catch (_) {
          // Cancellation is best-effort; a failed cleanup must not mask it.
        }
      }
      return null;
    }
    // addBook may return an existing record. A manually rebound shelf ID
    // does not identify the source and book URL we just validated.
    if (switched && !_sameSourceEdition(added, chosen)) {
      throw const NoReadableSourceException();
    }
    return (book: added, position: position == null ? null : chosen.position);
  }

  bool _isEnabledTextSource(String? id) => _sources.any(
    (source) => source.id == id && source.enabled && source.readsText,
  );

  static bool _sameSourceEdition(Book book, Book candidate) =>
      book.sourceId == candidate.sourceId && book.url == candidate.url;

  Future<Book> _initialCatalog(
    Book candidate, {
    Future<void>? abortTrigger,
  }) async {
    final loaded = candidate.chapters.isNotEmpty
        ? candidate
        : await engine.loadBook(
            _source(candidate.sourceId!),
            candidate,
            abortTrigger: abortTrigger,
          );
    if (!loaded.chapters.any(_hasChapterText)) {
      throw const SourceException(
        '目录没有可读的章节。',
        kind: SourceFailureKind.unreadable,
      );
    }
    return loaded;
  }

  /// A volume marker without a link cannot prove that a source has content.
  static bool _hasChapterText(Chapter chapter) =>
      chapter.url?.isNotEmpty == true || (!chapter.volume && chapter.isCached);

  Future<Book> _loadInitialChapter(
    Book catalog,
    ReadingPosition position, {
    Future<void>? abortTrigger,
  }) async {
    final chapters = catalog.chapters;
    var index = chapters.indexWhere(
      _hasChapterText,
      position.chapterIndex.clamp(0, chapters.length - 1),
    );
    if (index < 0) index = chapters.indexWhere(_hasChapterText);
    final slot = chapters[index];
    final chapter = slot.isCached
        ? slot
        : await engine.loadChapter(
            _source(catalog.sourceId!),
            slot,
            abortTrigger: abortTrigger,
            nextChapterUrl: catalog.followingChapterUrl(index),
          );
    if (!chapter.isCached) {
      throw const SourceException(
        '章节没有正文。',
        kind: SourceFailureKind.unreadable,
      );
    }
    return catalog.copyWith(
      chapters: slot == chapter ? null : ([...chapters]..[index] = chapter),
      position: ReadingPosition(
        chapterIndex: index,
        paragraphIndex: position.paragraphIndex.clamp(
          0,
          chapter.paragraphs.length - 1,
        ),
      ),
    );
  }

  /// Bounded to this Details action. Prefer cached search hits and avoid the
  /// catalog decoration and source-stat writes used by the manual switcher.
  Future<Book?> _findReadableAlternative(
    Book original,
    ReadingPosition position,
    List<Book> searchCandidates, {
    Future<void>? abortTrigger,
  }) async {
    final title = _matchKey(original.title);
    final author = _matchKey(original.author);
    if (title.isEmpty || author.isEmpty) return null;
    bool matches(Book candidate) =>
        candidate.sourceId != original.sourceId &&
        _matchKey(candidate.title) == title &&
        _matchKey(candidate.author) == author;

    final stop = Completer<void>();
    void cancel() {
      if (!stop.isCompleted) stop.complete();
    }

    abortTrigger?.then((_) => cancel(), onError: (_) => cancel());
    final deadline = Timer(const Duration(seconds: 12), cancel);
    final tried = <String?>{original.sourceId};
    var attempts = 0;
    const maxAttempts = 3;

    Future<Book?> tryCandidate(Book candidate) async {
      final sourceId = candidate.sourceId;
      if (stop.isCompleted ||
          attempts >= maxAttempts ||
          sourceId == null ||
          !matches(candidate) ||
          !_isEnabledTextSource(sourceId) ||
          !tried.add(sourceId)) {
        return null;
      }
      final existing = book(candidate.id);
      if (existing != null && !_sameSourceEdition(existing, candidate)) {
        return null;
      }
      attempts++;
      try {
        final catalog = await _initialCatalog(
          existing ?? candidate,
          abortTrigger: stop.future,
        );
        // Detail pages may fill a placeholder author or rename the title;
        // the source and book URL are what still identify this edition.
        if (stop.isCompleted || !_sameSourceEdition(catalog, candidate)) {
          return null;
        }
        final anchor = original.chapters.isEmpty
            ? const ReadingPosition()
            : const SourceSwitchMapper()
                  .plan(
                    current: original.copyWith(position: position),
                    replacement: catalog,
                    bookmarks: const [],
                  )
                  .book
                  .position;
        final ready = await _loadInitialChapter(
          catalog,
          anchor,
          abortTrigger: stop.future,
        );
        return !stop.isCompleted && _isEnabledTextSource(sourceId)
            ? ready
            : null;
      } on SourceException {
        return null;
      } on FormatException {
        return null;
      }
    }

    Future<Book?> find() async {
      for (final candidate in searchCandidates) {
        final ready = await tryCandidate(candidate);
        if (ready != null || stop.isCompleted || attempts >= maxAttempts) {
          return ready;
        }
      }
      final sources = _sources
          .where(
            (source) =>
                source.enabled &&
                source.readsText &&
                source.searchUrl.isNotEmpty &&
                !tried.contains(source.id),
          )
          .take(6);
      final selected = Completer<Book?>();
      final searching = const SourceSearchScheduler(maxConcurrent: 3).run(
        sources,
        (source) async {
          if (stop.isCompleted ||
              attempts >= maxAttempts ||
              !_isEnabledTextSource(source.id)) {
            return null;
          }
          try {
            final hits = await engine.search(
              source,
              original.title,
              abortTrigger: stop.future,
            );
            final hit = hits.where(matches).firstOrNull;
            return hit == null ? null : await tryCandidate(hit);
          } on SourceException {
            return null;
          } on FormatException {
            return null;
          }
        },
        abortTrigger: stop.future,
        onResult: (ready, _, _) {
          if (ready != null && !selected.isCompleted) selected.complete(ready);
        },
      );
      return Future.any([selected.future, searching.then((_) => null)]);
    }

    try {
      return await Future.any([find(), stop.future.then((_) => null)]);
    } finally {
      deadline.cancel();
      cancel();
    }
  }

  Future<void> removeBook(String id) async {
    await repository.removeBook(id);
    _chapterBindings.remove(id);
    _books = _books.where((book) => book.id != id).toList();
    _bookmarks = _bookmarks.where((note) => note.bookId != id).toList();
    _readerMarks = _readerMarks.where((mark) => mark.bookId != id).toList();
    _readingActivities = _readingActivities
        .where((activity) => activity.bookId != id)
        .toList();
    _shelfGroups = [for (final group in _shelfGroups) group.withoutBook(id)];
    _textRules.remove(id);
    _textRulesRevisions.remove(id);
    _notify();
  }

  Future<ShelfGroup> createShelfGroup(
    String name, {
    Set<String> moveBooks = const {},
  }) async {
    final group = await repository.createShelfGroup(name, moveBooks: moveBooks);
    _shelfGroups = await repository.shelfGroups();
    _notify();
    return group;
  }

  Future<void> moveShelfBooks(Set<String> ids, {String? target}) async {
    await repository.moveShelfBooks(ids, target: target);
    _shelfGroups = await repository.shelfGroups();
    _notify();
  }

  Future<void> shiftShelfGroup(String id, int step) async {
    await repository.shiftShelfGroup(id, step);
    _shelfGroups = await repository.shelfGroups();
    _notify();
  }

  Future<void> renameShelfGroup(String id, String name) async {
    await repository.renameShelfGroup(id, name);
    _shelfGroups = await repository.shelfGroups();
    _notify();
  }

  Future<void> deleteShelfGroup(String id) async {
    await repository.deleteShelfGroup(id);
    _shelfGroups = await repository.shelfGroups();
    _notify();
  }

  Future<void> setShelfGroupMembership(
    String groupId,
    String bookId,
    bool included,
  ) async {
    await repository.setShelfGroupMembership(groupId, bookId, included);
    _shelfGroups = await repository.shelfGroups();
    _notify();
  }

  Future<void> _reloadTextRules(String bookId) async {
    final rules = await repository.textRules(bookId);
    if (rules.isEmpty) {
      _textRules.remove(bookId);
    } else {
      _textRules[bookId] = rules;
    }
    _textRulesRevisions[bookId] = (_textRulesRevisions[bookId] ?? 0) + 1;
    _notify();
  }

  Future<BookTextRule> addTextRule(
    String bookId,
    String needle,
    String replacement,
  ) async {
    final rule = await repository.addTextRule(bookId, needle, replacement);
    await _reloadTextRules(bookId);
    return rule;
  }

  Future<void> updateTextRule(
    String bookId,
    String ruleId,
    String needle,
    String replacement,
  ) async {
    await repository.updateTextRule(bookId, ruleId, needle, replacement);
    await _reloadTextRules(bookId);
  }

  Future<void> setTextRuleEnabled(
    String bookId,
    String ruleId,
    bool enabled,
  ) async {
    await repository.setTextRuleEnabled(bookId, ruleId, enabled);
    await _reloadTextRules(bookId);
  }

  Future<void> moveTextRule(String bookId, String ruleId, int delta) async {
    await repository.moveTextRule(bookId, ruleId, delta);
    await _reloadTextRules(bookId);
  }

  Future<void> deleteTextRule(String bookId, String ruleId) async {
    await repository.deleteTextRule(bookId, ruleId);
    await _reloadTextRules(bookId);
  }

  Future<void> _updateGlobalTextRules(
    void Function(List<GlobalTextRule>) change,
  ) async {
    await ensureLibraryRest();
    _globalTextRules = await repository.changeGlobalTextRules(change);
    _globalTextRulesRevision++;
    _notify();
  }

  static int _globalRuleIndex(List<GlobalTextRule> rules, String id) {
    final index = rules.indexWhere((rule) => rule.id == id);
    if (index < 0) throw StateError('全局正文替换规则已不存在。');
    return index;
  }

  static String _nextGlobalTextRuleId(List<GlobalTextRule> rules) {
    var id =
        'global-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    while (rules.any((rule) => rule.id == id)) {
      id = '${id}_';
    }
    return id;
  }

  Future<void> saveGlobalTextRule({
    String? id,
    required String needle,
    required String replacement,
    String? name,
    String scope = '',
    String scopeExclude = '',
    String group = '',
    bool? scopeTitle,
    bool? scopeContent,
    GlobalTextScopeMatch? scopeMatch,
    bool? isRegex,
  }) => _updateGlobalTextRules((rules) {
    final index = id == null ? null : _globalRuleIndex(rules, id);
    final previous = index == null ? null : rules[index];
    final match =
        scopeMatch ?? previous?.scopeMatch ?? GlobalTextScopeMatch.exact;
    final saved = GlobalTextRule(
      id: id ?? _nextGlobalTextRuleId(rules),
      needle: needle,
      replacement: replacement,
      enabled: previous?.enabled ?? true,
      name: name?.trim() ?? previous?.name ?? '',
      scope: match == GlobalTextScopeMatch.exact ? scope.trim() : scope,
      scopeExclude: match == GlobalTextScopeMatch.exact
          ? scopeExclude.trim()
          : scopeExclude,
      group: group.trim(),
      scopeTitle: scopeTitle ?? previous?.scopeTitle ?? false,
      scopeContent: scopeContent ?? previous?.scopeContent ?? true,
      scopeMatch: match,
      isRegex: isRegex ?? previous?.isRegex ?? false,
    );
    if (index == null) {
      rules.add(saved);
    } else {
      rules[index] = saved;
    }
  });

  /// Appends the explicitly selected rules in preview order, atomically.
  /// Incoming IDs cannot update or overwrite a saved rule.
  Future<void> importGlobalTextRules(Iterable<GlobalTextRule> selected) async {
    final pending = selected.take(BookTextRules.maxGlobalRules + 1).toList();
    if (pending.isEmpty) return;
    await _updateGlobalTextRules((rules) {
      if (rules.length + pending.length > BookTextRules.maxGlobalRules) {
        throw const FormatException('全局替换规则数量已达上限，请减少本次导入的规则。');
      }
      for (final rule in pending) {
        rules.add(rule.copyWith(id: _nextGlobalTextRuleId(rules)));
      }
    });
  }

  Future<void> setGlobalTextRuleEnabled(String id, bool enabled) =>
      _updateGlobalTextRules((rules) {
        final index = _globalRuleIndex(rules, id);
        rules[index] = rules[index].copyWith(enabled: enabled);
      });

  Future<void> moveGlobalTextRule(String id, int delta) =>
      _updateGlobalTextRules((rules) {
        final index = _globalRuleIndex(rules, id);
        final target = index + delta;
        if (target >= 0 && target < rules.length) {
          rules.insert(target, rules.removeAt(index));
        }
      });

  Future<void> deleteGlobalTextRule(String id) => _updateGlobalTextRules(
    (rules) => rules.removeAt(_globalRuleIndex(rules, id)),
  );

  Future<Uint8List> exportLocalBackup() => repository.exportLocalBackup();

  Future<Uint8List> exportEncryptedLocalBackup(String password) =>
      repository.exportEncryptedLocalBackup(password);

  Future<LocalBackupPlan> prepareLocalBackup(Uint8List bytes) =>
      repository.prepareLocalBackup(bytes);

  Future<LocalBackupPlan> prepareEncryptedLocalBackup(
    Uint8List bytes,
    String password,
  ) => repository.prepareEncryptedLocalBackup(bytes, password);

  Future<LocalBackupImportResult> restoreLocalBackup(
    LocalBackupPlan plan, {
    bool restoreSettings = false,
  }) async {
    final result = await repository.restoreLocalBackup(
      plan,
      restoreSettings: restoreSettings,
    );
    _books = await repository.books();
    _chapterBindings.clear();
    _shelfGroups = await repository.shelfGroups();
    final loadedRules = Map.of(await repository.allTextRules());
    _textRulesRevisions.updateAll((_, revision) => revision + 1);
    for (final id in loadedRules.keys) {
      _textRulesRevisions.putIfAbsent(id, () => 1);
    }
    _textRules = loadedRules;
    _bookmarks = await repository.bookmarks();
    if (restoreSettings) _settings = await repository.settings();
    _notify();
    return result;
  }

  Future<Book> importText(Uint8List bytes, String fileName) =>
      addBook(TxtImporter().parse(bytes, fileName));

  Future<Book> importLocalFile(Uint8List bytes, String fileName) async =>
      addBook(_parseLocalFile(bytes, fileName));

  Future<List<Book>> importLocalFiles(Iterable<LocalImportFile> files) async {
    final selected = List<LocalImportFile>.unmodifiable(files);
    if (selected.isEmpty || selected.length > 5) {
      throw const FormatException('一次请选择 1–5 个 TXT 或 EPUB 文件。');
    }

    var totalBytes = 0;
    final parsed = <Book>[];
    final parsedIds = <String>{};
    for (final file in selected) {
      totalBytes += file.bytes.length;
      if (totalBytes > 32 * 1024 * 1024) {
        throw const FormatException('一次导入的文件总大小不能超过 32 MiB。');
      }
      final candidate = _parseLocalFile(file.bytes, file.fileName);
      if (!parsedIds.add(candidate.id)) {
        throw StateError('本次导入生成了重复的书籍标识，请重试。');
      }
      parsed.add(candidate.copyWith(addedAt: DateTime.now()));
    }

    final existingIds = _books.map((book) => book.id).toSet();
    final added = <Book>[];
    for (final book in parsed) {
      if (existingIds.add(book.id)) added.add(book);
    }
    if (added.isEmpty) return const [];

    await repository.saveBooks(added);
    _books = [..._books, ...added];
    _notify();
    return List.unmodifiable(added);
  }

  Book _parseLocalFile(Uint8List bytes, String fileName) {
    final name = fileName.trim().toLowerCase();
    if (name.endsWith('.txt')) return TxtImporter().parse(bytes, fileName);
    if (name.endsWith('.epub')) return EpubImporter().parse(bytes, fileName);
    throw const FormatException('只支持 TXT 或 EPUB 本地书籍。');
  }

  Future<void> recordReadingActivity(
    String bookId,
    int chapterIndex, {
    required ReadingActivityKind kind,
  }) async {
    final current = book(bookId);
    if (current == null ||
        chapterIndex < 0 ||
        chapterIndex >= current.chapters.length) {
      throw StateError('书籍或章节已移除，未记录阅读足迹。');
    }
    await repository.recordReadingActivity(current, chapterIndex, kind);
    _readingActivities = await repository.readingActivities();
    _notify();
  }

  Future<void> clearReadingActivities() async {
    await repository.clearReadingActivities();
    _readingActivities = [];
    _notify();
  }

  /// Saves a clamped logical anchor on the binding that supplied its content.
  /// An absent/empty book is a no-op; a binding lost during persistence throws
  /// StateError rather than publishing into a replacement. Storage errors propagate.
  Future<void> savePosition(
    String id,
    ReadingPosition position, {
    bool? finished,
  }) async {
    final current = book(id);
    if (current == null || current.chapters.isEmpty) return;
    final chapterIndex = position.chapterIndex.clamp(
      0,
      current.chapters.length - 1,
    );
    if (_cacheClears.contains(_chapterKey(current, chapterIndex))) {
      throw StateError('章节缓存正在清理，阅读进度未保存。');
    }
    final length = current.chapters[chapterIndex].paragraphs.length;
    final safe = ReadingPosition(
      chapterIndex: chapterIndex,
      paragraphIndex: position.paragraphIndex.clamp(
        0,
        length > 0 ? length - 1 : 0,
      ),
    );
    await repository.savePosition(
      id,
      safe,
      finished: finished,
      expectedBook: current,
    );
    final latest = book(id);
    if (latest == null ||
        latest.sourceId != current.sourceId ||
        latest.url != current.url ||
        chapterIndex >= latest.chapters.length ||
        latest.chapters[chapterIndex].id != current.chapters[chapterIndex].id) {
      // The write may have committed before a switch, but its completion is stale.
      throw StateError('书籍已移除或来源、章节已变化，旧阅读进度未应用到当前书籍。');
    }
    _replace(
      latest.copyWith(
        position: safe,
        lastOpenedAt: DateTime.now(),
        finished: finished,
      ),
    );
  }

  Object _chapterBinding(String bookId) =>
      _chapterBindings.putIfAbsent(bookId, Object.new);

  void _invalidateSourceReads(Set<String> changedIds) {
    for (final id in changedIds) {
      final check = _activeSourceChecks[id];
      if (check != null && !check.isCompleted) check.complete();
    }
    for (final item in _books) {
      if (changedIds.contains(item.sourceId)) _chapterBindings.remove(item.id);
    }
  }

  String _chapterKey(Book current, int index) =>
      '${current.id}::${current.sourceId}::${current.chapters[index].id}';

  _ChapterLoadKey _chapterLoadKey(Book current, int index) => (
    _chapterBinding(current.id),
    index,
    current.chapters[index].id,
    current.chapters[index].url,
  );

  /// Returns cached text or a downloaded chapter after its cache write succeeds.
  /// Throws SourceException if the book/binding/TOC slot becomes stale; retry the
  /// current binding instead of displaying the rejected download. Storage errors propagate.
  ///
  /// [refresh] ignores a cached body and asks the source again, so a chapter
  /// whose upstream text changed can be replaced without switching sources.
  Future<Chapter> chapter(
    String bookId,
    int index, {
    bool refresh = false,
  }) async {
    // 净化规则和书源都在后半段。缓存章节也要等它们，避免先按原文排版。
    await ensureLibraryRest();
    final current = book(bookId);
    if (current == null || index < 0 || index >= current.chapters.length) {
      throw const SourceException('这本书或章节已被移除。');
    }
    final chapter = current.chapters[index];
    if (_cacheClears.contains(_chapterKey(current, index))) {
      throw const SourceException('章节缓存正在清理，请稍后重试阅读。');
    }
    if (!refresh && chapter.isCached) return chapter;
    if (current.sourceId == null) throw const SourceException('本地章节没有正文。');
    final key = _chapterLoadKey(current, index);
    if (_chapterLoads.containsKey(key)) return _chapterLoads[key]!;
    final pending = _downloadChapter(current, index, key);
    _chapterLoads[key] = pending;
    try {
      return await pending;
    } finally {
      _chapterLoads.remove(key);
    }
  }

  /// Fetches the current chapter again from its source, bypassing its cached
  /// body, and stores the new text before publishing it to the book.
  ///
  /// Joins an in-flight read for the same chapter instead of starting a second
  /// request. Failures keep the text already on screen: a stale binding,
  /// missing source, cache cleanup, or rejected cache write throws like
  /// [chapter] and leaves the previous chapter untouched.
  Future<Chapter> refreshChapter(String bookId, int index) =>
      chapter(bookId, index, refresh: true);

  /// Warms at most ten TOC slots, not ten cache misses. Each read can be
  /// shared with the foreground, which never waits for the rest of the window.
  /// Cancellation stops queued work, not an already shared chapter request.
  Future<void> prefetchReadingWindow(
    String bookId,
    int currentIndex, {
    required bool Function() isActive,
    void Function(String reason)? onNetworkBlocked,
  }) async {
    final initial = book(bookId);
    if (_disposed ||
        !isActive() ||
        initial == null ||
        !initial.isRemote ||
        currentIndex < 0 ||
        currentIndex >= initial.chapters.length ||
        !_sources.any(
          (source) => source.id == initial.sourceId && source.enabled,
        )) {
      return;
    }
    final binding = _chapterBinding(bookId);
    final neighbors = _readingNeighbors(currentIndex, initial.chapters.length);
    for (final index in neighbors.take(10)) {
      if (_disposed || !isActive()) return;
      final latest = book(bookId);
      if (latest == null ||
          _chapterBindings[bookId] != binding ||
          latest.chapters.length != initial.chapters.length ||
          latest.chapters[index].id != initial.chapters[index].id ||
          latest.chapters[index].url != initial.chapters[index].url) {
        return;
      }
      if (latest.chapters[index].isCached) continue;
      if (_settings.wifiOnlyDownloads) {
        final reason = await _downloadBlockReason();
        if (_disposed || !isActive() || _chapterBindings[bookId] != binding) {
          return;
        }
        if (reason != null) {
          onNetworkBlocked?.call(reason);
          return;
        }
      }
      try {
        await chapter(bookId, index);
      } catch (_) {
        // This slot remains available for explicit retry; warm the other slots.
      }
    }
  }

  // Query for each missing queued chapter, not once per book: the active route
  // may change while the preceding chapter is in flight. Foreground reads never enter here.
  Future<String?> _downloadBlockReason() async {
    final wifi = await DownloadNetwork.activeWifi();
    if (!_settings.wifiOnlyDownloads || wifi == true) return null;
    return wifi == null
        ? '无法确认当前网络为 Wi-Fi，已暂停预读和批量下载；仍可直接翻阅。'
        : '当前不是可确认的 Wi-Fi 网络，已暂停预读和批量下载；仍可直接翻阅。';
  }

  static Iterable<int> _readingNeighbors(int current, int length) sync* {
    if (current + 1 < length) yield current + 1;
    if (current > 0) yield current - 1;
    for (var i = current + 2; i < length; i++) {
      yield i;
    }
    for (var i = current - 2; i >= 0; i--) {
      yield i;
    }
  }

  List<int> clearableCachedChapterIndices(String bookId) {
    final current = book(bookId);
    if (current == null || !current.isRemote) return const [];
    final anchored = <int>{
      current.position.chapterIndex,
      for (final note in _bookmarks)
        if (note.bookId == bookId) note.chapterIndex,
    };
    return List<int>.unmodifiable([
      for (var index = 0; index < current.chapters.length; index++)
        if (current.chapters[index].isCached &&
            !anchored.contains(index) &&
            !_chapterLoads.containsKey(_chapterLoadKey(current, index)) &&
            !_cacheClears.contains(_chapterKey(current, index)))
          index,
    ]);
  }

  Future<int> clearCachedChapters(
    String bookId,
    List<int> indices, {
    Book? expectedBook,
  }) async {
    final current = book(bookId);
    if (current == null || !current.isRemote) {
      throw const SourceException('只有书架中的网络书籍可以清理章节缓存。');
    }
    if (indices.isEmpty ||
        indices.length > 5 ||
        indices.toSet().length != indices.length ||
        indices.any((index) => index < 0 || index >= current.chapters.length)) {
      throw ArgumentError.value(
        indices,
        'indices',
        'select 1–5 distinct chapters',
      );
    }
    if (expectedBook != null &&
        (expectedBook.id != bookId ||
            expectedBook.sourceId != current.sourceId ||
            expectedBook.url != current.url ||
            indices.any(
              (index) =>
                  index >= expectedBook.chapters.length ||
                  expectedBook.chapters[index].id !=
                      current.chapters[index].id ||
                  expectedBook.chapters[index].url !=
                      current.chapters[index].url,
            ))) {
      throw StateError('书籍来源或目录已变化，请重新打开缓存管理。');
    }
    final eligible = clearableCachedChapterIndices(bookId).toSet();
    if (indices.any((index) => !eligible.contains(index))) {
      throw StateError('所选章节没有可清理缓存，或已被阅读进度、书签保护。');
    }
    final keys = {for (final index in indices) _chapterKey(current, index)};
    _cacheClears.addAll(keys);
    try {
      final updated = await repository.clearCachedChapters(current, indices);
      final latest = book(bookId);
      if (latest == null ||
          latest.sourceId != current.sourceId ||
          latest.url != current.url ||
          indices.any(
            (index) =>
                index >= latest.chapters.length ||
                latest.chapters[index].id != current.chapters[index].id ||
                latest.chapters[index].url != current.chapters[index].url,
          )) {
        throw const SourceException('书籍来源或目录已变化，旧缓存结果未应用。');
      }
      final chapters = [...latest.chapters];
      for (final index in indices) {
        chapters[index] = updated.chapters[index];
      }
      _replace(latest.copyWith(chapters: chapters));
      return indices.length;
    } finally {
      _cacheClears.removeAll(keys);
    }
  }

  /// Caches consecutive chapters from the current position on an unchanged
  /// remote binding. The batch may cover the rest of the book.
  /// Stop requests only prevent queued chapters; an in-flight read is not cancelled.
  /// Successful chapters remain cached if another chapter fails or the user stops.
  Future<ChapterCacheBatchResult> cacheChapterRange(
    String bookId, {
    required int startIndex,
    required int count,
    Future<void>? abortTrigger,
    void Function(int completed, int total)? onProgress,
  }) async {
    final initial = book(bookId);
    if (initial == null || !initial.isRemote) {
      throw const SourceException('只有书架中的网络书籍可以缓存章节。');
    }
    if (count < 1) {
      throw ArgumentError.value(count, 'count', 'must be at least 1');
    }
    if (startIndex < 0 || startIndex + count > initial.chapters.length) {
      throw ArgumentError.value(
        startIndex,
        'startIndex',
        'range exceeds chapters',
      );
    }
    final binding = _chapterBinding(bookId);
    // Removal/re-add and source edits can preserve every visible identifier.
    // Keep the original generation across awaits; only inspect the current slot.
    Chapter requireBoundChapter(int index) {
      final latest = book(bookId);
      if (_disposed ||
          _chapterBindings[bookId] != binding ||
          latest == null ||
          latest.sourceId != initial.sourceId ||
          latest.url != initial.url ||
          startIndex + count > latest.chapters.length ||
          latest.chapters[index].id != initial.chapters[index].id ||
          latest.chapters[index].url != initial.chapters[index].url) {
        throw const SourceException('书籍来源或目录已变化，章节缓存已停止。');
      }
      return latest.chapters[index];
    }

    var stop = false;
    abortTrigger?.then((_) => stop = true, onError: (Object _) => stop = true);
    var completed = 0;
    var downloaded = 0;
    var skippedCached = 0;
    final failed = <int>[];
    for (var offset = 0; offset < count; offset++) {
      if (abortTrigger != null) await Future<void>.value();
      if (stop) break;
      final index = startIndex + offset;
      if (requireBoundChapter(index).isCached) {
        skippedCached++;
      } else {
        if (_settings.wifiOnlyDownloads) {
          final reason = await _downloadBlockReason();
          if (stop) break;
          requireBoundChapter(index);
          if (reason != null) throw SourceException(reason);
        }
        try {
          await chapter(bookId, index);
          downloaded++;
        } catch (error) {
          if (error is! SourceException && error is! FormatException) rethrow;
          failed.add(index);
        }
        requireBoundChapter(index);
      }
      completed++;
      onProgress?.call(completed, count);
    }
    return ChapterCacheBatchResult(
      requested: count,
      completed: completed,
      downloaded: downloaded,
      skippedCached: skippedCached,
      failedIndices: failed,
      cancelled: stop && completed < count,
    );
  }

  Future<Chapter> _downloadChapter(
    Book current,
    int index,
    _ChapterLoadKey key,
  ) async {
    final source = _source(current.sourceId!);
    Book requireCurrentBinding() {
      final latest = book(current.id);
      if (_disposed ||
          latest == null ||
          index >= latest.chapters.length ||
          _chapterLoadKey(latest, index) != key) {
        throw const SourceException('书籍已移除或来源、章节已变化，请重新获取章节。');
      }
      return latest;
    }

    final loaded = await engine.loadChapter(
      source,
      current.chapters[index],
      nextChapterUrl: current.followingChapterUrl(index),
    );
    requireCurrentBinding();
    final saved = await repository.cacheChapter(
      current.id,
      index,
      loaded,
      expectedSourceId: source.id,
      expectedChapterId: current.chapters[index].id,
    );
    if (!saved) throw const SourceException('书籍已移除或来源、章节已变化，请重新获取章节。');
    // Reject the Future too: avoiding a stale cache write does not protect its caller.
    final latest = requireCurrentBinding();
    _replace(latest.copyWith(chapters: [...latest.chapters]..[index] = loaded));
    return loaded;
  }

  BookSource _source(String id) {
    for (final source in _sources) {
      if (source.id == id) return source;
    }
    throw const SourceException('书源已移除。已缓存章节仍可阅读，获取新章节需重新导入书源。');
  }

  /// Checks one source and records the verdict on it, like Legado does.
  ///
  /// The repository write is what makes the difference visible after the sheet
  /// closes: `respondTime`, the failing stage tags and the `// Error:` comment
  /// all land on the source record, so the list keeps showing which workflow
  /// broke instead of forgetting the diagnosis.
  Future<SourceHealthReport> checkSourceHealth(
    String sourceId, {
    Future<void>? abortTrigger,
  }) async => (await _checkSourceHealth(
    sourceId,
    trigger: SourceHealthTrigger.manual,
    abortTrigger: abortTrigger,
  )).report;

  Future<({SourceHealthReport report, bool committed})> _checkSourceHealth(
    String sourceId, {
    required SourceHealthTrigger trigger,
    Future<void>? abortTrigger,
  }) async {
    if (_disposed) throw StateError('书源管理已关闭。');
    if (_activeSourceChecks.containsKey(sourceId)) {
      throw StateError('这条书源正在校验。');
    }
    final source = _source(sourceId);
    final abort = Completer<void>();
    _activeSourceChecks[sourceId] = abort;
    void stop() {
      if (!abort.isCompleted) abort.complete();
    }

    abortTrigger?.then((_) => stop(), onError: (_) => stop());
    try {
      final report = await SourceHealthCheck(
        engine,
        settings: _sourceCheckSettings,
        retryTransientRequests: _sourceCheckSettings.retryTransientRequests,
      ).check(source, abortTrigger: abort.future);
      bool isActive() => !_disposed && !abort.isCompleted;
      if (!isActive() || _isCancelled(report)) {
        return (report: report, committed: false);
      }
      final entry = SourceHealthHistoryEntry.fromReport(
        report,
        completedAt: _sourceCheckClock().toUtc(),
        trigger: trigger,
      );
      final updated = await repository.recordSourceHealth(
        source: source,
        report: report,
        history: entry,
        isActive: isActive,
      );
      if (updated == null || _disposed) {
        return (report: report, committed: false);
      }
      final checked = jsonEncode(source.toJson());
      _sources = [
        for (final item in _sources)
          item.id == sourceId && jsonEncode(item.toJson()) == checked
              ? updated
              : item,
      ];
      _sourceHealthHistory = List.unmodifiable([
        entry,
        ..._sourceHealthHistory.take(SourceHealthHistoryEntry.maxEntries - 1),
      ]);
      _notify();
      return (report: report, committed: true);
    } finally {
      _activeSourceChecks.remove(sourceId);
      stop();
    }
  }

  static bool _isCancelled(SourceHealthReport report) => report.results.any(
    (result) => result.status == SourceHealthStatus.cancelled,
  );

  List<SourceHealthHistoryEntry> get sourceHealthHistory =>
      _sourceHealthHistory;
  SourceHealthBatchProgress? get sourceHealthBatch => _sourceHealthBatch;

  Future<SourceHealthBatchResult> runSourceHealthBatch(
    Iterable<String> sourceIds,
  ) async {
    final ids = sourceIds.toSet();
    await ensureLibraryRest();
    return _runSourceHealthBatch(ids, SourceHealthTrigger.manual);
  }

  void cancelSourceHealthBatch() {
    final abort = _sourceHealthBatchAbort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  Future<SourceHealthBatchResult> _runSourceHealthBatch(
    Iterable<String> ids,
    SourceHealthTrigger trigger, {
    Future<bool> Function()? claimSchedule,
  }) async {
    if (_disposed) throw StateError('书源管理已关闭。');
    if (_sourceHealthBatch != null) throw StateError('校验任务正在运行。');
    final abort = Completer<void>();
    _sourceHealthBatchAbort = abort;
    final total = ids.length;
    var completed = 0;
    var failed = 0;
    var skipped = 0;
    void publishProgress() {
      _sourceHealthBatch = (
        trigger: trigger,
        total: total,
        completed: completed,
        failed: failed,
        skipped: skipped,
      );
      _notify();
    }

    StreamSubscription<SourceCheckInterval>? scheduleWatch;
    try {
      publishProgress();
      if (claimSchedule != null) {
        final interval = _sourceCheckSettings.monitorInterval;
        scheduleWatch = repository.watchSourceCheckInterval().listen((saved) {
          if (saved != interval) cancelSourceHealthBatch();
        }, onError: (Object _, StackTrace _) => cancelSourceHealthBatch());
        if (!await claimSchedule() || abort.isCompleted) {
          return (
            passed: 0,
            failed: 0,
            skipped: 0,
            cancelled: abort.isCompleted,
          );
        }
      }
      if (abort.isCompleted) {
        return (passed: 0, failed: 0, skipped: 0, cancelled: true);
      }
      await _healthScheduler.run<String, SourceHealthStatus>(
        ids,
        (id) async {
          final source = _sources.where((item) => item.id == id).firstOrNull;
          if (source == null ||
              !source.enabled ||
              !source.readsText ||
              _activeSourceChecks.containsKey(id)) {
            return SourceHealthStatus.skipped;
          }
          try {
            final outcome = await _checkSourceHealth(
              id,
              trigger: trigger,
              abortTrigger: abort.future,
            );
            if (!outcome.committed) return SourceHealthStatus.skipped;
            if (outcome.report.hasFailures) return SourceHealthStatus.failed;
            return outcome.report.results.any(
                  (result) => result.status == SourceHealthStatus.passed,
                )
                ? SourceHealthStatus.passed
                : SourceHealthStatus.skipped;
          } catch (_) {
            return SourceHealthStatus.failed;
          }
        },
        abortTrigger: abort.future,
        onResult: (status, processed, _) {
          completed = processed;
          if (status == SourceHealthStatus.failed) failed++;
          if (status == SourceHealthStatus.skipped) skipped++;
          publishProgress();
        },
      );
      return (
        passed: completed - failed - skipped,
        failed: failed,
        skipped: skipped,
        cancelled: abort.isCompleted,
      );
    } finally {
      cancelSourceHealthBatch();
      await scheduleWatch?.cancel();
      _sourceHealthBatch = null;
      _sourceHealthBatchAbort = null;
      _notify();
    }
  }

  DateTime? get nextSourceCheckAt {
    final interval = _sourceCheckSettings.monitorInterval.duration;
    if (interval == null) return null;
    return (_sourceCheckSchedule?.startedAt ?? _sourceCheckClock()).add(
      interval,
    );
  }

  void resumeSourceChecks() => _armSourceCheckTimer();

  void _armSourceCheckTimer({Duration minimumDelay = Duration.zero}) {
    _sourceCheckTimer?.cancel();
    final due = nextSourceCheckAt;
    if (_disposed || !_restReady || due == null) return;
    final remaining = due.difference(_sourceCheckClock());
    final delay = remaining < minimumDelay ? minimumDelay : remaining;
    _sourceCheckTimer = Timer(
      delay,
      () => unawaited(_runScheduledSourceChecks()),
    );
  }

  Future<void> _runScheduledSourceChecks() async {
    const defer = Duration(minutes: 1);
    final interval = _sourceCheckSettings.monitorInterval;
    if (_disposed || !_restReady || interval.duration == null) return;
    if (_sourceHealthBatch != null || _activeSourceChecks.isNotEmpty) {
      _armSourceCheckTimer(minimumDelay: defer);
      return;
    }
    final previous = _sourceCheckSchedule;
    final now = _sourceCheckClock().toUtc();
    if (previous != null &&
        now.isBefore(previous.startedAt.add(interval.duration!))) {
      _armSourceCheckTimer();
      return;
    }
    final eligible = [
      for (final source in _sources)
        if (source.enabled && source.readsText) source.id,
    ]..sort();
    final cursor = previous?.cursor;
    final nextIndex = cursor == null
        ? 0
        : eligible.indexWhere((id) => id.compareTo(cursor) > 0);
    final start = nextIndex < 0 ? 0 : nextIndex;
    final ids = [
      for (
        var offset = 0;
        offset < eligible.length && offset < maxScheduledSourceChecks;
        offset++
      )
        eligible[(start + offset) % eligible.length],
    ];
    final next = (startedAt: now, cursor: ids.lastOrNull ?? previous?.cursor);
    try {
      var claimed = false;
      final result = await _runSourceHealthBatch(
        ids,
        SourceHealthTrigger.scheduled,
        claimSchedule: () async {
          claimed = await repository.claimSourceCheckSchedule(
            interval: interval,
            previous: previous,
            next: next,
          );
          if (!claimed ||
              _disposed ||
              _sourceCheckSettings.monitorInterval != interval) {
            return false;
          }
          _sourceCheckSchedule = next;
          return true;
        },
      );
      if (_disposed) return;
      if (!claimed || result.cancelled) {
        final settingsBeforeReload = _sourceCheckSettings;
        final savedSettings = await repository.sourceCheckSettings();
        final savedSchedule = await repository.sourceCheckSchedule();
        if (identical(settingsBeforeReload, _sourceCheckSettings)) {
          _sourceCheckSettings = savedSettings;
          _sourceCheckSchedule = savedSchedule;
        }
      }
      _armSourceCheckTimer(minimumDelay: claimed ? Duration.zero : defer);
      _notify();
    } catch (_) {
      _armSourceCheckTimer(minimumDelay: defer);
    }
  }

  Future<SourceImportPreview> prepareSourceImport(
    SourceImportInput input, {
    Future<void>? abortTrigger,
  }) => sourceImportService.prepare(input, abortTrigger: abortTrigger);

  Future<SourceImportCommitResult> commitSourceImport(
    SourceImportPreview preview, {
    Set<String>? selectedSourceIds,
  }) async {
    final result = await repository.commitSourceImport(
      preview,
      selectedSourceIds: selectedSourceIds,
    );
    _sources = await repository.sources();
    _invalidateSourceReads(result.sourceIds.toSet());
    _notify();
    return result;
  }

  Future<int> importSources(String input) async {
    final preview = await prepareSourceImport(SourceImportInput.text(input));
    final result = await commitSourceImport(preview);
    return result.total;
  }

  /// Turns off every enabled source that still carries a health-check tag.
  ///
  /// Returns how many sources were disabled. Sources that are already off,
  /// or that only have user groups, are left alone.
  Future<int> disableInvalidSources() => _disableSources(
    (source) => source.enabled && source.invalidGroups.isNotEmpty,
  );

  /// Turns off every enabled audio, image, file, or video source.
  Future<int> disableNonTextSources() =>
      _disableSources((source) => source.enabled && !source.readsText);

  Future<int> _disableSources(bool Function(BookSource source) select) async {
    final targets = [
      for (final source in _sources)
        if (select(source)) source,
    ];
    if (targets.isEmpty) return 0;
    for (final source in targets) {
      await repository.setSourceEnabled(source.id, false);
      _invalidateSourceReads({source.id});
    }
    final disabled = targets.map((source) => source.id).toSet();
    _sources = [
      for (final source in _sources)
        disabled.contains(source.id) ? source.withEnabled(false) : source,
    ];
    _notify();
    return targets.length;
  }

  Future<void> setSourceEnabled(BookSource source, bool value) async {
    if (!_sources.any((item) => item.id == source.id)) return;
    await repository.setSourceEnabled(source.id, value);
    if (!value) _invalidateSourceReads({source.id});
    _sources = _sources
        .map((item) => item.id == source.id ? item.withEnabled(value) : item)
        .toList();
    _notify();
  }

  Future<void> deleteSource(String id) async {
    await repository.deleteSource(id);
    _invalidateSourceReads({id});
    _sources = _sources.where((source) => source.id != id).toList();
    _notify();
  }

  /// 搜索全部启用书源。
  ///
  /// [onProgress] 每完成一个书源回调一次，用于展示查询进度；[onResult] 同时
  /// 带回该批结果，让界面可以边搜索边显示，而不是等全部书源结束。异步的
  /// [onResult] 会被等待，以便受限的下游队列能够向书源搜索施加背压。
  /// [sourceIds] is an allowlist at dispatch, not a result filter. An empty
  /// allowlist makes no requests; null keeps the all-enabled-source default.
  Future<List<SourceSearchGroup>> searchSources(
    String keyword, {
    Set<String>? sourceIds,
    int page = 1,
    Future<void>? abortTrigger,
    void Function(int processed, int total)? onProgress,
    FutureOr<void> Function(SourceSearchGroup group, int processed, int total)?
    onResult,
  }) async {
    await ensureLibraryRest();
    return _sourceSearchScheduler.run(
      _sources.where(
        (source) =>
            source.enabled &&
            source.readsText &&
            (sourceIds?.contains(source.id) ?? true),
      ),
      (source) =>
          _search(source, keyword, page: page, abortTrigger: abortTrigger),
      abortTrigger: abortTrigger,
      onResult: onProgress == null && onResult == null
          ? null
          : (group, processed, total) async {
              await onResult?.call(group, processed, total);
              onProgress?.call(processed, total);
            },
    );
  }

  /// Finds same-title results while keeping source order and author preference.
  Future<SourceCandidateSearchResult> findSourceCandidates(
    String bookId, {
    Future<void>? abortTrigger,
  }) {
    final current = book(bookId);
    if (current == null) {
      return Future.value(SourceCandidateSearchResult(const []));
    }
    return findSourceCandidatesFor(current, abortTrigger: abortTrigger);
  }

  /// Returns the still-valid source candidates loaded for this shelf book.
  ///
  /// The snapshot is book-scoped, not tied to the source or chapter. Reopening
  /// 换源 reuses the discovered rows and the previous source, rather than
  /// rerunning the search. A manual refresh can replace the snapshot.
  ///
  /// Only shelf books use this persistence: a discovery/search result has no
  /// stable local identity to clean up when it disappears.
  Future<SourceCandidateSearchResult?> sourceCandidateCacheFor(
    Book current,
  ) async {
    if (current.sourceId == null || book(current.id) == null) return null;
    final cache = await repository.sourceCandidateCache(current.id);
    if (cache == null) return null;
    final enabledSourceIds = {
      for (final source in _sources)
        if (source.enabled) source.id,
    };
    final entries = cache.entries
        .where(
          (entry) =>
              entry.candidate.sourceId != current.sourceId &&
              entry.candidate.sourceId != null &&
              enabledSourceIds.contains(entry.candidate.sourceId),
        )
        .toList();
    // A cached list is always authoritative for this opening, including when
    // every candidate is now the current source or has been removed. Requiring
    // a nonempty list here is what made the sheet rescan all sources again.
    return SourceCandidateSearchResult(
      entries.map((entry) => entry.candidate),
      failedSources: cache.failedSources,
      candidateInfoById: {
        for (final entry in entries)
          if (entry.info != null) entry.candidate.id: entry.info!,
      },
      fromCache: true,
      loadedAt: cache.loadedAt,
    );
  }

  /// Searches again and stores the result when this search still belongs to
  /// the chapter binding captured at the start.
  ///
  /// A complete result replaces the previous snapshot only if the search was
  /// not aborted and the book is still on the source it had when the search
  /// started. A switch or deletion skips the write, so a late search cannot
  /// cover the snapshot saved by the switch. An incomplete result (some
  /// enabled source failed) only seeds a book that has no snapshot yet, so a
  /// partially failing refresh keeps what the user already loaded without
  /// making the next opening scan every source again.
  Future<SourceCandidateSearchResult> reloadSourceCandidatesFor(
    Book current, {
    Set<String>? sourceIds,
    Future<void>? abortTrigger,
    void Function(
      SourceCandidateSearchResult partial,
      int processed,
      int total,
    )?
    onUpdate,
    ValueListenable<bool>? pauseMetadata,
  }) async {
    // Cache ordering is based on request start, not completion: a slow refresh
    // that finishes after a newer manual refresh must not overwrite it.
    final startedAt = DateTime.now().toUtc();
    final shelfBook = book(current.id);
    final binding = shelfBook != null && shelfBook.sourceId == current.sourceId
        ? _chapterBinding(current.id)
        : null;
    var aborted = false;
    abortTrigger?.then((_) => aborted = true, onError: (_) => aborted = true);
    final result = await findSourceCandidatesFor(
      current,
      sourceIds: sourceIds,
      abortTrigger: abortTrigger,
      onUpdate: onUpdate,
      pauseMetadata: pauseMetadata,
    );
    if (!aborted &&
        binding != null &&
        _chapterBindings[current.id] == binding) {
      final cache = _candidateSnapshot(current, result, startedAt);
      if (cache != null) {
        await repository.saveSourceCandidateCache(
          cache,
          replaceFreshExisting: result.hasCompleteCandidateResults,
          requireInstalledCandidateSources: true,
          requireOriginBinding: true,
        );
      }
    }
    return result;
  }

  SourceCandidateCache? _candidateSnapshot(
    Book origin,
    SourceCandidateSearchResult result,
    DateTime loadedAt,
  ) {
    // The persisted snapshot represents all sources, not a temporary scope.
    if (result.isScoped) return null;
    final target = _sourceCandidateTarget(origin);
    final sourceId = origin.sourceId;
    if (target == null || sourceId == null) return null;
    return SourceCandidateCache(
      bookId: origin.id,
      originSourceId: sourceId,
      targetChapterIndex: target.index,
      targetChapterId: target.id,
      targetChapterTitle: target.title,
      loadedAt: loadedAt,
      failedSources: result.failedSources,
      entries: [
        for (final candidate in result.candidates)
          SourceCandidateCacheEntry(
            candidate: candidate,
            info: result.infoFor(candidate),
          ),
      ],
    );
  }

  /// Same search as [findSourceCandidates], for books that are not on the shelf.
  ///
  /// 搜索结果里的书还没加入书架也能换源，此时只有内存中的这本对象，所以直接
  /// 用传入的书籍定位同名候选。
  ///
  /// [onUpdate] emits candidates as their sources return them. A candidate's
  /// mapped chapter and word count are filled in later by a bounded metadata
  /// queue, so a usable row appears long before a long all-source search ends.
  ///
  /// [pauseMetadata] is the candidate list's scroll signal: while it is true
  /// no new catalog/chapter decoration starts, so parsing does not compete
  /// with an in-progress scroll; reads already running finish, and setting it
  /// back to false resumes the queue.
  Future<SourceCandidateSearchResult> findSourceCandidatesFor(
    Book current, {
    Set<String>? sourceIds,
    Future<void>? abortTrigger,
    void Function(
      SourceCandidateSearchResult partial,
      int processed,
      int total,
    )?
    onUpdate,
    ValueListenable<bool>? pauseMetadata,
  }) async {
    if (!current.isRemote) {
      return SourceCandidateSearchResult(const []);
    }
    var aborted = false;
    final titleKey = _matchKey(current.title);
    final authorKey = _matchKey(current.author);
    // Legado `ChangeSourceSettings.checkAuthor`：开启后只保留作者命中的候选，
    // 避免把同名不同作者的书写进书架。默认关闭，因为各书源的作者写法差异很
    // 大，强制过滤会漏掉可用候选。
    final checkAuthor = _changeSourceSettings.checkAuthor;
    final sourceOrderById = {
      for (final (index, source) in _sources.indexed)
        if (source.enabled &&
            source.readsText &&
            source.id != current.sourceId &&
            (sourceIds?.contains(source.id) ?? true))
          source.id: index,
    };
    final seen = <String>{};
    final ready =
        <
          String,
          ({Book book, bool authorMatch, int sourceOrder, int candidateOrder})
        >{};
    final infoById = <String, SourceCandidateInfo>{};
    final metadataQueue =
        <
          ({Book book, bool authorMatch, int sourceOrder, int candidateOrder})
        >[];
    var nextMetadata = 0;
    var activeMetadataLoads = 0;
    var searchFinished = false;
    final metadataDrained = Completer<void>();
    var failedSources = 0;
    final unavailableCandidateSourceIds = <String>{};
    var lastProcessed = 0;
    var lastTotal = 0;

    bool isEnabledAlternativeSource(String? sourceId) =>
        sourceOrderById.containsKey(sourceId) &&
        _sources.any(
          (source) =>
              source.id == sourceId && source.enabled && source.readsText,
        );

    void markUnavailableCandidateSource(String? sourceId) {
      if (!isEnabledAlternativeSource(sourceId)) return;
      if (unavailableCandidateSourceIds.add(sourceId!)) failedSources++;
    }

    late void Function() finishMetadataIfDrained;

    void cancelMetadataWaiters() {
      if (aborted) return;
      aborted = true;
      finishMetadataIfDrained();
    }

    SourceCandidateSearchResult snapshot() {
      final sorted = ready.values.toList()
        ..sort((left, right) => _compareCandidates(left, right, infoById));
      return SourceCandidateSearchResult(
        sorted.map((item) => item.book),
        failedSources: failedSources,
        unavailableCandidateSourceIds: unavailableCandidateSourceIds,
        candidateInfoById: infoById,
        isScoped: sourceIds != null,
        pendingMetadata:
            activeMetadataLoads + metadataQueue.length - nextMetadata,
      );
    }

    Timer? reportTimer;
    var reportPending = false;
    var reportedOnce = false;

    void flushReport(SourceCandidateSearchResult result) {
      reportTimer?.cancel();
      reportTimer = null;
      reportPending = false;
      reportedOnce = true;
      onUpdate?.call(result, lastProcessed, lastTotal);
    }

    void report() {
      if (aborted || onUpdate == null) return;
      reportPending = true;
      // The first row must appear immediately; a burst of source results and
      // decoration completions afterwards is coalesced into one sheet rebuild.
      if (!reportedOnce) {
        flushReport(snapshot());
        return;
      }
      reportTimer ??= Timer(_candidateUpdateInterval, () {
        reportTimer = null;
        if (!aborted && reportPending) {
          reportPending = false;
          onUpdate(snapshot(), lastProcessed, lastTotal);
        }
      });
    }

    finishMetadataIfDrained = () {
      if (!metadataDrained.isCompleted &&
          (aborted ||
              (searchFinished &&
                  activeMetadataLoads == 0 &&
                  nextMetadata == metadataQueue.length))) {
        metadataDrained.complete();
      }
    };
    abortTrigger?.then(
      (_) => cancelMetadataWaiters(),
      onError: (_) => cancelMetadataWaiters(),
    );

    late void Function() scheduleMetadataLoads;

    Future<void> loadNextMetadata() async {
      if (aborted || nextMetadata >= metadataQueue.length) {
        finishMetadataIfDrained();
        return;
      }
      final item = metadataQueue[nextMetadata++];
      activeMetadataLoads++;
      try {
        final info = await _loadReadySourceCandidateInfo(
          current,
          item.book,
          abortTrigger: abortTrigger,
        );
        if (!aborted) {
          if (!isEnabledAlternativeSource(item.book.sourceId)) {
            // The source was removed or disabled mid-flight, so the candidate
            // shown optimistically for it must go away again.
            if (ready.remove(item.book.id) != null) {
              infoById.remove(item.book.id);
              report();
            }
          } else {
            if (info != null) {
              ready[item.book.id] = item;
              infoById[item.book.id] = info;
            } else {
              // The row stays selectable, only its chapter/word-count summary
              // is missing: switching loads the target anyway and reports its
              // own failure. A failed read still means this source did not
              // produce a complete candidate list, so an existing complete
              // cache must not be replaced by this truncated result.
              markUnavailableCandidateSource(item.book.sourceId);
            }
            report();
          }
        }
      } finally {
        activeMetadataLoads--;
        if (!aborted) scheduleMetadataLoads();
        finishMetadataIfDrained();
      }
    }

    scheduleMetadataLoads = () {
      // Decoration never gates the list or the search: the queue only decides
      // how many catalog reads may be in flight. While the user scrolls the
      // candidate list, no new catalog/chapter parse starts on the UI isolate.
      while (!aborted &&
          pauseMetadata?.value != true &&
          activeMetadataLoads < _sourceCandidateMetadataConcurrency &&
          nextMetadata < metadataQueue.length) {
        unawaited(loadNextMetadata());
      }
      finishMetadataIfDrained();
    };

    void resumeMetadata() {
      if (!aborted) scheduleMetadataLoads();
    }

    pauseMetadata?.addListener(resumeMetadata);

    await searchSources(
      current.title,
      sourceIds: sourceOrderById.keys.toSet(),
      abortTrigger: abortTrigger,
      onResult: (group, processed, total) async {
        lastProcessed = processed;
        lastTotal = total;
        if (group.error != null) {
          markUnavailableCandidateSource(group.source.id);
        }
        if (isEnabledAlternativeSource(group.source.id)) {
          final sourceOrder =
              sourceOrderById[group.source.id] ?? sourceOrderById.length;
          var candidateOrder = 0;
          for (final candidate in group.books) {
            final resultOrder = candidateOrder++;
            if (!seen.add(candidate.id) ||
                !_matchesCandidate(
                  candidate,
                  titleKey,
                  authorKey,
                  checkAuthor,
                ) ||
                !isEnabledAlternativeSource(candidate.sourceId)) {
              continue;
            }
            // A source that returned this title is already a switchable target:
            // switching loads the catalog itself and reports its own failure.
            // Chapter mapping and word count are decoration that arrives later,
            // so they must never hold the row back — with hundreds of sources a
            // read of every candidate catalog would delay the whole list.
            final item = (
              book: candidate,
              authorMatch: _authorMatches(candidate, authorKey),
              sourceOrder: sourceOrder,
              candidateOrder: resultOrder,
            );
            ready[candidate.id] = item;
            metadataQueue.add(item);
          }
          // Rows are published immediately and decoration is queued without
          // blocking the search, so a slow catalog read never keeps a found
          // source off screen nor stalls the remaining sources.
          scheduleMetadataLoads();
          report();
        }
        report();
      },
    );
    searchFinished = true;
    finishMetadataIfDrained();
    try {
      await metadataDrained.future;
      final finalResult = snapshot();
      if (!aborted && onUpdate != null) flushReport(finalResult);
      return finalResult;
    } finally {
      reportTimer?.cancel();
      pauseMetadata?.removeListener(resumeMetadata);
    }
  }

  Future<SourceCandidateInfo?> _loadReadySourceCandidateInfo(
    Book current,
    Book candidate, {
    Future<void>? abortTrigger,
  }) async {
    var aborted = false;
    abortTrigger?.then((_) => aborted = true, onError: (_) => aborted = true);
    try {
      final sourceId = candidate.sourceId;
      if (sourceId == null) return null;
      final source = _source(sourceId);
      final loaded = await engine.loadBook(
        source,
        candidate,
        abortTrigger: abortTrigger,
      );
      if (aborted) return null;
      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: loaded,
        bookmarks: const [],
      );
      final mappedIndex = plan.book.position.chapterIndex;
      if (mappedIndex < 0 || mappedIndex >= loaded.chapters.length) return null;
      final mappedChapter = loaded.chapters[mappedIndex];
      final chapter = await engine.loadChapter(
        source,
        mappedChapter,
        abortTrigger: abortTrigger,
        nextChapterUrl: loaded.followingChapterUrl(mappedIndex),
      );
      if (aborted) return null;
      final info = SourceCandidateInfo(
        chapterCount: loaded.chapters.length,
        mappedChapterIndex: mappedIndex,
        mappedChapterTitle: mappedChapter.title,
        latestChapterTitle: loaded.chapters.last.title,
        wordCount: _chapterWordCount(chapter),
      );
      return info.isReadyForDisplay ? info : null;
    } catch (_) {
      // A source that cannot supply the mapped chapter or content is not a
      // usable switch target, so it is deliberately omitted from the list.
      return null;
    }
  }

  ({int index, String id, String title})? _sourceCandidateTarget(Book current) {
    if (current.chapters.isEmpty) return null;
    final index = current.position.chapterIndex
        .clamp(0, current.chapters.length - 1)
        .toInt();
    final chapter = current.chapters[index];
    return (index: index, id: chapter.id, title: chapter.title);
  }

  static int _chapterWordCount(Chapter chapter) =>
      chapter.paragraphs.join().replaceAll(RegExp(r'\s+'), '').runes.length;

  /// Whether [candidate] may be offered as a replacement for the current book.
  ///
  /// Legado matches the name exactly and, when `checkAuthor` is on, requires the
  /// candidate's author to *contain* the current author
  /// (`fName == name && (!checkAuthor || fAuthor.contains(author))` in
  /// `ChangeSourceSearchUseCase.kt`). Containment rather than equality is what
  /// tolerates "天蚕土豆" vs "天蚕土豆 著" across sources.
  static bool _matchesCandidate(
    Book candidate,
    String titleKey,
    String authorKey,
    bool checkAuthor,
  ) {
    if (_matchKey(candidate.title) != titleKey) return false;
    if (!checkAuthor || authorKey.isEmpty) return true;
    return _authorMatches(candidate, authorKey);
  }

  static bool _authorMatches(Book candidate, String authorKey) =>
      authorKey.isNotEmpty && _matchKey(candidate.author).contains(authorKey);

  /// Measured chapter length first, configured source order for ties.
  int _compareCandidates(
    ({Book book, bool authorMatch, int sourceOrder, int candidateOrder}) left,
    ({Book book, bool authorMatch, int sourceOrder, int candidateOrder}) right,
    Map<String, SourceCandidateInfo> infoById,
  ) {
    if (_changeSourceSettings.sortByWordCount) {
      final words = SourceCandidateInfo.compareWords(
        infoById[left.book.id],
        infoById[right.book.id],
      );
      if (words != 0) return words;
    } else {
      final author = (right.authorMatch ? 1 : 0).compareTo(
        left.authorMatch ? 1 : 0,
      );
      if (author != 0) return author;
    }
    final source = left.sourceOrder.compareTo(right.sourceOrder);
    if (source != 0) return source;
    final candidate = left.candidateOrder.compareTo(right.candidateOrder);
    return candidate != 0 ? candidate : left.book.id.compareTo(right.book.id);
  }

  /// Rebinds one shelf book only after target content and persistence succeed.
  /// Rejects a destination change during loading so callers can retry explicitly.
  ///
  /// 不在书架的书（例如还没加入书架、只在发现页看到的搜索结果）换源只做内存
  /// 替换：加载目标书源的书目后直接返回，不写数据库，也没有书签与进度需要迁移，
  /// 与 Legado 对未上架书籍的处理一致。
  /// Rebinds the shelf book only after validating the destination directory
  /// and chapter. [discoveredCandidates] preserves rows already shown if this
  /// switch closes the sheet before the search has finished.
  Future<Book> switchBookSource(
    String bookId,
    Book candidate, {
    SourceCandidateSearchResult? discoveredCandidates,
  }) async {
    final current = book(bookId);
    if (candidate.sourceId == null) {
      throw const SourceException('请选择其他可用书源。');
    }
    if (current == null) {
      final source = _source(candidate.sourceId!);
      return engine.loadBook(source, candidate);
    }
    if (!current.isRemote) {
      throw const SourceException('只有书架中的网络书籍可以换源。');
    }
    if (candidate.sourceId == current.sourceId) {
      throw const SourceException('请选择其他可用书源。');
    }
    final source = _source(candidate.sourceId!);
    var replacement = await engine.loadBook(source, candidate);
    final currentBookmarks = _bookmarks
        .where((bookmark) => bookmark.bookId == current.id)
        .toList();
    final preliminary = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: currentBookmarks,
    );
    final targetIndex = preliminary.book.position.chapterIndex;
    final loadedChapter = await engine.loadChapter(
      source,
      replacement.chapters[targetIndex],
      nextChapterUrl: replacement.followingChapterUrl(targetIndex),
    );
    replacement = replacement.copyWith(
      chapters: [...replacement.chapters]..[targetIndex] = loadedChapter,
    );
    final latest = book(bookId);
    if (latest == null || latest.sourceId != current.sourceId) {
      throw const SourceException('书籍已删除或来源已改变，未执行换源。');
    }
    final latestBookmarks = _bookmarks
        .where((bookmark) => bookmark.bookId == current.id)
        .toList();
    final mapped = const SourceSwitchMapper().plan(
      current: latest,
      replacement: replacement,
      bookmarks: latestBookmarks,
    );
    final plan = const SourceSwitchMapper().applyMigration(
      mapped,
      previous: latest,
      settings: _changeSourceSettings,
    );
    // Only the prefetched destination is validated; do not chase a moving reader.
    if (plan.book.position.chapterIndex != targetIndex) {
      throw const SourceException('阅读位置已变化，目标章节尚未验证，请重试换源。');
    }
    await repository.replaceBookSource(
      plan.book,
      plan.bookmarks,
      expectedSourceId: latest.sourceId,
      expectedTargetSourceId: candidate.sourceId,
      expectedPosition: latest.position,
      candidatesSeen: _candidateSnapshot(
        latest,
        discoveredCandidates ?? SourceCandidateSearchResult(const []),
        DateTime.now().toUtc(),
      ),
    );

    _chapterBindings.remove(bookId);
    final mappedBookmarks = {for (final item in plan.bookmarks) item.id: item};
    _books = _books
        .map((item) => item.id == plan.book.id ? plan.book : item)
        .toList();
    _bookmarks = [
      for (final item in _bookmarks)
        if (mappedBookmarks[item.id] case final mapped?)
          item.copyWithPosition(
            chapterIndex: mapped.chapterIndex,
            paragraphIndex: mapped.paragraphIndex,
          )
        else
          item,
    ];
    _notify();
    return plan.book;
  }

  /// 只把另一书源里对应章节的正文写入当前章节，不改这本书的目录和书源。
  Future<Book> replaceChapterFromSource({
    required String bookId,
    required int chapterIndex,
    required Book candidate,
  }) async {
    await ensureLibraryRest();
    final current = book(bookId);
    if (current == null || !current.isRemote || current.sourceId == null) {
      throw const SourceException('只有网络书籍的当前章节可以换正文。');
    }
    if (chapterIndex < 0 || chapterIndex >= current.chapters.length) {
      throw const SourceException('当前章节已不在目录里。');
    }
    if (candidate.sourceId == null || candidate.sourceId == current.sourceId) {
      throw const SourceException('请选择其他可用书源。');
    }
    final source = _source(candidate.sourceId!);
    final catalog = candidate.chapters.isEmpty
        ? await engine.loadBook(source, candidate)
        : candidate;
    if (catalog.chapters.isEmpty) {
      throw const SourceException('这个书源没有目录。');
    }
    final anchored = current.copyWith(
      position: ReadingPosition(
        chapterIndex: chapterIndex,
        paragraphIndex: current.position.chapterIndex == chapterIndex
            ? current.position.paragraphIndex
            : 0,
      ),
    );
    final mapped = const SourceSwitchMapper().plan(
      current: anchored,
      replacement: catalog,
      bookmarks: const [],
    );
    final targetIndex = mapped.book.position.chapterIndex;
    final loaded = await engine.loadChapter(
      source,
      catalog.chapters[targetIndex],
      nextChapterUrl: catalog.followingChapterUrl(targetIndex),
    );
    final slot = current.chapters[chapterIndex];
    final stored = Chapter(
      id: slot.id,
      title: slot.title,
      url: slot.url,
      paragraphs: loaded.paragraphs,
    );
    final saved = await repository.cacheChapter(
      bookId,
      chapterIndex,
      stored,
      expectedSourceId: current.sourceId!,
      expectedChapterId: slot.id,
    );
    if (!saved) {
      throw const SourceException('书籍来源或章节已变化，未替换本章正文。');
    }
    final updated = current.copyWith(
      chapters: [...current.chapters]..[chapterIndex] = stored,
    );
    _replace(updated);
    return updated;
  }

  /// 把新源的书另存进书架，原书保持不动。字段是否照搬由换源保留项决定。
  Future<Book> addAlongsideFromSource(String bookId, Book candidate) async {
    await ensureLibraryRest();
    final current = book(bookId);
    if (current == null) throw const SourceException('这本书已不在书架。');
    if (candidate.sourceId == null || candidate.sourceId == current.sourceId) {
      throw const SourceException('请选择其他可用书源。');
    }
    final source = _source(candidate.sourceId!);
    final loaded = await engine.loadBook(source, candidate);
    if (loaded.chapters.isEmpty) {
      throw const SourceException('这个书源没有目录。');
    }
    if (book(loaded.id) != null) {
      throw const SourceException('这本新源的书已经在书架上。');
    }
    final mapped = const SourceSwitchMapper().plan(
      current: current,
      replacement: loaded,
      bookmarks: const [],
    );
    final settings = _changeSourceSettings;
    final alongside = loaded.copyWith(
      author: settings.migrateAuthor ? current.author : null,
      description: settings.migrateRemark ? current.description : null,
      category: settings.migrateCategory ? current.category : null,
      coverUrl: settings.migrateCover
          ? (current.coverUrl ?? loaded.coverUrl)
          : null,
      position: settings.migrateReadingProgress
          ? mapped.book.position
          : const ReadingPosition(),
      lastOpenedAt: settings.migrateReadingProgress
          ? current.lastOpenedAt
          : null,
    );
    return addBook(alongside);
  }

  /// 为多本书在选定书源里找同名结果。本地书跳过，当前书源不重复搜索。
  ///
  /// 查找是一本接一本的：批量换源要加载目录，并发会把同一批书源打满。
  Future<List<BatchSourceChangeItem>> previewBatchSourceChange(
    Iterable<String> bookIds,
    Iterable<String> sourceIds, {
    void Function(int done, int total, String title)? onProgress,
  }) async {
    await ensureLibraryRest();
    final selected = [
      for (final id in bookIds)
        if (book(id) case final Book item) item,
    ];
    final allowed = sourceIds.toSet();
    final sources = [
      for (final source in _sources)
        if (source.enabled && source.readsText && allowed.contains(source.id))
          source,
    ];
    final items = <BatchSourceChangeItem>[];
    for (var index = 0; index < selected.length; index++) {
      final current = book(selected[index].id) ?? selected[index];
      onProgress?.call(index + 1, selected.length, current.title);
      if (!current.isRemote) {
        items.add(
          BatchSourceChangeItem(
            book: current,
            status: BatchSourceChangeStatus.skipped,
          ),
        );
        continue;
      }
      Book? best;
      for (final source in sources) {
        if (source.id == current.sourceId) continue;
        try {
          final hits = await engine.search(source, current.title);
          final pick = pickBatchSourceCandidate(
            book: current,
            hits: hits,
            checkAuthor: _changeSourceSettings.checkAuthor,
          );
          if (pick == null) continue;
          final loaded = await engine.loadBook(source, pick);
          if (loaded.chapters.isEmpty) continue;
          if (best == null || loaded.chapters.length > best.chapters.length) {
            best = loaded;
          }
        } catch (_) {
          // 单个书源失败不影响其余书源。
        }
      }
      items.add(
        best == null
            ? BatchSourceChangeItem(
                book: current,
                status: BatchSourceChangeStatus.notFound,
              )
            : BatchSourceChangeItem(
                book: current,
                status: BatchSourceChangeStatus.matched,
                candidate: best,
              ),
      );
    }
    return items;
  }

  /// 把预览里能迁移的书逐本换源。失败的书留下，不回滚已经换成功的。
  Future<BatchSourceChangeResult> applyBatchSourceChange(
    Iterable<BatchSourceChangeItem> items,
  ) async {
    var changed = 0;
    var failed = 0;
    var skipped = 0;
    for (final item in items) {
      final candidate = item.candidate;
      if (item.status != BatchSourceChangeStatus.matched || candidate == null) {
        skipped++;
        continue;
      }
      try {
        await switchBookSource(item.book.id, candidate);
        changed++;
      } catch (_) {
        failed++;
      }
    }
    return BatchSourceChangeResult(
      changed: changed,
      failed: failed,
      skipped: skipped,
    );
  }

  /// Refreshes and validates a cover before publishing its new URL.
  Future<Book> refreshBookCover(String bookId) async {
    final current = book(bookId);
    if (current == null || current.sourceId == null) {
      throw const SourceException('本地书籍没有可刷新的网络封面。');
    }
    final source = _source(current.sourceId!);
    final refreshed = await engine.refreshBookInfo(
      source,
      current,
      canReName: false,
    );
    if (refreshed.coverUrl == null) {
      throw const SourceException('当前书源没有提供封面。');
    }
    await engine.loadCover(source, refreshed.coverUrl!);
    final updated = await repository.updateBookCover(
      bookId,
      refreshed.coverUrl!,
      expectedSourceId: current.sourceId,
    );
    if (updated == null) {
      throw const SourceException('书籍已删除或来源已改变，未保存封面。');
    }
    _replace(updated);
    return updated;
  }

  final Set<String> _coverFetches = {};

  /// Asks the current source for a cover when the shelf only has a placeholder.
  ///
  /// One attempt per book per session. A source that does not provide a cover
  /// leaves the flat placeholder in place.
  Future<void> ensureBookCover(Book value) async {
    if (!value.isRemote || value.coverUrl != null) return;
    if (!_coverFetches.add(value.id)) return;
    try {
      await refreshBookCover(value.id);
    } catch (_) {
      // The source may not publish a cover. The flat placeholder stays.
    }
  }

  /// Loads source-scoped cover bytes without persisting changes.
  /// Returns null when source/cover is absent; source and download failures propagate.
  Future<Uint8List?> loadBookCover(Book value) async {
    if (value.sourceId == null || value.coverUrl == null) return null;
    return engine.loadCover(_source(value.sourceId!), value.coverUrl!);
  }

  Future<ExploreKindSet> resolveExploreKinds(BookSource source) =>
      engine.resolveExploreKinds(source);

  Future<SourceSearchGroup> exploreSource(
    SourceExploreCategory category, {
    int page = 1,
    Map<String, String> exploreInfo = const {},
    Future<void>? abortTrigger,
  }) async {
    try {
      return SourceSearchGroup(
        category.source,
        await engine.explore(
          category.source,
          category.entry,
          page: page,
          exploreInfo: exploreInfo,
          abortTrigger: abortTrigger,
        ),
      );
    } catch (error) {
      return SourceSearchGroup(category.source, [], error: error.toString());
    }
  }

  /// Explores one source's category using the form values its own items
  /// collected, so text/toggle/select kinds reach the request as variables.
  Future<SourceSearchGroup> exploreKind(
    BookSource source,
    ExploreKind kind, {
    int page = 1,
    Future<void>? abortTrigger,
  }) async {
    final info = await repository.exploreInfo(source.id);
    final entry = SourceExploreEntry(title: kind.title, url: kind.url ?? '');
    try {
      return SourceSearchGroup(
        source,
        await engine.explore(
          source,
          entry,
          page: page,
          exploreInfo: info,
          abortTrigger: abortTrigger,
        ),
      );
    } catch (error) {
      return SourceSearchGroup(source, [], error: error.toString());
    }
  }

  /// Sources the discover page lists, in legado's order: `customOrder` first and
  /// only sources that opted into explore.
  List<BookSource> get exploreSources => List.unmodifiable([
    for (final source in _sources)
      if (source.enabled &&
          source.readsText &&
          source.enabledExplore &&
          source.hasExplore)
        source,
  ]);

  /// 换源面板的搜索开关（作者过滤、按字数排序）。
  ChangeSourceSettings get changeSourceSettings => _changeSourceSettings;

  /// 书源列表的排序。和阅读一样记在本机，下次打开仍用上次的选法。
  SourceListSort get sourceListSort => _sourceListSort;

  Future<void> setSourceListSort(SourceListSort sort) async {
    if (_sourceListSort == sort) return;
    _sourceListSort = sort;
    _notify();
    await repository.saveSourceListSort(sort);
  }

  /// 书源列表是否按域名分组。和排序记在同一处。
  bool get sourceListGroupByDomain => _sourceListGroupByDomain;

  Future<void> setSourceListGroupByDomain(bool value) async {
    if (_sourceListGroupByDomain == value) return;
    _sourceListGroupByDomain = value;
    _notify();
    await repository.saveSourceListGroupByDomain(value);
  }

  /// Every group name declared by any installed source, sorted for the filter.
  /// Every user-visible source group.
  ///
  /// Health verdicts are written into `bookSourceGroup` (legado does the same),
  /// but they are not groups the user ever chose — offering `搜索失效` or
  /// `校验超时` as a filter would let the user browse by brokenness and would
  /// contradict the source rows, which already hide those tags.
  List<String> get sourceGroups {
    final groups = <String>{};
    for (final source in _sources) {
      groups.addAll(
        source.groups.where((group) => !SourceHealthTag.isInvalid(group)),
      );
    }
    final sorted = groups.toList()..sort();
    return List.unmodifiable(sorted);
  }

  /// Sources in [group], or every explore source when [group] is null/blank.
  List<BookSource> exploreSourcesInGroup(String? group) {
    final name = group?.trim() ?? '';
    if (name.isEmpty) return exploreSources;
    return List.unmodifiable(
      exploreSources.where((source) => source.groups.contains(name)),
    );
  }

  Future<Map<String, String>> sourceExploreInfo(String sourceId) =>
      repository.exploreInfo(sourceId);

  Future<void> saveSourceExploreInfo(
    String sourceId,
    Map<String, String> values,
  ) => repository.saveExploreInfo(sourceId, values);

  Future<ExploreMainSelection> exploreSelection() =>
      repository.exploreSelection();

  Future<void> saveExploreSelection(ExploreMainSelection selection) =>
      repository.saveExploreSelection(selection);

  /// Recent search keywords, newest first.
  Future<List<String>> searchHistory() => repository.searchHistory();

  /// Records [keyword] at the top of the history and returns the new list.
  Future<List<String>> rememberSearch(String keyword) =>
      repository.rememberSearch(keyword);

  Future<void> clearSearchHistory() => repository.clearSearchHistory();

  Future<void> setSourceEnabledExplore(BookSource source, bool value) async {
    if (!_sources.any((item) => item.id == source.id)) return;
    await repository.setSourceEnabledExplore(source.id, value);
    _sources = _sources
        .map(
          (item) =>
              item.id == source.id ? item.withEnabledExplore(value) : item,
        )
        .toList();
    _notify();
  }

  /// Saves an edited source and refreshes the in-memory list.
  ///
  /// Editing the URL changes the record key (it is legado's primary key), so the
  /// old record is removed first to avoid leaving a duplicate behind.
  /// 保存一条书源的编辑结果。
  ///
  /// `bookSourceUrl` 是书源的主键，用户可以改它。此时新记录以新 id 写入，旧 id
  /// 的记录必须显式删掉，否则书源列表里会出现两条同名记录。
  Future<void> updateSource(BookSource source, {String? previousId}) async {
    final before = previousId ?? source.id;
    await repository.replaceSource(source);
    if (before != source.id) {
      await repository.deleteSource(before);
    }
    _sources = await repository.sources();
    _invalidateSourceReads({before, source.id});
    _notify();
  }

  Future<void> moveSourceToTop(String id) async {
    final moved = await repository.moveSourceToTop(id);
    if (moved == null) return;
    _sources = await repository.sources();
    _notify();
  }

  /// Removes [group] from each selected source. A missing name is ignored.
  Future<void> removeSourceGroup(Iterable<String> ids, String group) async {
    final name = group.trim();
    if (name.isEmpty) return;
    final wanted = ids.toSet();
    var changed = false;
    for (final source in _sources) {
      if (!wanted.contains(source.id) || !source.hasGroup(name)) continue;
      await repository.replaceSource(source.removeGroups([name]));
      changed = true;
    }
    if (!changed) return;
    _sources = await repository.sources();
    _notify();
  }

  /// Adds [group] to each selected source. An existing name is left as-is.
  Future<void> addSourceGroup(Iterable<String> ids, String group) async {
    final name = group.trim();
    if (name.isEmpty) return;
    final wanted = ids.toSet();
    var changed = false;
    for (final source in _sources) {
      if (!wanted.contains(source.id) || source.hasGroup(name)) continue;
      await repository.replaceSource(source.addGroups([name]));
      changed = true;
    }
    if (!changed) return;
    _sources = await repository.sources();
    _notify();
  }

  /// Drops health-check failure tags and `// Error:` notes on the given sources.
  Future<int> clearInvalidSourceMarks(Iterable<String> ids) async {
    final wanted = ids.toSet();
    var cleared = 0;
    for (final source in _sources) {
      if (!wanted.contains(source.id)) continue;
      final hasError = source.comment.contains(BookSource.errorCommentPrefix);
      if (source.invalidGroups.isEmpty && !hasError) continue;
      await repository.replaceSource(
        source.removeInvalidGroups().removeErrorComment(),
      );
      cleared++;
    }
    if (cleared == 0) return 0;
    _sources = await repository.sources();
    _notify();
    return cleared;
  }

  Future<void> moveSourceToBottom(String id) async {
    final moved = await repository.moveSourceToBottom(id);
    if (moved == null) return;
    _sources = await repository.sources();
    _notify();
  }

  /// Moves one source a single step in the manual order. [steps] is -1 or 1.
  Future<void> moveSource(String id, {required int steps}) async {
    final moved = await repository.moveSource(id, steps: steps);
    if (moved == null) return;
    _sources = await repository.sources();
    _notify();
  }

  /// Persists a drag drop using source IDs rather than stale row indices.
  Future<void> moveSourceRelative(
    String id,
    String anchorId, {
    required bool after,
  }) async {
    if (!await repository.moveSourceRelative(id, anchorId, after: after)) {
      return;
    }
    _sources = await repository.sources();
    _notify();
  }

  /// Applies a source-level action from the 换源 candidate list.
  ///
  /// Legado's change-source sheet offers 置顶/置底/停用/删除 per candidate
  /// (`ChangeBookSourceComposeViewModel`), because a bad source is usually
  /// discovered while hunting for a replacement. Returns whether the source is
  /// still installed afterwards, so callers can drop the row.
  Future<bool> applyCandidateSourceAction(
    String sourceId,
    CandidateSourceAction action,
  ) async {
    switch (action) {
      case CandidateSourceAction.top:
        await moveSourceToTop(sourceId);
        return true;
      case CandidateSourceAction.bottom:
        await moveSourceToBottom(sourceId);
        return true;
      case CandidateSourceAction.disable:
        final source = _sources
            .where((item) => item.id == sourceId)
            .firstOrNull;
        if (source == null) return false;
        await setSourceEnabled(source, false);
        return true;
      case CandidateSourceAction.replaceChapter:
      case CandidateSourceAction.coexist:
        throw StateError('这本书的操作不在书源菜单里。');
      case CandidateSourceAction.delete:
        await deleteSource(sourceId);
        return false;
    }
  }

  Future<void> deleteSources(Iterable<String> ids) async {
    final removing = ids.toSet();
    if (removing.isEmpty) return;
    for (final id in removing) {
      await repository.deleteSource(id);
    }
    _invalidateSourceReads(removing);
    _sources = _sources
        .where((source) => !removing.contains(source.id))
        .toList();
    _notify();
  }

  /// The JSON array legado's source manager exports, so a user's library can
  /// leave this app in a format every 阅读 client accepts.
  String exportSourcesJson() => const JsonEncoder.withIndent(
    '  ',
  ).convert([for (final source in _sources) source.toJson()]);

  Future<SourceSearchGroup> _search(
    BookSource source,
    String keyword, {
    required int page,
    Future<void>? abortTrigger,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final books = await engine.search(
        source,
        keyword,
        page: page,
        abortTrigger: abortTrigger,
      );
      watch.stop();
      await _rememberRespondTime(source.id, watch.elapsedMilliseconds);
      return SourceSearchGroup(source, books);
    } catch (error) {
      watch.stop();
      if (error is SourceException &&
          (error.kind == SourceFailureKind.timeout ||
              error.kind == SourceFailureKind.offline)) {
        // Legado sorts a dead source after every source that answered.
        await _rememberRespondTime(
          source.id,
          15000 + watch.elapsedMilliseconds,
        );
      }
      return SourceSearchGroup(source, [], error: error.toString());
    }
  }

  /// A successful search is a response-time sample, same idea as a health check.
  Future<void> _rememberRespondTime(String id, int milliseconds) async {
    if (_disposed || milliseconds < 0) return;
    final current = _sources.where((item) => item.id == id).firstOrNull;
    if (current == null) return;
    final recorded = milliseconds == 0 ? 1 : milliseconds;
    final updated = current.withRespondTime(recorded);
    try {
      await repository.replaceSource(updated);
    } catch (_) {
      return;
    }
    if (_disposed) return;
    _sources = [
      for (final item in _sources)
        if (item.id == id) updated else item,
    ];
    _notify();
  }

  Future<void> updateSettings(ReaderSettings settings) async {
    await repository.saveSettings(settings);
    _settings = settings;
    _notify();
  }

  Future<void> updateChangeSourceSettings(ChangeSourceSettings settings) async {
    await repository.saveChangeSourceSettings(settings);
    _changeSourceSettings = settings;
    _notify();
  }

  /// What a source health check is allowed to probe.
  SourceCheckSettings get sourceCheckSettings => _sourceCheckSettings;

  Future<void> updateSourceCheckSettings(SourceCheckSettings settings) async {
    if (!settings.isUsable) throw const FormatException('至少需要开启搜索或发现检查。');
    final intervalChanged =
        settings.monitorInterval != _sourceCheckSettings.monitorInterval;
    final schedule =
        intervalChanged && settings.monitorInterval.duration != null
        ? (startedAt: _sourceCheckClock().toUtc(), cursor: null)
        : null;
    await repository.saveSourceCheckSettings(settings, schedule: schedule);
    if (_disposed) return;
    _sourceCheckSettings = settings;
    if (schedule != null) _sourceCheckSchedule = schedule;
    if (intervalChanged) {
      if (_sourceHealthBatch?.trigger == SourceHealthTrigger.scheduled) {
        cancelSourceHealthBatch();
      }
      _armSourceCheckTimer();
    }
    _notify();
  }

  Future<ReaderStylePreset> saveReaderStylePreset(
    String name,
    ReaderSettings settings,
  ) async {
    final preset = await repository.saveReaderStylePreset(name, settings);
    _readerStylePresets = [..._readerStylePresets, preset];
    _notify();
    return preset;
  }

  Future<void> deleteReaderStylePreset(String id) async {
    await repository.deleteReaderStylePreset(id);
    _readerStylePresets = _readerStylePresets
        .where((preset) => preset.id != id)
        .toList();
    _notify();
  }

  Future<void> addBookmark(Bookmark bookmark) async {
    final current = book(bookmark.bookId);
    if (current != null &&
        bookmark.chapterIndex >= 0 &&
        bookmark.chapterIndex < current.chapters.length &&
        _cacheClears.contains(_chapterKey(current, bookmark.chapterIndex))) {
      throw StateError('章节缓存正在清理，书签未保存。');
    }
    await repository.saveBookmark(bookmark, expectedBook: current);
    _bookmarks = [
      bookmark,
      ..._bookmarks.where((note) => note.id != bookmark.id),
    ];
    _notify();
  }

  Future<void> deleteBookmark(String id) async {
    await repository.deleteBookmark(id);
    _bookmarks = _bookmarks.where((note) => note.id != id).toList();
    _notify();
  }

  Future<ReaderMark> addReaderMark(
    String bookId,
    int chapterIndex,
    int paragraphIndex, {
    required ReaderMarkColor color,
    required String note,
    String? selectedText,
  }) async {
    final current = book(bookId);
    if (current == null ||
        chapterIndex < 0 ||
        chapterIndex >= current.chapters.length ||
        paragraphIndex < 0 ||
        paragraphIndex >= current.chapters[chapterIndex].paragraphs.length) {
      throw StateError('书籍、章节或段落已变化，未保存段落标注。');
    }
    if (_cacheClears.contains(_chapterKey(current, chapterIndex))) {
      throw StateError('章节缓存正在清理，未保存段落标注。');
    }
    final paragraph = current.chapters[chapterIndex].paragraphs[paragraphIndex];
    final normalizedSelectedText = ReaderMark.validateSelectedText(
      selectedText,
    );
    if (normalizedSelectedText != null &&
        !ReaderMark.hasUniqueOccurrence(paragraph, normalizedSelectedText)) {
      throw const FormatException('选中文字已变化或在段落中不唯一。');
    }
    final mark = await repository.saveReaderMark(
      current,
      chapterIndex,
      paragraphIndex,
      color: color,
      note: note,
      selectedText: normalizedSelectedText,
      paragraphFingerprint: ReaderMark.fingerprint(paragraph),
    );
    _readerMarks = [
      mark,
      ..._readerMarks.where((existing) => existing.id != mark.id),
    ];
    _notify();
    return mark;
  }

  Future<void> deleteReaderMark(String id) async {
    await repository.deleteReaderMark(id);
    _readerMarks = _readerMarks.where((mark) => mark.id != id).toList();
    _notify();
  }

  static String _matchKey(String value) => value.toLowerCase().replaceAll(
    RegExp(r'[\s 　，。！？；：、,.!?;:\-—_《》【】()\[\]]+'),
    '',
  );

  void _replace(Book updated) {
    _books = _books
        .map((item) => item.id == updated.id ? updated : item)
        .toList();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sourceCheckTimer?.cancel();
    cancelSourceHealthBatch();
    for (final abort in _activeSourceChecks.values) {
      if (!abort.isCompleted) abort.complete();
    }
    engine.close();
    sourceImportService.close();
    super.dispose();
  }
}

class SourceExploreCategory {
  const SourceExploreCategory(this.source, this.entry);

  final BookSource source;
  final SourceExploreEntry entry;
  String get id => '${source.id}::${entry.title}::${entry.url}';
}

/// Summary of one user-requested bounded batch; downloaded chapters remain cached.
final class ChapterCacheBatchResult {
  ChapterCacheBatchResult({
    required this.requested,
    required this.completed,
    required this.downloaded,
    required this.skippedCached,
    required Iterable<int> failedIndices,
    required this.cancelled,
  }) : failedIndices = List.unmodifiable(failedIndices);

  final int requested;
  final int completed;
  final int downloaded;
  final int skippedCached;
  final List<int> failedIndices;
  final bool cancelled;
}

/// Ranked manual-switch candidates and failures among searched alternatives.
class SourceCandidateSearchResult {
  SourceCandidateSearchResult(
    Iterable<Book> candidates, {
    this.failedSources = 0,
    Iterable<String> unavailableCandidateSourceIds = const [],
    Map<String, SourceCandidateInfo> candidateInfoById = const {},
    this.pendingMetadata = 0,
    this.isScoped = false,
    this.fromCache = false,
    this.loadedAt,
  }) : candidates = List.unmodifiable(candidates),
       unavailableCandidateSourceIds = Set.unmodifiable(
         unavailableCandidateSourceIds,
       ),
       candidateInfoById = Map.unmodifiable(candidateInfoById);

  final List<Book> candidates;
  final int failedSources;

  /// Enabled alternative sources that did not finish this search. A result with
  /// any of these missing must not replace a complete persisted snapshot.
  final Set<String> unavailableCandidateSourceIds;

  bool get hasCompleteCandidateResults => unavailableCandidateSourceIds.isEmpty;

  /// Metadata is kept separate from [Book] so a search candidate never leaks
  /// source-switch-only state into shelf data or normal discovery results.
  final Map<String, SourceCandidateInfo> candidateInfoById;

  /// Candidate metadata still in the bounded load queue for a live search.
  /// Cached and final results always report zero.
  final int pendingMetadata;

  /// A result restricted to a source selection is not an all-source snapshot.
  final bool isScoped;

  /// True when these results are restored from disk rather than a live search.
  final bool fromCache;

  /// The UTC time of the stored search or first switch snapshot.
  final DateTime? loadedAt;

  SourceCandidateInfo? infoFor(Book candidate) =>
      candidateInfoById[candidate.id];

  /// Drops every candidate that came from [sourceId].
  ///
  /// Deleting or disabling a source from the 换源 list must remove its row at
  /// once; leaving it visible would offer a source that no longer exists.
  SourceCandidateSearchResult withoutSource(String sourceId) {
    final kept = [
      for (final candidate in candidates)
        if (candidate.sourceId != sourceId) candidate,
    ];
    if (kept.length == candidates.length) return this;
    return SourceCandidateSearchResult(
      kept,
      failedSources: failedSources,
      unavailableCandidateSourceIds: unavailableCandidateSourceIds,
      candidateInfoById: {
        for (final candidate in kept)
          candidate.id: ?candidateInfoById[candidate.id],
      },
      pendingMetadata: pendingMetadata,
      isScoped: isScoped,
      fromCache: fromCache,
      loadedAt: loadedAt,
    );
  }
}

/// Per-candidate source actions offered in the 换源 sheet.
///
/// Legado exposes the same four actions on each change-source candidate
/// (`ChangeBookSourceComposeViewModel`): promote, demote, disable and delete a
/// source without leaving the sheet.
enum CandidateSourceAction {
  top,
  bottom,
  disable,
  delete,
  replaceChapter,
  coexist,
}

class SourceSearchGroup {
  const SourceSearchGroup(this.source, this.books, {this.error});
  final BookSource source;
  final List<Book> books;
  final String? error;
}
