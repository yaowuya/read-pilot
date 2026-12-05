import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/domain/rss_source_definition.dart';
import 'package:read_pilot/services/rss_feed.dart';
import 'package:read_pilot/services/source_runtime/source_transport.dart';

const _origin = 'https://fixture.invalid';

RssSourceDefinition _htmlSource([Map<String, Object?> overrides = const {}]) =>
    RssSourceDefinition.fromJson({
      'sourceUrl': '$_origin/catalog/index',
      'sourceName': 'Local Gazette',
      'sortUrl': '专题::section/list',
      'ruleArticles': '-@CSS:article',
      'ruleTitle': '@CSS:h2@text',
      'rulePubDate': '@CSS:time@datetime',
      'ruleDescription': '@CSS:p@html',
      'ruleLink': '@CSS:a@href',
      'ruleNextPage': '@CSS:a.next@href',
      'ruleContent': '@CSS:main@html',
      ...overrides,
    });

RssSourceDefinition _jsonSource([Map<String, Object?> overrides = const {}]) =>
    RssSourceDefinition.fromJson({
      'sourceUrl': '$_origin/index',
      'sourceName': 'Dated notices',
      'sortUrl': '新近::/notices?filter=all&&p={{ page }}\n存档::/archive',
      'ruleArticles': r'@json:$.notices[*]',
      'ruleTitle': r'$.title',
      'rulePubDate': r'$.date',
      'ruleDescription': r'$.summary',
      'ruleLink': r'$.address',
      'ruleNextPage': 'PAGE',
      ...overrides,
    });

http.Response _redirect(String location) =>
    http.Response('', 302, headers: {'location': location});

http.Response _notices(Iterable<int> numbers) => http.Response(
  jsonEncode({
    'notices': [
      for (final n in numbers)
        {
          'title': 'Notice $n',
          'date': '2026-12-03',
          'summary': 'Rock &amp; sand',
          'address': '/stories/$n?view=full#read',
        },
    ],
  }),
  200,
  headers: {'content-type': 'application/json'},
);

RssFeedLoader _loader(FutureOr<http.Response> Function(http.Request) handle) {
  final loader = RssFeedLoader(
    transport: SourceTransport(
      client: MockClient((request) async => handle(request)),
    ),
  );
  addTearDown(loader.close);
  return loader;
}

Matcher _formatMentions(String text) => throwsA(
  isA<FormatException>().having(
    (error) => error.message,
    'message',
    contains(text),
  ),
);

const _card = '<article><h2>Starlight</h2><a href="/sky">Read</a></article>';

