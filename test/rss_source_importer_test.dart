import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/rss_source_importer.dart';
import 'package:sembast/sembast_memory.dart';

const _record = {
  'sourceUrl': 'https://feeds.example.test/news.xml',
  'sourceName': '本地资讯',
  'sourceGroup': '新闻',
  'sourceComment': '示例说明',
  'customOrder': -3,
};

const _rules = {
  'sortUrl': '最新::/latest?page={{ page }}\n专题::/topics',
  'ruleArticles': '-@CSS:article',
  'ruleTitle': '@CSS:h2@text',
  'rulePubDate': '@CSS:time@datetime',
  'ruleDescription': '@CSS:p@text',
  'ruleLink': '@CSS:a@href',
  'ruleNextPage': 'PAGE',
  'ruleContent': '@CSS:main@text',
};

void main() {
  test('round-trips catalogue data and declarative RSS rules', () {
    final raw = jsonEncode([
      {
        ..._record,
        ..._rules,
        'sourceIcon': 'https://images.example.test/icon.png',
        'loginUrl': 'https://feeds.example.test/sign-in',
        'header': '{"Cookie":"fixture"}',
        'jsLib': 'unused script',
        'injectJs': 'unused script',
        'autoUpdate': true,
      },
    ]);

    final definition = RssSourceImporter.parse(
      String.fromCharCode(0xfeff) + raw,
    ).single;
    expect(definition.toJson()['ruleArticles'], '-@CSS:article');
    expect(definition.toJson(), {..._record, ..._rules});
    expect(
      RssSourceImporter.parse(jsonEncode(definition.toJson())).single.toJson(),
      definition.toJson(),
    );
    expect(
      RssSourceImporter.parse(jsonEncode(_record)).single.toJson(),
      _record,
    );
  });

  test('rejects non-text and oversized RSS rule fields', () {
    for (final extra in [
      {'ruleContent': 42},
      {
        'sortUrl': ['latest'],
      },
      {'ruleArticles': 'x' * (64 * 1024)},
    ]) {
      expect(
        () => RssSourceImporter.parse(jsonEncode({..._record, ...extra})),
        throwsFormatException,
      );
    }
  });

  test('rejects addresses that are not plain HTTP(S) feed addresses', () {
    for (final address in [
      'file:///offline/feed.xml',
      '/feed.xml',
      'https://fixture:secret@feeds.example.test/news.xml',
      'https://feeds.example.test/news.xml,{"method":"POST"}',
      'https://feeds.example.test/\nnews.xml',
    ]) {
      expect(
        () => RssSourceImporter.parse(
          jsonEncode({..._record, 'sourceUrl': address}),
        ),
        throwsFormatException,
        reason: address,
      );
    }
  });

  test('rejects malformed records and excessively nested JSON', () {
    final nested = '${'[' * 65}0${']' * 65}';
    for (final input in [
      '[{]',
      'null',
      '[{"sourceName":"missing URL"}]',
      '[${jsonEncode(_record)}, null]',
      '{"sourceUrl":"https://example.test/feed.xml","sourceName":7}',
      '{"sourceUrl":"https://example.test/feed.xml","sourceName":"x",'
          '"extra":$nested}',
    ]) {
      expect(() => RssSourceImporter.parse(input), throwsFormatException);
    }
  });

  test('caps UTF-8 bytes at 1 MiB before decoding', () {
    const maxBytes = RssSourceImporter.maxBytes;
    expect(maxBytes, 1024 * 1024);
    final ascii = jsonEncode({
      'sourceUrl': _record['sourceUrl'],
      'sourceName': 'Fixture',
    });
    expect(RssSourceImporter.parse(ascii.padRight(maxBytes)), hasLength(1));
    final oversized = jsonEncode({..._record, 'unused': '订' * (maxBytes ~/ 3)});
    expect(oversized.length, lessThan(maxBytes));
    expect(utf8.encode(oversized).length, greaterThan(maxBytes));
    expect(() => RssSourceImporter.parse(oversized), throwsFormatException);
  });

  test('limits record count before deduplicating addresses', () {
    const maxDefinitions = RssSourceImporter.maxDefinitions;
    expect(
      () => RssSourceImporter.parse(
        jsonEncode(List.filled(maxDefinitions + 1, _record)),
      ),
      throwsFormatException,
    );
    expect(
      RssSourceImporter.parse(
        jsonEncode([
          _record,
          {..._record, 'sourceName': '新名称'},
        ]),
      ).single.sourceName,
      '新名称',
    );
  });

  test(
    'reimport upserts one address without replacing other feeds on its host',
    () async {
      final database = await databaseFactoryMemory.openDatabase('rss-upsert');
      addTearDown(database.close);
      final repository = AppRepository(database);
      final initial = RssSourceImporter.parse(
        jsonEncode([
          {..._record, 'sourceUrl': 'https://feeds.example.test/other.xml'},
          _record,
        ]),
      );
      await repository.saveRssSources(initial);
      final replacement = RssSourceImporter.parse(
        jsonEncode({
          ..._record,
          'sourceUrl': ' HTTPS://FEEDS.EXAMPLE.TEST:443/news.xml#anchor ',
          'sourceName': '新版资讯',
          'customOrder': -4,
          ..._rules,
        }),
      );
      expect(await repository.saveRssSources(replacement), 1);
      expect(await repository.saveRssSources(replacement), 1);

      expect(
        (await AppRepository(database).rssSources()).map((row) => row.toJson()),
        [
          {..._record, 'sourceName': '新版资讯', 'customOrder': -4, ..._rules},
          initial.first.toJson(),
        ],
      );
    },
  );

  test(
    'rejects an over-capacity save without applying any replacements',
    () async {
      final database = await databaseFactoryMemory.openDatabase(
        'rss-save-limit',
      );
      addTearDown(database.close);
      final repository = AppRepository(database);
      const maxDefinitions = RssSourceImporter.maxDefinitions;
      final initial = RssSourceImporter.parse(
        jsonEncode([
          for (var index = 0; index < maxDefinitions; index++)
            {..._record, 'sourceUrl': 'https://feeds.example.test/$index.xml'},
        ]),
      );
      await repository.saveRssSources(initial);
      final changes = RssSourceImporter.parse(
        jsonEncode([
          {...initial.first.toJson(), 'sourceName': '不能提前更新'},
          _record,
        ]),
      );
      await expectLater(
        repository.saveRssSources(changes),
        throwsFormatException,
      );
      final saved = await repository.rssSources();
      expect(saved, hasLength(maxDefinitions));
      expect(
        saved.every((row) => row.sourceName == _record['sourceName']),
        isTrue,
      );
      expect(
        saved.any((row) => row.sourceUrl == _record['sourceUrl']),
        isFalse,
      );
    },
  );
}
