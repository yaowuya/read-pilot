import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = 'line-layout';
  const first = '　 👩‍🔬 e\u0301 River';
  final raw = '　 我说${'：“江面上的白帆正往东去。”Hello river，山脚下春色正好。他说' * 12}：“终。”';
  late Database db;
  late AppController controller;
  setUpAll(() async {
    await (FontLoader(
      'NotoSerifSC',
    )..addFont(rootBundle.load('assets/fonts/NotoSerifSC-Regular.otf'))).load();
  });
  var fixtureIndex = 0;
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase('$id-${fixtureIndex++}');
    controller = AppController(AppRepository(db), SourceEngine());
    await controller.initialize();
    await controller.addBook(
      Book(
        id: id,
        title: '河上',
        sourceLabel: '本地',
        author: '',
        category: '',
        description: '',
        coverStyle: 0,
        addedAt: DateTime.utc(2026),
        chapters: [
          Chapter(id: 'one', title: '白帆', paragraphs: [first, raw]),
        ],
      ),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 560);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(controller: controller, bookId: id),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder paragraph(bool firstParagraph) => find
      .byWidgetPredicate(
        (w) =>
            w is ReaderParagraph &&
            (w.text == first) == firstParagraph &&
            w.selectOnHold,
      )
      .hitTestable();

  RenderParagraph rendered(WidgetTester tester, Finder parent) =>
      tester.renderObject<RenderParagraph>(
        find.descendant(of: parent, matching: find.byType(RichText)),
      );

  for (final flow in ReaderFlow.values) {
    testWidgets('copy after indent and grapheme uses raw offsets ($flow)', (
      tester,
    ) async {
      await tester.runAsync(
        () =>
            controller.updateSettings(controller.settings.copyWith(flow: flow)),
      );
      await open(tester);
      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final render = rendered(
        tester,
        find
            .byWidgetPredicate((w) => w is ReaderParagraph && w.text == first)
            .hitTestable(),
      );
      final wordStart =
          1 + ReaderParagraph.withoutSourceIndent(first).indexOf('River');
      final box = render
          .getBoxesForSelection(
            TextSelection(baseOffset: wordStart, extentOffset: wordStart + 1),
          )
          .single;
      await tester.longPressAt(render.localToGlobal(box.toRect().center));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader-selected-copy')));
      await tester.pump();
      expect(copied, 'River');
      expect(controller.book(id)!.chapters.single.paragraphs.first, first);
    });
  }

  testWidgets(
    'page edges paint the same glyph boxes as an unbroken paragraph',
    (tester) async {
      await open(tester);
      final viewport = find.byKey(const Key('reader-paged-view'));
      final visible = ReaderParagraph.withoutSourceIndent(raw);
      var consumed = 0;
      var pages = 0;
      while (consumed < visible.length) {
        final fragment = paragraph(false);
        final part = tester.widget<ReaderParagraph>(fragment);
        final render = rendered(tester, fragment);
        final source = consumed == 0
            ? ReaderParagraph.withoutSourceIndent(part.text)
            : part.text;
        expect(source, isNotEmpty);
        expect(visible.substring(consumed, consumed + source.length), source);
        final full = ReaderParagraph.layout(
          text: visible,
          style: part.style,
          width: render.size.width,
          direction: TextDirection.ltr,
          indent: true,
        );
        try {
          // Use the whole natural paragraph as the oracle: the last glyph on
          // a continued page must be justified, but not the book's real ending.
          final here = (consumed == 0 ? 1 : 0) + source.length;
          final there = 1 + consumed + source.length;
          TextSelection glyph(int end) =>
              TextSelection(baseOffset: end - 1, extentOffset: end);
          final firstHere = consumed == 0 ? 2 : 1;
          final firstThere = consumed + 2;
          expect(
            render.getBoxesForSelection(glyph(firstHere)).single.left,
            closeTo(
              full.getBoxesForSelection(glyph(firstThere)).single.left,
              .1,
            ),
            reason: 'Only natural paragraph starts are indented.',
          );
          final actual = render.getBoxesForSelection(glyph(here)).single;
          final expected = full.getBoxesForSelection(glyph(there)).single;
          expect(
            actual.right,
            closeTo(expected.right, .1),
            reason: 'Page ${pages + 1}, final visible glyph of «$source».',
          );
        } finally {
          full.dispose();
        }
        consumed += source.length;
        pages++;
        if (consumed < visible.length) {
          await tester.fling(viewport, const Offset(-350, 0), 1100);
          await tester.pumpAndSettle();
        }
      }
      expect(pages, greaterThan(1));
    },
  );
}
