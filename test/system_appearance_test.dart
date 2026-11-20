import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppController controller;
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'appearance-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(db), SourceEngine());
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  testWidgets(
    'starts in system dark and restores daylight without losing a pushed route or its input',
    (tester) async {
      final dispatcher = tester.platformDispatcher;
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ReadPilotApp(controller: controller));
      await tester.pumpAndSettle();
      ThemeData themeAt(Finder at) => Theme.of(tester.element(at));
      final shelf = find.byKey(const Key('shelf-title'));
      expect(themeAt(shelf).scaffoldBackgroundColor, AppPalette.dark.surface);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      await tester.tap(find.byKey(const Key('shelf-search-action')));
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('search-field'));
      await tester.enterText(field, '河岸');
      final route = ModalRoute.of(tester.element(field));
      expect(route?.isCurrent, isTrue);
      for (final brightness in [Brightness.light, Brightness.dark]) {
        dispatcher.platformBrightnessTestValue = brightness;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final theme = themeAt(field);
        expect(theme.brightness, brightness);
        expect(
          theme.scaffoldBackgroundColor,
          AppPalette.of(brightness).surface,
        );
        expect(
          theme.appBarTheme.systemOverlayStyle!.statusBarIconBrightness,
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
        );
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)),
          same(navigator),
        );
        expect(ModalRoute.of(tester.element(field)), same(route));
        expect(tester.widget<TextField>(field).controller!.text, '河岸');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'dark foreground roles remain readable and system navigation icons contrast',
    () {
      const p = AppPalette.dark;
      double contrast(Color a, Color b) {
        final x = a.computeLuminance(), y = b.computeLuminance();
        return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
      }

      for (final surface in [p.surface, p.panel, p.softBlue]) {
        for (final text in [
          p.ink,
          p.muted,
          p.blue,
          p.positive,
          p.warning,
          p.danger,
        ]) {
          expect(contrast(text, surface), greaterThanOrEqualTo(4.5));
        }
      }
      expect(contrast(p.onPrimary, p.blue), greaterThanOrEqualTo(4.5));
      final SystemUiOverlayStyle night = appSystemBars(Brightness.dark);
      expect(night.systemNavigationBarIconBrightness, Brightness.light);
      expect(
        appSystemBars(Brightness.light).systemNavigationBarIconBrightness,
        Brightness.dark,
      );
    },
  );
}
