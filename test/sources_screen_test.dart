import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/source_import.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_importer.dart';
import 'package:read_pilot/ui/components/source_import_sheet.dart';
import 'package:read_pilot/ui/screens/sources_screen.dart';
import 'package:read_pilot/ui/theme.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

class _JsonFilePicker extends FilePicker {
  _JsonFilePicker(this.file);
  final PlatformFile file;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([file]);
}

class _ImportController extends AppController {
  _ImportController(super.repository, super.engine, this.preview);

  final SourceImportPreview preview;
  SourceImportInput? preparedInput;
  bool committed = false;
  Object? commitError;
  Completer<void>? pendingPreparation;
  Completer<void>? pendingCommit;
  final calls = <String>[];

  @override
  Future<SourceImportPreview> prepareSourceImport(
    SourceImportInput input, {
    Future<void>? abortTrigger,
  }) async {
    calls.add('prepare');
    preparedInput = input;
    await pendingPreparation?.future;
    return preview;
  }

  Set<String>? committedSourceIds;

  @override
  Future<SourceImportCommitResult> commitSourceImport(
    SourceImportPreview preview, {
    Set<String>? selectedSourceIds,
  }) async {
    calls.add('commit');
    await pendingCommit?.future;
    if (commitError != null) throw commitError!;
    committed = true;
    committedSourceIds = selectedSourceIds;
    final selected = preview.sources
        .where(
          (source) =>
              selectedSourceIds == null ||
              selectedSourceIds.contains(source.id),
        )
        .toList();
    return SourceImportCommitResult(
      added: selected.length,
      updated: 0,
      sourceIds: selected.map((source) => source.id),
    );
  }
}