void main() {
  test('the empty final numbered page ends pagination', () async {
    final source = _jsonSource();
    final calls = <Uri>[];
    final loader = _loader((request) {
      calls.add(request.url);
      return _notices(request.url.queryParameters['p'] == '1' ? [1] : []);
    });
    final first = await loader.loadSource(source);
    final last = await loader.loadSource(source, cursor: first.nextPage!);
    expect(last.items, isEmpty);
    expect(last.nextPage, isNull);
    expect(calls.map((uri) => uri.queryParameters['p']), ['1', '2']);
  });

  test('a link rule with no usable address reports an error', () async {
    final loader = _loader(
      (_) => http.Response(
        '<article><h2>Example</h2><a href="mailto:fixture@example.invalid">Link</a></article>',
        200,
      ),
    );
    await expectLater(
      loader.loadSource(_htmlSource()),
      _formatMentions('ruleLink'),
    );
  });

  test('standard Atom counts unique links before the item limit', () async {
    final xml = StringBuffer('<feed><title>Field Notes</title>');
    for (var i = 0; i <= RssFeed.maxItems; i++) {
      final href = i == 1 ? '$_origin/item/0#same' : '/item/$i';
      xml.write('<entry><title>Item $i</title><link href="$href"/></entry>');
    }
    xml.write('</feed>');
    final loader = _loader((_) => http.Response(xml.toString(), 200));
    final feed = await loader.load(Uri.parse('$_origin/atom'));
    expect(feed.items, hasLength(RssFeed.maxItems));
    expect(feed.items.last.title, 'Item ${RssFeed.maxItems}');
  });

  test(
    'standard Atom resolves a relative link from the response URL',
    () async {
      final loader = _loader((request) {
        if (request.url.path == '/entry') return _redirect('/xml/atom');
        return http.Response('''
        <feed><title>Field Notes</title>
          <entry><title>Night sky</title><link href="story?q=one#here"/>
            <updated>2026-12-05T09:30:00Z</updated></entry>
          <entry><title>Elsewhere</title><link href="https://outside.invalid/item"/></entry>
        </feed>
        ''', 200);
      });

      final feed = await loader.load(Uri.parse('$_origin/entry'));
      expect(feed.title, 'Field Notes');
      expect(feed.items.first.published, '2026-12-05T09:30:00Z');
      expect(feed.items.map((item) => item.link), [
        '$_origin/xml/story?q=one',
        '',
      ]);
    },
  );

  test(
    'a saved category can supply a standard RSS feed and its XML title',
    () async {
      final loader = _loader((request) {
        expect(request.url.toString(), '$_origin/catalog/rss.xml');
        return http.Response('''
        <rss><channel><title>From XML</title><item><title>Note</title>
          <pubDate>Sat, 5 Dec 2026 09:30:00 GMT</pubDate>
          <link>note</link></item></channel></rss>
        ''', 200);
      });
      final source = _htmlSource({
        'ruleArticles': ' ',
        'sortUrl': '资讯::rss.xml',
      });
      expect(source.usesRules, isFalse);
      final feed = await loader.loadSource(
        source,
        category: loader.categories(source).single,
      );
      expect(feed.title, 'From XML');
      expect(feed.items.single.published, 'Sat, 5 Dec 2026 09:30:00 GMT');
    },
  );

  test('reads reversed HTML items from the redirected category URL', () async {
    final requested = <String>[];
    final loader = _loader((request) {
      expect(request.method, 'GET');
      expect(request.headers, isNot(contains('cookie')));
      requested.add(request.url.toString());
      if (request.url.path == '/catalog/section/list') {
        return _redirect('../weekly/list.html?issue=7');
      }
      return http.Response('''
        <base href="https://outside.invalid/injected/">
        <article><h2>First</h2><a href="first">Read</a></article>
        <article><h2>External</h2><a href="//outside.invalid/story">Read</a></article>
        <article><h2>Malformed</h2><a href="javascript:alert(1)">Read</a></article>
        <article><h2>Comet &amp; Ink</h2>
          <time datetime="2026-12-05">Saturday</time>
          <p>Clear &amp; cold<img src="https://outside.invalid/pixel"></p>
          <a href="story?edition=2&amp;edition=1#photo">Read</a>
        </article>
        <a class="next" href="https://outside.invalid/next">More</a>
        ''', 200);
    });
    final source = _htmlSource();
    expect(source.usesRules, isTrue);
    final category = loader.categories(source).single;
    expect(category.title, '专题');
    expect(requested, isEmpty);
    final feed = await loader.loadSource(source, category: category);
    expect(feed.title, source.sourceName);
    expect(feed.items.map((item) => item.title), ['Comet & Ink', 'First']);
    expect(
      feed.items.first.link,
      '$_origin/catalog/weekly/story?edition=2&edition=1',
    );
    expect(feed.items.first.summary, 'Clear & cold');
    expect(feed.items.first.published, '2026-12-05');
    expect(feed.nextPage, isNull);
    expect(requested, [
      '$_origin/catalog/section/list',
      '$_origin/catalog/weekly/list.html?issue=7',
    ]);
  });

  test(
    'numeric category pagination returns unique JSON articles up to 100',
    () async {
      final requested = <String>[];
      final loader = _loader((request) {
        requested.add(request.url.toString());
        return request.url.queryParameters['p'] == '1'
            ? _notices(Iterable.generate(60))
            : _notices([0, 10, ...Iterable.generate(80, (i) => i + 60)]);
      });
      final source = _jsonSource();
      final categories = loader.categories(source);
      expect(categories.map((category) => category.title), ['新近', '存档']);
      final first = await loader.loadSource(source, category: categories.first);
      expect(first.items, hasLength(60));
      expect(first.items.first.summary, 'Rock & sand');
      expect(first.items.first.published, '2026-12-03');
      expect(first.items.first.link, '$_origin/stories/0?view=full');
      final next = await loader.loadSource(
        source,
        category: categories.first,
        cursor: first.nextPage!,
      );
      expect(
        next.items.map((item) => item.title),
        List.generate(40, (i) => 'Notice ${i + 60}'),
      );
      expect(next.nextPage, isNull);
      expect(requested, [
        '$_origin/notices?filter=all&&p=1',
        '$_origin/notices?filter=all&&p=2',
      ]);
    },
  );

  test(
    'a pagination session stops after ten pages even when items repeat',
    () async {
      final requested = <int>[];
      final loader = _loader((request) {
        requested.add(int.parse(request.url.queryParameters['p']!));
        return _notices([1, 1]);
      });
      final source = _jsonSource();
      final category = loader.categories(source).first;
      RssPageCursor? cursor;
      for (var page = 1; page <= 10; page++) {
        final feed = await loader.loadSource(
          source,
          category: category,
          cursor: cursor,
        );
        expect(feed.items, hasLength(page == 1 ? 1 : 0));
        cursor = feed.nextPage;
        expect(cursor == null, page == 10);
      }
      expect(requested, List.generate(10, (i) => i + 1));
    },
  );

  test(
    'stops selector pagination when a request redirects to a visited page',
    () async {
      final requested = <String>[];
      final loader = _loader((request) {
        requested.add(request.url.path);
        if (request.url.path == '/next') return _redirect('/edition#again');
        if (request.url.path == '/catalog/section/list') {
          return _redirect('/edition');
        }
        return http.Response(
          '$_card<a class="next" href="/next">Next</a>',
          200,
        );
      });
      final source = _htmlSource();
      final category = loader.categories(source).single;
      final first = await loader.loadSource(source, category: category);
      final next = await loader.loadSource(
        source,
        category: category,
        cursor: first.nextPage!,
      );
      expect(next.items, isEmpty);
      expect(next.nextPage, isNull);
      expect(requested, [
        '/catalog/section/list',
        '/edition',
        '/next',
        '/edition',
      ]);
    },
  );

  test(
    'stops selector pagination before requesting a visited address',
    () async {
      final requested = <String>[];
      final loader = _loader((request) {
        requested.add(request.url.path);
        if (request.url.path == '/catalog/section/list') {
          return _redirect('/edition');
        }
        return http.Response(
          '$_card<a class="next" href="/catalog/section/list#repeat">Next</a>',
          200,
        );
      });
      final source = _htmlSource();
      final feed = await loader.loadSource(
        source,
        category: loader.categories(source).single,
      );
      expect(feed.items.single.title, 'Starlight');
      expect(feed.nextPage, isNull);
      expect(requested, ['/catalog/section/list', '/edition']);
    },
  );

  test(
    'a category and cursor are bound to their initiating source and category',
    () async {
      var requests = 0;
      final loader = _loader((_) {
        requests++;
        return _notices([1]);
      });
      final source = _jsonSource();
      final foreign = _jsonSource();
      final categories = loader.categories(source);
      final first = await loader.loadSource(source, category: categories.first);
      final cursor = first.nextPage!;
      await expectLater(
        loader.loadSource(foreign, category: categories.first),
        _formatMentions('分类'),
      );
      await expectLater(
        loader.loadSource(
          foreign,
          category: loader.categories(foreign).first,
          cursor: cursor,
        ),
        _formatMentions('分页'),
      );
      await expectLater(
        loader.loadSource(source, category: categories.last, cursor: cursor),
        _formatMentions('分页'),
      );
      expect(requests, 1);
      await loader.loadSource(
        source,
        category: loader.categories(source).first,
        cursor: cursor,
      );
      await expectLater(
        loader.loadSource(source, category: categories.first, cursor: cursor),
        _formatMentions('分页'),
      );
      expect(requests, 2);
    },
  );

  test(
    'malformed or unsupported category declarations fail without a fallback request',
    () async {
      final loader = _loader(
        (request) => fail('Unexpected fetch of ${request.url}'),
      );
      for (final sortUrl in [
        'Broken',
        '::/path',
        'Missing::',
        'Other::https://outside.invalid/list',
        'Other port::https://fixture.invalid:8443/list',
        'Options::/list,{"method":"POST"}',
        'Variable::/list/{{ next }}',
        'Script::@js:return "/list"',
      ]) {
        final source = _htmlSource({'sortUrl': sortUrl});
        expect(
          () => loader.categories(source),
          _formatMentions('分类'),
          reason: sortUrl,
        );
        await expectLater(
          loader.loadSource(source),
          _formatMentions('分类'),
          reason: sortUrl,
        );
      }
    },
  );

  test('a category template cannot change the origin between pages', () async {
    final loader = _loader(
      (request) => fail('Unexpected fetch of ${request.url}'),
    );
    final source = _htmlSource({
      'sourceUrl': 'https://fixture1.invalid/index',
      'sortUrl': 'News::https://fixture{{page}}.invalid/list',
      'ruleNextPage': 'PAGE',
    });
    expect(() => loader.categories(source), _formatMentions('分类'));
    await expectLater(loader.loadSource(source), _formatMentions('分类'));
  });

  test(
    'unsupported and missing required rules fail visibly before fetching',
    () async {
      final loader = _loader(
        (request) => fail('Unexpected fetch of ${request.url}'),
      );
      for (final (field, value) in [
        ('ruleArticles', '<js>hidden</js>'),
        ('ruleTitle', ''),
        ('ruleTitle', '@CSS:h2@text##(a+)+##'),
        ('ruleLink', r'/article/{{$.id}}'),
        ('ruleDescription', 'p@text@js:result'),
        ('ruleNextPage', '@webjs:location'),
      ]) {
        await expectLater(
          loader.loadSource(_htmlSource({field: value})),
          _formatMentions(field),
        );
      }
    },
  );

  test(
    'required selectors that cannot select rows or extract titles report the rule',
    () async {
      final loader = _loader((_) => http.Response(_card, 200));
      await expectLater(
        loader.loadSource(_htmlSource({'ruleArticles': '@CSS:['})),
        _formatMentions('ruleArticles'),
      );
      await expectLater(
        loader.loadSource(_htmlSource({'ruleTitle': '@CSS:h4'})),
        _formatMentions('ruleTitle'),
      );
    },
  );

  test(
    'fetches article content only through the selected link as plain text',
    () async {
      final requested = <String>[];
      final loader = _loader((request) {
        requested.add(request.url.path);
        if (request.url.path == '/catalog/section/list') {
          return http.Response(_card, 200);
        }
        expect(request.url.path, '/sky');
        return http.Response('''
        <main><p>Orbit &amp; tide</p><p>Visible <a href="https://outside.invalid">notes</a></p>
        <script>Hidden script</script><style>Hidden style</style>
        <img src="https://outside.invalid/beacon"></main>
        ''', 200);
      });
      final source = _htmlSource();
      final feed = await loader.loadSource(
        source,
        category: loader.categories(source).single,
      );
      expect(requested, ['/catalog/section/list']);
      expect(
        await loader.loadArticle(source, feed.items.single),
        'Orbit & tide Visible notes',
      );
      expect(requested, ['/catalog/section/list', '/sky']);
    },
  );

  test(
    'rejects off-origin article links and blocks off-origin redirects',
    () async {
      final requested = <String>[];
      final loader = _loader((request) {
        requested.add(request.url.toString());
        return _redirect('https://outside.invalid/redirect');
      });
      final source = _htmlSource();
      await expectLater(
        loader.loadArticle(
          source,
          const RssItem(
            title: 'Off-site',
            link: 'https://outside.invalid/story',
            summary: '',
          ),
        ),
        throwsFormatException,
      );
      expect(requested, isEmpty);
      await expectLater(
        loader.loadArticle(
          source,
          const RssItem(title: 'On-site', link: '$_origin/story', summary: ''),
        ),
        throwsA(
          isA<SourceTransportException>().having(
            (error) => error.kind,
            'kind',
            SourceTransportErrorKind.originDenied,
          ),
        ),
      );
      expect(requested, ['$_origin/story']);
    },
  );

  test(
    'rejects excessive parser depth in HTML and JSON rule responses',
    () async {
      final loader = _loader(
        (request) => http.Response(
          request.url.path == '/notices'
              ? '${'[' * 65}0${']' * 65}'
              : '${'<div>' * 140}$_card${'</div>' * 140}',
          200,
        ),
      );
      await expectLater(
        loader.loadSource(_jsonSource()),
        _formatMentions('JSON'),
      );
      await expectLater(
        loader.loadSource(_htmlSource()),
        _formatMentions('HTML'),
      );
    },
  );

  test('a cancelled page can be retried with the same cursor', () async {
    final waiting = Completer<void>();
    final stalled = Completer<http.Response>();
    var attempts = 0;
    final loader = _loader((request) {
      if (request.url.queryParameters['p'] == '1') return _notices([1]);
      if (++attempts > 1) return _notices([1, 2]);
      waiting.complete();
      return stalled.future;
    });
    final source = _jsonSource();
    final category = loader.categories(source).first;
    final first = await loader.loadSource(source, category: category);
    final cursor = first.nextPage!;
    final cancel = Completer<void>();
    final page = loader.loadSource(
      source,
      category: category,
      cursor: cursor,
      abortTrigger: cancel.future,
    );
    await waiting.future;
    await expectLater(
      loader.loadSource(source, category: category, cursor: cursor),
      _formatMentions('分页'),
    );
    final cancelled = expectLater(
      page,
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.cancelled,
        ),
      ),
    );
    cancel.complete();
    await cancelled;
    stalled.complete(_notices([99]));
    final retried = await loader.loadSource(
      source,
      category: category,
      cursor: cursor,
    );
    expect(retried.items.single.title, 'Notice 2');
  });
}
