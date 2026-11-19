import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

import 'support/reader_chrome.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'reader-auto-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> openPagedReader(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ReadPilotApp(
        controller: controller,
        initialRoute: '/read/public-fusheng',
      ),
    );
    await tester.pumpAndSettle();
    await showReaderToolChrome(tester);
  }

  double currentPage(WidgetTester tester) => tester
      .widget<Slider>(
        find.byKey(const Key('reader-progress-slider')).hitTestable(),
      )
      .value;

  Future<void> openAutoReadControls(WidgetTester tester) async {
    await openReaderMoreSheet(tester);
    final entry = find.byKey(const Key('reader-auto-read'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  Future<void> startFiveSecondTimer(WidgetTester tester) async {
    await openAutoReadControls(tester);
    await tester.tap(find.text('5 秒 / 页'));
    await tester.pumpAndSettle();
  }

  testWidgets('explicit auto read advances one paged reader and can stop', (
    tester,
  ) async {
    await openPagedReader(tester);
    final before = currentPage(tester);
    await startFiveSecondTimer(tester);
    await tester.pump(const Duration(seconds: 4));
    expect(currentPage(tester), before);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(currentPage(tester), before + 1);

    await openAutoReadControls(tester);
    await tester.tap(find.text('停止自动翻页'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(currentPage(tester), before + 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic page turns stop when the reader becomes inactive', (
    tester,
  ) async {
    await openPagedReader(tester);
    final before = currentPage(tester);
    await startFiveSecondTimer(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 6));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(currentPage(tester), before);
    await openAutoReadControls(tester);
    expect(find.text('5 秒 / 页'), findsOneWidget);
    expect(find.text('停止自动翻页'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