Map<String, dynamic> _sourceJson({
  String origin = 'https://books.example',
  String name = '网络预览源',
}) => {
  'bookSourceUrl': origin,
  'bookSourceName': name,
  'header': {'Referer': '$origin/private'},
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'bookUrl': '@CSS:a@href',
  },
  'ruleToc': {
    'chapterList': '@CSS:a',
    'chapterName': '@text',
    'chapterUrl': '@href',
  },
  'ruleContent': {'content': '@CSS:article@html'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late _ImportController controller;
  late String input;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'source-ui-${DateTime.now().microsecondsSinceEpoch}',
    );
    input = jsonEncode([
      _sourceJson(),
      _sourceJson(origin: 'https://skip.example', name: '不导入的源')
        ..['loginUrl'] = 'https://skip.example/login',
    ]);
    controller = _ImportController(
      AppRepository(database),
      SourceEngine(),
      SourceImportPreview(
        sources: SourceImporter().parse(input),
        provenance: SourceImportProvenance(
          kind: SourceImportKind.url,
          requestedUri: Uri.parse('https://feed.example/source.json'),
          finalUri: Uri.parse('https://cdn.example/source.json'),
          responseBytes: utf8.encode(input).length,
          contentType: 'application/json; charset=utf-8',
        ),
      ),
    );
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  Future<void> openImportSheet(
    WidgetTester tester, {
    bool pasteJson = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        darkTheme: appTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => SourceImportSheet.show(context, controller),
              child: const Text('打开导入'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    if (pasteJson) {
      await tester.tap(find.byKey(const Key('source-mode-text')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('source-json')), input);
    }
  }

  testWidgets('链接模式提示书源链接，文件模式仍提示 JSON', (tester) async {
    await openImportSheet(tester, pasteJson: false);
    expect(find.text('填写书源链接，先预览，再决定是否导入。'), findsOneWidget);
    expect(find.text('书源链接'), findsOneWidget);
    expect(find.text('选择自己的 JSON 来源，先预览，再决定是否导入。'), findsNothing);
    await tester.tap(find.byKey(const Key('source-mode-file')));
    await tester.pumpAndSettle();
    expect(find.text('选择自己的 JSON 来源，先预览，再决定是否导入。'), findsOneWidget);
    expect(find.text('填写书源链接，先预览，再决定是否导入。'), findsNothing);
    expect(find.text('选择 JSON 文件'), findsOneWidget);
  });

  testWidgets('fresh import opens URL and keeps its address after preview', (
    tester,
  ) async {
    await openImportSheet(tester, pasteJson: false);
    final field = find.byKey(const Key('source-url'));
    const url = 'https://feed.example/draft.json';
    expect(field.hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('source-json')), findsNothing);
    await tester.enterText(field, url);
    await tester.tap(find.byKey(const Key('source-import')));
    await tester.pumpAndSettle();
    expect(
      (controller.preparedInput as SourceUrlImportInput).uri,
      Uri.parse(url),
    );
    expect(controller.committed, isFalse);
    await tester.tap(find.byTooltip('返回编辑'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, url);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'import methods are ordered, readable tap targets in $brightness',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await openImportSheet(tester, pasteJson: false);
        double previousRight = 0;
        double? rowY;
        for (final label in ['网络 URL', '粘贴 JSON', '选择文件']) {
          final selected = label == '网络 URL';
          final text = find.text(label);
          final choice = find.widgetWithText(ChoiceChip, label);
          final rect = tester.getRect(choice);
          expect(choice.hitTestable(), findsOneWidget);
          expect(rect.left, greaterThan(previousRight));
          expect(rect.right, lessThanOrEqualTo(390 - 24));
          expect(rect.center.dy, rowY ?? rect.center.dy);
          expect(rect.height, greaterThanOrEqualTo(48));
          expect(
            tester.getSemantics(choice),
            isSemantics(
              label: label,
              isButton: true,
              isSelected: selected,
              hasTapAction: true,
            ),
          );
          final context = tester.element(text);
          final scheme = Theme.of(context).colorScheme;
          final fg = DefaultTextStyle.of(
            context,
          ).style.color!.computeLuminance();
          final bg = (selected ? scheme.secondaryContainer : scheme.surface)
              .computeLuminance();
          final contrast = fg >= bg
              ? (fg + .05) / (bg + .05)
              : (bg + .05) / (fg + .05);
          expect(contrast, greaterThanOrEqualTo(4.5), reason: label);
          previousRight = rect.right;
          rowY = rect.center.dy;
        }
      },
    );
  }

  testWidgets(
    'large text on a narrow sheet scrolls to the file method without wrapping',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openImportSheet(tester, pasteJson: false);
      final url = find.byKey(const Key('source-mode-url'));
      final paste = find.byKey(const Key('source-mode-text'));
      final file = find.byKey(const Key('source-mode-file'));
      expect(tester.getCenter(file).dy, tester.getCenter(url).dy);
      expect(tester.getCenter(paste).dy, tester.getCenter(url).dy);
      expect(file.hitTestable(), findsNothing);
      await tester.drag(url, const Offset(-450, 0));
      await tester.pumpAndSettle();
      expect(file.hitTestable(), findsOneWidget);
      await tester.tap(file);
      await tester.pumpAndSettle();
      expect(find.text('选择 JSON 文件'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('source-json')), input);
      final check = find.byKey(const Key('source-import'));
      await tester.ensureVisible(check);
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(controller.committed, isFalse);
      await tester.tap(find.byKey(const Key('source-preview-import')));
      await tester.pumpAndSettle();
      expect(controller.committed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('import sheet previews then commits only selected sources', (
    tester,
  ) async {
    await openImportSheet(tester);
    final sources = controller.preview.sources;

    expect(find.byKey(const Key('source-preview')), findsNothing);
    await tester.tap(find.byKey(const Key('source-import')));
    await tester.pumpAndSettle();

    expect(controller.calls, ['prepare']);
    expect((controller.preparedInput as SourceTextImportInput).text, input);
    expect(controller.committed, isFalse);
    expect(find.byKey(const Key('source-preview')), findsOneWidget);
    await tester.tap(
      find.byKey(Key('source-preview-select-${sources.last.id}')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('source-preview-import')));
    await tester.pumpAndSettle();

    expect(controller.calls, ['prepare', 'commit']);
    expect(controller.committed, isTrue);
    expect(controller.committedSourceIds, {sources.first.id});
    expect(find.byKey(const Key('source-json')), findsNothing);
  });

  testWidgets('atomic persistence disables cancellation after preparation', (
    tester,
  ) async {
    controller.pendingCommit = Completer<void>();
    await openImportSheet(tester);

    await tester.tap(find.byKey(const Key('source-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-preview-import')));
    await tester.pump();

    expect(controller.calls, ['prepare', 'commit']);
    final cancel = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '取消'),
    );
    expect(cancel.onPressed, isNull);
    expect(find.text('正在保存书源…'), findsOneWidget);

    controller.pendingCommit!.complete();
    await tester.pumpAndSettle();
    expect(controller.committed, isTrue);
    expect(find.byKey(const Key('source-json')), findsNothing);
  });

  testWidgets('cancelling preparation never starts persistence', (
    tester,
  ) async {
    controller.pendingPreparation = Completer<void>();
    await openImportSheet(tester);

    await tester.tap(find.byKey(const Key('source-import')));
    await tester.pump();
    expect(
      tester.getSemantics(find.byKey(const Key('source-mode-url'))),
      isSemantics(isEnabled: false, hasTapAction: false),
    );
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    controller.pendingPreparation!.complete();
    await tester.pumpAndSettle();

    expect(controller.calls, ['prepare']);
    expect(controller.committed, isFalse);
    expect(find.text('已取消导入书源。'), findsOneWidget);
    expect(find.byKey(const Key('source-import')), findsOneWidget);
  });

  testWidgets('commit failure keeps the import sheet and input visible', (
    tester,
  ) async {
    controller.commitError = StateError('保存失败');
    await openImportSheet(tester);

    await tester.tap(find.byKey(const Key('source-import')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-preview-import')));
    await tester.pumpAndSettle();

    expect(controller.calls, ['prepare', 'commit']);
    expect(controller.committed, isFalse);
    expect(find.byKey(const Key('source-preview')), findsOneWidget);
    expect(find.byTooltip('关闭错误提示').hitTestable(), findsOneWidget);
    expect(find.textContaining('保存失败'), findsOneWidget);
  });

  group('书源管理', _manageGroup);

  testWidgets(
    'empty source management can open local subscription definitions',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(home: SourcesScreen(controller: controller)),
      );

      await tester.tap(find.byKey(const Key('source-tools-toggle')));
      await tester.pumpAndSettle();
      final entry = find.byKey(const Key('source-subscription-definitions'));
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('source-subscription-sheet')),
        findsOneWidget,
      );
      expect(controller.sources, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'picked JSON keeps its file name and does not overwrite the paste draft',
    (tester) async {
      const name = 'local.json';
      final fileContents = jsonEncode(_sourceJson());
      final bytes = utf8.encode(fileContents);
      // Widget tests have no native plugin registrar or previous picker.
      FilePicker.platform = _JsonFilePicker(
        PlatformFile(name: name, size: bytes.length, bytes: bytes),
      );
      addTearDown(FilePickerIO.registerWith);
      await openImportSheet(tester);

      final paste = find.byKey(const Key('source-mode-text'));
      final file = find.byKey(const Key('source-mode-file'));
      final editor = find.byKey(const Key('source-json'));
      await tester.tap(file);
      await tester.pumpAndSettle();
      expect(find.text('最大 100 MiB，仅限 JSON。'), findsOneWidget);
      await tester.tap(find.text('选择 JSON 文件'));
      await tester.pumpAndSettle();
      expect(find.text(name), findsOneWidget);
      expect(tester.widget<TextField>(editor).controller!.text, fileContents);
      await tester.tap(paste);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, input);
      await tester.tap(file);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('source-import')));
      await tester.pumpAndSettle();
      final prepared = controller.preparedInput as SourceFileImportInput;
      expect(prepared.label, name);
      expect(prepared.text, fileContents);
      expect(controller.committed, isFalse);
      await tester.tap(find.byTooltip('返回编辑'));
      await tester.pumpAndSettle();
      expect(find.text(name), findsOneWidget);
      expect(tester.widget<TextField>(editor).controller!.text, fileContents);
    },
  );
}

