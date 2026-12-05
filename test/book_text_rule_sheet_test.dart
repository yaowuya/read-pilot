import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/book_details.dart';
import 'package:read_pilot/ui/components/book_text_rule_sheet.dart';
import 'package:read_pilot/ui/screens/app_settings_screen.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;
  late Book book;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'text-rules-ui-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
    book = controller.book('public-fusheng')!;
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> openSheet(WidgetTester tester, {double width = 390}) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookDetails(book: book, controller: controller, onRead: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('book-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('book-text-rules')));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'local books can create, preview, edit and toggle literal rules',
    (tester) async {
      final raw = book.chapters.first.paragraphs.first;
      await openSheet(tester);
      expect(find.textContaining('只影响显示'), findsOneWidget);
      await tester.tap(find.byKey(const Key('text-rule-add')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('text-rule-needle')), '余生');
      await tester.enterText(
        find.byKey(const Key('text-rule-replacement')),
        '我生',
      );
      await tester.tap(find.byKey(const Key('text-rule-save')));
      await tester.pumpAndSettle();
      final rule = controller.textRules(book.id).single;
      expect(find.byKey(Key('text-rule-${rule.id}')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('text-rule-preview-input')),
        '余生仍在',
      );
      await tester.pumpAndSettle();
      expect(find.text('预览：我生仍在'), findsOneWidget);
      expect(controller.book(book.id)!.chapters.first.paragraphs.first, raw);

      await tester.tap(find.byKey(Key('text-rule-enabled-${rule.id}')));
      await tester.pumpAndSettle();
      expect(controller.textRules(book.id).single.enabled, isFalse);
      expect(find.text('预览：余生仍在'), findsOneWidget);
      await tester.tap(find.byKey(Key('text-rule-edit-${rule.id}')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('text-rule-replacement')),
        '新生',
      );
      await tester.tap(find.byKey(const Key('text-rule-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('text-rule-enabled-${rule.id}')));
      await tester.pumpAndSettle();
      expect(find.text('预览：新生仍在'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('rules reorder and delete only after confirmation', (
    tester,
  ) async {
    final rules = await tester.runAsync(() async {
      final first = await controller.addTextRule(book.id, '旧', '中');
      final second = await controller.addTextRule(book.id, '中', '新');
      return [first, second];
    });
    await openSheet(tester);
    await tester.tap(find.byKey(Key('text-rule-up-${rules![1].id}')));
    await tester.pumpAndSettle();
    expect(controller.textRules(book.id).first.id, rules[1].id);

    await tester.tap(find.byKey(Key('text-rule-delete-${rules[0].id}')));
    await tester.pumpAndSettle();
    expect(controller.textRules(book.id), hasLength(2));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.textRules(book.id), hasLength(2));
    await tester.tap(find.byKey(Key('text-rule-delete-${rules[0].id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pumpAndSettle();
    expect(controller.textRules(book.id).single.id, rules[1].id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rule controls fit a 320-pixel phone viewport', (tester) async {
    final rule = await tester.runAsync(
      () => controller.addTextRule(book.id, '旧', '新'),
    );
    await openSheet(tester, width: 320);
    expect(find.byKey(Key('text-rule-${rule!.id}')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'settings can save a scoped global rule without editing book rules',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: AppSettingsScreen(
            controller: controller,
            onSources: () {},
            onBackup: () {},
          ),
        ),
      );
      final entry = find.byKey(const Key('settings-global-text-rules'));
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final add = find.byKey(const Key('text-rule-add'));
      expect(add, findsOneWidget);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const Key('global-text-rule-title')),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const Key('global-text-rule-content')),
            )
            .value,
        isTrue,
      );
      expect(find.byKey(const Key('global-text-rule-match')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('text-rule-needle')), '旧词');
      await tester.enterText(
        find.byKey(const Key('text-rule-replacement')),
        '新词',
      );
      final scope = find.byKey(const Key('global-text-rule-scope'));
      await tester.ensureVisible(scope);
      await tester.enterText(scope, book.title);
      await tester.tap(find.byKey(const Key('text-rule-save')));
      await tester.pumpAndSettle();

      final other = controller.books.firstWhere((item) => item.id != book.id);
      expect(controller.textRules(book.id), isEmpty);
      expect(controller.displayParagraph(book.id, '旧词'), '新词');
      expect(controller.displayParagraph(other.id, '旧词'), '旧词');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'local JSON previews without writing and imports only selected literal rules',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1050);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BookTextRuleSheet.global(controller: controller),
          ),
        ),
      );
      final import = find.byKey(const Key('global-text-rule-import'));
      expect(import, findsOneWidget);
      await tester.tap(import);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('global-rule-import-input')),
        '''[
      {"name":"排除本条","pattern":"序","replacement":"错误","isRegex":false},
      {"name":"章名规则","pattern":"序","replacement":"开篇","isRegex":false,"scopeTitle":true,"scopeContent":false},
      {"name":"正则跳过","pattern":"序+","replacement":"别执行","isRegex":true}
    ]''',
      );
      await tester.tap(find.byKey(const Key('global-rule-import-preview')));
      await tester.pumpAndSettle();
      expect(find.text('已跳过 1 条（正则 1 条）。'), findsOneWidget);
      expect(controller.globalTextRules, isEmpty);

      await tester.tap(find.byKey(const Key('global-rule-import-row-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('global-rule-import-save')));
      await tester.pumpAndSettle();
      expect(controller.globalTextRules.single.name, '章名规则');
      expect(controller.chapterTitleFormatter(book)('序'), '开篇');
      expect(controller.displayParagraph(book.id, '序'), '序');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('regex import requires opt-in and explicit row selection', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BookTextRuleSheet.global(controller: controller)),
      ),
    );
    await tester.tap(find.byKey(const Key('global-text-rule-import')));
    await tester.pumpAndSettle();

    final includeRegex = find.byKey(
      const Key('global-rule-import-include-regex'),
    );
    expect(tester.widget<SwitchListTile>(includeRegex).value, isFalse);
    await tester.tap(includeRegex);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('global-rule-import-input')),
      r'''[
        {"name":"字面规则","pattern":"山","replacement":"海","isRegex":false},
        {"name":"正则规则","pattern":"^第([0-9]+)章","replacement":"第$1节","isRegex":true},
        {"name":"不支持","pattern":"(?=章)","replacement":"节","isRegex":true},
        null
      ]''',
    );
    await tester.tap(find.byKey(const Key('global-rule-import-preview')));
    await tester.pumpAndSettle();

    final literal = find.byKey(const Key('global-rule-import-row-0'));
    final regex = find.byKey(const Key('global-rule-import-row-1'));
    final save = find.byKey(const Key('global-rule-import-save'));
    expect(find.text('已跳过 2 条（正则 1 条）。'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(literal).value, isTrue);
    expect(tester.widget<CheckboxListTile>(regex).value, isFalse);
    expect(
      find.descendant(of: regex, matching: find.textContaining('正则表达式')),
      findsOneWidget,
    );
    await tester.tap(literal);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.ensureVisible(regex);
    await tester.tap(regex);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    final rule = controller.globalTextRules.single;
    expect(rule.name, '正则规则');
    expect(controller.displayParagraph(book.id, '第12章'), '第12节');
    expect(find.textContaining('正则表达式'), findsOneWidget);
    final edit = find.byKey(Key('text-rule-edit-${rule.id}'));
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(find.text('查找模式（正则表达式）'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('text-rule-replacement')),
      r'卷$1',
    );
    await tester.tap(find.byKey(const Key('text-rule-save')));
    await tester.pumpAndSettle();
    expect(controller.displayParagraph(book.id, '第12章'), '卷12');
  });

  testWidgets('empty rules leave space before the add action', (tester) async {
    await openSheet(tester);
    final gap =
        tester.getTopLeft(find.byKey(const Key('text-rule-add'))).dy -
        tester.getBottomLeft(find.text('尚未添加正文替换。')).dy;
    expect(gap, greaterThanOrEqualTo(12));
    expect(tester.takeException(), isNull);
  });
}
