import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_mark.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/reader/reader_palette.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';
import 'package:read_pilot/ui/reader/reader_sheet_route.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

import 'support/reader_chrome.dart';

/// Count calls, not just final values: rewriting a previous value is a write.
class _WriteCountingRepository extends AppRepository {
  _WriteCountingRepository(super.database);
  int settingsWrites = 0;
  int positionWrites = 0;

  @override
  Future<void> saveSettings(ReaderSettings settings) {
    settingsWrites++;
    return super.saveSettings(settings);
  }

  @override
  Future<void> savePosition(
    String id,
    ReadingPosition position, {
    bool? finished,
    Book? expectedBook,
  }) {
    positionWrites++;
    return super.savePosition(
      id,
      position,
      finished: finished,
      expectedBook: expectedBook,
    );
  }
}

void main() {
  late Database database;
  late _WriteCountingRepository repo;
  late AppController controller;
  const id = 'system-reader';
  const text = '已保存的第二章';
  Finder key(String value) => find.byKey(Key(value));
  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'reader-dark-${DateTime.now().microsecondsSinceEpoch}',
    );
    repo = _WriteCountingRepository(database);
    controller = AppController(repo, SourceEngine());
    await controller.initialize();
    await controller.addBook(
      Book(
        id: id,
        title: '阅读外观',
        author: '',
        category: '',
        description: '',
        coverStyle: 0,
        sourceLabel: '本地导入',
        addedAt: DateTime.utc(2026),
        chapters: [
          Chapter(id: 'first', title: '第一章', paragraphs: ['上一章']),
          Chapter(
            id: 'second',
            title: '第二章',
            paragraphs: [text, '行文不变。' * 800],
          ),
        ],
        position: const ReadingPosition(chapterIndex: 1),
      ),
    );
  });
  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> open(
    WidgetTester tester,
    ReaderTheme preference, {
    ReaderFlow flow = ReaderFlow.paged,
  }) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => controller.updateSettings(
        controller.settings.copyWith(theme: preference, flow: flow),
      ),
    );
    await tester.pumpWidget(
      ReadPilotApp(controller: controller, initialRoute: '/read/$id'),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> system(WidgetTester tester, Brightness value) async {
    tester.platformDispatcher.platformBrightnessTestValue = value;
    await tester.pumpAndSettle();
    await tester.pump(
      const Duration(seconds: 1),
    ); // Include deferred progress saves.
  }

  final night = ReaderPalette.of(ReaderTheme.dark);
  final sage = ReaderPalette.of(ReaderTheme.sage);
  final paragraph = find.byWidgetPredicate(
    (w) => w is ReaderParagraph && w.text == text,
  );
  ReaderParagraph body(WidgetTester tester) =>
      tester.widget<ReaderParagraph>(paragraph);
  Color? canvas(WidgetTester tester) => tester
      .widget<Scaffold>(
        find.ancestor(of: paragraph, matching: find.byType(Scaffold)).first,
      )
      .backgroundColor;
  SystemUiOverlayStyle bars(WidgetTester tester) => tester
      .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find
            .ancestor(
              of: paragraph,
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            )
            .first,
      )
      .value;

  for (final flow in ReaderFlow.values) {
    testWidgets(
      'system night restores sage without writing settings, progress, or moving text ($flow)',
      (tester) async {
        await open(tester, ReaderTheme.sage, flow: flow);
        expect(canvas(tester), sage.background);
        expect(body(tester).style.color, sage.ink);
        final bounds = tester.getRect(paragraph);
        final initialAnchor = controller.book(id)!.position.toJson();
        expect(initialAnchor['chapterIndex'], 1);
        final writes = (repo.settingsWrites, repo.positionWrites);
        final page = flow == ReaderFlow.paged
            ? tester.widget<PageView>(key('reader-paged-view')).controller
            : null;
        await system(tester, Brightness.dark);
        expect(canvas(tester), night.background);
        expect(body(tester).style.color, night.ink);
        expect(bars(tester).statusBarIconBrightness, Brightness.light);
        expect(
          bars(tester).systemNavigationBarIconBrightness,
          Brightness.light,
        );
        expect(controller.settings.theme, ReaderTheme.sage);
        await system(tester, Brightness.light);
        expect(canvas(tester), sage.background);
        expect(body(tester).style.color, sage.ink);
        expect(bars(tester).statusBarIconBrightness, Brightness.dark);
        expect(tester.getRect(paragraph), bounds);
        if (page != null) {
          expect(
            tester.widget<PageView>(key('reader-paged-view')).controller,
            same(page),
          );
        }
        expect(controller.book(id)!.position.toJson(), initialAnchor);
        expect((repo.settingsWrites, repo.positionWrites), writes);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'system night disables the more-sheet toggle without overwriting daylight paper',
    (tester) async {
      await open(tester, ReaderTheme.sage);
      await openReaderMoreSheet(tester);
      final toggle = key('reader-tool-theme');
      await tester.ensureVisible(toggle);
      final writes = repo.settingsWrites;
      await system(tester, Brightness.dark);
      await tester.tapAt(tester.getCenter(toggle));
      await tester.pumpAndSettle();
      expect(repo.settingsWrites, writes);
      expect(find.text('跟随系统夜间'), findsOneWidget);
      expect(controller.settings.theme, ReaderTheme.sage);
      await system(tester, Brightness.light);
      expect(canvas(tester), sage.background);
      expect(find.text('切换到夜间'), findsOneWidget);
    },
  );

  testWidgets(
    'toolbar and already open native more sheet change paper together',
    (tester) async {
      await open(tester, ReaderTheme.sage);
      await tester.tap(key('reader-reading-progress'));
      await tester.pumpAndSettle();
      await tester.tap(key('reader-more'));
      await tester.pumpAndSettle();
      final menu = key('reader-tool-theme');
      final route = ModalRoute.of(tester.element(menu));
      final writes = (repo.settingsWrites, repo.positionWrites);
      for (final expected in [sage, night, sage]) {
        await system(tester, expected.brightness);
        expect(ModalRoute.of(tester.element(menu)), same(route));
        expect(
          tester.widget<BottomSheet>(find.byType(BottomSheet)).backgroundColor,
          expected.background,
        );
        expect(Theme.of(tester.element(menu)).brightness, expected.brightness);
        final scrim = tester.widget<ModalBarrier>(
          find
              .byWidgetPredicate((w) => w is ModalBarrier && w.dismissible)
              .last,
        );
        expect(
          scrim.color,
          expected.brightness == Brightness.dark
              ? Colors.black54
              : const Color(0x3D171C23),
        );
        expect(
          tester.widget<Material>(key('reader-tool-bottom')).color,
          expected.background,
        );
      }
      expect((repo.settingsWrites, repo.positionWrites), writes);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an explicit reader scrim survives system changes and still dismisses the sheet',
    (tester) async {
      await open(tester, ReaderTheme.sage);
      const customScrim = Color(0x3D141B26);
      final sheet = showReaderSheet<void>(
        context: tester.element(paragraph),
        preference: ReaderTheme.sage,
        barrierColor: customScrim,
        builder: (_) => const Text('指定遮罩的底单'),
      );
      await tester.pumpAndSettle();
      for (final value in [Brightness.dark, Brightness.light]) {
        await system(tester, value);
        final barrier = tester.widget<ModalBarrier>(
          find
              .byWidgetPredicate((w) => w is ModalBarrier && w.dismissible)
              .last,
        );
        expect(barrier.color, customScrim);
        expect(find.text('指定遮罩的底单'), findsOneWidget);
      }
      await tester.tapAt(const Offset(20, 60));
      await tester.pumpAndSettle();
      await sheet;
      expect(find.text('指定遮罩的底单'), findsNothing);
    },
  );

  testWidgets(
    'open directory changes appearance without resetting its search',
    (tester) async {
      await open(tester, ReaderTheme.sage);
      await tester.tap(key('reader-reading-progress'));
      await tester.pumpAndSettle();
      await tester.tap(key('reader-tool-toc'));
      await tester.pumpAndSettle();
      final search = find.byType(TextField);
      await tester.enterText(search, '二');
      final directory = key('book-directory-page');
      final route = ModalRoute.of(tester.element(directory));
      final writes = (repo.settingsWrites, repo.positionWrites);
      await system(tester, Brightness.dark);
      expect(
        tester.widget<Scaffold>(directory).backgroundColor,
        AppPalette.dark.surface,
      );
      await system(tester, Brightness.light);
      expect(tester.widget<Scaffold>(directory).backgroundColor, Colors.white);
      expect(ModalRoute.of(tester.element(directory)), same(route));
      expect(tester.widget<TextField>(search).controller!.text, '二');
      expect((repo.settingsWrites, repo.positionWrites), writes);
    },
  );

  testWidgets(
    'open settings preview follows system while the selected paper swatch stays sage',
    (tester) async {
      await open(tester, ReaderTheme.sage);
      await openReaderTypographySettings(tester);
      final swatch = key('reader-theme-sage');
      final preview = key('reader-preview');
      final writes = (repo.settingsWrites, repo.positionWrites);
      final route = ModalRoute.of(tester.element(swatch));
      for (final palette in [sage, night, sage]) {
        await system(tester, palette.brightness);
        expect(ModalRoute.of(tester.element(swatch)), same(route));
        final circle = tester.widget<Container>(
          find.descendant(of: swatch, matching: find.byType(Container)).first,
        );
        expect((circle.decoration! as BoxDecoration).color, sage.background);
        expect(
          find.descendant(of: swatch, matching: find.byType(Icon)),
          findsOneWidget,
        );
        final sample = tester.widget<ReaderParagraph>(
          find
              .descendant(of: preview, matching: find.byType(ReaderParagraph))
              .first,
        );
        expect(sample.style.color, palette.ink);
        expect(
          Theme.of(tester.element(preview)).brightness,
          palette.brightness,
        );
      }
      expect((repo.settingsWrites, repo.positionWrites), writes);
    },
  );

  testWidgets(
    'a nested removal confirmation updates without losing the draft or deleting the mark',
    (tester) async {
      await open(tester, ReaderTheme.sage);
      await tester.runAsync(
        () => controller.addReaderMark(
          id,
          1,
          0,
          color: ReaderMarkColor.mint,
          note: '原始备注',
        ),
      );
      await openReaderMoreSheet(tester);
      final mark = key('reader-mark');
      await tester.ensureVisible(mark);
      await tester.tap(mark);
      await tester.pumpAndSettle();
      final editor = key('reader-mark-note');
      await tester.enterText(editor, '未保存的草稿');
      final remove = key('reader-mark-delete');
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final route = ModalRoute.of(tester.element(dialog));
      final writes = (repo.settingsWrites, repo.positionWrites);
      for (final appearance in [Brightness.dark, Brightness.light]) {
        await system(tester, appearance);
        expect(Theme.of(tester.element(dialog)).brightness, appearance);
        expect(ModalRoute.of(tester.element(dialog)), same(route));
      }
      await tester.tap(find.descendant(of: dialog, matching: find.text('取消')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, '未保存的草稿');
      expect(controller.readerMarks(id).single.note, '原始备注');
      expect((repo.settingsWrites, repo.positionWrites), writes);
    },
  );

  testWidgets(
    'explicit night paper stays night through system dark then light',
    (tester) async {
      await open(tester, ReaderTheme.dark);
      final writes = (repo.settingsWrites, repo.positionWrites);
      for (final value in [
        Brightness.light,
        Brightness.dark,
        Brightness.light,
      ]) {
        await system(tester, value);
        expect(canvas(tester), night.background);
        expect(
          bars(tester).systemNavigationBarIconBrightness,
          Brightness.light,
        );
        expect(controller.settings.theme, ReaderTheme.dark);
      }
      expect((repo.settingsWrites, repo.positionWrites), writes);
    },
  );
}
