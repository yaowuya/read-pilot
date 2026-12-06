import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/reader_settings.dart';
import '../../domain/reader_mark.dart';
import '../../domain/reading_activity.dart';
import '../../services/android_read_aloud.dart';
import '../../services/book_text_rules.dart';
import '../../services/book_text_search.dart';
import '../../services/read_aloud.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../design_icons.dart';
import '../components/note_composer.dart';
import '../components/reader_cache_sheet.dart';
import '../components/reader_mark_sheet.dart';
import '../components/reader_marks_sheet.dart';
import '../components/reader_preferences.dart';
import '../components/reader_search_sheet.dart';
import '../components/reader_toc_sheet.dart';
import '../components/reading_assistant_sheet.dart';
import '../components/selected_note_sheet.dart';
import '../reader/selectable_page_surface.dart';
import '../../application/local_reading_notes.dart';
import '../components/source_switch_sheet.dart';
import '../reader/chapter_load_error.dart';
import '../reader/reader_paginator.dart';
import '../reader/reader_palette.dart';
import '../reader/reader_sheet_route.dart';
import '../reader/reader_paragraph.dart';
import '../reader/reader_typography.dart';
import '../theme.dart';
import 'audio_screen.dart';
import 'finish_screen.dart';
import 'notes_screen.dart';

part 'reader_page_window.dart';

/// 沉浸态 `.reader-head` 固定高度（与 CSS 一致）。
const double _immersiveHeadHeight = 36;

/// Reading line inside the scroll viewport, below the immersive heading.
const double _scrollReadingLine = 20;

// The reference's first text row starts near y=121 on a 390×844 phone.
// TextPainter supplies its own leading: don't add another inset for the title.
// Both layout and pagination consume the same insets (including while tools are open).
const double _paperTop = 20;
const double _paperBottom = 12;
const double _titleBodyGap = 14;

// Keep PageView's native drag distance, velocity and target selection. Only
// shorten the final spring: a slow release otherwise has a long, nearly
// stationary tail before the chapter can be committed on ScrollEnd.
class _ReaderSnapPhysics extends ScrollPhysics {
  const _ReaderSnapPhysics({super.parent});

  static final _snap = SpringDescription.withDampingRatio(
    mass: 0.5,
    stiffness: 500,
    ratio: 1,
  );

  @override
  SpringDescription get spring => _snap;

  @override
  _ReaderSnapPhysics applyTo(ScrollPhysics? ancestor) =>
      _ReaderSnapPhysics(parent: buildParent(ancestor));
}

