import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;
  const id = 'visual-test-local';
  const book = '河岸札记';
  const source = '本地导入';
  const chapter = '河面晨光';
  const first = '　 清晨，河面浮起薄雾。';
  const second = '　　绕过白杨，向东看去。';
  Finder key(String name) => find.byKey(Key(name));

  // Test the real CJK line boxes, not Flutter's synthetic square test font.
  setUpAll(() async {
    for (final font in {
      'NotoSerifSC': 'assets/fonts/NotoSerifSC-Regular.otf',
      'NotoSansSC': 'assets/fonts/NotoSansSC.ttf',
    }.entries) {
      final loader = FontLoader(font.key)..addFont(rootBundle.load(font.value));
      await loader.load();
    }
  });
  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'visual-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
    await controller.addBook(
      Book(
        id: id,
        title: book,
        sourceLabel: source,
        author: '',
        category: '',
        description: '',
        coverStyle: 0,
        addedAt: DateTime.utc(2026),
        chapters: [
          Chapter(
            id: 'first',
            title: chapter,
            paragraphs: [first, second, '前路渐渐明亮。' * 150],
          ),
          Chapter(id: 'next', title: '另一章', paragraphs: ['这是新的章节。']),
        ],
      ),
    );
  });
  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> open(WidgetTester tester, {double width = 390}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 844);
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 24);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('reader-frame'),
        child: ReadPilotApp(controller: controller, initialRoute: '/read/$id'),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder paragraph(String text) =>
      find.byWidgetPredicate((w) => w is ReaderParagraph && w.text == text);
  RenderParagraph renderParagraph(WidgetTester tester, Finder parent) =>
      tester.renderObject(
        find.descendant(of: parent, matching: find.byType(RichText)),
      );

  for (final flow in ReaderFlow.values) {
    testWidgets(
      'draft 08: measured 390 × 844 margins, type, indents and live furniture ($flow)',
      (tester) async {
        await tester.runAsync(
          () => controller.updateSettings(
            controller.settings.copyWith(flow: flow),
          ),
        );
        await open(tester);
        final paper = flow == ReaderFlow.paged
            ? key('reader-paged-view')
            : key('reader-scrolling-view');
        final header = tester.widget<Text>(key('reader-compact-heading'));
        final titleFinder = find.descendant(
          of: paper,
          matching: find.text(chapter),
        );
        final titleRect = tester.getRect(titleFinder);
        final p = paragraph(first);
        final p2 = paragraph(second);
        final body = tester.widget<ReaderParagraph>(p).style;
        expect(header.textSpan!.toPlainText(), '$book · $source');
        expect(header.style!.fontSize, 10);
        expect(tester.getTopLeft(key('reader-head-title')).dx, 29);
        expect(find.text('1 / 2'), findsOneWidget);
        expect(tester.getTopLeft(paper).dy, 48 + 36);
        expect(titleRect.left, 29);
        expect(titleRect.right, 390 - 29);
        expect(titleRect.top, 48 + 36 + 20);
        expect(tester.getCenter(key('reader-head-title')).dy, closeTo(75, 1));
        expect(titleRect.height, closeTo(39, .1));
        expect(tester.widget<Text>(titleFinder).style!.letterSpacing, 1);
        expect(tester.getTopLeft(p).dy - titleRect.bottom, 14);
        expect(tester.getTopLeft(p2).dy - tester.getBottomLeft(p).dy, 20);
        expect(body.color, const Color(0xFF37342F));
        expect(body.fontFamily, 'NotoSerifSC');
        expect(
          [body.fontSize, body.height, body.letterSpacing],
          [19, 1.95, .7],
        );
        expect(tester.getSize(p).height, closeTo(19 * 1.95, 1));
        final r = renderParagraph(tester, p);
        expect(r.textAlign, TextAlign.justify);
        expect(r.text.toPlainText(includePlaceholders: false), '清晨，河面浮起薄雾。');
        expect(
          r
              .getBoxesForSelection(
                const TextSelection(baseOffset: 1, extentOffset: 2),
              )
              .single
              .left,
          closeTo(38, 1),
        );
        expect(
          renderParagraph(tester, p2)
              .getBoxesForSelection(
                const TextSelection(baseOffset: 1, extentOffset: 2),
              )
              .single
              .left,
          closeTo(38, 1),
        );
        expect(tester.widget<Text>(key('reader-footer-chapter')).data, chapter);
        expect(
          tester.getBottomRight(key('reader-reading-progress')).dx,
          390 - 29,
        );
        expect(
          tester.getBottomLeft(key('reader-footer-chapter')).dy,
          844 - 29 - 8,
        );
        expect(
          tester.widget<Text>(key('reader-reading-progress')).data,
          matches(
            flow == ReaderFlow.paged ? r'^\d+% · 1/\d+$' : r'^\d+% · 滚动$',
          ),
        );
        expect(key('reader-bookmark'), findsNothing);
        expect(key('reader-tool-bottom'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('continuation ink matches the reference reading band', (
    tester,
  ) async {
    // The supplied 1264×2736 image measures ~46 px baseline spacing when
    // normalized to 390 px wide. Compare like for like, not 19 pt with 23.5 pt.
    await tester.runAsync(
      () => controller.updateSettings(
        controller.settings.copyWith(fontSize: 23.5, lineHeight: 1.95),
      ),
    );
    await open(tester);
    await tester.tapAt(const Offset(360, 400));
    await tester.pumpAndSettle();
    expect(
      tester.widget<PageView>(key('reader-paged-view')).controller!.page,
      1,
    );
    final frame = tester.renderObject<RenderRepaintBoundary>(
      key('reader-frame'),
    );
    final ink = await tester.runAsync(() async {
      final image = await frame.toImage();
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final rows = <int>[];
        for (var y = 90; y < 790; y++) {
          var dark = 0;
          for (var x = 29; x < 361; x++) {
            if (bytes.getUint8(4 * (y * image.width + x)) < 160) dark++;
          }
          if (dark > 6) rows.add(y);
        }
        return [rows.first, rows.last];
      } finally {
        image.dispose();
      }
    });
    expect(ink!.first, closeTo(121, 4));
    expect(ink.last, closeTo(740, 5));
  });

  testWidgets(
    'draft 09: opening live overlays replaces furniture without reflow',
    (tester) async {
      await open(tester);
      final bodyRect = tester.getRect(paragraph(first));
      final page = tester.widget<PageView>(key('reader-paged-view')).controller;
      await tester.tap(key('reader-reading-progress'));
      await tester.pumpAndSettle();
      expect(tester.getRect(paragraph(first)), bodyRect);
      expect(
        tester.widget<PageView>(key('reader-paged-view')).controller,
        same(page),
      );
      expect(tester.getRect(key('reader-tool-top')).bottom, 48 + 53);
      expect(
        tester.getRect(key('reader-tool-bottom')).height,
        closeTo(141, .1),
      );
      expect(tester.getCenter(key('reader-back')).dx, 12 + 22);
      expect(tester.getCenter(key('reader-more')).dx, 390 - 12 - 22);
      expect(tester.getSize(key('reader-progress-slider')).height, 22);
      final navLabels = find.descendant(
        of: key('reader-tool-bottom'),
        matching: find.byType(TextButton),
      );
      expect(navLabels, findsNWidgets(2));
      for (final button in tester.widgetList<TextButton>(navLabels)) {
        for (final states in [
          <WidgetState>{},
          {WidgetState.disabled},
        ]) {
          expect(
            button.style?.textStyle?.resolve(states)?.fontFamily,
            'NotoSansSC',
          );
        }
      }
      final toolRects = [
        'toc',
        'source',
        'notes',
        'settings',
      ].map((name) => tester.getRect(key('reader-tool-$name'))).toList();
      for (var i = 0; i < 4; i++) {
        expect(toolRects[i].height, 48);
        expect(toolRects[i].width, closeTo((390 - 2 * 24 - 3 * 5) / 4, .01));
        if (i > 0) {
          expect(toolRects[i].left - toolRects[i - 1].right, closeTo(5, .01));
        }
      }
      expect(toolRects.first.left, 24);
      expect(toolRects.last.right, 390 - 24);
      expect(toolRects.first.bottom, 844 - 34);
      expect(key('reader-tool-theme'), findsNothing);
      await tester.tap(key('reader-more'));
      await tester.pumpAndSettle();
      expect(key('reader-tool-theme'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('paper and both ends of the chapter bar paint the same color', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(key('reader-reading-progress'));
    await tester.pumpAndSettle();
    final bar = tester.getRect(key('reader-tool-bottom'));
    final rowY = tester.getCenter(find.text('上一章')).dy;
    final frame = tester.renderObject<RenderRepaintBoundary>(
      key('reader-frame'),
    );
    final samples = await tester.runAsync(() async {
      final image = await frame.toImage();
      try {
        final rgba = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        // Sample clear margins beside the body and both chapter controls, not glyphs.
        return [
          for (final point in [
            Offset(5, bar.top - 8),
            Offset(5, rowY),
            Offset(bar.right - 5, rowY),
          ])
            rgba.getUint32(
              4 * (point.dy.floor() * image.width + point.dx.floor()),
            ),
        ];
      } finally {
        image.dispose();
      }
    });
    expect(samples, [0xF4EFDCFF, 0xF4EFDCFF, 0xF4EFDCFF]);
  });

  final slider = key('reader-progress-slider');

  // The red channel alone separates the paper, ink and accent colors. Scan
  // the centre of the real track rather than inspecting SliderTheme fields.
  Future<List<int>> trackPixels(WidgetTester tester) async {
    final frame = tester.renderObject<RenderRepaintBoundary>(
      key('reader-frame'),
    );
    final track = tester.getRect(slider);
    return (await tester.runAsync(() async {
      final image = await frame.toImage();
      try {
        final rgba = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final start = track.center.dy.floor() * image.width + track.left.ceil();
        return List.generate(
          track.width.floor(),
          (x) => rgba.getUint8(4 * (start + x)),
        );
      } finally {
        image.dispose();
      }
    }))!;
  }

  int visibleDots(List<int> pixels, {required bool lighter}) {
    final track = (pixels.toList()..sort())[pixels.length ~/ 2];
    bool isDot(int red) => lighter ? red > track + 30 : red < track - 30;
    var dots = 0;
    for (var x = 1; x < pixels.length; x++) {
      if (isDot(pixels[x]) && !isDot(pixels[x - 1])) dots++;
    }
    return dots;
  }

  for (final (width, theme) in [
    (320.0, ReaderTheme.paper),
    (700.0, ReaderTheme.dark),
  ]) {
    testWidgets(
      'progress dots remain visible and draggable at $width ($theme)',
      (tester) async {
        const total = 1001;
        await tester.runAsync(() async {
          final many = controller
              .book(id)!
              .copyWith(
                chapters: List.generate(
                  total,
                  (i) => Chapter(id: '$i', title: '章节 $i', paragraphs: ['河边。']),
                ),
                position: const ReadingPosition(chapterIndex: 500),
              );
          await controller.removeBook(id);
          await controller.addBook(many);
          await controller.updateSettings(
            controller.settings.copyWith(
              flow: ReaderFlow.scrolling,
              theme: theme,
            ),
          );
        });
        await open(tester, width: width);
        await tester.tap(key('reader-reading-progress'));
        await tester.pumpAndSettle();
        final track = tester.getRect(slider);
        final red = await trackPixels(tester);
        // Ignore the end caps and the thumb. Dots must contrast with each half
        // and remain separated rather than blending into a solid stripe.
        for (final read in [true, false]) {
          final middle = red.length ~/ 2;
          final half = read
              ? red.sublist(8, middle - 9)
              : red.sublist(middle + 9, red.length - 8);
          expect(
            visibleDots(half, lighter: (theme == ReaderTheme.paper) == read),
            inInclusiveRange(half.length ~/ 16, half.length ~/ 5),
            reason: 'visible ${read ? "read" : "unread"} dots',
          );
        }
        // A physical drag must reach a real chapter between the sampled marks.
        final drag = await tester.startGesture(track.center);
        await drag.moveTo(
          Offset(track.left + track.width * .637, track.center.dy),
        );
        await drag.up();
        await tester.pumpAndSettle();
        expect(find.text('章节 637'), findsWidgets);
        expect(controller.book(id)!.position.chapterIndex, 637);
      },
    );
  }

  testWidgets(
    'progress dots mark individual pages but not a one-page chapter',
    (tester) async {
      await open(tester);
      await tester.tap(key('reader-reading-progress'));
      await tester.pumpAndSettle();
      final count = tester.widget<Slider>(slider).max.round();
      expect(count, greaterThanOrEqualTo(3));
      final red = await trackPixels(tester);
      expect(
        visibleDots(red.sublist(10, red.length - 10), lighter: false),
        count - 2,
      );

      final track = tester.getRect(slider);
      final drag = await tester.startGesture(
        track.centerLeft + const Offset(1, 0),
      );
      await drag.moveTo(
        track.centerLeft + Offset(track.width / (count - 1), 0),
      );
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        tester.widget<PageView>(key('reader-paged-view')).controller!.page,
        1,
      );
      expect(tester.widget<Slider>(slider).value, 2);

      await tester.tap(key('reader-next'));
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).max, 1);
      final plain = await trackPixels(tester);
      expect(plain.sublist(10, plain.length - 10).toSet(), hasLength(1));
      await tester.tapAt(
        tester.getRect(slider).centerRight - const Offset(1, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).value, 1);
      expect(paragraph('这是新的章节。'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'custom typography and a narrow night page keep measured text readable',
    (tester) async {
      await tester.runAsync(
        () => controller.updateSettings(
          controller.settings.copyWith(
            theme: ReaderTheme.dark,
            fontSize: 32,
            lineHeight: 2.2,
            paragraphSpacing: 28,
            boldText: true,
            serif: false,
          ),
        ),
      );
      await open(tester, width: 360);
      final p = paragraph(first);
      final body = tester.widget<ReaderParagraph>(p).style;
      expect(tester.getTopLeft(p).dx, 24);
      expect(
        [body.fontSize, body.height, body.fontWeight],
        [32, 2.2, FontWeight.bold],
      );
      expect(body.color, const Color(0xFFC3C0B8));
      expect(body.fontFamily, 'NotoSansSC');
      expect(
        tester.getTopLeft(paragraph(second)).dy - tester.getBottomLeft(p).dy,
        28,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
