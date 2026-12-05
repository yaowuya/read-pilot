import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_import_service.dart';
import 'package:read_pilot/services/source_subscription_importer.dart';
import 'package:read_pilot/ui/components/source_subscription_sheet.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

const _subscriptions = [
  {
    'id': 9223372036854775807,
    'name': '书源定义',
    'url': 'https://fixture.invalid/sources.json?label=测试',
    'type': 0,
    'customOrder': 9,
    'autoUpdate': true,
    'update': -9223372036854775808,
  },
  {
    'id': 17,
    'name': ' RSS 定义 ',
    'url': ' https://fixture.invalid/rss.json ',
    'type': 1,
    'customOrder': -1,
    'autoUpdate': false,
    'update': 42,
  },
  {
    'id': 19,
    'name': '替换定义',
    'url': 'https://fixture.invalid/replacements.json',
    'type': 2,
    'customOrder': 3,
    'autoUpdate': true,
    'update': 0,
  },
  {
    'id': 18,
    'name': '自动定义',
    'url': 'https://fixture.invalid/auto.json',
    'type': 3,
    'customOrder': 0,
    'autoUpdate': false,
    'update': 0,
  },
];

class _LocalJsonPicker extends FilePicker {
  _LocalJsonPicker(this.bytes);

  final List<int> bytes;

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
  }) async {
    expect(type, FileType.custom);
    expect(allowedExtensions, ['json']);
    expect(withData, isFalse);
    expect(withReadStream, isTrue);
    return FilePickerResult([
      PlatformFile(
        name: 'sourceSub.json',
        size: bytes.length,
        readStream: Stream.value(bytes),
      ),
    ]);
  }
}