/// Keeps visible text and saved anchors tied to the current source binding.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.controller,
    required this.bookId,
    this.initialPosition,
    this.readAloud,
  });
  final AppController controller;
  final String bookId;
  final ReadingPosition? initialPosition;
  final ReadAloudController? readAloud;
  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  List<GlobalKey> _paragraphKeys = [];
  Chapter? _chapter;
  Chapter? _displayRaw;
  Chapter? _displayChapter;
  int _displayRulesRevision = -1;
  int _chapterIndex = 0;
  int _paragraphIndex = 0;
  bool _refreshingChapter = false;
  int _requestedParagraphIndex = 0;
  bool _requestedLastPage = false;
  bool _savingJump = false;
  // Only a cached boundary leaves the pager parked on a retractable sentinel.
  bool _retractableTurn = false;
  ({int index, int paragraph, bool atEnd})? _pendingTurn;
  int _generation = 0;
  String? _bindingSourceId;
  String? _bindingChapterId;
  bool _loading = true;
  bool _restoring = true;
  bool _leaving = false;
  bool _routePopped = false;
  bool? _pendingFinished;
  Object? _error;
  String? _saveError;
  Timer? _saveTimer;
  Timer? _prefetchTimer;
  Future<void>? _prefetchInFlight;
  int _prefetchEpoch = 0;
  Timer? _autoReadTimer;
  int? _autoReadSeconds;
  double _lastWidth = 0;
  double _lastFont = 0;
  double _lastHeight = 0;
  PageController? _pageController;
  _ChapterPages? _pageLayout;
  _PageGeometry? _pageGeometry;
  ({String text, TextStyle style, double width, double height})? _titleMeasure;
  // Chapters are immutable. A replacement body, even with the same ID, is a miss.
  final _pageWindow = Map<Chapter, _ChapterPages>.identity();
  bool _warmupQueued = false;
  Completer<void>? _landingFrame;
  int _visiblePage = 0;
  bool _pagedFallback = false;
  // 进入阅读页默认沉浸式：只留紧凑标题与进度，点击正文中部再唤出工具栏。
  bool _chromeVisible = false;
  ReaderTheme? _dayTheme;
  LocalReadingAnchor? _selectedText;
  bool _writingSelectionNote = false;
  int? _scrollTapPointer;
  Offset? _scrollTapOrigin;
  Duration? _scrollTapStarted;
  final _recordedActivityKeys = <String>{};
  late final ReadAloudController _readAloud;
  late final bool _ownsReadAloud;

  AppController get controller => widget.controller;
  Book get book => controller.book(widget.bookId)!;

  Chapter _forDisplay(Chapter raw) {
    final revision = controller.textRulesRevision(widget.bookId);
    if (identical(_displayRaw, raw) &&
        _displayRulesRevision == revision &&
        _displayChapter != null) {
      return _displayChapter!;
    }
    _displayRaw = raw;
    _displayRulesRevision = revision;
    final prepared = _pageWindow[raw];
    _displayChapter = prepared != null && _pageGeometry?.rules == revision
        ? prepared.display
        : _applyDisplayRules(raw);
    return _displayChapter!;
  }

  Chapter _applyDisplayRules(Chapter raw) {
    final paragraphs = BookTextRules.applyChapter(
      raw.paragraphs,
      controller.effectiveTextRules(widget.bookId),
    );
    final title = controller.chapterTitleFormatter(book)(raw.title);
    return title == raw.title && identical(paragraphs, raw.paragraphs)
        ? raw
        : raw.withParagraphs(paragraphs, displayTitle: title);
  }

  ({int paragraphIndex, String raw, String display})? _currentMarkTarget() {
    final rawChapter = _chapter;
    if (rawChapter == null || rawChapter.paragraphs.isEmpty) return null;
    final displayChapter = _forDisplay(rawChapter);
    final paragraphIndex = _visibleParagraph()
        .clamp(0, rawChapter.paragraphs.length - 1)
        .toInt();
    return (
      paragraphIndex: paragraphIndex,
      raw: rawChapter.paragraphs[paragraphIndex],
      display: displayChapter.paragraphs[paragraphIndex],
    );
  }

  Color _markColor(ReaderMarkColor color) => switch (color) {
    ReaderMarkColor.amber => const Color(0xFFF3D77A),
    ReaderMarkColor.mint => const Color(0xFF9AD7BE),
    ReaderMarkColor.blue => const Color(0xFFAFCBEE),
  };

  bool get _hasActiveDisplayRules =>
      controller.effectiveTextRules(widget.bookId).any((rule) => rule.enabled);

  // Display rules may change offsets; only an exact raw quotation is actionable.
  bool get _canMarkSelectedText =>
      _selectedText != null && _chapter != null && !_hasActiveDisplayRules;
  bool get _canExplainSelection =>
      controller.settings.assistantEnabled && _canMarkSelectedText;

  void _onParagraphSelection(int paragraphIndex, String? text) {
    final chapter = _chapter;
    final anchor = text == null || text.isEmpty || _hasActiveDisplayRules
        ? null
        : LocalReadingAnchor.capture(
            book,
            _chapterIndex,
            paragraphIndex,
            selectedText: text,
          );
    if (anchor == null ||
        chapter == null ||
        anchor.chapterId != chapter.id ||
        paragraphIndex >= chapter.paragraphs.length ||
        anchor.fingerprint !=
            ReaderMark.fingerprint(chapter.paragraphs[paragraphIndex])) {
      if (_selectedText != null) setState(() => _selectedText = null);
      return;
    }
    final selected = _selectedText;
    if (selected?.paragraphIndex == paragraphIndex &&
        selected?.fingerprint == anchor.fingerprint &&
        selected?.quote == text) {
      return;
    }
    setState(() => _selectedText = anchor);
  }

  List<ReaderTextHighlight> _rangeHighlights(
    int paragraphIndex,
    String rawParagraph,
  ) => [
    for (final mark in controller.readerRangeMarksAt(
      widget.bookId,
      _chapterIndex,
      paragraphIndex,
      rawParagraph,
    ))
      ReaderTextHighlight(
        text: mark.selectedText!,
        color: _markColor(mark.color),
      ),
  ];

  Widget _markedParagraph(
    int paragraphIndex,
    String rawParagraph,
    Widget child, {
    int? chapterIndex,
  }) {
    final mark = controller.readerMarkAt(
      widget.bookId,
      chapterIndex ?? _chapterIndex,
      paragraphIndex,
      rawParagraph,
    );
    if (mark == null) return child;
    return Semantics(
      container: true,
      label: '段落标注',
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _markColor(mark.color).withValues(alpha: .26),
          borderRadius: BorderRadius.circular(4),
        ),
        // 标注只着色，不能缩窄段落导致测量好的分页重新换行。
        child: child,
      ),
    );
  }

  void _showMarkSheet() {
    final target = _currentMarkTarget();
    if (target == null) {
      showOperationError(context, '当前没有可标注的段落。');
      return;
    }
    final existing = controller.readerMarkAt(
      widget.bookId,
      _chapterIndex,
      target.paragraphIndex,
      target.raw,
    );
    final preview = target.display.length <= 1200
        ? target.display
        : '${target.display.substring(0, 1200)}…';
    showReaderSheet<void>(
      context: context,
      preference: controller.settings.theme,
      builder: (_) => ReaderMarkSheet(
        paragraph: preview,
        mark: existing,
        onSave: (color, note) => controller.addReaderMark(
          widget.bookId,
          _chapterIndex,
          target.paragraphIndex,
          color: color,
          note: note,
        ),
        onDelete: existing == null
            ? null
            : () => controller.deleteReaderMark(existing.id),
      ),
    );
  }

  void _showSelectedTextMarkSheet() {
    final selected = _selectedText;
    final rawChapter = _chapter;
    if (selected == null ||
        rawChapter == null ||
        _hasActiveDisplayRules ||
        selected.paragraphIndex < 0 ||
        selected.paragraphIndex >= rawChapter.paragraphs.length) {
      showOperationError(context, '当前没有可标注的唯一选中文字。');
      return;
    }
    final raw = rawChapter.paragraphs[selected.paragraphIndex];
    if (!ReaderMark.hasUniqueOccurrence(raw, selected.quote)) {
      showOperationError(context, '选中文字已变化或在段落中不唯一。');
      return;
    }
    ReaderMark? existing;
    for (final mark in controller.readerRangeMarksAt(
      widget.bookId,
      _chapterIndex,
      selected.paragraphIndex,
      raw,
    )) {
      if (mark.selectedText == selected.quote) {
        existing = mark;
        break;
      }
    }
    showReaderSheet<void>(
      context: context,
      preference: controller.settings.theme,
      builder: (_) => ReaderMarkSheet(
        paragraph: selected.quote,
        isSelectedText: true,
        mark: existing,
        onSave: (color, note) async {
          final index = selected.resolve(controller.book(widget.bookId));
          if (index == null) throw StateError('无法核对选中文字的原文。');
          final mark = await controller.addReaderMark(
            widget.bookId,
            index,
            selected.paragraphIndex,
            color: color,
            note: note,
            selectedText: selected.quote,
          );
          if (mounted) setState(() => _selectedText = null);
          return mark;
        },
        onDelete: existing == null
            ? null
            : () async {
                await controller.deleteReaderMark(existing!.id);
                if (mounted) setState(() => _selectedText = null);
              },
      ),
    );
  }

  Future<void> _showMarkManager() async {
    final location = await showReaderSheet<ReaderMarkLocation>(
      context: context,
      preference: controller.settings.theme,
      builder: (sheetContext) => ReaderMarksSheet(
        controller: controller,
        bookId: widget.bookId,
        onOpen: (target) => Navigator.pop(sheetContext, target),
      ),
    );
    if (!mounted || location == null) return;
    await _jump(location.chapterIndex, location.paragraphIndex);
  }

  @override
  void initState() {
    super.initState();
    _ownsReadAloud = widget.readAloud == null;
    final supported = AndroidReadAloudEngine.isSupported;
    _readAloud =
        widget.readAloud ??
        ReadAloudController(
          engine: supported ? AndroidReadAloudEngine() : null,
          supported: supported,
        );
    _readAloud.addListener(_onReadAloudChanged);
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    final position = widget.initialPosition ?? book.position;
    _load(
      position.chapterIndex.clamp(0, book.chapters.length - 1),
      position.paragraphIndex,
    );
  }

  void _onReadAloudChanged() {
    if (mounted) setState(() {});
  }

  // A source switch can replace the binding without starting this view's load.
  bool _matchesBinding(Book current) =>
      current.sourceId == _bindingSourceId &&
      _chapterIndex >= 0 &&
      _chapterIndex < current.chapters.length &&
      current.chapters[_chapterIndex].id == _bindingChapterId;

  bool _canUseLoad(int generation) {
    if (!mounted || generation != _generation) return false;
    final current = controller.book(widget.bookId);
    return current != null && _matchesBinding(current);
  }

  void _recordChapterActivity(int generation, Book current, int index) {
    if (!_canUseLoad(generation) ||
        index < 0 ||
        index >= current.chapters.length) {
      return;
    }
    final key = '${current.sourceId}::${current.chapters[index].id}';
    if (!_recordedActivityKeys.add(key)) return;
    final kind = _recordedActivityKeys.length == 1
        ? ReadingActivityKind.opened
        : ReadingActivityKind.chapter;
    unawaited(() async {
      try {
        await controller.recordReadingActivity(
          widget.bookId,
          index,
          kind: kind,
        );
      } catch (_) {
        _recordedActivityKeys.remove(key);
      }
    }());
  }

  void _scheduleRestore(int anchor) {
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_canUseLoad(generation)) _restore(anchor);
    });
  }

  void _scheduleBindingReload() {
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _generation) return;
      final current = controller.book(widget.bookId);
      if (current == null ||
          current.chapters.isEmpty ||
          _matchesBinding(current)) {
        return;
      }
      _pendingFinished = null;
      unawaited(
        _load(
          current.position.chapterIndex.clamp(0, current.chapters.length - 1),
          current.position.paragraphIndex,
        ),
      );
    });
  }

  void _scheduleChapterPrefetch(int generation) {
    _prefetchTimer?.cancel();
    final epoch = ++_prefetchEpoch;
    if (!_canUseLoad(generation) || !book.isRemote || _chapter == null) return;
    final index = _chapterIndex;
    bool active() {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      return epoch == _prefetchEpoch &&
          _canUseLoad(generation) &&
          !_leaving &&
          !_routePopped &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    }

    // Let the first page paint. Only background windows wait for the last
    // transfer; a foreground turn can join that transfer or fetch immediately.
    _prefetchTimer = Timer(const Duration(milliseconds: 120), () async {
      await _prefetchInFlight;
      if (!active()) return;
      final pending = controller.prefetchReadingWindow(
        widget.bookId,
        index,
        isActive: active,
        onNetworkBlocked: (reason) {
          if (active() && ModalRoute.of(context)?.isCurrent == true) {
            showMessage(context, reason);
          }
        },
      );
      _prefetchInFlight = pending;
      try {
        await pending;
      } finally {
        if (identical(_prefetchInFlight, pending)) _prefetchInFlight = null;
      }
    });
  }

  Future<void> _load(int index, int paragraph, {bool atEnd = false}) async {
    final generation = ++_generation;
    _wakeLanding();
    final current = book;
    final target = current.chapters[index];
    final keepReading = _chapter != null && _matchesBinding(current);
    _saveTimer?.cancel();
    _prefetchTimer?.cancel();

    void bindTarget() {
      _bindingSourceId = current.sourceId;
      _bindingChapterId = target.id;
      _chapterIndex = index;
      _requestedParagraphIndex = paragraph;
      _requestedLastPage = atEnd;
      _restoring = true;
      _chapter = null;
      _displayRaw = null;
      _displayChapter = null;
      _displayRulesRevision = -1;
      _pageLayout = null;
      _selectedText = null;
      _pendingTurn = null;
      _retractableTurn = false;
    }

    bool stillRequested() {
      if (!_canUseLoad(generation) || _routePopped) return false;
      final latest = book;
      return latest.sourceId == current.sourceId &&
          latest.url == current.url &&
          index < latest.chapters.length &&
          latest.chapters[index].id == target.id;
    }

    setState(() {
      _error = null;
      if (keepReading) {
        // Keep title, text and progress bound to the readable chapter until the
        // new one is ready. A slow edge turn must not make the whole screen busy.
        _pendingTurn = (index: index, paragraph: paragraph, atEnd: atEnd);
      } else {
        bindTarget();
        _loading = true;
      }
    });
    try {
      final chapter = await controller.chapter(widget.bookId, index);
      if (!stillRequested()) return;
      // A fast swipe can beat prewarming. Keep the settled edge on screen
      // while finishing its existing cursor in slices, not in the landing build.
      final published = book.chapters[index];
      while (keepReading &&
          controller.settings.flow == ReaderFlow.paged &&
          !_pagedFallback) {
        final landing = _pageWindow[chapter];
        if (landing == null ||
            !landing.pending ||
            (!atEnd && paragraph == 0 && landing.hasOpeningSpread)) {
          break;
        }
        await _nextLandingFrame(
          requestFrame: _mayWorkAfterPaint && !_pageMoving,
        );
        if (!stillRequested()) return;
        if (!identical(book.chapters[index], published)) {
          // A refresh replaced the destination's body during a yielded frame.
          await _load(index, paragraph, atEnd: atEnd);
          return;
        }
        if (_mayWorkAfterPaint &&
            !_pageMoving &&
            identical(_pageWindow[chapter], landing)) {
          _advancePageWork([landing]);
        }
      }
      setState(() {
        bindTarget();
        _chapter = chapter;
        _loading = false;
        _paragraphIndex = atEnd
            ? chapter.paragraphs.length - 1
            : paragraph.clamp(0, chapter.paragraphs.length - 1);
        _paragraphKeys = List.generate(
          chapter.paragraphs.length,
          (_) => GlobalKey(),
        );
      });
      _recordChapterActivity(generation, current, index);
      _scheduleChapterPrefetch(generation);
      // 段落偏移依赖本轮布局；字号或视口变化后也要重新定位。
      _scheduleRestore(_paragraphIndex);
    } catch (error) {
      if (stillRequested()) {
        _stopAutoRead();
        setState(() {
          // Remember the failed destination for retry, but do not discard the
          // last readable chapter or save a position in a failed download.
          if (keepReading) _pageLayout = null;
          _retractableTurn = false;
          _loading = false;
          _error = error;
          _chromeVisible = true;
        });
      }
    }
  }

  /// Re-fetches the current chapter body from its source and re-anchors the
  /// reader to the paragraph on screen.
  ///
  /// This is the menu action for chapters whose upstream text changed: it
  /// bypasses the cached body without switching books or sources. The previous
  /// text stays on screen if the download or cache write fails.
  Future<void> _refreshChapter() async {
    if (_refreshingChapter ||
        _loading ||
        _pendingTurn != null ||
        _savingJump ||
        _chapter == null ||
        !book.isRemote) {
      return;
    }
    final generation = _generation;
    final index = _chapterIndex;
    final anchor = _visibleParagraph();
    setState(() => _refreshingChapter = true);
    try {
      final refreshed = await controller.refreshChapter(widget.bookId, index);
      if (!_canUseLoad(generation)) return;
      setState(() {
        _chapter = refreshed;
        _error = null;
        _displayRaw = null;
        _displayChapter = null;
        _displayRulesRevision = -1;
        _pageLayout = null;
        _selectedText = null;
        _restoring = true;
        _requestedLastPage = false;
        _paragraphIndex = anchor.clamp(0, refreshed.paragraphs.length - 1);
        _paragraphKeys = List.generate(
          refreshed.paragraphs.length,
          (_) => GlobalKey(),
        );
      });
      _scheduleRestore(_paragraphIndex);
      _scheduleChapterPrefetch(generation);
      if (mounted) showMessage(context, '本章已刷新');
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _refreshingChapter = false);
    }
  }

  void _restore(int index) {
    if (!mounted || _chapter == null) return;
    if (controller.settings.flow == ReaderFlow.paged && !_pagedFallback) {
      _paragraphIndex = _requestedLastPage && _pageLayout != null
          ? _pageLayout!.pages[_visiblePage].anchorParagraphIndex
          : index;
      _requestedLastPage = false;
      _restoring = false;
      unawaited(_persist());
      return;
    }
    if (!_scroll.hasClients) return;
    final target = _paragraphKeys[index.clamp(0, _paragraphKeys.length - 1)]
        .currentContext
        ?.findRenderObject();
    if (index == 0) {
      _scroll.jumpTo(0);
    } else if (target != null) {
      final offset = RenderAbstractViewport.of(
        target,
      ).getOffsetToReveal(target, 0).offset;
      _scroll.jumpTo(
        (offset - _scrollReadingLine).clamp(
          0,
          _scroll.position.maxScrollExtent,
        ),
      );
    }
    _paragraphIndex = index;
    _requestedLastPage = false;
    _restoring = false;
    unawaited(_persist());
  }

  int _visibleParagraph() {
    if (controller.settings.flow == ReaderFlow.paged && !_pagedFallback) {
      return _paragraphIndex;
    }
    if (_restoring || !_scroll.hasClients) return _paragraphIndex;
    var visible = 0;
    for (var index = 0; index < _paragraphKeys.length; index++) {
      final target = _paragraphKeys[index].currentContext?.findRenderObject();
      if (target == null) continue;
      final offset = RenderAbstractViewport.of(
        target,
      ).getOffsetToReveal(target, 0).offset;
      if (offset <=
          _scroll.offset + _scrollReadingLine + precisionErrorTolerance) {
        visible = index;
      } else {
        break;
      }
    }
    return visible;
  }

  void _onScroll() {
    if (_loading || _restoring) return;
    _paragraphIndex = _visibleParagraph();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), _persist);
  }

  ReadingPosition get _currentPosition => ReadingPosition(
    chapterIndex: _chapterIndex,
    paragraphIndex: _paragraphIndex,
  );

  Future<bool> _persist({bool? finished}) async {
    _saveTimer?.cancel();
    final current = controller.book(widget.bookId);
    if (current == null || !_matchesBinding(current)) return false;
    final generation = _generation;
    // 完成标记失败后，重试和自动保存都必须保留原操作意图。
    if (finished != null) _pendingFinished = finished;
    if (_chapter == null || _loading) return _pendingFinished == null;
    final pendingFinished = _pendingFinished;
    try {
      await controller.savePosition(
        widget.bookId,
        _currentPosition,
        finished: pendingFinished,
      );
      if (!_canUseLoad(generation)) return false;
      if (_pendingFinished == pendingFinished) _pendingFinished = null;
      if (mounted && _saveError != null) setState(() => _saveError = null);
      return true;
    } catch (_) {
      if (_canUseLoad(generation)) {
        setState(() => _saveError = '阅读进度暂未保存，请检查本机存储空间。');
      }
      return false;
    }
  }

  Future<void> _retrySave() async {
    await _persist();
  }

  void _popReader() {
    // 路由退出动画期间仍然 mounted；迟到的保存完成不能再次弹出书架。
    if (!mounted || _routePopped) return;
    _routePopped = true;
    Navigator.of(context).pop();
  }

  void _discardAndLeave() {
    _leaving = true;
    _popReader();
  }

  Future<void> _markFinished() async {
    if (_loading || _chapter == null) return;
    if (await _persist(finished: true) && mounted) {
      try {
        await controller.recordReadingActivity(
          widget.bookId,
          _chapterIndex,
          kind: ReadingActivityKind.finished,
        );
      } catch (_) {
        // Reading completion remains saved even if optional local history fails.
      }
      if (!mounted) return;
      final finishedBook = book;
      final readerRoute = ModalRoute.of(context);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => FinishScreen(
            controller: controller,
            book: finishedBook,
            onShelf: () {
              // A reader can also be opened from Discover or Profile. Simply
              // popping to the first route would leave that tab selected.
              Navigator.of(context).pushNamedAndRemoveUntil('/', (_) => false);
            },
            onOpenNote: (note) {
              Navigator.of(
                context,
              ).popUntil((route) => route == readerRoute || route.isFirst);
              unawaited(_jump(note.chapterIndex, note.paragraphIndex));
            },
          ),
        ),
      );
    }
  }

  Future<void> _openAudio() async {
    if (_chapter == null || _loading || _savingJump || _pendingTurn != null) {
      return;
    }
    _stopAutoRead();
    final generation = _generation;
    final entry = book;
    final index = _chapterIndex;
    final paragraph = _visibleParagraph();
    ReadingPosition? chosen;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AudioScreen(
          controller: controller,
          book: entry,
          chapterIndex: index,
          paragraphIndex: paragraph,
          readAloud: _readAloud,
          onChapterSelected: (position) => chosen = position,
        ),
      ),
    );
    // Closing or seeking within the same chapter is not a reading-position write.
    final target = chosen;
    if (!mounted ||
        target == null ||
        _leaving ||
        _routePopped ||
        generation != _generation) {
      return;
    }
    final latest = controller.book(widget.bookId);
    final i = target.chapterIndex;
    if (latest == null ||
        latest.sourceId != entry.sourceId ||
        latest.url != entry.url ||
        i >= latest.chapters.length ||
        latest.chapters[i].id != entry.chapters[i].id ||
        latest.chapters[i].url != entry.chapters[i].url) {
      return;
    }
    await _jump(i, target.paragraphIndex);
  }

  Future<void> _jump(int chapterIndex, [int paragraph = 0]) =>
      _navigate(chapterIndex, paragraph: paragraph);

  void _returnToContentPage() {
    final pages = _pageController;
    if (pages == null || !pages.hasClients || _pageLayout == null) return;
    pages.jumpToPage((_chapterIndex > 0 ? 1 : 0) + _visiblePage);
  }

  void _cancelPendingTurn() {
    if (_pendingTurn == null && !_retractableTurn) return;
    _retractableTurn = false;
    // A new destination or close wins, even while its progress write is pending.
    ++_generation;
    _wakeLanding();
    setState(() => _pendingTurn = null);
  }

  Future<void> _navigate(
    int index, {
    int paragraph = 0,
    bool boundary = false,
  }) async {
    if (_loading ||
        _leaving ||
        _routePopped ||
        index < 0 ||
        index >= book.chapters.length) {
      return;
    }
    final atEnd = boundary && index < _chapterIndex;
    if (boundary && !book.chapters[index].isCached) _returnToContentPage();
    if (_savingJump ||
        (_error == null &&
            _pendingTurn ==
                (index: index, paragraph: paragraph, atEnd: atEnd))) {
      return;
    }
    _savingJump = true;
    if (_error == null) _cancelPendingTurn();
    _retractableTurn = boundary && book.chapters[index].isCached;
    final generation = _generation;
    try {
      unawaited(_readAloud.stop());
      if (!await _persist()) {
        _retractableTurn = false;
        if (boundary && _canUseLoad(generation)) _returnToContentPage();
        return;
      }
    } finally {
      _savingJump = false;
    }
    if (_canUseLoad(generation) && !_leaving && !_routePopped) {
      await _load(index, paragraph, atEnd: atEnd);
    }
  }

  Future<void> _leave() async {
    if (_leaving || _routePopped) return;
    _stopAutoRead();
    unawaited(_readAloud.stop());
    _leaving = true;
    if (_error == null) _cancelPendingTurn();
    if (await _persist()) {
      _popReader();
    } else {
      _leaving = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _schedulePageWarmup();
      _scheduleChapterPrefetch(_generation);
    } else {
      ++_prefetchEpoch;
      _prefetchTimer?.cancel();
      _stopAutoRead();
      unawaited(_readAloud.stop());
      unawaited(_persist());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wakeLanding();
    _readAloud.removeListener(_onReadAloudChanged);
    if (_ownsReadAloud) {
      _readAloud.dispose();
    } else {
      unawaited(_readAloud.stop());
    }
    _saveTimer?.cancel();
    _prefetchTimer?.cancel();
    _autoReadTimer?.cancel();
    _scroll.dispose();
    _pageController?.dispose();
    super.dispose();
  }

  void _clearScrollTap() {
    _scrollTapPointer = null;
    _scrollTapOrigin = null;
    _scrollTapStarted = null;
  }

  Widget _buildScrollingChapter({
    required double width,
    required Chapter chapter,
    required ReaderSettings settings,
    required Color ink,
    required Color muted,
  }) => Listener(
    // A short center tap opens tools; any short tap on exposed text closes them.
    onPointerDown: (event) {
      final x = event.localPosition.dx;
      if (!_chromeVisible && (x < width / 3 || x > width * 2 / 3)) {
        _clearScrollTap();
        return;
      }
      _scrollTapPointer = event.pointer;
      _scrollTapOrigin = event.localPosition;
      _scrollTapStarted = event.timeStamp;
    },
    onPointerMove: (event) {
      if (event.pointer == _scrollTapPointer &&
          (event.localPosition - _scrollTapOrigin!).distance > 12) {
        _clearScrollTap();
      }
    },
    onPointerUp: (event) {
      final elapsed = _scrollTapStarted == null
          ? null
          : event.timeStamp - _scrollTapStarted!;
      final tapped =
          event.pointer == _scrollTapPointer &&
          elapsed != null &&
          elapsed >= Duration.zero &&
          elapsed <= const Duration(milliseconds: 300) &&
          (event.localPosition - _scrollTapOrigin!).distance <= 12;
      _clearScrollTap();
      if (tapped) _toggleChrome();
    },
    onPointerCancel: (event) {
      if (event.pointer == _scrollTapPointer) _clearScrollTap();
    },
    child: Builder(
      builder: (context) {
        final horizontal = _chapterSideMargin(width);
        final bodyStyle = _bodyStyle(settings, ink);
        return SingleChildScrollView(
          key: const Key('reader-scrolling-view'),
          controller: _scroll,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontal,
                  _paperTop,
                  horizontal,
                  _paperBottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      chapter.title,
                      textScaler: TextScaler.noScaling,
                      style: _chapterTitleStyle(settings, ink),
                    ),
                    const SizedBox(height: _titleBodyGap),
                    for (
                      var index = 0;
                      index < chapter.paragraphs.length;
                      index++
                    )
                      Padding(
                        key: _paragraphKeys[index],
                        padding: EdgeInsets.only(
                          bottom: settings.paragraphSpacing,
                        ),
                        child: _markedParagraph(
                          index,
                          _chapter!.paragraphs[index],
                          ReaderParagraph(
                            text: chapter.paragraphs[index],
                            selectable: !_hasActiveDisplayRules,
                            highlights: _hasActiveDisplayRules
                                ? const []
                                : _rangeHighlights(
                                    index,
                                    _chapter!.paragraphs[index],
                                  ),
                            onSelectionChanged: _hasActiveDisplayRules
                                ? null
                                : (text) => _onParagraphSelection(index, text),
                            style: bodyStyle,
                          ),
                        ),
                      ),
                    const SizedBox(height: 32),
                    Center(
                      child: Text(
                        _chapterIndex + 1 == book.chapters.length
                            ? (book.isExcerpt ? '本书节选至此，感谢阅读。' : '全文完。')
                            : '本章结束，继续下一章。',
                        style: TextStyle(fontSize: 13, color: muted),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );

  // PageView.onPageChanged fires at the midpoint, even if the user is still
  // dragging back. Only adopt a new anchor/chapter once the page has landed.
  // Defer beyond the notification so jumpToPage recovery cannot re-enter the
  // ScrollPosition that is finishing its ballistic activity.
  void _settlePagedTurn(
    PageController pages,
    _ChapterPages layout,
    int chapterIndex,
  ) {
    scheduleMicrotask(() {
      if (!mounted ||
          _loading ||
          _restoring ||
          _leaving ||
          _routePopped ||
          !identical(pages, _pageController) ||
          !identical(layout, _pageLayout) ||
          _chapterIndex != chapterIndex ||
          !pages.hasClients ||
          pages.position.isScrollingNotifier.value) {
        return;
      }
      final page = pages.page;
      if (page == null || (page - page.round()).abs() > .001) return;
      final contentIndex = page.round() - (chapterIndex > 0 ? 1 : 0);
      if (contentIndex < 0 || contentIndex >= layout.pages.length) {
        unawaited(
          _navigate(chapterIndex + (contentIndex < 0 ? -1 : 1), boundary: true),
        );
        return;
      }
      if (_retractableTurn) _cancelPendingTurn();
      if (_visiblePage == contentIndex) return;
      setState(() {
        _selectedText = null;
        _visiblePage = contentIndex;
        _paragraphIndex = layout.pages[contentIndex].anchorParagraphIndex;
      });
      _saveTimer?.cancel();
      _saveTimer = Timer(const Duration(milliseconds: 500), _persist);
    });
  }

  Future<void> _turnPage(
    int delta,
    int pageCount, {
    required bool animate,
  }) async {
    final pages = _pageController;
    if (_loading ||
        _restoring ||
        pages == null ||
        !pages.hasClients ||
        pages.position.isScrollingNotifier.value) {
      return;
    }
    final current = (pages.page ?? 0).round();
    final target = (current + delta).clamp(0, pageCount - 1);
    if (target == current) return;
    if (!animate) {
      // A tap cuts directly; its scroll-end notification still commits the
      // same chapter/paragraph anchor as a completed drag.
      pages.jumpToPage(target);
      return;
    }
    await pages.animateToPage(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  /// 进度滑条跳到本章第 [contentPage] 页（从 0 起）。
  Future<void> _goToPage(int contentPage) async {
    final pages = _pageController;
    final layout = _pageLayout;
    if (_loading ||
        _restoring ||
        pages == null ||
        layout == null ||
        !pages.hasClients) {
      return;
    }
    final target = contentPage.clamp(0, layout.pages.length - 1);
    if (_visiblePage == target) return;
    final leading = _chapterIndex > 0 ? 1 : 0;
    await pages.animateToPage(
      leading + target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  bool get _autoReadActive => _autoReadTimer != null;

  bool get _canStartAutoRead =>
      !_loading &&
      !_restoring &&
      controller.settings.flow == ReaderFlow.paged &&
      !_pagedFallback &&
      _pageLayout != null;

  void _showAutoReadControls() {
    if (!_autoReadActive && !_canStartAutoRead) return;
    showDialog<void>(
      context: context,
      builder: (routeContext) => Theme(
        data: appTheme(
          ReaderPalette.effective(
            routeContext,
            controller.settings.theme,
          ).brightness,
        ),
        child: Builder(
          builder: (dialogContext) => AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 24,
            ),
            title: const Text('自动翻页'),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _autoReadActive
                          ? '当前每 ${_autoReadSeconds!} 秒翻一页。到最后一页、离开读者或切换滚动阅读时会停止。'
                          : '只在分页阅读中可用。到最后一页、离开读者或切换滚动阅读时会停止。',
                      style: TextStyle(
                        color: dialogContext.appColors.muted,
                        height: 1.7,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_autoReadActive)
                      ListTile(
                        key: const Key('reader-auto-read-stop'),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(DesignIcons.pause),
                        title: const Text('停止自动翻页'),
                        onTap: () {
                          _stopAutoRead();
                          Navigator.pop(dialogContext);
                        },
                      )
                    else
                      for (final seconds in [5, 10, 20])
                        ListTile(
                          key: Key('reader-auto-read-$seconds'),
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(DesignIcons.timer),
                          title: Text('$seconds 秒 / 页'),
                          onTap: () {
                            _startAutoRead(seconds);
                            Navigator.pop(dialogContext);
                          },
                        ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _startAutoRead(int seconds) {
    if (seconds <= 0 ||
        _loading ||
        _restoring ||
        controller.settings.flow != ReaderFlow.paged ||
        _pagedFallback) {
      return;
    }
    _autoReadTimer?.cancel();
    setState(() => _autoReadSeconds = seconds);
    _autoReadTimer = Timer.periodic(Duration(seconds: seconds), (_) {
      unawaited(_advanceAutoRead());
    });
  }

  void _stopAutoRead({bool notify = true}) {
    _autoReadTimer?.cancel();
    _autoReadTimer = null;
    if (_autoReadSeconds == null) return;
    if (notify && mounted) {
      setState(() => _autoReadSeconds = null);
    } else {
      _autoReadSeconds = null;
    }
  }

  Future<void> _advanceAutoRead() async {
    if (!mounted ||
        !_autoReadActive ||
        _loading ||
        _restoring ||
        controller.settings.flow != ReaderFlow.paged ||
        _pagedFallback) {
      _stopAutoRead();
      return;
    }
    final layout = _pageLayout;
    final pages = _pageController;
    if (layout == null || pages == null || !pages.hasClients) return;
    final hasPrevious = _chapterIndex > 0;
    final hasNext = !layout.pending && _chapterIndex + 1 < book.chapters.length;
    final itemCount =
        layout.pages.length + (hasPrevious ? 1 : 0) + (hasNext ? 1 : 0);
    final currentPage = (pages.page ?? 0).round();
    if (!hasNext && currentPage >= itemCount - 1) {
      if (!layout.pending) _stopAutoRead();
      return;
    }
    await _turnPage(1, itemCount, animate: true);
  }

  void _toggleChrome() => setState(() => _chromeVisible = !_chromeVisible);

  /// 设计稿 `reader-footer` 右侧：`进度% · 页/总页`；顶部已有章名时不重复展示。
  double _liveReadingProgress(ReaderSettings settings) {
    final chapters = book.chapters.length;
    if (chapters == 0) return book.progress;
    if (book.finished) return 1;
    final inChapter =
        settings.flow == ReaderFlow.paged &&
            !_pagedFallback &&
            _pageLayout?.pending == false
        ? (_visiblePage + 1) / math.max(1, _pageLayout!.pages.length)
        : () {
            final count = _chapter?.paragraphs.length ?? 0;
            if (count == 0) return 0.0;
            return _visibleParagraph() / count;
          }();
    return ((_chapterIndex + inChapter.clamp(0, 1)) / chapters).clamp(0, 1);
  }

  double _chapterSideMargin(double width) => width <= 370
      ? 24
      : width < 650
      ? 29
      : 48;

  TextStyle _bodyStyle(ReaderSettings settings, Color ink) => TextStyle(
    inherit: false,
    fontFamily: ReaderTypography.family(settings.serif),
    fontSize: settings.fontSize,
    fontWeight: settings.boldText ? FontWeight.bold : FontWeight.w400,
    height: settings.lineHeight,
    letterSpacing: .7,
    color: ink,
  );

  TextStyle _chapterTitleStyle(ReaderSettings settings, Color ink) => TextStyle(
    inherit: false,
    fontFamily: ReaderTypography.family(settings.serif),
    fontSize: 26,
    fontWeight: const FontWeight(550),
    height: 1.5,
    letterSpacing: 1,
    color: ink,
  );

  String _immersiveFooterLabel(ReaderSettings settings) {
    final percent = (_liveReadingProgress(settings) * 100).round();
    if (settings.flow == ReaderFlow.paged && !_pagedFallback) {
      final layout = _pageLayout;
      if (layout == null || layout.pending) {
        return '$percent% · 第${_visiblePage + 1}页';
      }
      return '$percent% · ${_visiblePage + 1}/${layout.pages.length}';
    }
    return '$percent% · 滚动';
  }

  /// 设计稿 `reader-more`：离线/换源/搜索/笔记/读完等；自动翻页与标注等不在「阅读设置」里。
  List<Widget> _readerAuxiliaryToolRows(BuildContext sheetContext) => [
    const SectionLabel('辅助能力'),
    ListTile(
      key: const Key('reader-auto-read'),
      contentPadding: EdgeInsets.zero,
      title: const Text('自动翻页'),
      subtitle: Text(
        _autoReadActive ? '当前每 ${_autoReadSeconds!} 秒翻一页' : '仅支持分页阅读',
      ),
      trailing: Icon(_autoReadActive ? DesignIcons.pause : DesignIcons.timer),
      enabled: _autoReadActive || _canStartAutoRead,
      onTap: _autoReadActive || _canStartAutoRead
          ? () {
              Navigator.pop(sheetContext);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _showAutoReadControls();
              });
            }
          : null,
    ),
    ListTile(
      key: const Key('reader-read-aloud'),
      contentPadding: EdgeInsets.zero,
      title: const Text('设备朗读'),
      subtitle: Text(
        _readAloud.isSpeaking
            ? '正在朗读当前章节'
            : (_readAloud.isSupported ? '使用设备已安装的中文语音' : '仅 Android 设备可用'),
      ),
      trailing: Icon(
        _readAloud.isSpeaking ? DesignIcons.stopCircle : DesignIcons.volume,
      ),
      onTap: () {
        Navigator.pop(sheetContext);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openAudio();
        });
      },
    ),
    ListTile(
      key: const Key('reader-mark'),
      contentPadding: EdgeInsets.zero,
      title: const Text('段落标注'),
      subtitle: const Text('标注当前显示段落，可添加本地备注'),
      trailing: const Icon(DesignIcons.highlighter),
      onTap: () {
        Navigator.pop(sheetContext);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showMarkSheet();
        });
      },
    ),
    ListTile(
      key: const Key('reader-selected-text-mark'),
      contentPadding: EdgeInsets.zero,
      title: const Text('选中文字标注'),
      subtitle: Text(
        _hasActiveDisplayRules
            ? '正文显示替换启用时不可使用'
            : _canMarkSelectedText
            ? '已选择唯一文字片段'
            : '长按并拖动选择当前段落文字',
      ),
      trailing: const Icon(DesignIcons.type),
      enabled: _canMarkSelectedText,
      onTap: !_canMarkSelectedText
          ? null
          : () {
              Navigator.pop(sheetContext);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _showSelectedTextMarkSheet();
              });
            },
    ),
    ListTile(
      key: const Key('reader-selected-explain'),
      contentPadding: EdgeInsets.zero,
      title: const Text('解释这段文字'),
      subtitle: Text(
        _canExplainSelection
            ? '用本机已读内容回顾这一段，不连接模型'
            : !controller.settings.assistantEnabled
            ? '阅读助手已在设置中关闭'
            : '长按并拖动选择当前段落文字',
      ),
      trailing: const Icon(DesignIcons.sparkles),
      enabled: _canExplainSelection,
      onTap: !_canExplainSelection
          ? null
          : () {
              Navigator.pop(sheetContext);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _openSelectionAssistant();
              });
            },
    ),
    ListTile(
      key: const Key('reader-mark-manager'),
      contentPadding: EdgeInsets.zero,
      title: const Text('段落标注管理'),
      subtitle: Text(
        '本书已保存 ${controller.readerMarks(widget.bookId).length} 条本地标注',
      ),
      trailing: const Icon(DesignIcons.bookmark),
      onTap: () {
        Navigator.pop(sheetContext);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_showMarkManager());
        });
      },
    ),
  ];

  void _showReaderMoreSheet() {
    showReaderSheet<void>(
      context: context,
      preference: controller.settings.theme,
      builder: (sheetContext) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 0, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '阅读工具',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: ReaderPalette.effective(
                          sheetContext,
                          controller.settings.theme,
                        ).ink,
                      ),
                    ),
                  ),
                  CircleIconButton(
                    icon: DesignIcons.close,
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheetContext),
                  ),
                ],
              ),
            ),
            if (book.isRemote)
              ListRow(
                icon: DesignIcons.sheetDownload,
                title: '离线阅读',
                subtitle: '下载后，没有网络也能读',
                onTap: () {
                  Navigator.pop(sheetContext);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    showReaderSheet<void>(
                      context: context,
                      preference: controller.settings.theme,
                      builder: (_) =>
                          ReaderCacheSheet(controller: controller, book: book),
                    );
                  });
                },
              ),
            if (book.isRemote)
              ListRow(
                icon: DesignIcons.toolSource,
                title: '更换来源',
                subtitle: '保留进度，重新匹配章节',
                onTap: _loading
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) unawaited(_changeSource());
                        });
                      },
              ),
            KeyedSubtree(
              key: const Key('reader-search'),
              child: ListRow(
                icon: DesignIcons.sheetSearch,
                title: '搜索已下载内容',
                onTap: _chapter == null
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) unawaited(_showSearch());
                        });
                      },
              ),
            ),
            KeyedSubtree(
              key: const Key('reader-tool-notes'),
              child: ListRow(
                icon: DesignIcons.toolNotes,
                title: '读书笔记',
                subtitle: '查看本书的想法与划线',
                onTap: () {
                  Navigator.pop(sheetContext);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _openNotes(book);
                  });
                },
              ),
            ),
            ListRow(
              icon: DesignIcons.selectionHighlight,
              title: '选择文字与写笔记',
              subtitle: controller.settings.flow == ReaderFlow.scrolling
                  ? null
                  : '切换到上下滚动后可选择文字',
              onTap: controller.settings.flow == ReaderFlow.scrolling
                  ? () {
                      Navigator.pop(sheetContext);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) showMessage(context, '长按正文选择文字。');
                      });
                    }
                  : null,
            ),
            ListRow(
              icon: DesignIcons.sheetMarkDone,
              title: '标记为已读完',
              onTap: book.finished
                  ? null
                  : () {
                      Navigator.pop(sheetContext);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) unawaited(_markFinished());
                      });
                    },
            ),
            _themeToolRow(sheetContext),
            ..._readerAuxiliaryToolRows(sheetContext),
          ],
        ),
      ),
    );
  }

  Widget _themeToolRow(BuildContext sheetContext) {
    final systemNight =
        MediaQuery.platformBrightnessOf(sheetContext) == Brightness.dark;
    final manualNight = controller.settings.theme == ReaderTheme.dark;
    return KeyedSubtree(
      key: const Key('reader-tool-theme'),
      child: ListRow(
        icon: !systemNight && manualNight ? DesignIcons.sun : DesignIcons.moon,
        title: systemNight
            ? '跟随系统夜间'
            : manualNight
            ? '切换到日间'
            : '切换到夜间',
        onTap: systemNight
            ? null
            : () {
                Navigator.pop(sheetContext);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) unawaited(_toggleTheme());
                });
              },
      ),
    );
  }

  Future<void> _toggleTheme() async {
    if (MediaQuery.platformBrightnessOf(context) == Brightness.dark) return;
    final currentTheme = controller.settings.theme;
    if (currentTheme != ReaderTheme.dark) _dayTheme = currentTheme;
    final nextTheme = currentTheme == ReaderTheme.dark
        ? (_dayTheme ?? ReaderTheme.paper)
        : ReaderTheme.dark;
    try {
      await _updateReaderSettings(
        controller.settings.copyWith(theme: nextTheme),
      );
    } catch (error) {
      if (mounted) {
        showOperationError(context, '阅读主题未保存：${errorMessage(error)}');
      }
    }
  }

  void _clearPageWindow() {
    _pageGeometry = null;
    _pageWindow.clear();
    _pageLayout = null;
  }

  bool get _mayWorkAfterPaint {
    final state = WidgetsBinding.instance.lifecycleState;
    return mounted &&
        !_leaving &&
        !_routePopped &&
        (state == null || state == AppLifecycleState.resumed) &&
        (ModalRoute.isCurrentOf(context) ?? true);
  }

  bool get _pageMoving {
    final view = _pageController;
    return view != null &&
        view.hasClients &&
        view.position.isScrollingNotifier.value;
  }

  void _wakeLanding() {
    final frame = _landingFrame;
    _landingFrame = null;
    frame?.complete();
  }

  Future<void> _nextLandingFrame({required bool requestFrame}) {
    final frame = _landingFrame = Completer<void>();
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (identical(_landingFrame, frame)) _wakeLanding();
    });
    if (requestFrame) binding.ensureVisualUpdate();
    return frame.future;
  }

  // Work after paint; do not lay out an unseen chapter during a user's drag.
  // A held drag needs no ticking animation of its own: the next natural frame
  // (movement or release) checks again. No setState per paragraph/page.
  void _schedulePageWarmup({bool requestFrame = true}) {
    if (_warmupQueued || !_pageWindow.values.any((pages) => pages.pending)) {
      return;
    }
    final binding = WidgetsBinding.instance;
    _warmupQueued = true;
    binding.addPostFrameCallback((_) {
      _warmupQueued = false;
      final view = _pageController;
      if (!_mayWorkAfterPaint ||
          _pendingTurn != null ||
          _pagedFallback ||
          controller.settings.flow != ReaderFlow.paged ||
          view == null ||
          !view.hasClients ||
          !_canUseLoad(_generation)) {
        return;
      }
      if (_pageMoving) {
        _schedulePageWarmup(requestFrame: false);
        return;
      }
      final pending = _pageWindow.values
          .where((pages) => pages.pending)
          .toList();
      // Round-robin across the two neighbors; neither waits for the other's
      // whole chapter. A checkpoint is at most one pagination fragment.
      if (pending.isNotEmpty) {
        final reading = _pageLayout;
        final before = reading != null && reading.pending
            ? reading.pages.length
            : null;
        final nearEnd = before != null && _visiblePage + 2 >= before;
        _advancePageWork(nearEnd ? [reading!] : pending);
        if (before != null &&
            (!reading!.pending || (nearEnd && reading.pages.length > before))) {
          // Publish more turnable pages near the reader, or the final total.
          // Appending never replaces the PageController or resets its anchor.
          setState(() {});
        }
        _schedulePageWarmup();
      }
    });
    if (requestFrame) binding.ensureVisualUpdate();
  }

  static void _advancePageWork(List<_ChapterPages> pending) {
    final budget = Stopwatch()..start();
    for (var step = 0; step < 6; step++) {
      pending[step % pending.length].advance();
      if (budget.elapsedMicroseconds >= 1500 && step + 1 >= pending.length) {
        break;
      }
    }
  }

  double _pagedTitleHeight(String text, TextStyle style, double width) {
    final cached = _titleMeasure;
    if (cached != null &&
        cached.text == text &&
        cached.style == style &&
        cached.width == width) {
      return cached.height;
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width);
    final height = painter.height;
    painter.dispose();
    _titleMeasure = (text: text, style: style, width: width, height: height);
    return height;
  }

  Widget _buildPagedChapter({
    required Chapter chapter,
    required ReaderSettings settings,
    required Color ink,
    required Color muted,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final horizontalPadding = _chapterSideMargin(constraints.maxWidth);
      final contentWidth = math.max(
        1.0,
        math.min(760.0, constraints.maxWidth) - horizontalPadding * 2,
      );

      final contentHeight = math.max(
        1.0,
        constraints.maxHeight - _paperTop - _paperBottom,
      );
      final bodyStyle = _bodyStyle(settings, ink);
      final titleStyle = _chapterTitleStyle(settings, ink);
      final titleLayoutStyle = titleStyle.copyWith(color: Colors.black);
      // A page needs room for the chapter title and a few lines to read;
      // a one-line first page is better presented as a continuous scroll.
      final minimumHeight =
          _pagedTitleHeight(chapter.title, titleLayoutStyle, contentWidth) +
          _titleBodyGap +
          3 * settings.fontSize * settings.lineHeight;
      // Landscape and large accessibility text must remain readable, not crash.
      if (contentHeight < minimumHeight) {
        if (!_pagedFallback) {
          _pagedFallback = true;
          _clearPageWindow();
          _scheduleRestore(_paragraphIndex);
        }
        return _buildScrollingChapter(
          width: constraints.maxWidth,
          chapter: chapter,
          settings: settings,
          ink: ink,
          muted: muted,
        );
      }
      if (_pagedFallback) _pageLayout = null;
      _pagedFallback = false;
      final currentIndex = _chapterIndex;
      final currentRaw = _chapter!;
      final currentBook = book;
      final chapters = currentBook.chapters;
      final geometry = (
        width: contentWidth, height: contentHeight,
        // Paint-only theme/brightness changes must not invalidate page breaks.
        body: bodyStyle.copyWith(color: Colors.black),
        title: titleLayoutStyle,
        spacing: settings.paragraphSpacing, rules: _displayRulesRevision,
        source: currentBook.sourceId, url: currentBook.url,
      );
      if (_pageGeometry != geometry) {
        _pageWindow.clear();
        _pageGeometry = geometry;
      }
      final neighbors = [
        if (currentIndex + 1 < chapters.length) chapters[currentIndex + 1],
        if (currentIndex > 0) chapters[currentIndex - 1],
      ];
      _pageWindow.removeWhere(
        (raw, _) => !identical(raw, currentRaw) && !neighbors.contains(raw),
      );
      for (final raw in [currentRaw, ...neighbors]) {
        if (!raw.isCached) continue;
        _pageWindow.putIfAbsent(
          raw,
          () => _ChapterPages(
            identical(raw, currentRaw)
                ? () => chapter
                : () => _applyDisplayRules(raw),
            geometry,
          ),
        );
      }
      final layout = _pageWindow[currentRaw]!;
      if (_pageLayout != layout) {
        final leading = _chapterIndex > 0 ? 1 : 0;
        final contentPage = layout.landingPage(
          _paragraphIndex,
          atEnd: _requestedLastPage,
        );
        final oldController = _pageController;
        _pageController = PageController(
          initialPage: leading + contentPage,
          keepPage: false,
        );
        _pageLayout = layout;
        _visiblePage = contentPage;
        if (oldController != null) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => oldController.dispose(),
          );
        }
      }

      final pageController = _pageController!;
      _schedulePageWarmup();
      final hasPrevious = currentIndex > 0;
      // An unfinished prefix is not the chapter boundary. Its existing indices
      // never change as the same paginator appends canonical pages.
      final hasNext = !layout.pending && currentIndex + 1 < chapters.length;
      final leading = hasPrevious ? 1 : 0;
      final contentCount = layout.pages.length;
      final itemCount = contentCount + leading + (hasNext ? 1 : 0);
      return Stack(
        // A controller's initialPage only applies to a fresh ScrollPosition.
        // Reusing the outgoing PageView leaves its sentinel under the new header.
        key: ObjectKey(pageController),
        children: [
          NotificationListener<ScrollEndNotification>(
            onNotification: (event) {
              if (event.depth == 0 && event.metrics is PageMetrics) {
                _settlePagedTurn(pageController, layout, currentIndex);
              }
              return false;
            },
            child: PageView.builder(
              key: const Key('reader-paged-view'),
              physics: const _ReaderSnapPhysics(),
              controller: pageController,
              itemCount: itemCount,
              itemBuilder: (context, index) {
                final contentIndex = index - leading;
                final previous = contentIndex < 0;
                final next = contentIndex >= contentCount;
                final pageChapterIndex =
                    currentIndex +
                    (previous
                        ? -1
                        : next
                        ? 1
                        : 0);
                final pageRaw = previous || next
                    ? chapters[pageChapterIndex]
                    : currentRaw;
                final ReaderPage page;
                final _ChapterPages pageLayout;
                if (previous || next) {
                  if (!pageRaw.isCached) {
                    return Center(
                      child: Text(previous ? '正在打开上一章…' : '正在打开下一章…'),
                    );
                  }
                  pageLayout = _pageWindow[pageRaw]!;
                  final preview = pageLayout.edge(previous: previous);
                  if (preview == null) {
                    return _ColdPageEdge(
                      chapter: pageLayout.display,
                      previous: previous,
                      inset: horizontalPadding,
                      titleStyle: titleStyle,
                      bodyStyle: bodyStyle,
                      spacing: settings.paragraphSpacing,
                    );
                  }
                  page = preview;
                } else {
                  pageLayout = layout;
                  page = layout.pages[contentIndex];
                }
                return SelectablePageSurface(
                  chromeVisible: _chromeVisible,
                  onTapZone: (direction) {
                    if (direction == 0) {
                      _toggleChrome();
                    } else {
                      unawaited(
                        _turnPage(direction, itemCount, animate: false),
                      );
                    }
                  },
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          horizontalPadding,
                          _paperTop,
                          horizontalPadding,
                          _paperBottom,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (page.showsChapterHeader) ...[
                              Text(
                                pageLayout.display.title,
                                style: titleStyle,
                                textScaler: TextScaler.noScaling,
                              ),
                              const SizedBox(height: _titleBodyGap),
                            ],
                            for (final fragment in page.fragments)
                              Padding(
                                padding: EdgeInsets.only(
                                  bottom: fragment.trailingSpacing,
                                ),
                                child: _markedParagraph(
                                  fragment.paragraphIndex,
                                  pageRaw.paragraphs[fragment.paragraphIndex],
                                  ReaderParagraph(
                                    text: fragment.text,
                                    selectOnHold:
                                        !previous &&
                                        !next &&
                                        !_hasActiveDisplayRules,
                                    highlights:
                                        previous ||
                                            next ||
                                            _hasActiveDisplayRules
                                        ? const []
                                        : [
                                            if (_selectedText
                                                case final selected?
                                                when selected.paragraphIndex ==
                                                    fragment.paragraphIndex)
                                              ReaderTextHighlight(
                                                text: selected.quote,
                                                color: const Color(0xffd6bd65),
                                              ),
                                            ..._rangeHighlights(
                                              fragment.paragraphIndex,
                                              pageRaw.paragraphs[fragment
                                                  .paragraphIndex],
                                            ),
                                          ],
                                    onSelectionChanged: (value) {
                                      if (_visiblePage == contentIndex &&
                                          identical(_chapter, currentRaw)) {
                                        _onParagraphSelection(
                                          fragment.paragraphIndex,
                                          value,
                                        );
                                      }
                                    },
                                    isContinuation: fragment.isContinuation,
                                    pageBreak: fragment.pageBreak,
                                    style: bodyStyle,
                                  ),
                                  chapterIndex: pageChapterIndex,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Offstage(
            child: Text(
              layout.pending
                  ? '第${_visiblePage + 1}页'
                  : '${_visiblePage + 1}/$contentCount',
              key: const Key('reader-page-indicator'),
            ),
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final settings = controller.settings;
      final current = controller.book(widget.bookId);
      final bindingChanged =
          current != null &&
          current.chapters.isNotEmpty &&
          !_matchesBinding(current);
      if (bindingChanged) _scheduleBindingReload();
      if (_pageGeometry != null &&
          (settings.flow != ReaderFlow.paged ||
              bindingChanged ||
              current == null)) {
        _clearPageWindow();
      }
      final nextDisabled =
          _loading ||
          bindingChanged ||
          ((_chapter == null || _pendingTurn != null) &&
              _chapterIndex + 1 == book.chapters.length) ||
          (_error != null && _pendingTurn?.index == book.chapters.length - 1);
      final palette = ReaderPalette.effective(context, settings.theme);
      final dark = palette.isDark;
      final background = palette.background;
      final ink = palette.ink;
      final muted = palette.muted;
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) _leave();
        },
        child: ReaderPaper(
          palette: palette,
          // A cold failure has no readable chapter to operate on. Keep the
          // reader chrome for an in-place failure only when text already exists.
          child: _chapter == null && _error != null && !bindingChanged
              ? _chapterLoadError(
                  _error!,
                  ink: dark ? ink : AppColors.ink,
                  muted: dark ? const Color(0xFFABAFB7) : AppColors.muted,
                  standalone: true,
                )
              : Scaffold(
                  backgroundColor: background,
                  body: LayoutBuilder(
                    builder: (context, constraints) {
                      final rulesChanged =
                          _displayChapter != null &&
                          _displayRulesRevision !=
                              controller.textRulesRevision(widget.bookId);
                      final changed =
                          _lastWidth != constraints.maxWidth ||
                          _lastFont != settings.fontSize ||
                          _lastHeight != settings.lineHeight ||
                          rulesChanged;
                      if (changed &&
                          !_loading &&
                          _chapter != null &&
                          _lastWidth != 0) {
                        final anchor = _visibleParagraph();
                        _restoring = true;
                        _scheduleRestore(anchor);
                      }
                      _lastWidth = constraints.maxWidth;
                      _lastFont = settings.fontSize;
                      _lastHeight = settings.lineHeight;
                      if (_loading || bindingChanged) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final top = _chromeVisible
                          ? _readerToolTop(
                              background: background,
                              ink: ink,
                              bindingChanged: bindingChanged,
                            )
                          : _readerImmersiveHead(book: book, muted: muted);
                      final tools = _chromeVisible
                          ? _readerToolChrome(
                              palette: palette,
                              book: book,
                              settings: settings,
                              background: background,
                              ink: ink,
                              muted: muted,
                              nextDisabled: nextDisabled,
                            )
                          : null;
                      if (_error != null) {
                        // Keep navigation and recovery actions reachable even when the
                        // landscape viewport cannot fit both toolbars and the error.
                        return SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: constraints.maxHeight,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                top,
                                _chapterLoadError(
                                  _error!,
                                  ink: ink,
                                  muted: muted,
                                ),
                                ?tools,
                              ],
                            ),
                          ),
                        );
                      }
                      final chapter = _forDisplay(_chapter!);
                      // 工具栏用叠层浮在正文之上：高度变化不会改分页可用高度。
                      return Stack(
                        children: [
                          Column(
                            children: [
                              const SafeArea(
                                bottom: false,
                                child: SizedBox(height: _immersiveHeadHeight),
                              ),
                              Expanded(
                                child: settings.flow == ReaderFlow.scrolling
                                    ? _buildScrollingChapter(
                                        width: constraints.maxWidth,
                                        chapter: chapter,
                                        settings: settings,
                                        ink: ink,
                                        muted: muted,
                                      )
                                    : _buildPagedChapter(
                                        chapter: chapter,
                                        settings: settings,
                                        ink: ink,
                                        muted: muted,
                                      ),
                              ),
                              // Keep the real footer's size even under the tool overlay.
                              Visibility(
                                visible: !_chromeVisible,
                                maintainSize: true,
                                maintainState: true,
                                maintainAnimation: true,
                                child: _readerFooter(
                                  chapter.title,
                                  settings,
                                  muted,
                                ),
                              ),
                            ],
                          ),
                          if (tools != null)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: tools,
                            ),
                          if (_selectedText != null)
                            Positioned(
                              left: 22,
                              right: 22,
                              top: _writingSelectionNote
                                  ? constraints.maxHeight * .27
                                  : null,
                              bottom: _writingSelectionNote
                                  ? null
                                  : (_chromeVisible ? 148 : 56),
                              child: _selectionActionBar(),
                            ),
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: Column(
                              children: [
                                top,
                                if (_pendingTurn case final pending?)
                                  if (pending.index <
                                          current!.chapters.length &&
                                      !current.chapters[pending.index].isCached)
                                    const IgnorePointer(
                                      child: LinearProgressIndicator(
                                        minHeight: 2,
                                        semanticsLabel: '正在加载章节',
                                      ),
                                    ),
                                if (_saveError != null)
                                  _saveFailureBanner(_saveError!, palette),
                              ],
                            ),
                          ),
                          if (settings.brightness < 100)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: ColoredBox(
                                  key: const Key('reader-page-dimmer'),
                                  color: Colors.black.withValues(
                                    alpha: 1 - settings.brightness / 100,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
        ),
      );
    },
  );

  Widget _chapterLoadError(
    Object error, {
    required Color ink,
    required Color muted,
    bool standalone = false,
  }) {
    final current = book;
    final retry = _pendingTurn;
    final index = retry?.index ?? _chapterIndex;
    final saved = current.position;
    final savedIndex = saved.chapterIndex.clamp(0, current.chapters.length - 1);
    final cachedIndex = current.chapters[savedIndex].isCached
        ? savedIndex
        : current.chapters.indexWhere((chapter) => chapter.isCached);
    Future<void> readCache() async {
      final latest = controller.book(widget.bookId);
      if (latest == null ||
          !_matchesBinding(latest) ||
          latest.url != current.url ||
          cachedIndex < 0 ||
          cachedIndex >= latest.chapters.length ||
          latest.chapters[cachedIndex].id != current.chapters[cachedIndex].id ||
          latest.chapters[cachedIndex].url !=
              current.chapters[cachedIndex].url ||
          !latest.chapters[cachedIndex].isCached) {
        return;
      }
      // Cache-only recovery restores the last saved paragraph without warming
      // the unavailable chapter that caused this error.
      final restored = _load(
        cachedIndex,
        cachedIndex == savedIndex ? saved.paragraphIndex : 0,
      );
      final generation = _generation;
      await restored;
      if (mounted && _generation == generation) _prefetchTimer?.cancel();
    }

    return ChapterLoadError(
      preference: controller.settings.theme,
      error: error,
      onReturn: standalone
          ? (cachedIndex == savedIndex ? readCache : _leave)
          : null,
      ink: ink,
      muted: muted,
      sourceLabel: current.sourceLabel,
      chapterTitle: current.chapters[index].title,
      cached: current.cachedChapters,
      total: current.chapters.length,
      onRetry: () => _load(
        index,
        retry?.paragraph ?? _requestedParagraphIndex,
        atEnd: retry?.atEnd ?? _requestedLastPage,
      ),
      onReadCache: cachedIndex < 0 ? null : readCache,
      onChangeSource: current.isRemote ? _changeSource : null,
    );
  }

  Widget _saveFailureBanner(String error, ReaderPalette palette) => Container(
    width: double.infinity,
    color: palette.errorBackground,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            error,
            style: TextStyle(color: palette.errorInk, fontSize: 12),
          ),
        ),
        TextButton(
          key: const Key('reader-save-retry'),
          onPressed: _retrySave,
          child: const Text('重试保存'),
        ),
        TextButton(
          key: const Key('reader-discard-progress'),
          onPressed: _discardAndLeave,
          child: const Text('不保存退出'),
        ),
      ],
    ),
  );

  /// 设计稿 `.reader-tool-top`：仅返回、书签与更多，不占用书名位。
  Widget _readerToolTop({
    required Color background,
    required Color ink,
    required bool bindingChanged,
  }) {
    final border = ink.withValues(alpha: .05);
    return Material(
      key: const Key('reader-tool-top'),
      color: background,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: border)),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 5),
            child: Row(
              children: [
                CircleIconButton(
                  key: const Key('reader-back'),
                  icon: DesignIcons.readerBack,
                  tooltip: '返回书架',
                  onPressed: _leave,
                ),
                const Spacer(),
                CircleIconButton(
                  key: const Key('reader-refresh'),
                  icon: DesignIcons.refresh,
                  tooltip: '刷新本章',
                  onPressed:
                      _chapter == null ||
                          bindingChanged ||
                          !book.isRemote ||
                          _refreshingChapter
                      ? null
                      : _refreshChapter,
                ),
                const SizedBox(width: 8),
                CircleIconButton(
                  key: const Key('reader-bookmark'),
                  icon: DesignIcons.readerBookmark,
                  tooltip: '添加书签笔记',
                  onPressed: _chapter == null || bindingChanged
                      ? null
                      : _addNote,
                ),
                const SizedBox(width: 8),
                CircleIconButton(
                  key: const Key('reader-more'),
                  icon: DesignIcons.readerMore,
                  tooltip: '阅读更多操作',
                  onPressed: _showReaderMoreSheet,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Running furniture stays outside the text measure. The system inset may
  /// exceed the reference's 29 px; don't add that inset twice.
  Widget _readerFooter(String title, ReaderSettings settings, Color muted) {
    final style = TextStyle(fontSize: 10, height: 1.3, color: muted);
    Widget action(String label, Key key, VoidCallback onTap, TextAlign align) =>
        Semantics(
          button: true,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                label,
                key: key,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: align,
                style: style,
              ),
            ),
          ),
        );
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(29, 0, 29, 29),
      child: Row(
        children: [
          Expanded(
            child: action(
              title,
              const Key('reader-footer-chapter'),
              _showToc,
              TextAlign.left,
            ),
          ),
          const SizedBox(width: 12),
          KeyedSubtree(
            key: const Key('reader-footer-progress'),
            child: action(
              _immersiveFooterLabel(settings),
              const Key('reader-reading-progress'),
              _toggleChrome,
              TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }

  /// `.reader-head`: the actual book and source, not the chapter already in the footer.
  Widget _readerImmersiveHead({required Book book, required Color muted}) =>
      Material(
        color: Colors.transparent,
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: _immersiveHeadHeight,
            child: Padding(
              // Shift the running head toward the text, not the body downward.
              padding: EdgeInsets.fromLTRB(
                29,
                (_immersiveHeadHeight -
                        MediaQuery.textScalerOf(context).scale(10) * 1.65)
                    .clamp(0.0, 16.0),
                29,
                0,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: KeyedSubtree(
                      key: const Key('reader-head-title'),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: book.title),
                            if (book.sourceLabel.isNotEmpty)
                              TextSpan(
                                text: ' · ${book.sourceLabel}',
                                style: TextStyle(
                                  color: muted.withValues(alpha: .6),
                                ),
                              ),
                          ],
                        ),
                        key: const Key('reader-compact-heading'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: muted,
                          letterSpacing: .2,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  KeyedSubtree(
                    key: const Key('reader-head-chapter'),
                    child: Text(
                      '${_chapterIndex + 1} / ${book.chapters.length}',
                      style: TextStyle(
                        fontSize: 10,
                        color: muted,
                        letterSpacing: .2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  /// 设计稿底栏：进度滑条 + 上一/下一 + 四等宽带文案工具。
  Widget _readerToolChrome({
    required ReaderPalette palette,
    required Book book,
    required ReaderSettings settings,
    required Color background,
    required Color ink,
    required Color muted,
    required bool nextDisabled,
  }) {
    final chapterTotal = math.max(1, book.chapters.length);
    final pageTotal = math.max(1, _pageLayout?.pages.length ?? 1);
    final usePages = settings.flow == ReaderFlow.paged && !_pagedFallback;
    final progressMax = usePages
        ? pageTotal.toDouble()
        : chapterTotal.toDouble();
    final progressValue = usePages
        ? (_visiblePage + 1).clamp(1, pageTotal).toDouble()
        : (_chapterIndex + 1).clamp(1, chapterTotal).toDouble();
    final night = palette.isDark;
    final toolInk = night ? ink : const Color(0xFF727783);
    final progressInk = night ? ink : const Color(0xFF797A7E);
    final navStyle = TextButton.styleFrom(
      foregroundColor: progressInk,
      disabledForegroundColor: progressInk.withValues(alpha: .55),
      minimumSize: const Size(0, 22),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
      textStyle: const TextStyle(
        fontFamily: 'NotoSansSC',
        fontSize: 11,
        letterSpacing: 0,
        height: 1.3,
      ),
    );
    // Design draft `.reader-tools`: 4 equal columns, icon above 10px label.
    Widget tool({
      required Key key,
      required IconData icon,
      required String label,
      required VoidCallback? onPressed,
    }) => Expanded(
      child: InkWell(
        key: key,
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 21,
                color: onPressed == null
                    ? toolInk.withValues(alpha: .45)
                    : toolInk,
              ),
              const SizedBox(height: 9),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  height: 1.3,
                  letterSpacing: 0,
                  color: onPressed == null
                      ? toolInk.withValues(alpha: .45)
                      : toolInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final toolBorder = ink.withValues(alpha: .10);
    return Material(
      key: const Key('reader-tool-bottom'),
      color: background,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: toolBorder)),
        ),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(24, 0, 24, 34),
          child: Padding(
            padding: const EdgeInsets.only(top: 17),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      TextButton(
                        style: navStyle,
                        onPressed: _loading || _chapterIndex == 0
                            ? null
                            : () => _jump(_chapterIndex - 1),
                        child: const Text('上一章'),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: usePages && _pageLayout?.pending != false
                            ? const Center(child: Text('正在计算页数…'))
                            : SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  activeTrackColor: const Color(0xFF6E86A5),
                                  inactiveTrackColor: progressInk.withValues(
                                    alpha: .25,
                                  ),
                                  thumbColor: const Color(0xFF6E86A5),
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 7,
                                  ),
                                  overlayShape: SliderComponentShape.noOverlay,
                                  trackShape: _ReaderProgressTrack(
                                    progressMax.toInt() - 1,
                                  ),
                                  tickMarkShape: _ReaderProgressTrack.dot,
                                  activeTickMarkColor: background,
                                  inactiveTickMarkColor: progressInk,
                                ),
                                child: SizedBox(
                                  height: 22,
                                  child: Slider(
                                    key: const Key('reader-progress-slider'),
                                    padding: EdgeInsets.zero,
                                    min: 1,
                                    max: progressMax,
                                    divisions: progressMax > 1
                                        ? progressMax.round() - 1
                                        : null,
                                    value: progressValue,
                                    onChanged: _loading
                                        ? null
                                        : (value) {
                                            final next = value.round() - 1;
                                            if (usePages) {
                                              unawaited(_goToPage(next));
                                            } else if (next != _chapterIndex) {
                                              unawaited(_jump(next));
                                            }
                                          },
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(width: 16),
                      TextButton(
                        key: const Key('reader-next'),
                        style: navStyle,
                        onPressed: nextDisabled
                            ? null
                            : () async {
                                if (_chapterIndex + 1 < book.chapters.length) {
                                  await _jump(_chapterIndex + 1);
                                } else {
                                  await _markFinished();
                                }
                              },
                        child: Text(
                          _chapterIndex + 1 < book.chapters.length
                              ? '下一章'
                              : (book.finished ? '已读完' : '标记读完'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      tool(
                        key: const Key('reader-tool-toc'),
                        icon: DesignIcons.toolToc,
                        label: '目录',
                        onPressed: _showToc,
                      ),
                      const SizedBox(width: 5),
                      KeyedSubtree(
                        key: const Key('reader-change-source'),
                        child: tool(
                          key: const Key('reader-tool-source'),
                          icon: DesignIcons.toolSource,
                          label: '换源',
                          onPressed: _loading || !book.isRemote
                              ? null
                              : _changeSource,
                        ),
                      ),
                      const SizedBox(width: 5),
                      tool(
                        key: const Key('reader-tool-notes'),
                        icon: DesignIcons.toolNotes,
                        label: '笔记',
                        onPressed: () => _openNotes(book),
                      ),
                      const SizedBox(width: 5),
                      KeyedSubtree(
                        key: const Key('reader-settings'),
                        child: tool(
                          key: const Key('reader-tool-settings'),
                          icon: DesignIcons.toolSettings,
                          label: '设置',
                          onPressed: _showSettings,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _saveSelection({required bool writeNote}) async {
    final anchor = _selectedText;
    final index = anchor?.resolve(controller.book(widget.bookId));
    if (anchor == null || index == null || _hasActiveDisplayRules) {
      showOperationError(context, '无法核对选中文字的原文。');
      return;
    }
    final matches = controller.readerRangeMarksAt(
      widget.bookId,
      index,
      anchor.paragraphIndex,
      book.chapters[index].paragraphs[anchor.paragraphIndex],
    );
    final match = matches
        .where((m) => m.selectedText == anchor.quote)
        .firstOrNull;
    Future<void> save(String note) async {
      final resolved = anchor.resolve(controller.book(widget.bookId));
      if (resolved == null) throw StateError('原文或书源已变化，未保存。');
      await controller.addReaderMark(
        widget.bookId,
        resolved,
        anchor.paragraphIndex,
        color: match?.color ?? ReaderMarkColor.amber,
        note: note,
        selectedText: anchor.quote,
      );
    }

    try {
      if (writeNote) {
        setState(() => _writingSelectionNote = true);
        final saved = await showReaderSheet<bool>(
          context: context,
          preference: controller.settings.theme,
          showDragHandle: false,
          barrierColor: Colors.transparent,
          paper: false,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          ),
          builder: (_) => SelectedNoteSheet(
            quote: anchor.quote,
            initialNote: match?.note ?? '',
            onSave: save,
          ),
        );
        if (saved != true) return;
      } else if (match == null) {
        await save('');
      }
      if (mounted) {
        setState(() => _selectedText = null);
        showMessage(context, writeNote ? '笔记已保存' : '已划线');
      }
    } catch (e) {
      if (mounted) showOperationError(context, errorMessage(e));
    } finally {
      if (mounted && _writingSelectionNote) {
        setState(() => _writingSelectionNote = false);
      }
    }
  }

  Widget _selectionActionBar() {
    Future<void> copy() async {
      final text = _selectedText?.quote;
      if (text == null) return;
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) showMessage(context, '已复制选中文字');
    }

    const menuInk = Colors.white;
    const menuMuted = Color(0xBFFFFFFF);
    TextStyle actionStyle(bool enabled) =>
        TextStyle(fontSize: 13, color: enabled ? menuInk : menuMuted);
    Widget action({
      required Key key,
      required String label,
      required IconData icon,
      required VoidCallback? onPressed,
    }) => Expanded(
      child: TextButton(
        key: key,
        style: TextButton.styleFrom(
          foregroundColor: menuInk,
          padding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onPressed: onPressed,
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            Icon(
              icon,
              size: 15,
              color: onPressed == null ? menuMuted : menuInk,
            ),
            Text(label, style: actionStyle(onPressed != null)),
          ],
        ),
      ),
    );
    Widget divider() => Container(
      width: 1,
      height: 22,
      color: Colors.white.withValues(alpha: .18),
    );
    return Material(
      key: const Key('reader-selection-bar'),
      color: const Color(0xFF363A40),
      elevation: 8,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: [
            action(
              key: const Key('reader-selected-mark'),
              label: '划线',
              icon: DesignIcons.highlighter,
              onPressed: _canMarkSelectedText
                  ? () => _saveSelection(writeNote: false)
                  : null,
            ),
            divider(),
            action(
              key: const Key('reader-selected-note'),
              label: '笔记',
              icon: DesignIcons.notebookPen,
              onPressed: _canMarkSelectedText
                  ? () => _saveSelection(writeNote: true)
                  : null,
            ),
            divider(),
            action(
              key: const Key('reader-selection-explain'),
              label: '解释',
              icon: DesignIcons.sparkles,
              onPressed: _canExplainSelection ? _openSelectionAssistant : null,
            ),
            divider(),
            action(
              key: const Key('reader-selected-copy'),
              label: '复制',
              icon: DesignIcons.copy,
              onPressed: copy,
            ),
          ],
        ),
      ),
    );
  }

  void _openNotes(Book book) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => NotesScreen(
          controller: controller,
          bookId: book.id,
          onOpen: (note) {
            Navigator.pop(context);
            _jump(note.chapterIndex, note.paragraphIndex);
          },
        ),
      ),
    );
  }

  Future<void> _showSearch() async {
    final start = controller.book(widget.bookId);
    if (start == null || !_matchesBinding(start)) return;
    final displayRulesActive = controller
        .effectiveTextRules(widget.bookId)
        .any((rule) => rule.enabled);
    final hit = await showReaderSheet<BookTextHit>(
      context: context,
      preference: controller.settings.theme,
      builder: (_) => ReaderSearchSheet(
        book: start,
        displayRulesActive: displayRulesActive,
      ),
    );
    if (!mounted || hit == null) return;
    final latest = controller.book(widget.bookId);
    if (latest == null ||
        latest.sourceId != start.sourceId ||
        hit.chapterIndex < 0 ||
        hit.chapterIndex >= latest.chapters.length ||
        latest.chapters[hit.chapterIndex].id != hit.chapterId ||
        !latest.chapters[hit.chapterIndex].isCached) {
      showOperationError(context, '书籍来源或缓存已变化，请重新查找。');
      return;
    }
    await _jump(hit.chapterIndex, hit.paragraphIndex);
  }

  /// 阅读中直接换源：换完由 [_scheduleBindingReload] 按当前位置自动重载。
  Future<void> _changeSource() async {
    final switched = await showSourceSwitcher(
      context,
      controller: controller,
      book: book,
      chapterIndex: _chapterIndex,
    );
    if (switched != null && mounted) {
      showSourceSwitchSuccess(
        context,
        switched.sourceLabel,
        onCorrect: _showToc,
      );
    }
  }

  Future<void> _showToc() async {
    final selection = await openBookDirectory(
      context,
      controller: controller,
      book: book,
      currentChapterIndex: _chapterIndex,
    );
    if (mounted && selection != null) {
      await _jump(selection.chapterIndex, selection.paragraphIndex);
    }
  }

  Future<void> _updateReaderSettings(ReaderSettings settings) async {
    final generation = _generation;
    final previous = controller.settings;
    final flowChanged = previous.flow != settings.flow;
    final selectedText = flowChanged ? _selectedText : null;
    final anchor = _visibleParagraph();
    final relayout =
        flowChanged ||
        previous.fontSize != settings.fontSize ||
        previous.lineHeight != settings.lineHeight ||
        previous.paragraphSpacing != settings.paragraphSpacing ||
        previous.boldText != settings.boldText ||
        previous.serif != settings.serif;
    if (selectedText != null && mounted) {
      setState(() => _selectedText = null);
    }
    try {
      await controller.updateSettings(settings);
    } catch (_) {
      if (selectedText != null && mounted) {
        setState(() => _selectedText = selectedText);
      }
      rethrow;
    }
    if (settings.flow != ReaderFlow.paged) _stopAutoRead();
    if (!_canUseLoad(generation) || !relayout) return;
    setState(() {
      _paragraphIndex = anchor;
      _pageLayout = null;
      _restoring = true;
    });
    _scheduleRestore(anchor);
  }

  void _showSettings() =>
      showReaderPreferences(context, controller, _updateReaderSettings);

  void _openSelectionAssistant() {
    final selected = _selectedText;
    final sourceIndex = selected?.resolve(controller.book(widget.bookId));
    if (!controller.settings.assistantEnabled ||
        selected == null ||
        sourceIndex == null) {
      showOperationError(context, '请先启用助手，并选择可核对的原文。');
      return;
    }
    showReaderSheet<void>(
      context: context,
      preference: controller.settings.theme,
      showDragHandle: false,
      paper: false,
      barrierColor: const Color(0x3D141B26),
      backgroundColor: Colors.transparent,
      constraints: const BoxConstraints(maxWidth: 620),
      builder: (_) => ReadingAssistantSheet.forAnchor(
        book: book,
        controller: controller,
        chapterIndex: sourceIndex,
        paragraphIndex: selected.paragraphIndex,
        selectedText: selected.quote,
        onOpenReference: () {
          // Keep a split paragraph on the precise page that supplied the quote.
          final page = _pageLayout?.pages.elementAtOrNull(_visiblePage);
          final samePage = page?.fragments.any(
            (f) =>
                f.paragraphIndex == selected.paragraphIndex &&
                f.text.contains(selected.quote),
          );
          if (controller.settings.flow == ReaderFlow.paged &&
              _chapterIndex == sourceIndex &&
              samePage == true) {
            if (mounted) setState(() => _selectedText = selected);
          } else {
            unawaited(_jump(sourceIndex, selected.paragraphIndex));
          }
        },
      ),
    );
  }

  void _addNote() {
    _paragraphIndex = _visibleParagraph();
    showReaderSheet<void>(
      context: context,
      preference: controller.settings.theme,
      builder: (context) => NoteComposer(
        controller: controller,
        book: book,
        chapterIndex: _chapterIndex,
        paragraphIndex: _paragraphIndex,
      ),
    );
  }
}

/// Keep Material's round ticks even when the real divisions are too dense.
class _ReaderProgressTrack extends RoundedRectSliderTrackShape {
  const _ReaderProgressTrack(this.divisions);

  final int divisions;
  static const dot = RoundSliderTickMarkShape(tickMarkRadius: 1.5);

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
    if (!isDiscrete) return;
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    // Slider paints every tick itself when their centres are at least three
    // tick widths apart; otherwise it skips the lot. Sample only in that case.
    final span = track.width - track.height;
    final diameter = dot
        .getPreferredSize(isEnabled: isEnabled, sliderTheme: sliderTheme)
        .width;
    final intervals = (span / (3 * diameter)).floor();
    if (intervals < 1 || divisions <= intervals) return;
    for (var i = 0; i <= intervals; i++) {
      final stop = (i * divisions / intervals).round();
      final x = track.left + track.height / 2 + span * stop / divisions;
      dot.paint(
        context,
        Offset(x, track.center.dy),
        parentBox: parentBox,
        sliderTheme: sliderTheme,
        enableAnimation: enableAnimation,
        textDirection: textDirection,
        thumbCenter: thumbCenter,
        isEnabled: isEnabled,
      );
    }
  }
}
