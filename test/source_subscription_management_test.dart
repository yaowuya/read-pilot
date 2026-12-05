import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/source_subscription.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_import_service.dart';
import 'package:read_pilot/ui/components/source_subscription_sheet.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

SourceSubscription _definition(int id, String name, String url, int order) =>
    SourceSubscription.fromJson({
      'id': id,
      'name': name,
      'url': url,
      'type': 0,
      'customOrder': order,
      'autoUpdate': true,
      'update': 831,
    });

Future<AppRepository> _repository(String name) async {
  final database = await databaseFactoryMemory.openDatabase(name);
  addTearDown(database.close);
  return AppRepository(database);
}

Finder _control(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder target) async {
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<({AppRepository repository, List<http.Request> requests})> _openSheet(
  WidgetTester tester,
  String databaseName, {
  List<SourceSubscription> saved = const [],
}) async {
  final repository = (await tester.runAsync(() async {
    final repository = await _repository(databaseName);
    await repository.importSourceSubscriptions(saved);
    return repository;
  }))!;
  final requests = <http.Request>[];
  final client = MockClient((request) async {
    requests.add(request);
    return http.Response('[]', 200);
  });
  final controller = AppController(
    repository,
    SourceEngine(client: client),
    sourceImportService: SourceImportService(client: client),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (_) => SourceSubscriptionSheet(controller: controller),
            ),
            child: const Text('打开订阅定义'),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, find.text('打开订阅定义'));
  return (repository: repository, requests: requests);
}

