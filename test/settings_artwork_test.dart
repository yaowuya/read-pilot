import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/app_settings_screen.dart';
import 'package:read_pilot/ui/screens/backup_screen.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppController controller;
  Finder key(String k) => find.byKey(Key(k));
  setUpAll(() async {
    for (final font in {
      'packages/lucide_icons_flutter/Lucide':
          'packages/lucide_icons_flutter/assets/lucide.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
      'NotoSansSC': 'assets/fonts/NotoSansSC.ttf',
      'NotoSerifSC': 'assets/fonts/NotoSerifSC-Regular.otf',
    }.entries) {
      await (FontLoader(font.key)..addFont(rootBundle.load(font.value))).load();
    }
  });
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'settings-art-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(db), SourceEngine());
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> open(WidgetTester t, Widget home, double width) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, width == 320 ? 568 : 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: const Key('frame'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(),
          home: home,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> capture(WidgetTester t, String name) async {
    expect(t.takeException(), isNull);
    // Opt-in review artifacts: never a dependency of a normal test run.
    if (!const bool.fromEnvironment('SETTINGS_ARTWORK')) return;
    final boundary = t.renderObject<RenderRepaintBoundary>(key('frame'));
    await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File('build/settings-artwork/$name.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'drafts 21,12,13: live controls and day/night sheet at $width',
      (t) async {
        await open(
          t,
          AppSettingsScreen(
            controller: controller,
            onSources: () {},
            onBackup: () {},
          ),
          width,
        );
        await capture(t, 'settings-${width.toInt()}');
        await t.tap(key('settings-assistant'));
        await t.pumpAndSettle();
        expect(
          (await t.runAsync(controller.repository.settings))!.assistantEnabled,
          isFalse,
        );
        await t.tap(find.text('阅读排版'));
        await t.pumpAndSettle();
        await capture(t, 'reading-day-${width.toInt()}');
        final themes = [
          'light',
          'paper',
          'sage',
          'dark',
        ].map((e) => key('reader-theme-$e')).toList();
        final swatches = themes.map(t.getRect).toList();
        for (final r in swatches) {
          expect(r.left, greaterThanOrEqualTo(0));
          expect(r.right, lessThanOrEqualTo(width));
          expect(r.center.dy, closeTo(swatches.first.center.dy, .1));
        }
        expect(themes.last.hitTestable(), findsOneWidget);
        await t.tap(themes.last);
        await t.pumpAndSettle();
        expect(controller.settings.theme, ReaderTheme.dark);
        expect(
          Theme.of(t.element(key('reader-font-sans'))).brightness,
          Brightness.dark,
        );
        await capture(t, 'reading-night-${width.toInt()}');
        await t.tap(key('reader-settings-close'));
        await t.pumpAndSettle();
        expect(key('settings-offline'), findsOneWidget);
        await t.ensureVisible(key('settings-offline'));
        await t.tap(key('settings-offline'));
        await t.pumpAndSettle();
        expect(find.textContaining('缓存'), findsWidgets);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'draft 22: narrow local-only WebDAV edit, validation and auto preference',
    (t) async {
      await open(t, BackupScreen(controller: controller), 320);
      await capture(t, 'backup-320');
      expect(find.textContaining('不联网'), findsOneWidget);
      await t.ensureVisible(key('backup-webdav'));
      await t.tap(key('backup-webdav'));
      await t.pumpAndSettle();
      await t.enterText(
        key('backup-endpoint'),
        'https://dav.invalid/?token=secret',
      );
      await t.tap(key('backup-endpoint-save'));
      await t.pumpAndSettle();
      expect(find.textContaining('不要包含账号'), findsOneWidget);
      expect(
        (await t.runAsync(controller.repository.localBackupOptions))!.endpoint,
        isNull,
      );
      await t.enterText(key('backup-endpoint'), 'https://dav.invalid/shelf/');
      await t.tap(key('backup-endpoint-save'));
      await t.pumpAndSettle();
      expect(find.text('查看配置'), findsOneWidget);
      await t.ensureVisible(key('backup-automatic'));
      await t.tap(key('backup-automatic'));
      await t.pumpAndSettle();
      expect(
        (await t.runAsync(controller.repository.localBackupOptions))!.automatic,
        isTrue,
      );
      expect(find.textContaining('未运行自动备份或云同步'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
