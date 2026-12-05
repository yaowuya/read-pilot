import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/source_import.dart';
import 'package:read_pilot/domain/source_subscription.dart';
import 'package:read_pilot/services/global_text_rule_import.dart';
import 'package:read_pilot/services/rss_feed.dart';
import 'package:read_pilot/services/source_import_service.dart';
import 'package:read_pilot/services/source_runtime/source_transport.dart';
import 'package:read_pilot/services/source_subscription_loader.dart';
import 'package:sembast/sembast_memory.dart';

const _url = 'https://subscription.invalid/rules.json';
const _book = {
  'bookSourceUrl': 'https://books.invalid',
  'bookSourceName': '示例书源',
};
const _rss = {
  'sourceUrl': 'https://news.invalid/feed.xml',
  'sourceName': '示例 RSS',
};
const _rule = {'pattern': '广告', 'replacement': '', 'isRegex': false};

SourceSubscription _subscription(int type, {String url = _url}) =>
    SourceSubscription.fromJson({
      'id': 1,
      'name': '示例订阅',
      'url': url,
      'type': type,
      'customOrder': 0,
      'autoUpdate': true,
      'update': 0,
    });

http.Response _response(Object payload) => http.Response.bytes(
  utf8.encode(jsonEncode(payload)),
  200,
  headers: {'content-type': 'application/json'},
);

SourceSubscriptionLoader _loader(
  Future<http.Response> Function(http.Request) send,
) {
  final service = SourceImportService(client: MockClient(send));
  addTearDown(service.close);
  return SourceSubscriptionLoader(service);
}

Matcher _importError(SourceImportErrorKind kind) =>
    isA<SourceImportException>().having((error) => error.kind, 'kind', kind);

void main() {
  for (final type in [0, 3]) {
    test(
      'book subscription type $type uses the existing source preview',
      () async {
        final requests = <http.Request>[];
        final loader = _loader((request) async {
          requests.add(request);
          return _response([_book]);
        });

        final payload = await loader.prepare(_subscription(type));

        final preview = (payload as BookSourceSubscriptionPayload).preview;
        expect(preview.sources.single.name, '示例书源');
        expect(preview.provenance.requestedUri, Uri.parse(_url));
        expect(preview.provenance.kind, SourceImportKind.url);
        expect(requests.single.url, Uri.parse(_url));
        expect(requests.single.method, 'GET');
        expect(requests.single.headers, isEmpty);
      },
    );
  }

  for (final type in [1, 3]) {
    test('RSS subscription type $type accepts feed definitions', () async {
      final loader = _loader((_) async => _response(_rss));

      final payload = await loader.prepare(_subscription(type));

      expect(
        (payload as RssSourceSubscriptionPayload).sources.single.sourceUrl,
        _rss['sourceUrl'],
      );
    });
  }

  test(
    'fetched RSS rules survive confirmation and drive explicit reading',
    () async {
      final database = await databaseFactoryMemory.openDatabase(
        'rss-subscription-runtime',
      );
      addTearDown(database.close);
      final repository = AppRepository(database);
      const listUrl = 'https://stories.invalid/recent/';
      const articleUrl = 'https://stories.invalid/notes/entry';
      final requests = <String>[];
      final subscriptionLoader = _loader((request) async {
        requests.add(request.url.toString());
        return _response({
          'sourceUrl': listUrl,
          'sourceName': '测试故事订阅',
          'ruleArticles': '@CSS:article',
          'ruleTitle': '@CSS:a@text',
          'ruleLink': '@CSS:a@href',
          'ruleContent': '@CSS:main@text',
        });
      });
      final reader = RssFeedLoader(
        transport: SourceTransport(
          client: MockClient((request) async {
            final url = request.url.toString();
            requests.add(url);
            final html = switch (url) {
              listUrl => '<article><a href="/notes/entry">第一则故事</a></article>',
              articleUrl => '<main>正文段落</main>',
              _ => fail('Unexpected RSS request: $url'),
            };
            return http.Response(
              html,
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          }),
        ),
      );
      addTearDown(reader.close);

      final preview =
          await subscriptionLoader.prepare(_subscription(1))
              as RssSourceSubscriptionPayload;
      expect(await repository.rssSources(), isEmpty);
      await repository.saveRssSources(preview.sources);
      final saved = (await AppRepository(database).rssSources()).single;
      expect(requests, [_url]);

      final feed = await reader.loadSource(saved);
      final item = feed.items.single;
      expect(item.title, '第一则故事');
      expect(requests, [_url, listUrl]);
      expect(await reader.loadArticle(saved, item), '正文段落');
      expect(requests, [_url, listUrl, articleUrl]);
    },
  );

  for (final type in [2, 3]) {
    test(
      'replacement subscription type $type supplies the existing rule parser',
      () async {
        final loader = _loader((_) async => _response([_rule]));

        final payload = await loader.prepare(_subscription(type));

        final json = (payload as TextRuleSubscriptionPayload).json;
        expect(
          const GlobalTextRuleImporter().parse(json).rules.single.needle,
          '广告',
        );
      },
    );
  }

  test(
    'explicit type does not silently switch to a different importer',
    () async {
      final loader = _loader((_) async => _response(_rss));
      await expectLater(
        loader.prepare(_subscription(0)),
        throwsA(_importError(SourceImportErrorKind.invalidJson)),
      );
    },
  );

  test('automatic detection rejects unsupported documents', () async {
    final loader = _loader(
      (_) async => _response([
        {'themeName': '只支持规则'},
      ]),
    );
    await expectLater(
      loader.prepare(_subscription(3)),
      throwsA(_importError(SourceImportErrorKind.invalidJson)),
    );
  });

  test('automatic detection checks JSON depth before decoding', () async {
    final loader = _loader(
      (_) async => http.Response('${'[' * 65}0${']' * 65}', 200),
    );
    await expectLater(
      loader.prepare(_subscription(3)),
      throwsA(
        isA<SourceImportException>().having(
          (error) => error.message,
          'message',
          contains('64'),
        ),
      ),
    );
  });

  test('replacement downloads use the rule limit while streaming', () async {
    final loader = _loader(
      (_) async =>
          http.Response('x' * (GlobalTextRuleImporter.maxBytes + 1), 200),
    );
    await expectLater(
      loader.prepare(_subscription(2)),
      throwsA(_importError(SourceImportErrorKind.tooLarge)),
    );
  });

  test(
    'an invalid saved address is rejected before sending a request',
    () async {
      final loader = _loader((_) async => fail('must not send an invalid URL'));
      await expectLater(
        loader.prepare(_subscription(1, url: 'http://localhost/rss.json')),
        throwsA(_importError(SourceImportErrorKind.invalidUrl)),
      );
    },
  );
}
