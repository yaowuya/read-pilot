import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/main.dart' show launchReadPilot;
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/brand_mark.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppController library;
  late Database db;
  tearDown(() async {
    library.dispose();
    await db.close();
  });
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'startup-${DateTime.now().microsecondsSinceEpoch}',
    );
    library = AppController(AppRepository(db), SourceEngine());
    await library.initialize();
  });
  testWidgets(
    'renders a branded first frame during a slow open, then enables the shelf before the fade ends',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final gate = Completer<AppController>();
      launchReadPilot(
        initialRoute: '/',
        openLibrary: () => gate.future,
        hostShowsLoading: false,
      );
      await tester.pump();
      expect(find.byType(BrandMark), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(const Key('shelf-title')), findsNothing);
      gate.complete(library);
      await tester.pump();
      await tester.pump();
      final fade = find.byKey(const Key('startup-entry-opacity'));
      expect(tester.widget<Opacity>(fade).opacity, lessThan(1));
      await tester.tap(find.byKey(const Key('shelf-search-action')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-field')), findsOneWidget);
      expect(tester.widget<Opacity>(fade).opacity, 1);
    },
  );

  testWidgets(
    'Android opens storage before its first frame and paints the real route first',
    (tester) async {
      // On Android the OS is already presenting the launch artwork. Opening the
      // library must not wait for another Dart loading route to mount.
      final gate = Completer<AppController>();
      var opened = false;
      launchReadPilot(
        initialRoute: '/',
        openLibrary: () {
          opened = true;
          return gate.future;
        },
      );
      final openedBeforeFrame = opened;
      await tester.pump();
      final extraSplash = find.text('正在打开书架…').evaluate().isNotEmpty;
      gate.complete(library);
      await tester.pumpAndSettle();
      expect(openedBeforeFrame, isTrue);
      expect(extraSplash, isFalse);
      await tester.tap(find.byKey(const Key('shelf-search-action')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-field')), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'with host splash the first Flutter route is the actual destination',
    (tester) async {
      final gate = Completer<AppController>();
      launchReadPilot(
        initialRoute: '/',
        openLibrary: () => gate.future,
        hostShowsLoading: true,
      );
      await tester.pump();
      expect(find.byType(BrandMark), findsNothing);
      gate.complete(library);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shelf-search-action')), findsOneWidget);
      expect(find.byKey(const Key('startup-entry-opacity')), findsNothing);
    },
  );

  testWidgets(
    'storage failure retries once, preserving the reader link and reduced motion',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      var calls = 0;
      final retry = Completer<AppController>();
      launchReadPilot(
        initialRoute: '/read/public-fusheng',
        hostShowsLoading: false,
        openLibrary: () {
          calls++;
          if (calls == 1) return Future.error(StateError('unavailable'));
          return retry.future;
        },
      );
      await tester.pump();
      await tester.pumpAndSettle();
      final button = find.text('重试');
      await tester.tap(button);
      await tester.tap(button);
      await tester.pump();
      expect(calls, 2);
      expect(find.byType(BrandMark), findsOneWidget);
      retry.complete(library);
      await tester.pump();
      await tester.pump();
      final fade = find.byKey(const Key('startup-entry-opacity'));
      expect(
        fade.evaluate().isEmpty || tester.widget<Opacity>(fade).opacity == 1,
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-compact-heading')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
  );
}
