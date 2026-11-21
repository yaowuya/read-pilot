import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/explore_kind.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/explore_kind_row.dart';
import 'package:read_pilot/ui/components/source_switch_sheet.dart';
import 'package:read_pilot/ui/screens/discover_screen.dart';
import 'package:read_pilot/ui/screens/search_screen.dart';
import 'package:read_pilot/ui/screens/sources_screen.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  late Database database;
  late AppController controller;
  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'sources-dark-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> open(WidgetTester tester, Widget home) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        darkTheme: appTheme(Brightness.dark),
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> changeSystem(WidgetTester tester, Brightness brightness) async {
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    await tester.pumpAndSettle();
  }

  Color sheetColor(WidgetTester tester) => tester
      .widgetList<BottomSheet>(find.byType(BottomSheet))
      .last
      .backgroundColor!;

  testWidgets('发现页保留搜索草稿，暗色下输入和提示能从背景区分', (tester) async {
    await open(
      tester,
      Scaffold(
        body: DiscoverScreen(
          controller: controller,
          onDetails: (_) {},
          onSources: () {},
        ),
      ),
    );
    final field = find.byKey(const Key('discover-search-field'));
    await tester.enterText(field, '仍在编辑');
    await changeSystem(tester, Brightness.dark);
    final input = tester.widget<TextField>(field);
    expect(input.controller!.text, '仍在编辑');
    expect(input.style!.color, AppPalette.dark.ink);
    expect(input.decoration!.hintStyle!.color, AppPalette.dark.muted);
    await changeSystem(tester, Brightness.light);
    expect(tester.widget<TextField>(field).controller!.text, '仍在编辑');
  });

  testWidgets('发现分类的错误提示在暗色背景上仍有足够的文字对比度', (tester) async {
    await open(
      tester,
      Scaffold(
        body: ExploreKindRow(
          source: 'demo',
          kinds: const [ExploreKind(title: '错误', errorMessage: '规则无效')],
          values: const {},
          onOpen: (_) {},
          onButton: (_) {},
          onValueChanged: (_, _) {},
        ),
      ),
    );
    await changeSystem(tester, Brightness.dark);
    final label = tester.widget<Text>(find.text('分类规则有误')).style!.color!;
    final tile = tester.widget<Material>(
      find.byKey(const Key('explore-kind-demo-error')),
    );
    final surface = Color.alphaBlend(tile.color!, AppPalette.dark.surface);
    expect(label, AppPalette.dark.danger);
    expect(
      (label.computeLuminance() + .05) / (surface.computeLuminance() + .05),
      greaterThanOrEqualTo(4.5),
    );
  });

  testWidgets('搜索范围打开时跟随系统明暗，并保留未确认的筛选词', (tester) async {
    await open(tester, SearchScreen(controller: controller, onDetails: (_) {}));
    await tester.tap(find.byKey(const Key('search-scope')));
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('search-scope-field'));
    await tester.enterText(field, '刚输入的分组');
    await changeSystem(tester, Brightness.dark);
    final colors = tester.element(field).appColors;
    expect(sheetColor(tester), colors.surface);
    expect(find.text('刚输入的分组'), findsOneWidget);
    final hint = tester.widget<TextField>(field).decoration!.hintStyle!;
    expect(hint.color, colors.muted);
    await changeSystem(tester, Brightness.light);
    expect(sheetColor(tester), Colors.white);
    expect(find.text('刚输入的分组'), findsOneWidget);
  });

  testWidgets('书源管理的摘要和已打开的导入面板一起切换，不清空 JSON 草稿', (tester) async {
    await open(tester, SourcesScreen(controller: controller));
    await tester.tap(find.byKey(const Key('import-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-mode-text')));
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('source-json'));
    await tester.enterText(field, '{"bookSourceName":"草稿"');
    await changeSystem(tester, Brightness.dark);
    final colors = tester.element(field).appColors;
    expect(sheetColor(tester), colors.surface);
    expect(
      tester.widget<Text>(find.text('选择自己的 JSON 来源，先预览，再决定是否导入。')).style!.color,
      colors.muted,
    );
    expect(
      tester.widget<TextField>(field).controller!.text,
      '{"bookSourceName":"草稿"',
    );
    Navigator.pop(tester.element(field));
    await tester.pumpAndSettle();
    final summary = tester.widget<Container>(
      find.byKey(const Key('sources-summary')),
    );
    expect((summary.decoration as BoxDecoration).color, colors.panel);
  });

  for (final manualNight in [false, true]) {
    testWidgets('换源选项打开时随系统变化，手动夜间=$manualNight', (tester) async {
      if (manualNight) {
        await tester.runAsync(
          () => controller.updateSettings(
            controller.settings.copyWith(theme: ReaderTheme.dark),
          ),
        );
      }
      await open(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSourceSwitcher(
                context,
                controller: controller,
                book: controller.books.first,
              ),
              child: const Text('打开换源'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开换源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('source-switch-options')));
      await tester.pumpAndSettle();
      final option = find.byKey(const Key('source-options-check-author'));
      final old = tester.widget<SwitchListTile>(option).value;
      await tester.tap(option);
      await changeSystem(tester, Brightness.dark);
      expect(sheetColor(tester).computeLuminance(), lessThan(.1));
      expect(Theme.of(tester.element(option)).brightness, Brightness.dark);
      await changeSystem(tester, Brightness.light);
      expect(tester.widget<SwitchListTile>(option).value, !old);
      expect(
        Theme.of(tester.element(option)).brightness,
        manualNight ? Brightness.dark : Brightness.light,
      );
      expect(
        sheetColor(tester).computeLuminance(),
        manualNight ? lessThan(.1) : greaterThan(.9),
      );
    });
  }
}
