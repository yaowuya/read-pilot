import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/services/read_aloud.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:sembast/sembast_memory.dart';

import 'support/reader_chrome.dart';

class _ReaderFakeEngine implements ReadAloudEngine {
  final spoken = <String>[];
  final rates = <double>[];
  var completed = Completer<void>();
  var stops = 0;

  @override
  Future<void> speak(String text, {double rate = 1}) {
    spoken.add(text);
    rates.add(rate);
    completed = Completer<void>();
    return completed.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (!completed.isCompleted) completed.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'reader-read-aloud-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> openAudioScreen(
    WidgetTester tester,
    ReadAloudController readAloud,
  ) async {
    addTearDown(readAloud.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          controller: controller,
          bookId: 'public-fusheng',
          readAloud: readAloud,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openReaderMoreSheet(tester);
    final entry = find.text('设备朗读');
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('听书'), findsOneWidget);
  }

  testWidgets('reader starts and stops explicit device read aloud', (
    tester,
  ) async {
    final engine = _ReaderFakeEngine();
    final readAloud = ReadAloudController(engine: engine, supported: true);
    await openAudioScreen(tester, readAloud);
    expect(engine.spoken, isEmpty);
    expect(find.text('系统朗读 · 点播放开始'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('开始朗读'));
    await tester.pump();
    expect(find.text('正在朗读本章'), findsOneWidget);
    expect(readAloud.state, ReadAloudState.speaking);
    final chapter = controller.book('public-fusheng')!.chapters.first;
    expect(engine.spoken.single, startsWith(chapter.paragraphs.first));

    await tester.tap(find.bySemanticsLabel('停止朗读'));
    await tester.pumpAndSettle();
    expect(find.text('系统朗读 · 点播放开始'), findsOneWidget);
    expect(readAloud.state, ReadAloudState.idle);
    expect(engine.stops, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('estimated seek and sleep timer control the actual utterance', (
    tester,
  ) async {
    final engine = _ReaderFakeEngine();
    await openAudioScreen(tester, ReadAloudController(engine: engine));
    final slider = find.byKey(const Key('audio-progress'));
    expect(slider, findsOneWidget);
    final original = controller.book('public-fusheng')!.position;
    final text = controller
        .book('public-fusheng')!
        .chapters
        .first
        .paragraphs
        .join('\n');
    final bar = tester.widget<Slider>(slider);
    bar.onChanged!(bar.max / 2);
    bar.onChangeEnd!(bar.max / 2);
    await tester.pump();
    await tester.tap(find.byKey(const Key('audio-timer')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 分钟'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('开始朗读'));
    await tester.pump();
    expect(text.contains(engine.spoken.single), isTrue);
    expect(text.startsWith(engine.spoken.single), isFalse);
    await tester.pump(const Duration(minutes: 15));
    await tester.pumpAndSettle();
    expect(engine.stops, 1);
    expect(find.bySemanticsLabel('开始朗读'), findsOneWidget);
    await tester.tap(find.byKey(const Key('topbar-back')));
    await tester.pumpAndSettle();
    final saved = controller.book('public-fusheng')!.position;
    expect(
      (saved.chapterIndex, saved.paragraphIndex),
      (original.chapterIndex, original.paragraphIndex),
    );
  });

  testWidgets(
    'live rate and both 15-second controls restart at the matching text',
    (tester) async {
      final engine = _ReaderFakeEngine();
      await openAudioScreen(tester, ReadAloudController(engine: engine));
      final text = controller
          .book('public-fusheng')!
          .chapters
          .first
          .paragraphs
          .join('\n');
      await tester.tap(find.byKey(const Key('audio-toggle')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('audio-speed')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5 ×'));
      await tester.pumpAndSettle();
      expect(engine.rates, [1, 1.5]);
      final before = tester
          .widget<Slider>(find.byKey(const Key('audio-progress')))
          .value
          .toInt();
      await tester.tap(find.byKey(const Key('audio-forward')));
      await tester.pump();
      expect(engine.rates.last, 1.5);
      expect(
        text.substring(before + 90).startsWith(engine.spoken.last),
        isTrue,
      );
      await tester.tap(find.byKey(const Key('audio-back')));
      await tester.pump();
      expect(text.substring(before).startsWith(engine.spoken.last), isTrue);
      await tester.tap(find.byKey(const Key('topbar-back')));
      await tester.pumpAndSettle();
      expect(engine.stops, 4);
    },
  );

  testWidgets(
    'audio chapter selection stays in player and returns selected chapter',
    (tester) async {
      await openAudioScreen(
        tester,
        ReadAloudController(engine: _ReaderFakeEngine()),
      );
      await tester.tap(find.byKey(const Key('audio-next')));
      await tester.pumpAndSettle();
      expect(find.text('听书'), findsOneWidget);
      expect(controller.book('public-fusheng')!.position.chapterIndex, 0);
      await tester.tap(find.byKey(const Key('topbar-back')));
      await tester.pumpAndSettle();
      expect(controller.book('public-fusheng')!.position.chapterIndex, 1);
    },
  );

  for (final fromDirectory in [true, false]) {
    testWidgets(
      fromDirectory
          ? 'audio directory can rewind the current chapter to paragraph zero'
          : 'audio next and previous preserve the original reading paragraph',
      (tester) async {
        const bookId = 'public-fusheng';
        await tester.runAsync(
          () => controller.savePosition(
            bookId,
            const ReadingPosition(chapterIndex: 0, paragraphIndex: 4),
          ),
        );
        await openAudioScreen(
          tester,
          ReadAloudController(engine: _ReaderFakeEngine()),
        );
        final entry = controller.book(bookId)!.position.paragraphIndex;
        expect(entry, greaterThan(0));
        if (fromDirectory) {
          await tester.tap(find.byKey(const Key('audio-toc')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('toc-chapter-0')));
        } else {
          await tester.tap(find.byKey(const Key('audio-next')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('audio-prev')));
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('topbar-back')));
        await tester.pumpAndSettle();
        final saved = controller.book(bookId)!.position;
        expect(saved.chapterIndex, 0);
        expect(saved.paragraphIndex, fromDirectory ? 0 : entry);
      },
    );
  }

  testWidgets('reader identifies unsupported read aloud before starting', (
    tester,
  ) async {
    final readAloud = ReadAloudController(supported: false);
    await openAudioScreen(tester, readAloud);
    expect(find.text('当前平台不支持本机朗读。'), findsOneWidget);
    expect(find.bySemanticsLabel('开始朗读'), findsNothing);
    expect(find.text('系统朗读 · 点播放开始'), findsNothing);
    expect(readAloud.state, ReadAloudState.idle);
    expect(tester.takeException(), isNull);
  });
}
