import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/reader_preferences.dart';
import 'package:read_pilot/ui/components/source_switch_sheet.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';
import 'package:read_pilot/ui/design_icons.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:sembast/sembast_memory.dart';

const _bookId = 'recovery-fixture';
const _saveError = '阅读进度暂未保存，请检查本机存储空间。';

List<String> _paragraphs(String prefix) =>
    List.generate(15, (index) => '$prefix $index. ${'用于验证阅读锚点的正文。' * 15}');

class _FailingProgressRepository extends AppRepository {
  _FailingProgressRepository(super.database);
  bool failWrites = false;
  int failedWrites = 0;
  int progressWrites = 0;
  Completer<void>? pendingWrite;
  Completer<void>? pendingSettingsWrite;

  @override
  Future<void> saveSettings(ReaderSettings settings) async {
    await pendingSettingsWrite?.future;
    await super.saveSettings(settings);
  }

  @override
  Future<void> savePosition(
    String id,
    ReadingPosition position, {
    bool? finished,
    Book? expectedBook,
  }) async {
    progressWrites++;
    if (failWrites) {
      failedWrites++;
      throw StateError('Storage write failed');
    }
    await pendingWrite?.future;
    await super.savePosition(
      id,
      position,
      finished: finished,
      expectedBook: expectedBook,
    );
  }
}

class _RetrySourceEngine extends SourceEngine {
  _RetrySourceEngine()
    : super(
        client: MockClient(
          (_) async => throw StateError('Unexpected HTTP request'),
        ),
      );
  final requestedChapterIds = <String>[];
  int get requests => requestedChapterIds.length;
  bool failRequests = true;
  Completer<void>? pendingResponse;

  @override
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) async {
    requestedChapterIds.add(chapter.id);
    await pendingResponse?.future;
    if (failRequests) throw const SourceException('临时网络错误');
    return chapter.withParagraphs(_paragraphs('Second chapter'));
  }
}

class _SwitchingSourceEngine extends _RetrySourceEngine {
  final oldChapter = Completer<Chapter>();

  @override
  Future<Book> loadBook(
    BookSource source,
    Book result, {
    Future<void>? abortTrigger,
  }) async => result;

