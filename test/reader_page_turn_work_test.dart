import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

const _count = 48;
const _body = '雨停以后，老张沿着石桥走到江岸。岸上新开的茶馆里，船夫正谈起昨夜的水位。';
String _prefix(int i) => '江岸第$i段：';

/// Count real TextPainter creations whose source text starts at a marked
/// paragraph. ReaderParagraph.layout constructs and lays out a fresh painter;
/// visible RenderParagraphs may also create painters. Middle-chapter markers
/// cannot belong to the first/last preview or to its adjacent visible page.
class _BodyPainterWork {
  static final marker = RegExp(r'^江岸第(\d+)段：');
  final starts = <int, int>{};

  void record(ObjectEvent event) {
    if (event is! ObjectCreated || event.object is! TextPainter) return;
    final text = (event.object as TextPainter).text?.toPlainText(
      includePlaceholders: false,
    );
    final hit = text == null ? null : marker.firstMatch(text);
    if (hit != null) {
      starts.update(int.parse(hit[1]!), (n) => n + 1, ifAbsent: () => 1);
    }
  }

  Set<int> get middle =>
      starts.keys.where((i) => i >= _count ~/ 4 && i < 3 * _count ~/ 4).toSet();

  @override
  String toString() =>
      '${starts.values.fold(0, (a, b) => a + b)} marked '
      'painters / ${starts.length} distinct paragraphs / ${middle.length} middle';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('NotoSerifSC')
      ..addFont(rootBundle.load('assets/fonts/NotoSerifSC-Regular.otf'));
    await loader.load();
  });

  for (final previous in [false, true]) {
    final direction = previous ? 'previous' : 'next';
    final bookId = 'page-turn-work-$direction';
    late Database db;
    late AppController controller;
    final long = Chapter(
      id: 'river',
      title: '江岸',
      paragraphs: [
        for (var i = 0; i < _count; i++) '${_prefix(i)}${_body * 3}',
      ],
    );
    final short = Chapter(id: 'bridge', title: '桥上', paragraphs: ['从桥上望向江岸。']);
    final chapters = previous ? [long, short] : [short, long];
    group(direction, () {
      setUp(() async {
        db = await databaseFactoryMemory.openDatabase(
          '$bookId-${DateTime.now().microsecondsSinceEpoch}',
        );
        controller = AppController(AppRepository(db), SourceEngine());
        await controller.initialize();
        await controller.addBook(
          Book(
            id: bookId,
            title: '河上行记',
            sourceLabel: '本地',
            author: '',
            category: '',
            description: '',
            coverStyle: 0,
            addedAt: DateTime.utc(2026),
            chapters: chapters,
          ),
        );
        await controller.savePosition(
          bookId,
          ReadingPosition(chapterIndex: chapters.indexOf(short)),
        );
      });
      tearDown(() async {
        controller.dispose();
        await db.close();
      });

      Future<Finder> openColdChapter(WidgetTester tester) async {
        final veryLong = long.withParagraphs([
          for (var i = 0; i < 1200; i++) '${_prefix(i)}小舟已靠岸。',
        ]);
        await tester.runAsync(() async {
          await AppRepository(db).saveBook(
            controller
                .book(bookId)!
                .copyWith(
                  chapters: previous ? [veryLong, short] : [short, veryLong],
                ),
          );
          await controller.initialize();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        final paged = find.byKey(const Key('reader-paged-view'));
        await tester.pumpWidget(
          ReadPilotApp(controller: controller, initialRoute: '/read/$bookId'),
        );
        for (var i = 0; paged.evaluate().isEmpty && i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        return paged;
      }

      if (previous) {
        testWidgets('retracting a settled cold turn keeps the source anchor', (
          tester,
        ) async {
          final paged = await openColdChapter(tester);
          final area = tester.getRect(paged);
          await tester.tapAt(Offset(area.left + 12, area.center.dy));
          await tester.pump(const Duration(milliseconds: 16));
          final pages = tester.widget<PageView>(paged).controller!;
          expect(pages.page, 0); // Settled on the previous chapter sentinel.
          expect(pages.position.isScrollingNotifier.value, isFalse);
          expect(controller.book(bookId)!.position.chapterIndex, 1);
          await tester.drag(paged, Offset(-area.width * .8, 0));
          await tester.pumpAndSettle();
          expect(controller.book(bookId)!.position.chapterIndex, 1);
          expect(controller.book(bookId)!.position.paragraphIndex, 0);
          expect(
            find
                .byWidgetPredicate(
                  (w) =>
                      w is ReaderParagraph && w.text == short.paragraphs.first,
                )
                .hitTestable(),
            findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
      if (!previous) {
        testWidgets('settled page turns reuse the chapter title measurement', (
          tester,
        ) async {
          await tester.runAsync(
            () => controller.savePosition(
              bookId,
              const ReadingPosition(chapterIndex: 1),
            ),
          );
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(390, 844);
          addTearDown(tester.view.reset);
          final paged = find.byKey(const Key('reader-paged-view'));
          await tester.pumpWidget(
            ReadPilotApp(controller: controller, initialRoute: '/read/$bookId'),
          );
          await tester.pumpAndSettle();
          final area = tester.getRect(paged);
          final pages = tester.widget<PageView>(paged).controller!;
          final startingPage = pages.page!;

          var measurements = 0;
          void countTitlePainters(ObjectEvent event) {
            if (event is ObjectCreated &&
                event.object is TextPainter &&
                (event.object as TextPainter).text?.toPlainText() ==
                    long.title) {
              measurements++;
            }
          }

          FlutterMemoryAllocations.instance.addListener(countTitlePainters);
          addTearDown(() {
            FlutterMemoryAllocations.instance.removeListener(
              countTitlePainters,
            );
          });
          TextPainter(
            text: TextSpan(text: long.title),
            textDirection: TextDirection.ltr,
          ).dispose();
          expect(measurements, 1, reason: 'the allocation probe is active');
          measurements = 0;

          for (var i = 0; i < 2; i++) {
            await tester.tapAt(Offset(area.right - 12, area.center.dy));
            await tester.pumpAndSettle();
          }
          expect(pages.page, startingPage + 2);
          expect(measurements, 0);
          await tester.pumpWidget(const SizedBox.shrink());
        });

        testWidgets(
          'cold forward landing exposes the next page before the chapter total',
          (tester) async {
            final work = _BodyPainterWork();
            FlutterMemoryAllocations.instance.addListener(work.record);
            addTearDown(
              () =>
                  FlutterMemoryAllocations.instance.removeListener(work.record),
            );
            final paged = await openColdChapter(tester);
            final area = tester.getRect(paged);
            final right = Offset(area.right - 12, area.center.dy);
            await tester.tapAt(right);
            for (
              var i = 0;
              i < 24 && controller.book(bookId)!.position.chapterIndex == 0;
              i++
            ) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(
              controller.book(bookId)!.position.chapterIndex,
              1,
              reason:
                  'enter on the first finished pages, not after 1,200 paragraphs',
            );
            await tester.pump();
            final footer = find.byKey(const Key('reader-footer-progress'));
            String progress() => tester
                .widget<Text>(
                  find.descendant(
                    of: footer,
                    matching: find.byType(Text),
                    matchRoot: true,
                  ),
                )
                .data!;
            expect(progress(), isNot(matches(RegExp(r'/\d+$'))));
            await tester.tapAt(right);
            await tester.pump(const Duration(milliseconds: 16));
            final shown = tester.widgetList<ReaderParagraph>(
              find.byType(ReaderParagraph).hitTestable(),
            );
            final anchor = int.parse(
              _BodyPainterWork.marker.firstMatch(shown.first.text)![1]!,
            );
            expect(
              anchor,
              greaterThan(0),
              reason: 'the second tap must turn to new source text',
            );
            expect(
              work.starts.keys.where((i) => i >= 600),
              isEmpty,
              reason: 'no synchronous walk of the remaining chapter',
            );
            await tester.pump(const Duration(milliseconds: 550));
            await tester.pumpAndSettle();
            expect(controller.book(bookId)!.position.paragraphIndex, anchor);
            expect(progress(), matches(RegExp(r'2/\d+$')));
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
        testWidgets(
          'speculative work pauses behind a route and in the background',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(390, 844);
            addTearDown(tester.view.reset);
            final work = _BodyPainterWork();
            FlutterMemoryAllocations.instance.addListener(work.record);
            addTearDown(
              () =>
                  FlutterMemoryAllocations.instance.removeListener(work.record),
            );
            await tester.pumpWidget(
              ReadPilotApp(
                controller: controller,
                initialRoute: '/read/$bookId',
              ),
            );
            final paged = find.byKey(const Key('reader-paged-view'));
            for (var i = 0; paged.evaluate().isEmpty && i < 20; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            final nav = Navigator.of(tester.element(paged));
            nav.push<void>(
              PageRouteBuilder(
                pageBuilder: (_, _, _) => const ColoredBox(color: Colors.white),
              ),
            );
            await tester.pumpAndSettle();
            for (var i = 0; i < 12; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(work.middle, isEmpty);
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            addTearDown(
              () => tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              ),
            );
            nav.pop();
            await tester.pumpAndSettle();
            for (var i = 0; i < 12; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(work.middle, isEmpty);
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            await tester.pumpAndSettle();
            expect(work.middle.length, _count ~/ 2);
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
        testWidgets(
          'edge pages renew on same-ID text, rule, font and viewport changes',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = const Size(390, 844);
            addTearDown(tester.view.reset);
            await tester.pumpWidget(
              ReadPilotApp(
                controller: controller,
                initialRoute: '/read/$bookId',
              ),
            );
            await tester.pumpAndSettle();
            final paged = find.byKey(const Key('reader-paged-view'));
            // Reveal the neighbor and then retract without navigating. Each read
            // interrogates the same drag surface, not the cache implementation.
            Future<String> preview() async {
              final area = tester.getRect(paged);
              final drag = await tester.startGesture(area.center);
              await drag.moveBy(const Offset(-30, 0));
              await tester.pump();
              await drag.moveBy(Offset(-area.width * .28, 0));
              await tester.pump();
              final visible = tester
                  .widgetList<ReaderParagraph>(find.byType(ReaderParagraph))
                  .where((p) => p.text != short.paragraphs.first)
                  .map((p) => p.text)
                  .join();
              await drag.moveBy(Offset(area.width * .28, 0));
              await drag.up();
              await tester.pumpAndSettle();
              expect(controller.book(bookId)!.position.chapterIndex, 0);
              return visible;
            }

            final original = await preview();
            expect(original, startsWith(_prefix(0)));
            final current = controller.book(bookId)!;
            // No rules yet => revision is unchanged by initialize; even chapter
            // IDs, title, source and metrics are identical across this reload.
            final revision = controller.textRulesRevision(bookId);
            await tester.runAsync(() async {
              await AppRepository(db).saveBook(
                current.copyWith(
                  chapters: [
                    short,
                    long.withParagraphs([
                      for (final p in long.paragraphs) p.replaceAll('江岸', '山间'),
                    ]),
                  ],
                ),
              );
              await controller.initialize();
            });
            await tester.pumpAndSettle();
            expect(controller.textRulesRevision(bookId), revision);
            expect(await preview(), startsWith('山间第0段'));
            await tester.runAsync(
              () => controller.addTextRule(bookId, '山间', '林中'),
            );
            await tester.pumpAndSettle();
            final cleaned = await preview();
            expect(cleaned, startsWith('林中第0段'));
            await tester.runAsync(
              () => controller.updateSettings(
                controller.settings.copyWith(fontSize: 30),
              ),
            );
            await tester.pumpAndSettle();
            final bigger = await preview();
            expect(bigger, startsWith('林中第0段'));
            expect(bigger.length, lessThan(cleaned.length));
            tester.view.physicalSize = const Size(610, 844);
            await tester.pumpAndSettle();
            final wider = await preview();
            expect(wider, startsWith('林中第0段'));
            expect(wider.length, greaterThan(bigger.length));
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
      for (final warm in [true, false]) {
        final phase = warm
            ? 'after idle prewarm'
            : 'as soon as the reader opens';
        testWidgets('$phase: preview and entry do not measure the same chapter twice', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(390, 844);
          addTearDown(tester.view.reset);
          var work = _BodyPainterWork();
          void listen(ObjectEvent e) => work.record(e);
          FlutterMemoryAllocations.instance.addListener(listen);
          addTearDown(
            () => FlutterMemoryAllocations.instance.removeListener(listen),
          );
          // Positive control: SDK changes must not turn a disconnected probe green.
          ReaderParagraph.layout(
            text: long.paragraphs[24],
            style: const TextStyle(fontSize: 19),
            width: 330,
            direction: TextDirection.ltr,
            indent: true,
          ).dispose();
          expect(work.middle, {24});

          final atOpen = work = _BodyPainterWork();
          await tester.pumpWidget(
            ReadPilotApp(controller: controller, initialRoute: '/read/$bookId'),
          );
          final paged = find.byKey(const Key('reader-paged-view'));
          if (warm) {
            await tester.pumpAndSettle();
          } else {
            for (var i = 0; paged.evaluate().isEmpty && i < 20; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            expect(
              atOpen.middle,
              isEmpty,
              reason: 'cold gesture must precede the warmup',
            );
          }
          expect(
            find
                .byWidgetPredicate(
                  (widget) =>
                      widget is ReaderParagraph &&
                      widget.text == short.paragraphs.first,
                )
                .hitTestable(),
            findsOneWidget,
          );
          final area = tester.getRect(paged);
          final sign = previous ? 1.0 : -1.0;
          // Move beyond drag slop but not the half-page navigation threshold.
          final preview = work = _BodyPainterWork();
          final drag = await tester.startGesture(area.center);
          await drag.moveBy(Offset(30 * sign, 0));
          await tester.pump();
          await drag.moveBy(Offset(area.width * .28 * sign, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            controller.book(bookId)!.position.chapterIndex,
            chapters.indexOf(short),
          );
          final edgeText = previous
              ? long.paragraphs.last
              : long.paragraphs.first;
          bool edgeBodyOnscreen() =>
              tester.elementList(find.byType(ReaderParagraph)).any((element) {
                final text = (element.widget as ReaderParagraph).text;
                return (text.isNotEmpty && edgeText.contains(text)) &&
                    area.overlaps(
                      tester.getRect(
                        find.byElementPredicate((e) => e == element),
                      ),
                    );
              });
          expect(
            edgeBodyOnscreen(),
            isTrue,
            reason: 'preview must show actual target text',
          );

          // Keep the page over halfway with the pointer still down. Neither
          // idle callbacks nor entering the target may run a full chapter walk.
          await drag.moveBy(Offset(area.width * .38 * sign, 0));
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(
            controller.book(bookId)!.position.chapterIndex,
            chapters.indexOf(short),
          );
          final entry = _BodyPainterWork();
          await drag.up();
          var maxMiddlePerLandingFrame = 0;
          var frames = 0;
          do {
            work = _BodyPainterWork();
            await tester.pump(const Duration(milliseconds: 16));
            for (final e in work.starts.entries) {
              entry.starts.update(
                e.key,
                (n) => n + e.value,
                ifAbsent: () => e.value,
              );
            }
            if (work.middle.length > maxMiddlePerLandingFrame) {
              maxMiddlePerLandingFrame = work.middle.length;
            }
            expect(frames++, lessThan(500), reason: 'chapter never settled');
          } while (tester.binding.hasScheduledFrame);
          if (warm) {
            expect(
              entry.middle,
              isEmpty,
              reason: 'landing should reuse the warm layout',
            );
          }
          expect(
            maxMiddlePerLandingFrame,
            lessThan(_count ~/ 2),
            reason:
                'cold landing must yield, not scan all middle paragraphs in one frame',
          );
          expect(
            controller.book(bookId)!.position.chapterIndex,
            chapters.indexOf(long),
          );
          expect(edgeBodyOnscreen(), isTrue);

          final ordinary = work = _BodyPainterWork();
          await tester.drag(paged, Offset(area.width * .75 * sign, 0));
          await tester.pumpAndSettle();
          expect(
            controller.book(bookId)!.position.chapterIndex,
            chapters.indexOf(long),
          );
          final duplicate = preview.middle.intersection(entry.middle);
          debugPrint(
            'page-turn-work[$direction, $phase] open: $atOpen; drag: $preview; '
            'enter: $entry; peak distinct middle/landing frame: $maxMiddlePerLandingFrame; '
            'next in-chapter page: $ordinary; duplicated middle: ${duplicate.length}',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          expect(
            ordinary.middle,
            isEmpty,
            reason: 'ordinary page turns do not scan the chapter',
          );
          expect(
            duplicate,
            isEmpty,
            reason: 'preview layout should not be repeated on entry',
          );
          expect(
            preview.middle,
            isEmpty,
            reason:
                'revealing an edge page should not synchronously lay out unrelated middle paragraphs',
          );
        });
      }
    });
  }
}
