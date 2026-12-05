import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/source_import.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_import_service.dart';
import 'package:read_pilot/ui/screens/sources_screen.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

const _definition = {
  'id': 1,
  'name': '测试订阅',
  'url': 'https://fixture.invalid/subscription.json',
  'type': 0,
  'customOrder': 0,
  'autoUpdate': true,
  'update': 83,
};
const _firstSource = 'https://books-a.invalid';
const _secondSource = 'https://books-b.invalid';
const _bookRows = [
  {'bookSourceUrl': _firstSource, 'bookSourceName': '示例书源甲'},
  {'bookSourceUrl': _secondSource, 'bookSourceName': '示例书源乙'},
];

http.Response _response(Object json) => http.Response.bytes(
  utf8.encode(jsonEncode(json)),
  200,
  headers: {'content-type': 'application/json'},
);

Future<void> _tap(WidgetTester tester, Finder button) async {
  expect(button, findsOneWidget);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<AppRepository> _openDefinitions(
  WidgetTester tester,
  String databaseName,
  MockClient client,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final database = (await tester.runAsync(
    () => databaseFactoryMemory.openDatabase(databaseName),
  ))!;
  final repository = AppRepository(database);
  final controller = AppController(
    repository,
    SourceEngine(client: client),
    sourceImportService: SourceImportService(client: client),
  );
  addTearDown(database.close);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(home: SourcesScreen(controller: controller)),
  );
  await _tap(tester, find.byKey(const Key('source-tools-toggle')));
  await _tap(tester, find.byKey(const Key('source-subscription-definitions')));
  return repository;
}

Future<void> _saveDefinition(
  WidgetTester tester,
  Map<String, Object> json,
) async {
  final sheet = find.byKey(const Key('source-subscription-sheet'));
  await tester.enterText(
    find.descendant(of: sheet, matching: find.byType(TextField)),
    jsonEncode([json]),
  );
  await _tap(tester, find.text('检查并预览'));
  expect(find.text('手动获取'), findsNothing);
  await _tap(tester, find.text('保存到本机'));
}

void main() {
  testWidgets(
    'manual book fetch opens a preview before saving selected sources',
    (tester) async {
      final requests = <http.Request>[];
      final repository = await _openDefinitions(
        tester,
        'manual-book-subscription',
        MockClient((request) async {
          requests.add(request);
          return _response(_bookRows);
        }),
      );
      await _saveDefinition(tester, _definition);
      expect(requests, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _tap(
        tester,
        find.byKey(const Key('source-subscription-definitions')),
      );
      expect(requests, isEmpty);
      expect(find.text('书源 · 自动更新标记 是'), findsOneWidget);

      await _tap(tester, find.text('手动获取'));
      expect(requests.single.method, 'GET');
      final url = Uri.parse(_definition['url']! as String);
      expect(requests.single.url, url);
      expect(find.byKey(const Key('source-preview')), findsOneWidget);
      expect(await tester.runAsync(repository.sources), isEmpty);
      expect(
        await tester.runAsync(() => repository.sourceState(_firstSource)),
        isNull,
      );

      await _tap(tester, find.widgetWithText(CheckboxListTile, '示例书源乙'));
      await _tap(tester, find.byKey(const Key('source-preview-import')));
      final sources = (await tester.runAsync(repository.sources))!;
      expect(sources.map((source) => source.id), [_firstSource]);
      final state = (await tester.runAsync(
        () => repository.sourceState(_firstSource),
      ))!;
      expect(state.kind, SourceImportKind.url);
      expect(state.requestedUri, url);
      expect(state.finalUri, url);
      final definitions = (await tester.runAsync(
        repository.sourceSubscriptions,
      ))!;
      expect(definitions.single.toJson(), _definition);
      expect(requests, hasLength(1));
    },
  );

  testWidgets(
    'fetched replacement rules require regex opt-in and confirmation',
    (tester) async {
      var requests = 0;
      final repository = await _openDefinitions(
        tester,
        'manual-replacement-subscription',
        MockClient((_) async {
          requests++;
          return _response([
            {'name': '示例字面规则', 'pattern': '旧字', 'isRegex': false},
            {'name': '示例正则规则', 'pattern': '示.规则', 'isRegex': true},
          ]);
        }),
      );
      await _saveDefinition(tester, {..._definition, 'type': 2});
      await _tap(tester, find.text('手动获取'));
      final regexToggle = find.byKey(
        const Key('global-rule-import-include-regex'),
      );
      expect(tester.widget<SwitchListTile>(regexToggle).value, isFalse);
      expect(await tester.runAsync(repository.globalTextRules), isEmpty);

      final literal = find.widgetWithText(CheckboxListTile, '示例字面规则');
      expect(literal, findsOneWidget);
      final regex = find.widgetWithText(CheckboxListTile, '示例正则规则');
      expect(regex, findsNothing);
      await _tap(tester, literal);
      await _tap(tester, regexToggle);
      expect(tester.widget<CheckboxListTile>(literal).value, isFalse);
      expect(tester.widget<CheckboxListTile>(regex).value, isFalse);
      await _tap(tester, regex);
      expect(await tester.runAsync(repository.globalTextRules), isEmpty);
      await _tap(tester, find.byKey(const Key('global-rule-import-save')));
      final rules = (await tester.runAsync(repository.globalTextRules))!;
      expect(rules.single.name, '示例正则规则');
      expect(rules.single.isRegex, isTrue);
      expect(requests, 1);
    },
  );

  testWidgets('automatic subscription opens the RSS definition preview', (
    tester,
  ) async {
    const feed = 'https://news.invalid/feed.xml';
    final requests = <Uri>[];
    final repository = await _openDefinitions(
      tester,
      'manual-rss-subscription',
      MockClient((request) async {
        requests.add(request.url);
        return _response({'sourceName': '示例 RSS', 'sourceUrl': feed});
      }),
    );
    await _saveDefinition(tester, {..._definition, 'type': 3});
    await _tap(tester, find.text('手动获取'));
    expect(find.text('示例 RSS'), findsOneWidget);
    expect(await tester.runAsync(repository.rssSources), isEmpty);
    await _tap(tester, find.text('导入选中'));
    final saved = (await tester.runAsync(repository.rssSources))!;
    expect(saved.single.sourceUrl, feed);
    expect(requests, [Uri.parse(_definition['url']! as String)]);
  });

  for (final close in [false, true]) {
    testWidgets(
      'pending fetch discards its result on ${close ? 'close' : 'cancel'}',
      (tester) async {
        var requests = 0;
        final pending = Completer<http.Response>();
        final repository = await _openDefinitions(
          tester,
          'pending-subscription-$close',
          MockClient((_) {
            requests++;
            return pending.future;
          }),
        );
        await _saveDefinition(tester, _definition);
        final fetch = find.widgetWithText(OutlinedButton, '手动获取');
        await tester.ensureVisible(fetch);
        await tester.tap(fetch);
        await tester.tap(fetch);
        await tester.pump();
        expect(requests, 1);
        expect(tester.widget<OutlinedButton>(fetch).onPressed, isNull);

        if (close) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.text('取消获取'));
          await tester.pump();
          expect(tester.widget<OutlinedButton>(fetch).onPressed, isNotNull);
        }
        pending.complete(_response(_bookRows));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('source-preview')), findsNothing);
        expect(find.byKey(const Key('operation-error')), findsNothing);
        expect(await tester.runAsync(repository.sources), isEmpty);
      },
    );
  }
}