  @override
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) async {
    if (source.id == 'https://books.example') return oldChapter.future;
    return chapter.withParagraphs(_paragraphs('New source'));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late _FailingProgressRepository repository;
  late AppController controller;
  late _RetrySourceEngine engine;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'recovery-${DateTime.now().microsecondsSinceEpoch}',
    );
    repository = _FailingProgressRepository(database);
    engine = _RetrySourceEngine();
    controller = AppController(repository, engine);
    await controller.initialize();
    await controller.updateSettings(
      controller.settings.copyWith(flow: ReaderFlow.scrolling),
    );
    await controller.importSources(
      jsonEncode({
        'bookSourceUrl': 'https://books.example',
        'bookSourceName': '恢复测试书源',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {
          'bookList': '@CSS:.book',
          'name': '@CSS:a@text',
          'bookUrl': '@CSS:a@href',
        },
        'ruleToc': {
          'chapterList': '@CSS:a',
          'chapterName': '@text',
          'chapterUrl': '@href',
        },
        'ruleContent': {'content': '@CSS:article@html'},
      }),
    );
    await controller.addBook(
      Book(
        id: _bookId,
        title: '复现书',
        author: 'Test',
        description: '',
        category: 'Test',
        coverStyle: 0,
        sourceLabel: '恢复测试书源',
        sourceId: 'https://books.example',
        url: 'https://books.example/book/1',
        addedAt: DateTime.utc(2026),
        chapters: [
          Chapter(
            id: 'first',
            title: 'First chapter',
            url: 'https://books.example/c/1',
            paragraphs: _paragraphs('First chapter'),
          ),
          Chapter(
            id: 'second',
            title: 'Second chapter',
            url: 'https://books.example/c/2',
          ),
        ],
      ),
    );
    await controller.savePosition(
      _bookId,
      const ReadingPosition(chapterIndex: 0, paragraphIndex: 7),
    );
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> openReader(WidgetTester tester) async {
    await tester.pumpWidget(
      ReadPilotApp(
        key: UniqueKey(),
        controller: controller,
        initialRoute: '/read/$_bookId',
      ),
    );
    await tester.pumpAndSettle();
  }

  // 阅读页默认沉浸式，需要先点正文中部唤出工具栏才能操作顶栏与底栏。
  /// 主题切换现在收在顶栏「更多」菜单里（设计稿 reader-more），
  /// 测试里用这个帮助方法替代原来直点的 reader-theme-toggle 按钮。
  Future<void> toggleThemeFromMoreMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('reader-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reader-tool-theme')));
    await tester.pumpAndSettle();
  }

  Future<void> showChrome(WidgetTester tester) async {
    final body =
        find.byKey(const Key('reader-paged-view')).evaluate().isNotEmpty
        ? find.byKey(const Key('reader-paged-view'))
        : find.byKey(const Key('reader-scrolling-view'));
    await tester.tapAt(tester.getRect(body).center);
    await tester.pumpAndSettle();
  }

  Future<void> failLeaving(WidgetTester tester) async {
    await openReader(tester);
    await showChrome(tester);
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView).first)
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    repository.failWrites = true;
    await tester.tap(find.byKey(const Key('reader-back')));
    await tester.pumpAndSettle();
  }

  Future<void> checkSourceRebind(
    WidgetTester tester, {
    required bool cachedOld,
    bool delayProgress = false,
  }) async {
    final original = controller.book(_bookId)!;
    final old = Chapter(
      id: 'first',
      title: 'First chapter',
      url: 'https://books.example/c/1',
      paragraphs: cachedOld ? _paragraphs('Old source') : const [],
    );
    final switching = _SwitchingSourceEngine();
    final delayedWrite = delayProgress ? Completer<void>() : null;
    await tester.runAsync(() async {
      controller.dispose();
      engine = switching;
      await repository.saveBook(original.copyWith(chapters: [old]));
      controller = AppController(repository, engine);
      await controller.initialize();
      await controller.importSources(
        jsonEncode({
          'bookSourceUrl': 'https://alternate.example',
          'bookSourceName': '新书源',
          'searchUrl': '/search?q={{key}}',
          'ruleSearch': {
            'bookList': '@CSS:.book',
            'name': '@text',
            'bookUrl': '@href',
          },
          'ruleToc': {
            'chapterList': '@CSS:a',
            'chapterName': '@text',
            'chapterUrl': '@href',
          },
          'ruleContent': {'content': '@CSS:article@html'},
        }),
      );
    });
    await tester.pumpWidget(
      ReadPilotApp(
        key: UniqueKey(),
        controller: controller,
        initialRoute: '/read/$_bookId',
      ),
    );
    await tester.pump();
    if (cachedOld) {
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const Key('reader-scrolling-view')),
          )
          .controller!;
      repository.pendingWrite = delayedWrite;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump(
        delayProgress ? const Duration(milliseconds: 600) : Duration.zero,
      );
    }
    final replacement = Book(
      id: 'alternate-candidate',
      title: original.title,
      author: original.author,
      description: '',
      category: '测试',
      coverStyle: 0,
      sourceLabel: '新书源',
      sourceId: 'https://alternate.example',
      url: 'https://alternate.example/book',
      addedAt: DateTime.utc(2026),
      chapters: [
        Chapter(
          id: 'new-first',
          title: 'First chapter',
          url: 'https://alternate.example/c/1',
        ),
      ],
    );
    await tester.runAsync(
      () => controller.switchBookSource(_bookId, replacement),
    );
    repository.pendingWrite = null;
    await tester.runAsync(() async {
      switching.oldChapter.complete(
        old.withParagraphs(_paragraphs('Old source')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    if (delayedWrite != null) {
      await tester.runAsync(() async {
        delayedWrite.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
    }
    final displayed = tester
        .widgetList<ReaderParagraph>(find.byType(ReaderParagraph))
        .map((paragraph) => paragraph.text)
        .toList();
    expect(displayed.any((text) => text.startsWith('New source')), isTrue);
    expect(displayed.any((text) => text.startsWith('Old source')), isFalse);
    expect(find.text('重新加载'), findsNothing);
    expect(controller.book(_bookId)!.sourceId, 'https://alternate.example');
    expect(controller.book(_bookId)!.position.paragraphIndex, 7);
    expect(find.text(_saveError), findsNothing);
    expect(tester.takeException(), isNull);
  }

  testWidgets('source rebinding invalidates a pending old chapter', (
    tester,
  ) async {
    await checkSourceRebind(tester, cachedOld: false);
  });

  testWidgets(
    'source rebinding reloads cached text without saving stale anchors',
    (tester) async {
      await checkSourceRebind(tester, cachedOld: true);
    },
  );

  testWidgets(
    'late progress rejection does not show a storage error on the new source',
    (tester) async {
      await checkSourceRebind(tester, cachedOld: true, delayProgress: true);
    },
  );

  testWidgets('reader chrome exposes 换源 and opens the source sheet', (
    tester,
  ) async {
    // 用户要求：阅读中点中央唤出的菜单里要能直接换源（对齐 Legado）。
    await openReader(tester);
    await showChrome(tester);

    final entry = find.byKey(const Key('reader-tool-source'));
    expect(
      find.descendant(of: entry, matching: find.text('换源')),
      findsOneWidget,
    );

    await tester.tap(entry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final sheet = find.byType(SourceSwitchSheet);
    expect(
      find.descendant(of: sheet, matching: find.text('换源')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.byKey(const Key('source-switch-filter')),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // 关掉面板后阅读页仍然可用（本套 fixture 默认是滚动阅读）。
    await tester.tap(
      find.descendant(of: sheet, matching: find.byTooltip('关闭')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-scrolling-view')), findsWidgets);
  });

  testWidgets(
    'reader refresh re-fetches the current chapter and keeps the anchor',
    (tester) async {
      // 用户要求：源更新后能在阅读菜单里单独刷新当前页，停留原段落。
      await tester.runAsync(() async {
        await controller.savePosition(
          _bookId,
          const ReadingPosition(chapterIndex: 0, paragraphIndex: 3),
        );
      });
      await openReader(tester);
      await showChrome(tester);
      int firstRequests() =>
          engine.requestedChapterIds.where((id) => id == 'first').length;
      // The cached first chapter was shown without a source request; prefetching
      // the next chapter may still have touched the engine.
      expect(firstRequests(), 0);

      engine.failRequests = false;
      await tester.tap(find.byKey(const Key('reader-refresh')));
      await tester.pumpAndSettle();

      expect(firstRequests(), 1);
      expect(find.textContaining('First chapter 0.'), findsNothing);
      expect(find.textContaining('Second chapter 0.'), findsWidgets);
      expect(
        controller.book(_bookId)!.chapters.first.paragraphs.first,
        startsWith('Second chapter 0.'),
      );
      expect(controller.book(_bookId)!.position.chapterIndex, 0);
      expect(controller.book(_bookId)!.position.paragraphIndex, 3);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('local books disable the reader 换源 entry', (tester) async {
    // 内置离线书籍没有书源，入口应禁用而不是打开一个空面板。
    await tester.runAsync(() async {
      await controller.addBook(
        Book(
          id: 'local-only',
          title: '本地书',
          author: '作者',
          description: '',
          category: '公版',
          coverStyle: 0,
          sourceLabel: '内置',
          addedAt: DateTime.utc(2026),
          chapters: [
            Chapter(
              id: 'local-1',
              title: '第一章',
              url: 'local://local-only/1',
              paragraphs: _paragraphs('Local'),
            ),
          ],
        ),
      );
    });
    await tester.pumpWidget(
      ReadPilotApp(
        key: UniqueKey(),
        controller: controller,
        initialRoute: '/read/local-only',
      ),
    );
    await tester.pumpAndSettle();
    await showChrome(tester);

    final entry = find.byKey(const Key('reader-tool-source'));
    expect(tester.widget<InkWell>(entry).onTap, isNull);
    final refresh = find.byKey(const Key('reader-refresh'));
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: refresh, matching: find.byType(InkWell)),
          )
          .onTap,
      isNull,
    );
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(SourceSwitchSheet), findsNothing);
    expect(find.byKey(const Key('reader-scrolling-view')), findsOneWidget);
  });

  testWidgets('paged reader swipes and restores a logical paragraph anchor', (
    tester,
  ) async {
    await tester.runAsync(
      () => controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      ),
    );
    await tester.pumpWidget(
      ReadPilotApp(
        key: UniqueKey(),
        controller: controller,
        initialRoute: '/read/$_bookId',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final paged = find.byKey(const Key('reader-paged-view'));
    expect(paged, findsOneWidget);
    final pageController = tester.widget<PageView>(paged).controller!;
    final initialPage = pageController.page!;

    for (var index = 0; index < 4; index++) {
      await tester.drag(paged, const Offset(-700, 0));
      await tester.pumpAndSettle();
    }
    await tester.pump(const Duration(milliseconds: 600));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(pageController.page, greaterThan(initialPage));
    final saved = controller.book(_bookId)!.position.paragraphIndex;
    expect(saved, greaterThan(7));

    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-back')));
    await tester.pumpAndSettle();
    await openReader(tester);
    expect(find.byKey(const Key('reader-paged-view')), findsOneWidget);
    expect(controller.book(_bookId)!.position.paragraphIndex, saved);
  });

  testWidgets('center tap toggles reading chrome without repagination', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 812));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(
      () => controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      ),
    );
    await openReader(tester);
    final paged = find.byKey(const Key('reader-paged-view'));
    final pageController = tester.widget<PageView>(paged).controller;
    final page = pageController!.page;
    final anchor = controller.book(_bookId)!.position.paragraphIndex;
    final center = tester.getRect(paged).center;

    // 进入阅读页默认沉浸式：先无工具栏，点中部才唤出。
    expect(find.byKey(const Key('reader-back')), findsNothing);
    expect(find.byKey(const Key('reader-settings')), findsNothing);
    expect(find.byKey(const Key('reader-compact-heading')), findsOneWidget);
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    expect(find.byKey(const Key('reader-settings')), findsOneWidget);
    expect(find.byKey(const Key('reader-compact-heading')), findsNothing);
    expect(tester.widget<PageView>(paged).controller, same(pageController));
    expect(pageController.page, page);
    expect(controller.book(_bookId)!.position.paragraphIndex, anchor);

    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsNothing);
    expect(find.byKey(const Key('reader-settings')), findsNothing);
    expect(find.byKey(const Key('reader-compact-heading')), findsOneWidget);
    expect(find.byKey(const Key('reader-reading-progress')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d+/\d+$')), findsNothing);
    expect(tester.widget<PageView>(paged).controller, same(pageController));
    expect(pageController.page, page);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a finger-driven turn does not rebuild the outgoing text at halfway',
    (tester) async {
      await tester.runAsync(() async {
        await controller.updateSettings(
          controller.settings.copyWith(flow: ReaderFlow.paged),
        );
        await controller.savePosition(_bookId, const ReadingPosition());
      });
      await openReader(tester);
      final view = find.byKey(const Key('reader-paged-view'));
      final rect = tester.getRect(view);
      final pages = tester.widget<PageView>(view).controller!;
      final drag = await tester.startGesture(
        Offset(rect.right - 8, rect.center.dy),
      );
      await drag.moveBy(const Offset(-24, 0)); // Win the drag arena first.
      await tester.pump();
      await drag.moveBy(Offset(-rect.width * .28, 0));
      await tester.pump();
      final body = find
          .descendant(of: view, matching: find.byType(ReaderParagraph))
          .first
          .evaluate()
          .single;
      final outgoing = body.widget;
      await drag.moveBy(Offset(-rect.width * .38, 0));
      await tester.pump();
      await tester.pump();
      expect(pages.page, inInclusiveRange(.50, .72));
      expect(body.mounted, isTrue);
      expect(
        identical(body.widget, outgoing),
        isTrue,
        reason:
            'only the scroll transform needs to move while the finger is down',
      );
      await drag.up();
      await tester.pumpAndSettle();
      expect(pages.page, 1);
    },
  );

  testWidgets('page edges still turn pages while controls are hidden', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      );
      await controller.savePosition(_bookId, const ReadingPosition());
    });
    await openReader(tester);
    final paged = find.byKey(const Key('reader-paged-view'));
    final pages = tester.widget<PageView>(paged).controller!;
    final viewport = tester.getRect(paged);
    // 默认即隐藏工具栏，边缘翻页不需要先唤出控件。
    expect(find.byKey(const Key('reader-back')), findsNothing);
    await tester.tapAt(Offset(viewport.right - 12, viewport.center.dy));
    await tester.pumpAndSettle();
    expect(pages.page, 1);
    expect(find.byKey(const Key('reader-back')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling text also toggles chrome without losing position', (
    tester,
  ) async {
    await openReader(tester);
    final scrolling = find.byKey(const Key('reader-scrolling-view'));
    final scrollController = tester
        .widget<SingleChildScrollView>(scrolling)
        .controller;
    await tester.drag(scrolling, const Offset(0, -180));
    await tester.pumpAndSettle();
    // 默认沉浸式：滚动后仍保持隐藏，中部点按才切换。
    expect(find.byKey(const Key('reader-back')), findsNothing);
    final offset = scrollController!.offset;
    await tester.tapAt(tester.getRect(scrolling).center);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    expect(scrollController.offset, offset);
    final bounds = tester.getRect(scrolling);
    await tester.tapAt(Offset(bounds.right - 12, bounds.center.dy));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsNothing);
    expect(scrollController.offset, offset);
    // Finish the 500 ms scroll-save debounce and the in-memory store's yield.
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reading toolbar theme shortcut saves without moving the anchor',
    (tester) async {
      await openReader(tester);
      await showChrome(tester);
      final anchor = controller.book(_bookId)!.position.paragraphIndex;
      await toggleThemeFromMoreMenu(tester);
      expect(controller.settings.theme, ReaderTheme.dark);
      expect(controller.book(_bookId)!.position.paragraphIndex, anchor);
      await toggleThemeFromMoreMenu(tester);
      expect(controller.settings.theme, ReaderTheme.paper);
      expect(controller.book(_bookId)!.position.paragraphIndex, anchor);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapping page edges cuts directly and the middle stays put', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      );
      await controller.savePosition(_bookId, const ReadingPosition());
    });
    await openReader(tester);
    final paged = find.byKey(const Key('reader-paged-view'));
    final pages = tester.widget<PageView>(paged).controller!;
    final rect = tester.getRect(paged);
    expect(find.bySemanticsLabel('上一页'), findsWidgets);
    expect(find.bySemanticsLabel('下一页'), findsWidgets);
    expect(pages.page, 0);
    await tester.tapAt(Offset(rect.left + 12, rect.center.dy));
    await tester.pumpAndSettle();
    expect(pages.page, 0);

    Future<void> tapAndExpectPage(double x, int target) async {
      await tester.tapAt(Offset(x, rect.center.dy));
      await tester.pump(); // First frame after tap up, without advancing time.
      expect(pages.page, target.toDouble());
      expect(pages.position.isScrollingNotifier.value, isFalse);
    }

    await tapAndExpectPage(rect.right - 12, 1);
    await tapAndExpectPage(rect.right - 12, 2);
    await tapAndExpectPage(rect.left + 12, 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    expect(pages.page, 1);
    // 默认沉浸式，边缘翻页不会唤起工具栏。
    expect(find.byKey(const Key('reader-back')), findsNothing);

    await tester.tapAt(rect.center);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    expect(pages.page, 1);
    expect(find.bySemanticsLabel('收起阅读工具栏'), findsWidgets);
    expect(find.bySemanticsLabel('下一页'), findsNothing);
    Future<void> dismissThenTurn(double x, int from, int to) async {
      await tapAndExpectPage(x, from);
      expect(find.byKey(const Key('reader-back')), findsNothing);
      await tapAndExpectPage(x, to);
    }

    await dismissThenTurn(rect.right - 12, 1, 2);
    await tester.tapAt(rect.center);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    await dismissThenTurn(rect.left + 12, 2, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'paged reader uses the draft title spacing and fills its viewport',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(375, 812));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(() async {
        await controller.updateSettings(
          controller.settings.copyWith(flow: ReaderFlow.paged),
        );
        await controller.savePosition(_bookId, const ReadingPosition());
      });
      await openReader(tester);
      final paged = find.byKey(const Key('reader-paged-view'));
      final viewport = tester.getRect(paged);
      final title = find.descendant(
        of: paged,
        matching: find.text('First chapter'),
      );
      final heading = tester.getRect(title);
      expect(heading.top - viewport.top, closeTo(20, .01));
      final bodyParagraphs = find.descendant(
        of: paged,
        matching: find.byType(ReaderParagraph),
      );
      final fragments = bodyParagraphs
          .evaluate()
          .map((element) => tester.getRect(find.byWidget(element.widget)))
          .toList();
      expect(fragments, isNotEmpty);
      expect(fragments.first.top - heading.bottom, closeTo(14, .01));
      final lastBottom = fragments
          .map((rect) => rect.bottom)
          .reduce((left, right) => left > right ? left : right);
      expect(viewport.bottom - lastBottom, lessThan(100));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'short reader viewport safely falls back instead of overflowing',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(700, 220));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(
        () => controller.updateSettings(
          controller.settings.copyWith(flow: ReaderFlow.paged, fontSize: 32),
        ),
      );
      await openReader(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('reader-scrolling-view')), findsOneWidget);
    },
  );

  testWidgets('both reading flows apply bold text without moving the anchor', (
    tester,
  ) async {
    for (final flow in ReaderFlow.values) {
      await tester.runAsync(
        () => controller.updateSettings(
          controller.settings.copyWith(
            flow: flow,
            boldText: true,
            paragraphSpacing: 40,
          ),
        ),
      );
      await openReader(tester);
      final paragraphs = tester.widgetList<ReaderParagraph>(
        find.byType(ReaderParagraph),
      );
      expect(paragraphs, isNotEmpty);
      expect(
        paragraphs.every(
          (paragraph) => paragraph.style.fontWeight == FontWeight.bold,
        ),
        isTrue,
      );
      expect(controller.book(_bookId)!.position.paragraphIndex, 7);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('scrolling reader uses the chosen paragraph spacing', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        controller.settings.copyWith(paragraphSpacing: 40),
      );
      await controller.savePosition(_bookId, const ReadingPosition());
    });
    await openReader(tester);
    final paragraphs = find.byType(ReaderParagraph);
    final first = tester.getRect(paragraphs.at(0));
    final second = tester.getRect(paragraphs.at(1));
    expect(second.top - first.bottom, closeTo(40, .1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('paged layout invalidates when spacing or weight changes', (
    tester,
  ) async {
    await tester.runAsync(
      () => controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      ),
    );
    await openReader(tester);
    final paged = find.byKey(const Key('reader-paged-view'));
    var previous = tester.widget<PageView>(paged).controller;
    for (final settings in [
      controller.settings.copyWith(paragraphSpacing: 40),
      controller.settings.copyWith(paragraphSpacing: 40, boldText: true),
    ]) {
      await tester.runAsync(() => controller.updateSettings(settings));
      await tester.pumpAndSettle();
      final current = tester.widget<PageView>(paged).controller;
      expect(current, isNot(same(previous)));
      expect(controller.book(_bookId)!.position.paragraphIndex, 7);
      expect(tester.takeException(), isNull);
      previous = current;
    }
  });

  testWidgets('reader search opens a cached hit without network access', (
    tester,
  ) async {
    await openReader(tester);
    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reader-search')));
    await tester.pumpAndSettle();
    expect(find.text('仅检索已缓存的 1 / 2 章'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('reader-search-query')),
      'First chapter 10',
    );
    await tester.tap(find.byKey(const Key('reader-search-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reader-search-hit-0-10')));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    final current = controller.book(_bookId)!;
    expect(current.position.paragraphIndex, 10);
    expect(engine.requestedChapterIds, everyElement(current.chapters[1].id));
    expect(tester.takeException(), isNull);
  });

  testWidgets('directory order persists and still opens the original chapter', (
    tester,
  ) async {
    engine.failRequests = false;
    await openReader(tester);
    await showChrome(tester);
    final originalIds = controller
        .book(_bookId)!
        .chapters
        .map((chapter) => chapter.id)
        .toList();
    await tester.tap(find.byKey(const Key('reader-tool-toc')));
    await tester.pumpAndSettle();
    final order = find.byKey(const Key('reader-toc-order'));
    expect(order, findsOneWidget);
    await tester.tap(order);
    await tester.pumpAndSettle();
    expect(controller.settings.tocDescending, isTrue);
    expect(find.text('Second chapter'), findsOneWidget);
    expect(
      controller.book(_bookId)!.chapters.map((chapter) => chapter.id),
      originalIds,
    );
    await tester.tap(find.byKey(const ValueKey('toc-chapter-1')));
    await tester.pumpAndSettle();
    expect(controller.book(_bookId)!.position.chapterIndex, 1);
    await tester.tap(find.byKey(const Key('reader-tool-toc')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('改为正序'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('toc-chapter-1')),
        matching: find.byIcon(DesignIcons.audioLines),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'sorting a directory preserves typography and the current page controller',
    (tester) async {
      await tester.runAsync(
        () => controller.updateSettings(
          controller.settings.copyWith(
            flow: ReaderFlow.paged,
            paragraphSpacing: 32,
            boldText: true,
          ),
        ),
      );
      await openReader(tester);
      await showChrome(tester);
      final paged = find.byKey(const Key('reader-paged-view'));
      final pages = tester.widget<PageView>(paged).controller;
      await tester.tap(find.byKey(const Key('reader-tool-toc')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader-toc-order')));
      await tester.pumpAndSettle();
      expect(paged, findsNothing); // Independent directory covers the reader.
      final back = find.byType(BackButton);
      final tooltip = MaterialLocalizations.of(
        tester.element(back),
      ).backButtonTooltip;
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
      expect(tester.widget<PageView>(paged).controller, same(pages));
      expect(controller.settings.paragraphSpacing, 32);
      expect(controller.settings.boldText, isTrue);
      expect(controller.settings.tocDescending, isTrue);
      expect(controller.book(_bookId)!.position.paragraphIndex, 7);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reader preferences persist the selected flow', (tester) async {
    await openReader(tester);
    expect(find.byKey(const Key('reader-scrolling-view')), findsOneWidget);
    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-settings')));
    await tester.pumpAndSettle();

    final paged = find.byKey(const Key('reader-flow-paged'));
    await tester.ensureVisible(paged);
    await tester.tap(paged);
    await tester.pumpAndSettle();

    expect(controller.settings.flow, ReaderFlow.paged);
  });

  testWidgets(
    'late settings completion cannot restore another chapter anchor',
    (tester) async {
      engine.failRequests = false;
      await openReader(tester);
      await showChrome(tester);
      final pending = Completer<void>();
      repository.pendingSettingsWrite = pending;
      await tester.tap(find.byKey(const Key('reader-settings')));
      await tester.pumpAndSettle();
      final bold = find.byKey(const Key('reader-bold-text'));
      await tester.ensureVisible(bold);
      await tester.tap(bold);
      await tester.pump();
      Navigator.of(tester.element(find.byType(ReaderPreferences))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader-next')));
      await tester.pumpAndSettle();
      expect(controller.book(_bookId)!.position.chapterIndex, 1);
      expect(controller.book(_bookId)!.position.paragraphIndex, 0);
      pending.complete();
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(controller.book(_bookId)!.position.chapterIndex, 1);
      expect(controller.book(_bookId)!.position.paragraphIndex, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'height-only fallback restores the paragraph reached while scrolling',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(700, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(
        () => controller.updateSettings(
          controller.settings.copyWith(flow: ReaderFlow.paged),
        ),
      );
      await openReader(tester);
      final paged = find.byKey(const Key('reader-paged-view'));
      final original = tester.widget<PageView>(paged).controller;
      await tester.binding.setSurfaceSize(const Size(700, 220));
      await tester.pumpAndSettle();
      final scrolling = find.byKey(const Key('reader-scrolling-view'));
      expect(scrolling, findsOneWidget);
      final scroll = tester
          .widget<SingleChildScrollView>(scrolling)
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      final anchor = controller.book(_bookId)!.position.paragraphIndex;
      expect(anchor, greaterThan(7));
      await tester.binding.setSurfaceSize(const Size(700, 700));
      await tester.pumpAndSettle();
      final pages = tester.widget<PageView>(paged).controller!;
      expect(pages, isNot(same(original)));
      final restoredPage = pages.page!;
      final paragraphStart = find.descendant(
        of: paged,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is ReaderParagraph &&
              !widget.isContinuation &&
              widget.text.startsWith('First chapter $anchor.'),
        ),
      );
      expect(paragraphStart, findsOneWidget);
      expect(
        tester.getRect(paged).contains(tester.getCenter(paragraphStart)),
        isTrue,
      );
      expect(controller.book(_bookId)!.position.paragraphIndex, anchor);

      // Compare with opening the same saved paragraph at this viewport, not a
      // second paginator built with guessed margins and header dimensions.
      await openReader(tester);
      final reopened = tester.widget<PageView>(paged).controller!.page!;
      expect(restoredPage, closeTo(reopened, .001));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('paged headings share the measured text scaling policy', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      );
      await controller.savePosition(_bookId, const ReadingPosition());
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: ReaderScreen(controller: controller, bookId: _bookId),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final paged = find.byKey(const Key('reader-paged-view'));
    expect(paged, findsOneWidget);
    final headingFinder = find.descendant(
      of: paged,
      matching: find.text('First chapter'),
    );
    final heading = tester.widget<Text>(headingFinder);
    final scaler =
        heading.textScaler ??
        MediaQuery.textScalerOf(tester.element(headingFinder));
    expect(scaler.scale(26), 26);
    expect(tester.takeException(), isNull);
  });

  testWidgets('theme-only change keeps the current paged screen', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        controller.settings.copyWith(
          flow: ReaderFlow.paged,
          theme: ReaderTheme.sage,
        ),
      );
      await controller.savePosition(_bookId, const ReadingPosition());
    });
    await openReader(tester);
    final paged = find.byKey(const Key('reader-paged-view'));
    final pages = tester.widget<PageView>(paged).controller!;
    final viewport = tester.getRect(paged);
    await tester.tapAt(Offset(viewport.right - 12, viewport.center.dy));
    await tester.pumpAndSettle();
    expect(pages.page, 1);

    await showChrome(tester);
    await toggleThemeFromMoreMenu(tester);
    expect(controller.settings.theme, ReaderTheme.dark);
    expect(tester.widget<PageView>(paged).controller, same(pages));
    expect(pages.page, 1);

    await toggleThemeFromMoreMenu(tester);
    expect(controller.settings.theme, ReaderTheme.sage);
    expect(tester.widget<PageView>(paged).controller, same(pages));
    expect(pages.page, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reading controls fit a narrow phone at large text scale', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: ReaderScreen(controller: controller, bookId: _bookId),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await showChrome(tester);
    expect(find.byKey(const Key('reader-settings')), findsOneWidget);
    expect(find.byKey(const Key('reader-more')), findsOneWidget);
    final next = find.byKey(const Key('reader-next'));
    expect(
      find.descendant(of: next, matching: find.text('下一章')),
      findsOneWidget,
    );
    engine.failRequests = false;
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(controller.book(_bookId)!.position.chapterIndex, 1);
    expect(tester.takeException(), isNull);
  });

  Future<void> openBoundaryReader(
    WidgetTester tester,
    int index, {
    bool uncachedMiddle = false,
  }) async {
    final original = controller.book(_bookId)!;
    await tester.runAsync(() async {
      await controller.removeBook(_bookId);
      await controller.addBook(
        original.copyWith(
          chapters: [
            for (var i = 0; i < 3; i++)
              Chapter(
                id: 'c$i',
                title: 'chapter $i',
                url: 'https://books.example/b/$i',
                paragraphs: i == 1 && uncachedMiddle ? [] : ['body $i'],
              ),
          ],
          position: ReadingPosition(chapterIndex: index),
        ),
      );
      await controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      );
    });
    await openReader(tester);
  }

  final pagedView = find.byKey(const Key('reader-paged-view'));
  bool bodyOnScreen(WidgetTester tester, String text) {
    final body = find.byWidgetPredicate(
      (widget) => widget is ReaderParagraph && widget.text == text,
    );
    return body.evaluate().any((element) {
      final match = find.byElementPredicate((e) => identical(e, element));
      return tester.getRect(pagedView).contains(tester.getCenter(match));
    });
  }

  testWidgets('edge taps cut to cached chapters in either direction', (
    tester,
  ) async {
    await openBoundaryReader(tester, 1);
    final rect = tester.getRect(pagedView);
    for (final (x, index) in [(rect.right - 12, 2), (rect.left + 12, 1)]) {
      await tester.tapAt(Offset(x, rect.center.dy));
      await tester.pump();
      expect(bodyOnScreen(tester, 'body $index'), isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpAndSettle();
      expect(controller.book(_bookId)!.position.chapterIndex, index);
      expect(engine.requests, 0);
    }
  });

  testWidgets(
    'a cached chapter boundary follows the finger and can be reversed',
    (tester) async {
      await openBoundaryReader(tester, 0);
      final original = tester.widget<PageView>(pagedView).controller!;
      final rect = tester.getRect(pagedView);
      final gesture = await tester.startGesture(
        Offset(rect.right - 8, rect.center.dy),
      );
      await gesture.moveBy(const Offset(-24, 0)); // Win the drag arena first.
      await tester.pump();
      await gesture.moveBy(Offset(-rect.width * .30, 0));
      await tester.pump();
      await gesture.moveBy(Offset(-rect.width * .34, 0));
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<PageView>(pagedView).controller,
        same(original),
        reason: 'do not snap to a new chapter halfway through a drag',
      );
      expect(original.page, inInclusiveRange(.55, .7));
      await gesture.moveBy(Offset(rect.width * .53, 0));
      await tester.pump(const Duration(milliseconds: 150));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(bodyOnScreen(tester, 'body 0'), isTrue);
      expect(controller.book(_bookId)!.position.chapterIndex, 0);
    },
  );

  testWidgets(
    'cached previous swipe lands on real body, not the previous sentinel',
    (tester) async {
      await openBoundaryReader(tester, 2);
      expect(bodyOnScreen(tester, 'body 2'), isTrue);
      await tester.drag(pagedView, const Offset(720, 0));
      await tester.pumpAndSettle();
      expect(find.text('正在打开上一章…').hitTestable(), findsNothing);
      expect(bodyOnScreen(tester, 'body 1'), isTrue);
      expect(controller.book(_bookId)!.position.chapterIndex, 1);
      expect(engine.requests, 0);
    },
  );

  testWidgets('cached next swipe shows text even while progress is saving', (
    tester,
  ) async {
    await openBoundaryReader(tester, 0);
    final pending = repository.pendingWrite = Completer<void>();
    await tester.drag(pagedView, const Offset(-720, 0));
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('正在打开下一章…').hitTestable(), findsNothing);
    expect(bodyOnScreen(tester, 'body 1'), isTrue);
    pending.complete();
    await tester.pumpAndSettle();
    expect(controller.book(_bookId)!.position.chapterIndex, 1);
    expect(bodyOnScreen(tester, 'body 1'), isTrue);
    expect(engine.requests, 0);
  });

  testWidgets(
    'cached next toolbar action never lands on the previous sentinel',
    (tester) async {
      await openBoundaryReader(tester, 0);
      await showChrome(tester);
      await tester.tap(find.byKey(const Key('reader-next')));
      await tester.pumpAndSettle();
      expect(find.text('正在打开上一章…').hitTestable(), findsNothing);
      expect(bodyOnScreen(tester, 'body 1'), isTrue);
      expect(controller.book(_bookId)!.position.chapterIndex, 1);
    },
  );

  testWidgets('a repeated chapter turn waits for the first progress save', (
    tester,
  ) async {
    await openBoundaryReader(tester, 0);
    await showChrome(tester);
    final pending = repository.pendingWrite = Completer<void>();
    final writes = repository.progressWrites;
    final next = find.byKey(const Key('reader-next'));
    await tester.tap(next);
    await tester.pump();
    await tester.tap(next);
    await tester.pump();
    expect(repository.progressWrites - writes, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(bodyOnScreen(tester, 'body 1'), isTrue);
    expect(controller.book(_bookId)!.position.chapterIndex, 1);
  });

  testWidgets(
    'a failed boundary save returns to readable text and allows another swipe',
    (tester) async {
      await openBoundaryReader(tester, 2);
      repository.failWrites = true;
      await tester.drag(pagedView, const Offset(720, 0));
      await tester.pumpAndSettle();
      expect(find.text(_saveError), findsOneWidget);
      expect(controller.book(_bookId)!.position.chapterIndex, 2);
      expect(bodyOnScreen(tester, 'body 2'), isTrue);
      repository.failWrites = false;
      await tester.drag(pagedView, const Offset(720, 0));
      await tester.pumpAndSettle();
      expect(bodyOnScreen(tester, 'body 1'), isTrue);
      expect(controller.book(_bookId)!.position.chapterIndex, 1);
    },
  );

  testWidgets(
    'slow uncached previous chapter can retry and lands on its last page',
    (tester) async {
      final response = engine.pendingResponse = Completer<void>();
      await openBoundaryReader(tester, 2, uncachedMiddle: true);
      await tester.drag(pagedView, const Offset(720, 0));
      // The chapter request is committed on landing, not when the finger
      // crosses the midpoint. Advance the spring with the response held.
      final loading = find.bySemanticsLabel('正在加载章节');
      for (var frame = 0; frame < 30 && loading.evaluate().isEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        loading,
        findsOneWidget,
        reason:
            'The swipe should land and request the missing chapter within 480 ms.',
      );
      expect(bodyOnScreen(tester, 'body 2'), isTrue);
      expect(engine.requestedChapterIds, ['c1']);
      response.complete();
      await tester.pumpAndSettle();
      expect(find.text('临时网络错误'), findsOneWidget);
      expect(controller.book(_bookId)!.position.chapterIndex, 2);
      engine.failRequests = false;
      final retry = engine.pendingResponse = Completer<void>();
      await tester.tap(find.text('重新加载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(bodyOnScreen(tester, 'body 2'), isTrue);
      retry.complete();
      await tester.pumpAndSettle();
      expect(engine.requestedChapterIds, ['c1', 'c1']);
      expect(controller.book(_bookId)!.position.chapterIndex, 1);
      final counter = tester
          .widget<Text>(
            find.byKey(const Key('reader-page-indicator'), skipOffstage: false),
          )
          .data!
          .split('/');
      expect(int.parse(counter.last), greaterThan(1));
      expect(counter.first, counter.last);
      await tester.drag(pagedView, const Offset(-720, 0));
      await tester.pumpAndSettle();
      expect(bodyOnScreen(tester, 'body 2'), isTrue);
      expect(controller.book(_bookId)!.position.chapterIndex, 2);
    },
  );

  testWidgets(
    'selecting another cached chapter wins over a late boundary download',
    (tester) async {
      final response = engine.pendingResponse = Completer<void>();
      engine.failRequests = false;
      await openBoundaryReader(tester, 2, uncachedMiddle: true);
      await showChrome(tester);
      await tester.tap(find.text('上一章'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(bodyOnScreen(tester, 'body 2'), isTrue);
      expect(find.bySemanticsLabel('正在加载章节'), findsOneWidget);
      await tester.tap(find.byKey(const Key('reader-tool-toc')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const Key('toc-chapter-0')));
      await tester.pumpAndSettle();
      expect(bodyOnScreen(tester, 'body 0'), isTrue);
      response.complete();
      await tester.pumpAndSettle();
      expect(bodyOnScreen(tester, 'body 0'), isTrue);
      expect(controller.book(_bookId)!.position.chapterIndex, 0);
      expect(engine.requestedChapterIds, ['c1']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'leaving during a boundary download preserves the last read chapter',
    (tester) async {
      final response = engine.pendingResponse = Completer<void>();
      engine.failRequests = false;
      await openBoundaryReader(tester, 0, uncachedMiddle: true);
      await showChrome(tester);
      await tester.tap(find.byKey(const Key('reader-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final save = repository.pendingWrite = Completer<void>();
      await tester.tap(find.byKey(const Key('reader-back')));
      await tester.pump();
      response.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(bodyOnScreen(tester, 'body 0'), isTrue);
      save.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shelf-title')), findsOneWidget);
      expect(controller.book(_bookId)!.position.chapterIndex, 0);
    },
  );

  testWidgets('chapter load failure restores hidden reader controls', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await controller.updateSettings(
        controller.settings.copyWith(flow: ReaderFlow.paged),
      );
      await controller.savePosition(_bookId, const ReadingPosition());
    });
    await openReader(tester);
    final paged = find.byKey(const Key('reader-paged-view'));
    final pages = tester.widget<PageView>(paged).controller!;
    // 默认沉浸式，隐藏工具栏时遇到加载失败也必须把控件暴露出来。
    expect(find.byKey(const Key('reader-back')), findsNothing);

    final nextChapterPage =
        (pages.position.maxScrollExtent / pages.position.viewportDimension)
            .round();
    pages.jumpToPage(nextChapterPage);
    await tester.pumpAndSettle();
    expect(find.text('临时网络错误'), findsOneWidget);
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    expect(find.byKey(const Key('reader-settings')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('next chapter retry retains the requested start anchor', (
    tester,
  ) async {
    await openReader(tester);
    await showChrome(tester);
    expect(controller.book(_bookId)!.position.paragraphIndex, 7);
    await tester.tap(find.byKey(const Key('reader-next')));
    await tester.pumpAndSettle();
    expect(find.text('临时网络错误'), findsOneWidget);
    final failedRequests = engine.requests;
    engine.failRequests = false;
    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();
    expect(controller.book(_bookId)!.position.chapterIndex, 1);
    expect(controller.book(_bookId)!.position.paragraphIndex, 0);
    expect(engine.requests, failedRequests + 1);
  });

  testWidgets(
    'failed close-time progress save keeps the reader and allows retry',
    (tester) async {
      await failLeaving(tester);
      expect(repository.failedWrites, greaterThan(0));
      expect(controller.book(_bookId)!.position.paragraphIndex, 7);
      expect(find.text(_saveError), findsOneWidget);
      expect(find.byKey(const Key('reader-back')), findsOneWidget);
      repository.failWrites = false;
      await tester.tap(find.byKey(const Key('reader-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-back')), findsNothing);
      expect(controller.book(_bookId)!.position.paragraphIndex, greaterThan(7));
    },
  );

  testWidgets('save retry clears the error without leaving the reader', (
    tester,
  ) async {
    await failLeaving(tester);
    repository.failWrites = false;
    await tester.tap(find.byKey(const Key('reader-save-retry')));
    await tester.pumpAndSettle();
    expect(find.text(_saveError), findsNothing);
    expect(find.byKey(const Key('reader-back')), findsOneWidget);
    expect(controller.book(_bookId)!.position.paragraphIndex, greaterThan(7));
  });

  testWidgets('explicit discard exits without another progress write', (
    tester,
  ) async {
    await failLeaving(tester);
    final failedWrites = repository.failedWrites;
    await tester.tap(find.byKey(const Key('reader-discard-progress')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-back')), findsNothing);
    expect(controller.book(_bookId)!.position.paragraphIndex, 7);
    expect(repository.failedWrites, failedWrites);
  });

  testWidgets('failed progress save prevents moving to another chapter', (
    tester,
  ) async {
    await openReader(tester);
    await showChrome(tester);
    await tester.pump(const Duration(milliseconds: 600));
    final requestsBeforeJump = engine.requests;
    repository.failWrites = true;
    await tester.tap(find.byKey(const Key('reader-next')));
    await tester.pumpAndSettle();
    expect(engine.requests, requestsBeforeJump);
    expect(controller.book(_bookId)!.position.chapterIndex, 0);
    expect(find.text(_saveError), findsOneWidget);
  });

  testWidgets('next chapter is automatically cached and an open TOC updates', (
    tester,
  ) async {
    final response = Completer<void>();
    engine
      ..failRequests = false
      ..pendingResponse = response;
    await openReader(tester);
    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-tool-toc')));
    await tester.pumpAndSettle();
    expect(find.text('共 2 章 · 1 章已缓存'), findsOneWidget);
    expect(engine.requests, 1);

    response.complete();
    await tester.pumpAndSettle();
    expect(find.text('共 2 章 · 2 章已缓存'), findsOneWidget);
    expect(controller.book(_bookId)!.position.chapterIndex, 0);
    final stored = await tester.runAsync(repository.books);
    expect(
      stored!.singleWhere((book) => book.id == _bookId).chapters[1].isCached,
      isTrue,
    );

    await tester.tap(find.byKey(const Key('toc-chapter-1')));
    await tester.pumpAndSettle();
    expect(controller.book(_bookId)!.position.chapterIndex, 1);
    expect(engine.requests, 1); // Selecting a warmed chapter needs no network.
  });

  testWidgets('failed final chapter loading cannot report completion', (
    tester,
  ) async {
    await openReader(tester);
    await showChrome(tester);
    await tester.tap(find.byKey(const Key('reader-next')));
    await tester.pumpAndSettle();
    expect(find.text('临时网络错误'), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.byKey(const Key('reader-next'))).onPressed,
      isNull,
    );
    expect(controller.book(_bookId)!.finished, isFalse);
    expect(find.text('又读完一本，下一本见。'), findsNothing);
  });

  testWidgets('save retry preserves a failed completion request', (
    tester,
  ) async {
    await tester.runAsync(() async {
      engine.failRequests = false;
      await controller.chapter(_bookId, 1);
      await controller.savePosition(
        _bookId,
        const ReadingPosition(chapterIndex: 1),
      );
    });
    await openReader(tester);
    await showChrome(tester);
    repository.failWrites = true;
    await tester.tap(find.byKey(const Key('reader-next')));
    await tester.pumpAndSettle();
    expect(find.text(_saveError), findsOneWidget);
    repository.failWrites = false;
    await tester.tap(find.byKey(const Key('reader-save-retry')));
    await tester.pumpAndSettle();
    expect(find.text(_saveError), findsNothing);
    expect(controller.book(_bookId)!.finished, isTrue);
    await tester.runAsync(() async {
      final stored = (await repository.books()).singleWhere(
        (book) => book.id == _bookId,
      );
      expect(stored.finished, isTrue);
    });
  });

  testWidgets('discard during pending close retry pops the reader only once', (
    tester,
  ) async {
    await failLeaving(tester);
    repository.failWrites = false;
    final pending = Completer<void>();
    repository.pendingWrite = pending;
    await tester.tap(find.byKey(const Key('reader-back')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('reader-discard-progress')));
    await tester.pump(const Duration(milliseconds: 10));
    pending.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('reader-back')), findsNothing);
    expect(find.byKey(const Key('shelf-title')), findsOneWidget);
  });

  testWidgets('marking a book finished reports storage failure', (
    tester,
  ) async {
    await tester.runAsync(() async {
      engine.failRequests = false;
      await controller.chapter(_bookId, 1);
      await controller.savePosition(
        _bookId,
        const ReadingPosition(chapterIndex: 1),
      );
    });
    await openReader(tester);
    await showChrome(tester);
    repository.failWrites = true;
    await tester.tap(find.byKey(const Key('reader-next')));
    await tester.pumpAndSettle();
    expect(controller.book(_bookId)!.finished, isFalse);
    expect(find.text(_saveError), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
