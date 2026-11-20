import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/ui/components/common.dart';
import 'package:read_pilot/ui/components/design.dart';
import 'package:read_pilot/ui/theme.dart';

bool _isRoundKnob(Widget widget) =>
    widget is Container &&
    widget.decoration is BoxDecoration &&
    (widget.decoration! as BoxDecoration).shape == BoxShape.circle;

Color _fill(WidgetTester tester, Finder container) =>
    (tester.widget<Container>(container).decoration! as BoxDecoration).color!;

void main() {
  testWidgets(
    'shared controls stay readable and recover the original light design',
    (tester) async {
      final platform = tester.platformDispatcher;
      platform.platformBrightnessTestValue = Brightness.light;
      addTearDown(platform.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(
        MaterialApp(
          darkTheme: ThemeData.dark(),
          home: Scaffold(
            body: Column(
              children: [
                const SurfaceCard(child: SectionLabel('说明')),
                const SearchPill(hintText: '搜索'),
                SwitchDot(value: false, semanticLabel: '启用', onChanged: (_) {}),
              ],
            ),
          ),
        ),
      );

      Finder inside(Type parent, Finder matching) =>
          find.descendant(of: find.byType(parent), matching: matching);
      Color card() => tester
          .widget<Material>(inside(SurfaceCard, find.byType(Material)))
          .color!;
      Color label() => tester.widget<Text>(find.text('说明')).style!.color!;
      Color searchFill() =>
          _fill(tester, inside(SearchPill, find.byType(Container)).first);
      Color searchInk() =>
          tester.widget<TextField>(find.byType(TextField)).style!.color!;
      Color knob() => _fill(
        tester,
        inside(SwitchDot, find.byWidgetPredicate(_isRoundKnob)),
      );
      void expectOriginalDay() {
        expect(card(), Colors.white);
        expect(label(), const Color(0xFFA1A8B2));
        expect(searchFill(), const Color(0xFFF4F5F7));
        expect(searchInk(), const Color(0xFF23262C));
        expect(knob(), Colors.white);
      }

      expectOriginalDay();
      platform.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(card().computeLuminance(), lessThan(.12));
      expect(searchFill().computeLuminance(), lessThan(.12));
      expect(
        (label().computeLuminance() + .05) / (card().computeLuminance() + .05),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        (searchInk().computeLuminance() + .05) /
            (searchFill().computeLuminance() + .05),
        greaterThanOrEqualTo(4.5),
      );
      expect(knob(), Colors.white);
      platform.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expectOriginalDay();
    },
  );

  testWidgets('open removal confirmation follows system contrast in place', (
    tester,
  ) async {
    final platform = tester.platformDispatcher;
    platform.platformBrightnessTestValue = Brightness.light;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        darkTheme: appTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => confirmRemoval(context, '移除书籍', '移除后无法撤销'),
              child: const Text('移除'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    Color dangerInk() => tester.widget<Text>(find.text('确认移除')).style!.color!;
    expect(dangerInk(), const Color(0xFFB54444));
    platform.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    final dialogMaterial = find
        .descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Material),
        )
        .first;
    final fill = tester.widget<Material>(dialogMaterial).color!;
    expect(fill.computeLuminance(), lessThan(.12));
    expect(
      (dangerInk().computeLuminance() + .05) / (fill.computeLuminance() + .05),
      greaterThanOrEqualTo(4.5),
    );
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(dangerInk(), const Color(0xFFB54444));
  });

  testWidgets('reader ink and muted override shared row and button defaults', (
    tester,
  ) async {
    const reader = ChromeColors(
      ink: Color(0xFF443D31),
      muted: Color(0xFF6C6458),
      surface: Color(0xFFF6F3EC),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark().copyWith(extensions: [reader]),
        home: const Scaffold(
          body: Column(
            children: [
              ListRow(icon: Icons.book, title: '章节', subtitle: '进度'),
              CircleIconButton(
                icon: Icons.close,
                tooltip: '关闭',
                onPressed: null,
              ),
            ],
          ),
        ),
      ),
    );
    expect(tester.widget<Text>(find.text('章节')).style!.color, reader.ink);
    expect(tester.widget<Text>(find.text('进度')).style!.color, reader.muted);
    expect(tester.widget<Icon>(find.byIcon(Icons.close)).color, reader.ink);
  });
}
