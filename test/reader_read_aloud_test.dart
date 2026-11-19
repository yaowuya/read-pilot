import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/read_aloud.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:sembast/sembast_memory.dart';

import 'support/reader_chrome.dart';

class _ReaderFakeEngine implements ReadAloudEngine {
  final spoken = <String>[];
  final completed = Completer<void>();
  var stops = 0;

  @override
  Future<void> speak(String text) {
    spoken.add(text);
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