void main() {
  test('validates array shape, fields, count and UTF-8 byte length', () {
    const importer = SourceSubscriptionImporter.parse;
    expect(() => importer('{}'), throwsFormatException);
    expect(() => importer('[{]'), throwsFormatException);
    expect(
      () => importer(
        jsonEncode([
          _subscriptions[0],
          {'type': 1},
        ]),
      ),
      throwsFormatException,
    );
    expect(
      () => importer(
        jsonEncode(
          List.filled(
            SourceSubscriptionImporter.maxDefinitions + 1,
            _subscriptions[0],
          ),
        ),
      ),
      throwsFormatException,
    );
    expect(
      () => importer('订' * (SourceSubscriptionImporter.maxBytes ~/ 3 + 1)),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains(SourceSubscriptionImporter.maxBytesLabel),
        ),
      ),
    );
  });

  test('rejects deep extra values before reading subscription fields', () {
    final record = jsonEncode(_subscriptions.first);
    final input =
        '[${record.substring(0, record.length - 1)},'
        '"extra":${'[' * 65}0${']' * 65}}]';
    expect(
      () => SourceSubscriptionImporter.parse(input),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('嵌套'),
        ),
      ),
    );
  });

  test(
    'updates matching IDs and applies the stored definition order',
    () async {
      final database = await databaseFactoryMemory.openDatabase(
        'subscription-restore',
      );
      addTearDown(database.close);
      final repository = AppRepository(database);
      final initial = SourceSubscriptionImporter.parse(
        jsonEncode(_subscriptions.take(2).toList()),
      );
      await repository.importSourceSubscriptions(initial);
      final changed = {
        ..._subscriptions.first,
        'name': '已更新',
        'customOrder': -2,
      };
      final replacement = SourceSubscriptionImporter.parse(
        jsonEncode([changed]),
      );
      await repository.importSourceSubscriptions(replacement);
      await repository.importSourceSubscriptions(replacement);
      expect(
        (await repository.sourceSubscriptions()).map(
          (definition) => definition.toJson(),
        ),
        [changed, _subscriptions[1]],
      );
    },
  );

  test('validates declared size, streamed size and UTF-8 decoding', () async {
    const maxBytes = SourceSubscriptionImporter.maxBytes;
    const emptyArray = [0x5b, 0x5d];
    await expectLater(
      SourceSubscriptionImporter.readFile(
        Stream.value(emptyArray),
        declaredSize: maxBytes + 1,
      ),
      throwsFormatException,
    );
    final whitespace = Uint8List(maxBytes)..fillRange(0, maxBytes, 0x20);
    await expectLater(
      SourceSubscriptionImporter.readFile(
        Stream.fromIterable([whitespace, emptyArray]),
        declaredSize: emptyArray.length,
      ),
      throwsFormatException,
    );
    await expectLater(
      SourceSubscriptionImporter.readFile(
        Stream.value([0xff]),
        declaredSize: 1,
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('UTF-8'),
        ),
      ),
    );
  });

  test(
    'rejects a restore that would exceed the saved count atomically',
    () async {
      final database = await databaseFactoryMemory.openDatabase(
        'subscription-limit',
      );
      addTearDown(database.close);
      final repository = AppRepository(database);
      final definitions = SourceSubscriptionImporter.parse(
        jsonEncode([
          for (var i = 0; i < SourceSubscriptionImporter.maxDefinitions; i++)
            {..._subscriptions.first, 'id': i},
        ]),
      );
      await repository.importSourceSubscriptions(definitions);
      await expectLater(
        repository.importSourceSubscriptions(
          SourceSubscriptionImporter.parse(jsonEncode([_subscriptions.first])),
        ),
        throwsFormatException,
      );
      expect(
        (await repository.sourceSubscriptions()).map(
          (definition) => definition.toJson(),
        ),
        definitions.map((definition) => definition.toJson()),
      );
    },
  );

  testWidgets('previews paste and file before appending inert definitions', (
    tester,
  ) async {
    final database = (await tester.runAsync(
      () => databaseFactoryMemory.openDatabase('subscription-sheet'),
    ))!;
    addTearDown(database.close);
    final repository = AppRepository(database);
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      fail('Subscription definitions must stay local.');
    });
    final controller = AppController(
      repository,
      SourceEngine(client: client),
      sourceImportService: SourceImportService(client: client),
    );
    addTearDown(controller.dispose);
    final fileBytes = utf8.encode(jsonEncode(_subscriptions.skip(2).toList()));
    FilePicker.platform = _LocalJsonPicker([0xef, 0xbb, 0xbf, ...fileBytes]);
    addTearDown(FilePickerIO.registerWith);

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
    Future<void> tap(String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    Future<List<Map<String, Object?>>> saved() async => (await tester.runAsync(
      () async => (await repository.sourceSubscriptions())
          .map((definition) => definition.toJson())
          .toList(),
    ))!;

    await tap('打开订阅定义');
    await tester.enterText(
      find.byType(TextField),
      jsonEncode(_subscriptions.take(2).toList()),
    );
    await tap('检查并预览');
    expect(find.text('预览订阅定义 · 2 条'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.text(_subscriptions[0]['url']! as String))
          .textSpan,
      isNull,
    );
    expect(find.text('书源 · 自动更新标记 是'), findsOneWidget);
    expect(await saved(), isEmpty);
    await tap('保存到本机');
    expect(await saved(), [_subscriptions[1], _subscriptions[0]]);

    await tap('选择 JSON 文件');
    expect(find.text('sourceSub.json'), findsOneWidget);
    expect(find.text('替换规则 · 自动更新标记 是'), findsOneWidget);
    expect(await saved(), [_subscriptions[1], _subscriptions[0]]);
    await tap('保存到本机');
    expect(await saved(), [
      _subscriptions[1],
      _subscriptions[3],
      _subscriptions[2],
      _subscriptions[0],
    ]);

    Navigator.of(tester.element(find.byType(SourceSubscriptionSheet))).pop();
    await tester.pumpAndSettle();
    await tap('打开订阅定义');
    expect(find.text('本机订阅定义 · 4 条'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('自动定义'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('自动 · 自动更新标记 否'), findsOneWidget);
    expect(await tester.runAsync(repository.sources), isEmpty);
    expect(requests, 0);
  });
}