void main() {
  test('appends a local entry even at the maximum saved order', () async {
    final repository = await _repository('manage-append');
    final last = _definition(
      18,
      '末项',
      'https://example.invalid/last',
      2147483647,
    );
    await repository.importSourceSubscriptions([last]);

    await repository.addSourceSubscription(
      name: '   ',
      url: ' https://example.invalid/new?token=fixture ',
      type: 3,
    );
    final saved = await repository.sourceSubscriptions();
    expect(saved.first.toJson(), last.toJson());
    expect(saved, hasLength(2));
    expect(saved.last.id, isNot(last.id));
    expect(saved.last.name, isEmpty);
    expect(saved.last.url, 'https://example.invalid/new?token=fixture');
    expect(saved.last.type, 3);
    expect(saved.last.autoUpdate, isFalse);
    expect(saved.last.update, 0);
  });

  test(
    'validates public addresses, name length and subscription type',
    () async {
      final repository = await _repository('manage-validation');
      for (final url in [
        'feed.json',
        'file:///fixtures/feed.json',
        'http://127.0.0.1/feed.json',
        'https://person:secret@example.invalid/feed.json',
      ]) {
        await expectLater(
          repository.addSourceSubscription(name: '示例', url: url, type: 0),
          throwsFormatException,
        );
      }
      await expectLater(
        repository.addSourceSubscription(
          name: '源' * 257,
          url: 'https://example.invalid/feed.json',
          type: 0,
        ),
        throwsFormatException,
      );
      await expectLater(
        repository.addSourceSubscription(
          name: '示例',
          url: 'https://example.invalid/feed.json',
          type: 4,
        ),
        throwsFormatException,
      );
      expect(await repository.sourceSubscriptions(), isEmpty);
    },
  );

  test(
    'manual duplicates ignore fragments and credentials but keep queries',
    () async {
      final repository = await _repository('manage-duplicates');
      final original = _definition(
        19,
        '导入定义',
        ' https://person@example.invalid:443/feed.json?q=one#original ',
        -2,
      );
      final restored = _definition(
        23,
        '另一条导入定义',
        'https://example.invalid/feed.json?q=one',
        1,
      );
      await repository.importSourceSubscriptions([original, restored]);

      const duplicate = 'https://EXAMPLE.invalid/feed.json?q=one#changed';
      await expectLater(
        repository.addSourceSubscription(name: '重复', url: duplicate, type: 2),
        throwsFormatException,
      );
      await repository.deleteSourceSubscriptions([restored.id]);
      await expectLater(
        repository.addSourceSubscription(name: '重复', url: duplicate, type: 2),
        throwsFormatException,
      );
      final saved = await repository.addSourceSubscription(
        name: '另一个查询',
        url: 'https://example.invalid/feed.json?q=two',
        type: 1,
      );
      await expectLater(
        repository.editSourceSubscription(
          saved.last.id,
          name: '重复修改',
          url: duplicate,
          type: 3,
        ),
        throwsFormatException,
      );
      expect(
        (await repository.sourceSubscriptions()).map((entry) => entry.toJson()),
        [original.toJson(), saved.last.toJson()],
      );
    },
  );

  test(
    'checks duplicate addresses within concurrent storage mutations',
    () async {
      final repository = await _repository('manage-concurrency');
      const url = 'https://example.invalid/sub.json';
      final first = repository.addSourceSubscription(
        name: '甲',
        url: url,
        type: 0,
      );
      final rejected = expectLater(
        repository.addSourceSubscription(name: '乙', url: '$url#same', type: 1),
        throwsFormatException,
      );
      await first;
      await rejected;
      expect((await repository.sourceSubscriptions()).single.name, '甲');
    },
  );

  test(
    'edits the current record without changing its order or flags',
    () async {
      final repository = await _repository('manage-stable-edit');
      final original = _definition(31, '名称', 'https://a.invalid/old', 9);
      final earlier = _definition(32, '前项', 'https://b.invalid/other', -1);
      await repository.importSourceSubscriptions([original, earlier]);
      final refreshed = {
        ...original.toJson(),
        'autoUpdate': false,
        'update': 902,
        'customOrder': 2,
      };
      await repository.importSourceSubscriptions([
        SourceSubscription.fromJson(refreshed),
      ]);
      await repository.editSourceSubscription(
        original.id,
        name: '新名称',
        url: 'https://a.invalid/new?token=fixture',
        type: 2,
      );
      expect(
        (await repository.sourceSubscriptions()).map((entry) => entry.toJson()),
        [
          earlier.toJson(),
          {
            ...refreshed,
            'name': '新名称',
            'url': 'https://a.invalid/new?token=fixture',
            'type': 2,
          },
        ],
      );
    },
  );

  test('a stale edit cannot recreate a selected subscription', () async {
    final repository = await _repository('manage-stale-edit');
    final original = _definition(42, '将移除', 'https://a.invalid/remove', 6);
    final retained = _definition(43, '应保留', 'https://b.invalid/keep', 8);
    await repository.importSourceSubscriptions([original, retained]);

    final deleted = repository.deleteSourceSubscriptions([original.id, 99]);
    final rejected = expectLater(
      repository.editSourceSubscription(
        original.id,
        name: '过期编辑',
        url: original.url,
        type: 1,
      ),
      throwsStateError,
    );
    await deleted;
    await rejected;
    expect(
      (await repository.sourceSubscriptions()).single.toJson(),
      retained.toJson(),
    );
  });

  test('resets numbers in persisted order, including ties', () async {
    final repository = await _repository('manage-reset-order');
    final last = _definition(54, '最后', 'https://d.invalid/last', 16);
    final tiedFirst = _definition(51, ' 同序甲 ', ' https://a.invalid/tie ', 3);
    final tiedSecond = _definition(50, '同序乙', 'http://127.0.0.1/legacy', 3);
    final first = _definition(52, '先排', 'https://c.invalid/first', -7);
    await repository.importSourceSubscriptions([
      last,
      tiedFirst,
      tiedSecond,
      first,
    ]);

    await repository.resetSourceSubscriptionOrder();
    expect(
      (await repository.sourceSubscriptions()).map((entry) => entry.toJson()),
      [
        {...first.toJson(), 'customOrder': 1},
        {...tiedFirst.toJson(), 'customOrder': 2},
        {...tiedSecond.toJson(), 'customOrder': 3},
        {...last.toJson(), 'customOrder': 4},
      ],
    );
  });

  testWidgets('creates and edits a local subscription from the modal', (
    tester,
  ) async {
    final sheet = await _openSheet(tester, 'manage-subscription-entry');
    await _tap(tester, find.text('新增订阅'));
    final name = _control('source-subscription-edit-name');
    final url = _control('source-subscription-edit-url');
    final save = _control('source-subscription-edit-save');
    await tester.enterText(name, '手工新增');
    await tester.enterText(url, 'https://manual.invalid/new.json');
    await _tap(tester, save);

    final initial = (await tester.runAsync(
      sheet.repository.sourceSubscriptions,
    ))!.single;
    expect(initial.name, '手工新增');
    expect(initial.url, 'https://manual.invalid/new.json');
    expect(initial.customOrder, 1);
    await _tap(tester, _control('source-subscription-edit-${initial.id}'));
    await tester.enterText(name, '手工改名');
    await tester.enterText(url, 'https://manual.invalid/revised.json');
    await _tap(tester, _control('source-subscription-edit-type'));
    await _tap(tester, find.text('替换规则').last);
    await _tap(tester, save);

    final updated = (await tester.runAsync(
      sheet.repository.sourceSubscriptions,
    ))!.single;
    expect(updated.toJson(), {
      ...initial.toJson(),
      'name': '手工改名',
      'url': 'https://manual.invalid/revised.json',
      'type': 2,
    });
    expect(sheet.requests, isEmpty);
  });

  testWidgets('confirms removal of only selected rows in the current search', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final first = _definition(
      71,
      'Morning News',
      'https://a.invalid/a.json',
      4,
    );
    final second = _definition(72, '晚间读物', 'https://b.invalid/evening.json', 4);
    final retained = _definition(73, '周报', 'https://c.invalid/c.json', 9);
    final sheet = await _openSheet(
      tester,
      'manage-subscription-delete',
      saved: [first, second, retained],
    );

    final importedSource = BookSource({
      'bookSourceUrl': 'https://books.invalid',
      'bookSourceName': '先前导入的书源',
    });
    await tester.runAsync(() => sheet.repository.saveSource(importedSource));
    await _tap(tester, _control('source-subscription-reset-order'));
    expect(
      (await tester.runAsync(
        sheet.repository.sourceSubscriptions,
      ))!.map((definition) => definition.customOrder),
      [1, 2, 3],
    );
    await tester.pumpAndSettle();

    await _tap(tester, _control('source-subscription-search-toggle'));
    final search = _control('source-subscription-search');
    await tester.enterText(search, 'morning');
    await tester.pumpAndSettle();
    expect(find.text(first.name), findsOneWidget);
    expect(find.text(second.name), findsNothing);
    await _tap(tester, _control('source-subscription-select-71'));

    await tester.enterText(search, 'EVENING');
    await tester.pumpAndSettle();
    expect(find.text(first.name), findsNothing);
    expect(find.text(second.name), findsOneWidget);
    await _tap(tester, _control('source-subscription-select-72'));

    final remove = _control('source-subscription-delete');
    expect(find.text('删除选中 (1)'), findsOneWidget);
    await _tap(tester, remove);
    await _tap(tester, find.text('取消'));
    Future<Iterable<int>> ids() async => (await tester.runAsync(
      sheet.repository.sourceSubscriptions,
    ))!.map((definition) => definition.id);
    expect(await ids(), [71, 72, 73]);

    await _tap(tester, remove);
    await _tap(tester, find.text('确认移除'));
    expect(await ids(), [71, 73]);
    expect(remove, findsNothing);
    expect(
      (await tester.runAsync(sheet.repository.sources))!.single.id,
      importedSource.id,
    );
    expect(sheet.requests, isEmpty);
  });
}