// ------------------------------------------------------------ 书源管理

Map<String, dynamic> _manageJson({
  required String url,
  required String name,
  String? group,
  bool? enabled,
  String? comment,
  String? explore,
}) => {
  'bookSourceUrl': url,
  'bookSourceName': name,
  'bookSourceGroup': ?group,
  'enabled': ?enabled,
  'bookSourceComment': ?comment,
  'exploreUrl': ?explore,
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {'bookList': '@CSS:.book', 'name': '@CSS:a@text'},
};

/// 真实控制器 + 内存库，用来测列表本身的行为（不替换任何方法）。
Future<AppController> _pumpManage(
  WidgetTester tester, {
  required List<Map<String, dynamic>> sources,
  Size size = const Size(1200, 2400),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  late final Database database;
  late final AppController manage;
  await tester.runAsync(() async {
    database = await databaseFactoryMemory.openDatabase(
      'manage-${DateTime.now().microsecondsSinceEpoch}',
    );
    manage = AppController(AppRepository(database), SourceEngine());
    await manage.initialize();
    await manage.importSources(jsonEncode(sources));
  });
  addTearDown(() async {
    manage.dispose();
    await database.close();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SourcesScreen(controller: manage)),
    ),
  );
  await tester.pumpAndSettle();
  return manage;
}

