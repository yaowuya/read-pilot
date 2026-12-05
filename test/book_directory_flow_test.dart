import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/application/local_reading_notes.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/domain/source_switch_candidate.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/book_details.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

Book _hit(String id) => Book(
  id: id,
  title: '夜航',
  author: '作者',
  description: '真实简介',
  category: '文学',
  coverStyle: 0,
  sourceLabel: '站点$id',
  sourceId: 'https://$id.example',
  url: 'https://$id.example/book',
  addedAt: DateTime.utc(2026),
);

class _CatalogEngine extends SourceEngine {
  int loads = 0;
  @override
  Future<Book> loadBook(
    BookSource source,
    Book result, {
    Future<void>? abortTrigger,
  }) async {
    loads++;
    return result.copyWith(
      chapters: List.generate(
        3,
        (i) => Chapter(
          id: '${result.id}-$i',
          title: '航程$i',
          url: '${result.sourceId}/$i',
        ),
      ),
    );
  }

  @override
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) async => chapter.withParagraphs([
    '序段',
    chapter.url!.startsWith('https://alternate.example/') ? '不同版本的段落' : '锚点段',
  ]);
}

class _Controller extends AppController {
  _Controller(super.repository, super.engine);
  SourceCandidateSearchResult? snapshot;
  @override
  Future<SourceCandidateSearchResult?> sourceCandidateCacheFor(
    Book current,
  ) async => snapshot;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late _Controller controller;
  late _CatalogEngine engine;
  ReadingPosition? readAt;
  Book? read;
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'directory-${DateTime.now().microsecondsSinceEpoch}',
    );
    final repo = AppRepository(db);
    for (final id in ['original', 'alternate', 'unknown', 'pinned']) {
      await repo.saveSource(
        BookSource({
          'bookSourceUrl': 'https://$id.example',
          'bookSourceName': '站点$id',
          'customOrder': id == 'pinned' ? -5 : 0,
        }),
      );
    }
    engine = _CatalogEngine();
    controller = _Controller(repo, engine);
    await controller.initialize(deferLibraryChoice: true);
    readAt = null;
    read = null;
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> details(
    WidgetTester t,
    Book book, {
    Size size = const Size(390, 844),
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => Navigator.of(ctx).push(
                MaterialPageRoute<void>(
                  builder: (_) => BookDetails(
                    book: book,
                    controller: controller,
                    onRead: (b) => read = b,
                    onReadAt: (b, p) {
                      read = b;
                      readAt = p;
                    },
                  ),
                ),
              ),
              child: const Text('搜索结果'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('搜索结果'));
    await t.pumpAndSettle();
  }

  String? fontOf(WidgetTester t, Finder label) => t
      .widget<RichText>(
        find.descendant(of: label, matching: find.byType(RichText)),
      )
      .text
      .style
      ?.fontFamily;

  Future<void> directory(WidgetTester t) async {
    final row = find.byKey(const Key('book-toc-row'));
    await t.ensureVisible(row);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('book-directory-page')), findsOneWidget);
    expect(find.byKey(const Key('book-details-page')), findsNothing);
    expect(
      fontOf(
        t,
        find.descendant(of: find.byType(AppBar), matching: find.text('目录')),
      ),
      'NotoSansSC',
    );
  }

  Future<void> sources(WidgetTester t) async {
    await t.tap(find.byKey(const Key('book-more')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('book-change-source')));
    await t.pumpAndSettle();
  }

  testWidgets(
    'search directory and cancelled start leave database untouched; explicit start reuses preview',
    (t) async {
      final hit = _hit('original');
      await details(t, hit, size: const Size(320, 568));
      expect(fontOf(t, find.text('加入书架')), 'NotoSansSC');
      expect(fontOf(t, find.text('展开简介')), 'NotoSansSC');
      await directory(t);
      expect(engine.loads, 1);
      expect(
        (await t.runAsync(
          controller.repository.books,
        ))!.where((b) => b.id == hit.id),
        isEmpty,
      );
      await t.enterText(find.byKey(const Key('toc-search-field')), '航程2');
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('toc-chapter-2')));
      await t.pumpAndSettle();
      await t.tap(find.text('继续浏览'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('book-directory-page')), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(controller.book(hit.id), isNull);
      expect(read, isNull);
      await directory(t);
      await t.tap(find.byKey(const Key('toc-chapter-2')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('toc-start-reading')));
      await t.pumpAndSettle();
      expect(engine.loads, 1);
      expect(
        (await t.runAsync(
          controller.repository.books,
        ))!.where((b) => b.id == hit.id),
        hasLength(1),
      );
      expect(read?.id, hit.id);
      expect(readAt?.chapterIndex, 2);
      expect(readAt?.paragraphIndex, 0);
      expect(find.text('搜索结果'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'directory reflects newly cached chapters and bookmarks, preserves exact anchor in night mode',
    (t) async {
      final b = (await t.runAsync(() => controller.addBook(_hit('original'))))!;
      await t.runAsync(
        () => controller.updateSettings(
          controller.settings.copyWith(theme: ReaderTheme.dark),
        ),
      );
      await details(t, b);
      expect(fontOf(t, find.text('已在书架')), 'NotoSansSC');
      expect(fontOf(t, find.text('展开简介')), 'NotoSansSC');
      await directory(t);
      expect(
        t
            .widget<Scaffold>(find.byKey(const Key('book-directory-page')))
            .backgroundColor,
        AppColors.night,
      );
      expect(find.textContaining('0 章已缓存'), findsOneWidget);
      await t.runAsync(() => controller.chapter(b.id, 1));
      await t.pump();
      expect(find.textContaining('1 章已缓存'), findsOneWidget);
      await t.tap(find.byKey(const Key('toc-tab-bookmarks')));
      await t.pump();
      await t.runAsync(
        () => controller.addBookmark(
          Bookmark(
            id: 'a',
            bookId: b.id,
            chapterIndex: 1,
            paragraphIndex: 1,
            quote: '锚点段',
            note: '已标记',
            createdAt: DateTime.utc(2026),
          ),
        ),
      );
      await t.pump();
      await t.tap(find.byKey(const Key('toc-bookmark-a')));
      await t.pumpAndSettle();
      expect(readAt?.chapterIndex, 1);
      expect(readAt?.paragraphIndex, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('directory keeps a stale source bookmark without opening it', (
    t,
  ) async {
    final switched = (await t.runAsync(() async {
      final book = await controller.addBook(_hit('original'));
      await controller.chapter(book.id, 0);
      final anchor = LocalReadingAnchor.capture(
        controller.book(book.id)!,
        0,
        1,
      )!;
      await anchor.saveAnswer(controller, '旧源的笔记');
      return controller.switchBookSource(book.id, _hit('alternate'));
    }))!;
    expect(switched.chapters.first.paragraphs[1], '不同版本的段落');
    await details(t, switched);
    await directory(t);
    await t.tap(find.byKey(const Key('toc-tab-bookmarks')));
    await t.pump();
    await t.tap(find.text('旧源的笔记'));
    await t.pumpAndSettle();
    expect(readAt, isNull);
    expect(find.text('旧源的笔记'), findsOneWidget);
    expect(find.text('无法定位原文'), findsOneWidget);
  });

  Future<void> chooseAlternate(WidgetTester t) async {
    await t.tap(find.byKey(const Key('source-candidate-alternate')));
    await t.pumpAndSettle();
  }

  Future<void> expectTimedSuccess(WidgetTester t) async {
    final message = find.text('已切换到 站点alternate。');
    final action = find.text('从目录修正');
    expect(message, findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    expect(action, findsOneWidget);
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(message, findsNothing);
    expect(action, findsNothing);
  }

  testWidgets(
    'details switch notice waits its turn then expires after three seconds',
    (t) async {
      final b = (await t.runAsync(() => controller.addBook(_hit('original'))))!;
      controller.snapshot = SourceCandidateSearchResult([_hit('alternate')]);
      await details(t, b);
      final messenger = ScaffoldMessenger.of(
        t.element(find.byType(BookDetails)),
      );
      await sources(t);
      messenger.showSnackBar(
        SnackBar(
          content: const Text('另一个操作失败'),
          action: SnackBarAction(label: '知道了', onPressed: () {}),
        ),
      );
      await chooseAlternate(t);
      await t.pump(const Duration(seconds: 5));
      expect(find.text('另一个操作失败'), findsOneWidget);
      expect(find.text('从目录修正'), findsNothing);
      await t.tap(find.text('知道了'));
      await t.pumpAndSettle();
      await expectTimedSuccess(t);
    },
  );

  Future<Book> switchFromReader(WidgetTester t) async {
    final b = (await t.runAsync(() => controller.addBook(_hit('original'))))!;
    controller.snapshot = SourceCandidateSearchResult([_hit('alternate')]);
    await t.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: ReaderScreen(controller: controller, bookId: b.id),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('reader-paged-view')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('reader-tool-source')));
    await t.pumpAndSettle();
    await chooseAlternate(t);
    return b;
  }

  testWidgets(
    'reader can correct the chapter before the switch notice expires',
    (t) async {
      final b = await switchFromReader(t);
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.text('从目录修正'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('toc-chapter-2')));
      await t.pumpAndSettle();
      expect(controller.book(b.id)!.position.chapterIndex, 2);
    },
  );

  testWidgets('reader switch notice expires after three seconds', (t) async {
    await switchFromReader(t);
    await expectTimedSuccess(t);
  });

  testWidgets('accessible reader switch notice can be closed without a swipe', (
    t,
  ) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await switchFromReader(t);
    await t.pump(const Duration(seconds: 6));
    expect(find.text('从目录修正'), findsOneWidget);
    final bar = find.byType(SnackBar);
    final closeLabel = MaterialLocalizations.of(
      t.element(bar),
    ).closeButtonTooltip;
    await t.tap(find.descendant(of: bar, matching: find.byTooltip(closeLabel)));
    await t.pumpAndSettle();
    expect(find.text('已切换到 站点alternate。'), findsNothing);
  });

  testWidgets(
    'cached sources sort measured words (pin breaks tie), filter mapped/latest, then correct persisted progress',
    (t) async {
      final b = (await t.runAsync(() => controller.addBook(_hit('original'))))!;
      final alternate = _hit('alternate'),
          unknown = _hit('unknown'),
          pinned = _hit('pinned');
      controller.snapshot = SourceCandidateSearchResult(
        [unknown, alternate, pinned],
        fromCache: true,
        candidateInfoById: {
          alternate.id: const SourceCandidateInfo(
            mappedChapterIndex: 0,
            mappedChapterTitle: '起航',
            latestChapterTitle: '灯塔',
            wordCount: 300,
          ),
          pinned.id: const SourceCandidateInfo(
            mappedChapterIndex: 0,
            mappedChapterTitle: '迷雾',
            latestChapterTitle: '航标',
            wordCount: 300,
          ),
        },
      );
      // Expose all three lazy candidate cards so their actual visual order is measurable.
      await details(t, b, size: const Size(420, 1300));
      await sources(t);
      Finder candidate(String id) => find.byKey(Key('source-candidate-$id'));
      expect(
        t.getTopLeft(candidate(pinned.id)).dy,
        lessThan(t.getTopLeft(candidate(alternate.id)).dy),
      );
      expect(
        t.getTopLeft(candidate(alternate.id)).dy,
        lessThan(t.getTopLeft(candidate(unknown.id)).dy),
      );
      final filter = find.byKey(const Key('source-switch-filter'));
      await t.enterText(filter, '迷雾');
      await t.pump();
      expect(candidate(pinned.id), findsOneWidget);
      expect(candidate(alternate.id), findsNothing);
      await t.enterText(filter, '灯塔');
      await t.pump();
      expect(candidate(alternate.id), findsOneWidget);
      expect(candidate(pinned.id), findsNothing);
      await t.tap(candidate(alternate.id));
      await t.pumpAndSettle();
      expect(controller.book(b.id)?.sourceId, alternate.sourceId);
      await t.tap(find.text('从目录修正'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('toc-chapter-2')));
      await t.pumpAndSettle();
      expect(
        (await t.runAsync(
          controller.repository.books,
        ))!.singleWhere((v) => v.id == b.id).position.chapterIndex,
        2,
      );
      expect(read, isNull);
      expect(t.takeException(), isNull);
    },
  );
}
