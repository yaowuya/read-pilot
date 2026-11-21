import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/app_shell.dart';
import 'package:read_pilot/ui/components/book_details.dart';
import 'package:read_pilot/ui/components/common.dart';
import 'package:read_pilot/ui/components/source_import_sheet.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

void main() {
  late Database database;
  late AppController controller;
  final missingSourceBook = Book(
    id: 'orphan',
    title: '离线候选',
    author: '作者',
    description: '简介',
    category: '文学',
    coverStyle: 0,
    sourceLabel: '旧源',
    sourceId: 'https://removed.example',
    url: 'https://removed.example/book',
    chapters: const [],
    addedAt: DateTime.utc(2026),
  );

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'errors-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget page, {
    double scale = 1,
  }) async {
    tester.view.physicalSize = const Size(412, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 44);
    tester.view.viewPadding = const FakeViewPadding(top: 44);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> checkTopError(WidgetTester tester, String reason) async {
    final text = find.textContaining(reason);
    expect(text.hitTestable(), findsOneWidget, reason: '失败原因必须位于当前可见、可交互的层');
    final bounds = tester.getRect(text);
    expect(bounds.top, inInclusiveRange(44, 240), reason: '失败原因应该在安全区顶部，而非页尾');
    expect(bounds.bottom, lessThan(844));
    expect(find.bySemanticsLabel(RegExp(RegExp.escape(reason))), findsWidgets);
    final close = find.byTooltip('关闭错误提示').hitTestable();
    expect(close, findsOneWidget);
    expect(
      find.ancestor(
        of: text,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      ),
      findsWidgets,
    );
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(text, findsNothing);
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'repeated failures replace each other without intercepting input or leaving the originating route',
    (tester) async {
      late BuildContext origin;
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                builder: (sheet) {
                  origin = sheet;
                  return TextField(focusNode: focus);
                },
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      await tester.pump();
      showOperationError(origin, '第一条');
      await tester.pump();
      showOperationError(origin, '第二条');
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      expect(find.text('第一条'), findsNothing);
      expect(find.text('第二条').hitTestable(), findsOneWidget);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(find.text('第二条'), findsNothing);
      showOperationError(origin, '第三条');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('第三条'), findsNothing);
      expect(find.text('打开').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'a pushed page does not inherit visible or late errors from the previous page',
    (tester) async {
      late BuildContext origin;
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) {
              origin = context;
              return const Text('起始页面');
            },
          ),
        ),
      );
      showOperationError(origin, '旧操作');
      await tester.pump();
      Navigator.of(origin).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('新页面')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('旧操作'), findsNothing);
      showOperationError(origin, '迟到的失败');
      await tester.pump();
      expect(find.text('旧操作'), findsNothing);
      expect(find.text('迟到的失败'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭错误提示'), findsNothing);
    },
  );

  Future<void> details(WidgetTester tester) => pump(
    tester,
    BookDetails(
      book: missingSourceBook,
      controller: controller,
      onRead: (_) {},
    ),
  );

  testWidgets(
    'manual night details show cover refresh errors in their own theme',
    (tester) async {
      await tester.runAsync(() async {
        await controller.repository.saveBook(missingSourceBook);
        await controller.initialize();
        await controller.updateSettings(
          controller.settings.copyWith(theme: ReaderTheme.dark),
        );
      });
      await details(tester);
      await tester.tap(find.byKey(const Key('book-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('book-refresh-cover')));
      await tester.pumpAndSettle();
      final localTheme = Theme.of(
        tester.element(find.byKey(const Key('book-details-page'))),
      );
      expect(localTheme.brightness, Brightness.dark);
      final banner = tester.widget<Material>(
        find.byKey(const Key('operation-error')),
      );
      expect(banner.color, localTheme.colorScheme.errorContainer);
      await checkTopError(tester, '书源已移除');
      expect(controller.book('orphan')!.coverUrl, isNull);
    },
  );

  testWidgets(
    'adding an unavailable remote book fails visibly without shelving it',
    (tester) async {
      await details(tester);
      await tester.tap(find.byKey(const Key('book-add-shelf')));
      await tester.pumpAndSettle();
      await checkTopError(tester, '书源已移除');
      expect(controller.book('orphan'), isNull);
    },
  );

  testWidgets(
    'invalid source JSON is readable above its modal sheet at large scale',
    (tester) async {
      await pump(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => SourceImportSheet.show(context, controller),
              child: const Text('导入'),
            ),
          ),
        ),
        scale: 2,
      );
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      final paste = find.byKey(const Key('source-mode-text'));
      await tester.ensureVisible(paste);
      await tester.tap(paste);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('source-json')), '{invalid');
      final preview = find.byKey(const Key('source-import'));
      await tester.ensureVisible(preview);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      await checkTopError(tester, '不是有效的 JSON');
      expect(find.text('{invalid'), findsOneWidget);
      expect(preview.hitTestable(), findsOneWidget);
    },
  );

  Future<void> openImport(WidgetTester tester, LocalBookFilePicker pick) async {
    await pump(tester, AppShell(controller: controller, pickLocalFiles: pick));
    await tester.tap(find.byKey(const Key('shelf-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shelf-add-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-pick-files')));
    await tester.pumpAndSettle();
  }

  final pdf = [
    (bytes: Uint8List.fromList([1, 2]), fileName: '不支持.pdf'),
  ];
  testWidgets(
    'unsupported local file fails on import page and preserves the shelf',
    (tester) async {
      final before = controller.books.length;
      await openImport(tester, () async => pdf);
      await checkTopError(tester, '只支持 TXT 或 EPUB');
      expect(controller.books, hasLength(before));
      expect(
        find.byKey(const Key('import-pick-files')).hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a picker failure after leaving import does not surface on the shelf',
    (tester) async {
      final result = Completer<List<LocalImportFile>?>();
      await openImport(tester, () => result.future);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      result.completeError(const FormatException('文件已移动。'));
      await tester.pumpAndSettle();
      expect(find.textContaining('文件已移动'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