Finder _name(String name) => find.byWidgetPredicate(
  (widget) =>
      widget is Text &&
      widget.data == name &&
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith('source-name-'),
);

double _top(WidgetTester tester, String name) =>
    tester.getTopLeft(_name(name)).dy;

void _manageGroup() {
  testWidgets('a row shows its name, groups, status and address', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源', group: '玄幻,都市'),
        _manageJson(
          url: 'https://b.example',
          name: '乙书源',
          enabled: false,
          comment: '备用',
        ),
      ],
    );

    expect(_name('甲书源'), findsOneWidget);
    expect(find.text('https://a.example'), findsOneWidget);
    expect(find.text('玄幻'), findsOneWidget);
    expect(find.text('都市'), findsOneWidget);
    expect(find.text('已启用 · 无发现规则'), findsOneWidget);
    expect(find.text('已停用 · 不参与搜索与换源'), findsOneWidget);
    expect(find.text('备用'), findsOneWidget);
    expect(find.text('2 个'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search matches name, address and group, then clears', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://alpha.example', name: '阿尔法', group: '玄幻'),
        _manageJson(url: 'https://beta.example', name: '贝塔', group: '都市'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-search-toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('source-search')), '贝塔');
    await tester.pumpAndSettle();
    expect(_name('贝塔'), findsOneWidget);
    expect(_name('阿尔法'), findsNothing);

    await tester.enterText(find.byKey(const Key('source-search')), 'alpha');
    await tester.pumpAndSettle();
    expect(_name('阿尔法'), findsOneWidget);
    expect(_name('贝塔'), findsNothing);

    await tester.enterText(find.byKey(const Key('source-search')), '都市');
    await tester.pumpAndSettle();
    expect(_name('贝塔'), findsOneWidget);
    expect(_name('阿尔法'), findsNothing);

    await tester.enterText(find.byKey(const Key('source-search')), '找不到');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的书源'), findsOneWidget);
    await tester.tap(find.byKey(const Key('source-clear-filter')));
    await tester.pumpAndSettle();
    expect(_name('阿尔法'), findsOneWidget);
    expect(_name('贝塔'), findsOneWidget);

    // 收起搜索框后不应再留下筛选条件。
    await tester.tap(find.byKey(const Key('source-search-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('source-search')), findsNothing);
    expect(_name('阿尔法'), findsOneWidget);
    expect(_name('贝塔'), findsOneWidget);
  });

  testWidgets('the group filter narrows the list and 全部 restores it', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源', group: '玄幻'),
        _manageJson(url: 'https://b.example', name: '乙书源', group: '都市'),
      ],
    );

    // 分组筛选是顶栏按钮 + 面板（legado 的 showGroupFilterSheet），不是平铺 chips。
    await tester.tap(find.byKey(const Key('source-group-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-group-都市')));
    await tester.pumpAndSettle();
    expect(_name('乙书源'), findsOneWidget);
    expect(_name('甲书源'), findsNothing);
    expect(find.text('1 / 2 个'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-group-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-group-all')));
    await tester.pumpAndSettle();
    expect(_name('甲书源'), findsOneWidget);
    expect(_name('乙书源'), findsOneWidget);
    expect(find.text('2 个'), findsOneWidget);
  });

  testWidgets('health tags never become group filters', (tester) async {
    // 校验结论写进 bookSourceGroup（legado 也这么做），但它们不是用户选的分组：
    // 让它们出现在筛选行里，等于允许用户按「坏掉了」浏览。
    await _pumpManage(
      tester,
      sources: [
        _manageJson(
          url: 'https://a.example',
          name: '甲书源',
          group: '玄幻,搜索链接规则为空,校验超时',
        ),
        _manageJson(url: 'https://b.example', name: '乙书源', group: '都市,搜索失效'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-group-filter')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('source-group-玄幻')), findsOneWidget);
    expect(find.byKey(const Key('source-group-都市')), findsOneWidget);
    expect(find.byKey(const Key('source-group-搜索链接规则为空')), findsNothing);
    expect(find.byKey(const Key('source-group-校验超时')), findsNothing);
    expect(find.byKey(const Key('source-group-搜索失效')), findsNothing);
  });

  testWidgets('置顶 moves the chosen source above the others', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
        _manageJson(url: 'https://c.example', name: '丙书源'),
      ],
    );
    expect(_top(tester, '丙书源'), greaterThan(_top(tester, '甲书源')));

    await tester.tap(find.byKey(const Key('source-menu-https://c.example')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('置顶'));
    await tester.pumpAndSettle();

    final moved = manage.sources.firstWhere(
      (source) => source.id == 'https://c.example',
    );
    expect(moved.customOrder, lessThan(0));
    expect(_top(tester, '丙书源'), lessThan(_top(tester, '甲书源')));
    expect(_top(tester, '丙书源'), lessThan(_top(tester, '乙书源')));
    final stored = await tester.runAsync(() => manage.repository.sources());
    expect(
      stored!
          .firstWhere((source) => source.id == 'https://c.example')
          .customOrder,
      moved.customOrder,
    );
  });

  testWidgets('置底 moves the chosen source below the others', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
        _manageJson(url: 'https://c.example', name: '丙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-menu-https://a.example')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('置底'));
    await tester.pumpAndSettle();

    expect(_top(tester, '甲书源'), greaterThan(_top(tester, '乙书源')));
    expect(_top(tester, '甲书源'), greaterThan(_top(tester, '丙书源')));
    final moved = manage.sources.firstWhere(
      (source) => source.id == 'https://a.example',
    );
    expect(moved.customOrder, greaterThan(0));
  });

  testWidgets('clearing an empty non-text filter restores text sources', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [_manageJson(url: 'https://text.example', name: '文字源')],
    );

    await tester.tap(find.byKey(const Key('source-status-media')));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的书源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-clear-filter')));
    await tester.pumpAndSettle();

    expect(_name('文字源'), findsOneWidget);
  });

  testWidgets('the non-text filter hides text sources', (tester) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://text.example', name: '文字源'),
        {
          ..._manageJson(url: 'https://image.example', name: '图片源'),
          'bookSourceType': 2,
        },
      ],
    );

    await tester.tap(find.byKey(const Key('source-status-media')));
    await tester.pumpAndSettle();

    expect(_name('图片源'), findsOneWidget);
    expect(_name('文字源'), findsNothing);
  });

  testWidgets('debug explains that a non-text source is not used for reading', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(url: 'https://image.example', name: '图片源'),
          'bookSourceType': 2,
        },
      ],
    );

    await tester.tap(
      find.byKey(const Key('source-debug-https://image.example')),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('这是漫画书源'), findsOneWidget);
    expect(find.textContaining('不执行 JavaScript'), findsNothing);
  });

  testWidgets('a book URL pattern is mentioned on the source row', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(url: 'https://text.example', name: '文字源'),
          'bookUrlPattern': r'/book/\d+',
        },
      ],
    );

    expect(find.textContaining('限定书籍链接'), findsOneWidget);
  });

  testWidgets('a non-text source shows its type on the row', (tester) async {
    await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(url: 'https://image.example', name: '图片源'),
          'bookSourceType': 2,
        },
      ],
    );

    expect(find.textContaining('漫画'), findsOneWidget);
  });

  testWidgets('停用非文字 leaves text sources enabled', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://text.example', name: '文字源'),
        {
          ..._manageJson(url: 'https://image.example', name: '图片源'),
          'bookSourceType': 2,
        },
      ],
    );

    await tester.tap(find.byKey(const Key('sources-disable-non-text')));
    await tester.pumpAndSettle();

    final sources = {for (final source in manage.sources) source.name: source};
    expect(sources['文字源']!.enabled, isTrue);
    expect(sources['图片源']!.enabled, isFalse);
  });

  testWidgets('停用失效 turns off only sources with a health tag', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://bad.example', name: '失效源', group: '搜索失效'),
        _manageJson(url: 'https://ok.example', name: '正常源', group: '玄幻'),
      ],
    );

    await tester.tap(find.byKey(const Key('sources-disable-invalid')));
    await tester.pumpAndSettle();

    final sources = {for (final source in manage.sources) source.name: source};
    expect(sources['失效源']!.enabled, isFalse);
    expect(sources['正常源']!.enabled, isTrue);
  });

  testWidgets('校验选中 limits the label to the multi-selection', (tester) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    expect(find.text('校验'), findsOneWidget);
    await tester.tap(find.byKey(const Key('source-select-mode')));
    await tester.pumpAndSettle();
    await tester.tap(_name('乙书源'));
    await tester.pumpAndSettle();

    expect(find.text('校验选中'), findsOneWidget);
    expect(find.text('已选 1 个书源'), findsOneWidget);
  });

  testWidgets('上移 moves a source one step in manual order', (tester) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
        _manageJson(url: 'https://c.example', name: '丙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-menu-https://c.example')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上移'));
    await tester.pumpAndSettle();

    expect(_top(tester, '甲书源'), lessThan(_top(tester, '丙书源')));
    expect(_top(tester, '丙书源'), lessThan(_top(tester, '乙书源')));
  });

  testWidgets('the discover switch in the row menu flips enabledExplore', (
    tester,
  ) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(
          url: 'https://a.example',
          name: '甲书源',
          explore: '玄幻::/xuanhuan',
        ),
      ],
    );
    expect(manage.sources.single.enabledExplore, isTrue);

    await tester.tap(find.byKey(const Key('source-menu-https://a.example')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭发现'));
    await tester.pumpAndSettle();

    expect(manage.sources.single.enabledExplore, isFalse);
    expect(find.text('已启用 · 不参与发现'), findsOneWidget);
  });

  testWidgets('batch delete removes exactly the selected sources', (
    tester,
  ) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
        _manageJson(url: 'https://c.example', name: '丙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-select-mode')));
    await tester.pumpAndSettle();
    await tester.tap(_name('甲书源'));
    await tester.pumpAndSettle();
    await tester.tap(_name('丙书源'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个书源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-batch-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pumpAndSettle();

    expect([for (final source in manage.sources) source.name], ['乙书源']);
    expect(_name('甲书源'), findsNothing);
    expect(_name('丙书源'), findsNothing);
    expect(_name('乙书源'), findsOneWidget);
    final stored = await tester.runAsync(() => manage.repository.sources());
    expect([for (final source in stored!) source.name], ['乙书源']);
  });

  testWidgets('long-press enters multi-select and 反选 inverts it', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.longPress(_name('甲书源'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个书源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-select-invert')));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个书源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-select-all')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个书源'), findsOneWidget);
  });

  testWidgets('batch enable and disable update every selected source', (
    tester,
  ) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-select-mode')));
    await tester.pumpAndSettle();
    await tester.tap(_name('甲书源'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-batch-disable')));
    await tester.pumpAndSettle();

    expect(manage.sources.every((source) => !source.enabled), isFalse);
    expect(manage.sources.where((source) => !source.enabled).length, 1);
    expect(find.text('已停用 · 不参与搜索与换源'), findsOneWidget);
  });

  testWidgets('export copies a JSON array holding every source', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源', group: '玄幻'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-export')));
    await tester.pumpAndSettle();

    final decoded = jsonDecode(copied!) as List;
    expect(decoded, hasLength(2));
    expect(
      [for (final entry in decoded) (entry as Map)['bookSourceName']],
      ['甲书源', '乙书源'],
    );
    expect(find.text('已复制 2 个书源的 JSON，可粘贴到其他阅读客户端。'), findsOneWidget);
  });

  testWidgets('editing from a row renames it in place', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-edit-https://a.example')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('source-edit-name')), '甲书源改名');
    await tester.tap(find.byKey(const Key('source-edit-save')));
    await tester.pumpAndSettle();

    expect(_name('甲书源改名'), findsOneWidget);
    expect(_name('甲书源'), findsNothing);
    expect(manage.sources.first.name, '甲书源改名');
    final stored = await tester.runAsync(() => manage.repository.sources());
    expect(stored!.map((source) => source.name), contains('甲书源改名'));
  });

  testWidgets('a rejected address keeps the sheet open and the row unchanged', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [_manageJson(url: 'https://a.example', name: '甲书源')],
    );

    await tester.tap(find.byKey(const Key('source-edit-https://a.example')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('source-edit-url')),
      'not-a-url',
    );
    await tester.tap(find.byKey(const Key('source-edit-save')));
    await tester.pumpAndSettle();

    expect(find.text('bookSourceUrl 必须是无账号密码的 HTTP(S) 地址。'), findsOneWidget);
    expect(find.byKey(const Key('source-edit-save')), findsOneWidget);
  });

  testWidgets('删除 asks first and then drops the source', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-menu-https://a.example')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(manage.sources, hasLength(2));

    await tester.tap(find.byKey(const Key('source-menu-https://a.example')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pumpAndSettle();

    expect([for (final source in manage.sources) source.name], ['乙书源']);
  });

  testWidgets(
    'compact management keeps three sources and help visible with accessible controls',
    (tester) async {
      final manage = await _pumpManage(
        tester,
        sources: [
          for (var i = 0; i < 3; i++)
            _manageJson(
              url: 'https://$i.example',
              name: '来源 $i',
              enabled: i < 2,
            ),
        ],
        size: const Size(390, 844),
      );
      Finder byKey(String id) => find.byKey(Key(id));
      final topbar = tester.getRect(find.byType(AppBar));
      final tools = tester.getRect(byKey('source-tools-toggle'));
      final check = tester.getRect(byKey('sources-validate'));
      final first = tester.getRect(byKey('source-switch-https://0.example'));
      final second = tester.getRect(byKey('source-switch-https://1.example'));
      expect(topbar.contains(tools.center), isTrue);
      for (final r in [tools, check, first]) {
        expect(r.width, greaterThanOrEqualTo(44));
        expect(r.height, greaterThanOrEqualTo(44));
      }
      expect(second.center.dy - first.center.dy, closeTo(78, 1));
      expect(find.text('检查书源'), findsNothing);
      expect(
        tester.getBottomLeft(byKey('sources-help-import')).dy,
        lessThanOrEqualTo(844),
      );
      // Tap the outer edge, outside the 26px painted switch.
      await tester.tapAt(Offset(first.center.dx, first.top + 2));
      await tester.pumpAndSettle();
      expect(
        manage.sources.singleWhere((s) => s.id == 'https://0.example').enabled,
        isFalse,
      );
      expect(find.text('检查书源'), findsNothing);
      await tester.tap(byKey('source-tools-toggle'));
      await tester.pumpAndSettle();
      expect(byKey('source-search-toggle'), findsOneWidget);
      await tester.tap(byKey('source-tools-toggle'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(320, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      await tester.tap(_name('来源 1'));
      await tester.pumpAndSettle();
      expect(find.text('检查书源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a phone-width layout still lists and reaches 检查书源', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [_manageJson(url: 'https://a.example', name: '甲书源')],
      size: const Size(390, 844),
    );

    expect(find.text('检查书源'), findsNothing);
    await tester.tap(_name('甲书源'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('检查书源'),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('检查书源'));
    await tester.pumpAndSettle();

    expect(find.text('书源健康检查'), findsOneWidget);
    expect(find.text('开始检查'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('source list can show only disabled or invalid sources', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源', enabled: false),
        _manageJson(url: 'https://c.example', name: '丙书源', group: '搜索失效'),
      ],
    );

    expect(_name('甲书源'), findsOneWidget);
    expect(_name('乙书源'), findsOneWidget);
    expect(_name('丙书源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-status-disabled')));
    await tester.pumpAndSettle();
    expect(_name('乙书源'), findsOneWidget);
    expect(_name('甲书源'), findsNothing);
    expect(_name('丙书源'), findsNothing);

    await tester.tap(find.byKey(const Key('source-status-invalid')));
    await tester.pumpAndSettle();
    expect(_name('丙书源'), findsOneWidget);
    expect(_name('乙书源'), findsNothing);

    await tester.tap(find.byKey(const Key('source-status-all')));
    await tester.pumpAndSettle();
    expect(_name('甲书源'), findsOneWidget);
    expect(_name('乙书源'), findsOneWidget);
    expect(_name('丙书源'), findsOneWidget);
  });

  testWidgets('dragging a source commits the new manual order', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
        _manageJson(url: 'https://c.example', name: '丙书源', comment: '保留备注'),
      ],
    );
    final handle = find.byKey(const Key('source-reorder-https://a.example'));
    expect(handle, findsOneWidget);
    final lastRow = find.byKey(const Key('source-reorder-https://c.example'));
    final distance = tester.getCenter(lastRow).dy - tester.getCenter(handle).dy;
    final drag = await tester.startGesture(tester.getCenter(handle));
    await drag.moveBy(const Offset(0, 30));
    await tester.pump();
    await drag.moveBy(Offset(0, distance + 100));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();

    final stored = (await tester.runAsync(manage.repository.sources))!;
    expect(stored.map((source) => source.name), ['乙书源', '甲书源', '丙书源']);
    await tester.pumpAndSettle();
    expect(_top(tester, '乙书源'), lessThan(_top(tester, '甲书源')));

    expect(stored.last.comment, '保留备注');
    expect(tester.takeException(), isNull);
  });

  testWidgets('source list can sort by name instead of manual order', (
    tester,
  ) async {
    await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(url: 'https://b.example', name: '乙源'),
          'customOrder': 0,
        },
        {
          ..._manageJson(url: 'https://a.example', name: '丁源'),
          'customOrder': 1,
        },
      ],
    );

    expect(_top(tester, '乙源'), lessThan(_top(tester, '丁源')));
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('source-sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('名称'));
    await tester.pumpAndSettle();

    expect(_top(tester, '丁源'), lessThan(_top(tester, '乙源')));
    expect(find.byType(ReorderableDragStartListener), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('source search matches a private comment', (tester) async {
    await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源', comment: '内部备注'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-search-toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('source-search')), '内部备注');
    await tester.pumpAndSettle();

    expect(_name('甲书源'), findsOneWidget);
    expect(_name('乙书源'), findsNothing);
  });

  testWidgets('selected sources can leave a group', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源', group: '玄幻,科幻'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-select-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-batch-ungroup')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('source-batch-ungroup-field')),
      '科幻',
    );
    await tester.tap(find.byKey(const Key('source-batch-ungroup-save')));
    await tester.pumpAndSettle();

    expect(manage.sources.single.groups, ['玄幻']);
  });

  testWidgets('selected sources can be added to a group', (tester) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        _manageJson(url: 'https://a.example', name: '甲书源', group: '玄幻'),
        _manageJson(url: 'https://b.example', name: '乙书源'),
      ],
    );

    await tester.tap(find.byKey(const Key('source-select-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-batch-group')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('source-batch-group-field')),
      '科幻',
    );
    await tester.tap(find.byKey(const Key('source-batch-group-save')));
    await tester.pumpAndSettle();

    expect(
      manage.sources
          .firstWhere((source) => source.id == 'https://a.example')
          .groups,
      ['玄幻', '科幻'],
    );
    expect(
      manage.sources
          .firstWhere((source) => source.id == 'https://b.example')
          .groups,
      ['科幻'],
    );
  });

  testWidgets('clearing invalid marks drops the failure tag and error note', (
    tester,
  ) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(
            url: 'https://a.example',
            name: '甲书源',
            group: '玄幻,搜索失效',
          ),
          'bookSourceComment': '// Error: 超时\n\n自己的备注',
        },
      ],
    );

    await tester.tap(find.byKey(const Key('source-select-mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-select-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('source-batch-clear-invalid')));
    await tester.pumpAndSettle();

    final source = manage.sources.single;
    expect(source.groups, ['玄幻']);
    expect(source.comment, '自己的备注');
  });

  testWidgets('source list can group rows by domain', (tester) async {
    await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(url: 'https://b.example/1', name: '乙书源'),
          'customOrder': 0,
        },
        {
          ..._manageJson(url: 'https://a.example/1', name: '甲书源'),
          'customOrder': 1,
        },
        {
          ..._manageJson(url: 'https://a.example/2', name: '丙书源'),
          'customOrder': 2,
        },
      ],
    );
    expect(_top(tester, '乙书源'), lessThan(_top(tester, '甲书源')));
    expect(_top(tester, '甲书源'), lessThan(_top(tester, '丙书源')));

    await tester.ensureVisible(find.byKey(const Key('source-group-domain')));
    await tester.tap(find.byKey(const Key('source-group-domain')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('source-domain-a.example')), findsOneWidget);
    expect(find.byKey(const Key('source-domain-b.example')), findsOneWidget);
    expect(_top(tester, '甲书源'), lessThan(_top(tester, '丙书源')));
    expect(_top(tester, '丙书源'), lessThan(_top(tester, '乙书源')));
  });

  testWidgets('source list sort is still selected after a restart', (
    tester,
  ) async {
    final manage = await _pumpManage(
      tester,
      sources: [
        {
          ..._manageJson(url: 'https://b.example', name: '乙源'),
          'customOrder': 0,
        },
        {
          ..._manageJson(url: 'https://a.example', name: '丁源'),
          'customOrder': 1,
        },
      ],
    );
    await tester.tap(find.byKey(const Key('source-sort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('名称'));
    await tester.pumpAndSettle();

    final again = AppController(manage.repository, SourceEngine());
    addTearDown(again.dispose);
    await tester.runAsync(again.initialize);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SourcesScreen(controller: again)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('名称'), findsOneWidget);
    expect(_top(tester, '丁源'), lessThan(_top(tester, '乙源')));
  });
}
