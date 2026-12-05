import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/source_capability.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_importer.dart';
import 'package:read_pilot/services/source_runtime/script_runtime.dart';
import 'package:read_pilot/services/source_runtime/source_transport.dart';

Map<String, dynamic> sourceJson({
  String origin = 'https://books.example',
  String searchUrl = '/search?q={{key}}&page={{page}}',
}) => {
  'bookSourceUrl': origin,
  'bookSourceName': '测试公版书源',
  'bookSourceType': 0,
  'enabled': true,
  'searchUrl': searchUrl,
  'ruleSearch': {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'author': '@CSS:.author@text',
    'bookUrl': '@CSS:a@href',
  },
  'ruleBookInfo': {
    'name': '@CSS:h1@text',
    'author': '@CSS:#info a@text',
    'intro': '@CSS:.intro@text',
    'tocUrl': '@CSS:.toc@href',
    'canReName': 'true',
  },
  'ruleToc': {
    'chapterList': '@CSS:#chapters a',
    'chapterName': '@text',
    'chapterUrl': '@href',
  },
  'ruleContent': {'content': '@CSS:article@html'},
};

Book bookResult({String url = 'https://books.example/book/1'}) => Book(
  id: 'book-1',
  title: '测试书',
  author: '作者',
  description: '',
  category: '测试',
  coverStyle: 0,
  sourceLabel: '测试公版书源',
  sourceId: 'https://books.example',
  url: url,
  addedAt: DateTime.utc(2026),
);

class _EngineScriptRuntime extends SandboxedScriptRuntime {
  String? script;
  String? library;
  Map<String, Object?>? globals;
  Object? result;

  @override
  Future<Object?> evaluate(
    String script, {
    Map<String, Object?> globals = const {},
    String library = '',
  }) async {
    this.script = script;
    this.library = library;
    this.globals = globals;
    return result;
  }
}

void main() {
  final importer = SourceImporter();

  test('accepts an empty review-rule array while preserving raw JSON', () {
    final raw = sourceJson()..['ruleReview'] = <dynamic>[];
    final source = importer.parse(jsonEncode(raw)).single;
    expect(source.toJson()['ruleReview'], isEmpty);
    expect(source.searchUrl, isNotEmpty);
    expect(
      () => importer.parse(jsonEncode(sourceJson()..['ruleReview'] = ['rule'])),
      throwsFormatException,
    );
  });

  test('imports JSON arrays and JSON-encoded nested rules', () {
    final raw = sourceJson();
    raw['ruleSearch'] = jsonEncode(raw['ruleSearch']);
    final sources = importer.parse(jsonEncode([raw]));
    expect(sources.single.name, '测试公版书源');
    expect(sources.single.searchRules['name'], '@CSS:a@text');
    expect(sources.single.enabled, isTrue);
  });

  test(
    'accepts executable fields as format and reports runtime requirements',
    () {
      final raw = sourceJson()..['jsLib'] = 'java.get("private")';
      final source = importer.parse(jsonEncode(raw)).single;

      expect(source.toJson()['jsLib'], raw['jsLib']);
      expect(
        source.requiredCapabilities,
        contains(SourceCapability.javascript),
      );
      expect(
        source
            .capabilitiesFor(SourceRuntimeProfile.nativeCore)
            .runtimeImplemented,
        isFalse,
      );
    },
  );

  test('accepts advanced rule syntax without claiming it is implemented', () {
    final cases = <(String, String, SourceCapability)>[
      ('@js:1+1', 'ruleSearch.name', SourceCapability.javascript),
      ('{{java.get()}}', 'ruleSearch.name', SourceCapability.javascript),
      ('@XPath://a', 'ruleSearch.name', SourceCapability.xpath),
      ('@Json:\$.books[*]', 'ruleSearch.name', SourceCapability.jsonPath),
      ('@CSS:a@text##x##y', 'ruleSearch.name', SourceCapability.regex),
    ];
    for (final (rule, path, capability) in cases) {
      final raw = sourceJson();
      (raw['ruleSearch'] as Map)['name'] = rule;
      final source = importer.parse(jsonEncode(raw)).single;
      expect(source.requiredCapabilities, contains(capability), reason: rule);
      expect(
        source
            .capabilitiesFor(SourceRuntimeProfile.nativeCore)
            .diagnostics
            .map((item) => item.path),
        contains(path),
        reason: rule,
      );
    }

    final raw = sourceJson()..['searchUrl'] = '/s?q={{key.toUpperCase()}}';
    final source = importer.parse(jsonEncode(raw)).single;
    expect(source.requiredCapabilities, contains(SourceCapability.javascript));
  });

  test('preserves advanced workflow fields and reports their capabilities', () {
    final raw = sourceJson();
    (raw['ruleContent'] as Map)
      ..['nextContentUrl'] = '@CSS:a@href'
      ..['webJs'] = 'document.body.innerHTML'
      ..['replaceRegex'] = '广告##';

    final source = importer.parse(jsonEncode(raw)).single;
    expect(
      source.requiredCapabilities,
      containsAll({
        SourceCapability.contentPagination,
        SourceCapability.javascript,
        SourceCapability.regex,
      }),
    );
    expect(
      (source.toJson()['ruleContent'] as Map)['nextContentUrl'],
      '@CSS:a@href',
    );
  });

  test('rejects invalid source types and unsafe URL schemes', () {
    for (final origin in [
      'file:///etc/passwd',
      'javascript:alert(1)',
      'data:text/plain,test',
    ]) {
      final raw = sourceJson()..['bookSourceUrl'] = origin;
      expect(() => importer.parse(jsonEncode(raw)), throwsFormatException);
    }
    for (final type in [-1, 5, '2']) {
      expect(
        () =>
            importer.parse(jsonEncode(sourceJson()..['bookSourceType'] = type)),
        throwsFormatException,
      );
    }
    final imageSource = importer
        .parse(jsonEncode(sourceJson()..['bookSourceType'] = 2))
        .single;
    expect(imageSource.requiredCapabilities, contains(SourceCapability.image));
    expect(() => importer.parse('{}'), throwsFormatException);
    expect(() => importer.parse('[]'), throwsFormatException);
  });

  test('reports missing required workflow rules before HTTP', () async {
    final searchRaw = sourceJson();
    (searchRaw['ruleSearch'] as Map).remove('bookList');
    final contentRaw = sourceJson()..['ruleContent'] = <String, dynamic>{};
    final searchSource = importer.parse(jsonEncode(searchRaw)).single;
    final contentSource = importer.parse(jsonEncode(contentRaw)).single;
    final engine = SourceEngine(
      client: MockClient((_) async => fail('must not request')),
    );
    addTearDown(engine.close);

    await expectLater(
      engine.search(searchSource, '测试'),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          contains('ruleSearch.bookList'),
        ),
      ),
    );
    await expectLater(
      engine.loadChapter(
        contentSource,
        Chapter(
          id: 'c',
          title: 'Chapter',
          url: 'https://books.example/chapter/1',
        ),
      ),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          contains('ruleContent.content'),
        ),
      ),
    );
  });

  test('preserves unknown descriptive metadata for export', () {
    final raw = sourceJson()..['bookSourceComment'] = '由用户授权使用的公版来源';
    expect(
      importer.parse(jsonEncode(raw)).single.toJson()['bookSourceComment'],
      raw['bookSourceComment'],
    );
  });

  test(
    'checkKeyWord keeps only titles that contain the search keyword',
    () async {
      final engine = SourceEngine(
        client: MockClient(
          (_) async => http.Response(
            '<div class="book"><a href="/book/1">词甲</a></div>'
            '<div class="book"><a href="/book/2">其他</a></div>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      addTearDown(engine.close);
      final raw = sourceJson()..['checkKeyWord'] = '1';
      final source = importer.parse(jsonEncode(raw)).single;

      final books = await engine.search(source, '词');

      expect([for (final book in books) book.title], ['词甲']);
    },
  );

  test('searches every URL in a searchUrl array and merges hits', () async {
    final engine = SourceEngine(
      client: MockClient((request) async {
        final title = request.url.path == '/one' ? '甲书' : '乙书';
        final href = request.url.path == '/one' ? '/book/1' : '/book/2';
        return http.Response(
          '<div class="book"><a href="$href">$title</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['searchUrl'] = ['/one?q={{key}}', '/two?q={{key}}'];
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect([for (final book in books) book.title], ['甲书', '乙书']);
  });

  test('a nested search cannot overwrite the active catalog variable', () async {
    final catalogRaw = sourceJson();
    (catalogRaw['ruleBookInfo'] as Map)['name'] =
        '@put:{"group":"@CSS:.group@text"}@CSS:h1@text';
    (catalogRaw['ruleToc'] as Map)['chapterList'] =
        '@CSS:#chapters .@get:{group} a';
    final catalogSource = importer.parse(jsonEncode(catalogRaw)).single;
    final searchRaw = sourceJson(origin: 'https://other.example');
    (searchRaw['ruleSearch'] as Map)
      ..['bookList'] = '@put:{"group":"archive"}@CSS:.book'
      ..['bookUrl'] = '@CSS:a[data-group="@get:{group}"]@href';
    final searchSource = importer.parse(jsonEncode(searchRaw)).single;

    late final SourceEngine engine;
    engine = SourceEngine(
      client: MockClient((request) async {
        final String body;
        switch ((request.url.host, request.url.path)) {
          case ('books.example', '/book/1'):
            body =
                '<h1>Catalog</h1><span class="group">active</span>'
                '<a class="toc" href="/catalog">Chapters</a>';
          case ('books.example', '/catalog'):
            final found = await engine.search(searchSource, 'Nested');
            expect(found.single.url, 'https://other.example/book/2');
            body =
                '<div id="chapters">'
                '<div class="active"><a href="/correct">Correct chapter</a></div>'
                '<div class="archive"><a href="/wrong">Wrong chapter</a></div>'
                '</div>';
          case ('other.example', '/search'):
            body =
                '<div class="book">'
                '<a data-group="archive" href="/book/2">Nested book</a></div>';
          default:
            fail('Unexpected mock request ${request.url}');
        }
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);

    final book = await engine.loadBook(catalogSource, bookResult());

    expect(book.chapters.single.url, 'https://books.example/correct');
  });

  test(
    'substitutes source variables without overriding the search key',
    () async {
      late http.Request captured;
      final engine = SourceEngine(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            '<div class="book"><a href="/book/1">变量书</a></div>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      addTearDown(engine.close);
      final raw = sourceJson(searchUrl: '/{{site}}/search?q={{key}}')
        ..['variable'] = {'site': 'novels', 'key': '不应覆盖'};
      final source = importer.parse(jsonEncode(raw)).single;

      final books = await engine.search(source, '词');

      expect(books.single.title, '变量书');
      expect(captured.url.path, '/novels/search');
      expect(captured.url.query, 'q=%E8%AF%8D');
      expect(source.sourceVariables, {'site': 'novels'});
    },
  );

  test('evaluates a pure search URL expression before planning', () async {
    late http.Request captured;
    final scripts = _EngineScriptRuntime()..result = '词x';
    final engine = SourceEngine(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '<div class="book"><a href="/book/1">表达式</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final source = importer
        .parse(jsonEncode(sourceJson(searchUrl: '/search?q={{key + "x"}}')))
        .single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '表达式');
    expect(captured.url.query, 'q=%E8%AF%8Dx');
    expect(scripts.script, 'key + "x"');
  });

  test('a host-bridge search expression does not send a request', () async {
    var requested = false;
    final engine = SourceEngine(
      client: MockClient((_) async {
        requested = true;
        return http.Response('', 500);
      }),
    );
    addTearDown(engine.close);
    final source = importer
        .parse(jsonEncode(sourceJson(searchUrl: '/search?q={{java.get("k")}}')))
        .single;

    await expectLater(
      engine.search(source, '词'),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          contains('宿主接口'),
        ),
      ),
    );
    expect(requested, isFalse);
  });

  test('evaluates a script-wrapped search request before planning', () async {
    late http.Request captured;
    final scripts = _EngineScriptRuntime()
      ..result = '/search,{"method":"POST","body":{"q":"测试词","page":"3"}}';
    final engine = SourceEngine(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '<div class="book"><a href="/book/1">脚本搜索结果</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final source = importer
        .parse(
          jsonEncode(
            sourceJson(
              searchUrl:
                  '<js>"/search?q=" + encodeURIComponent(key) + "&page=" + page</js>',
            ),
          ),
        )
        .single;

    final books = await engine.search(source, '测试词', page: 3);

    expect(books.single.title, '脚本搜索结果');
    expect(captured.method, 'POST');
    expect(captured.body, 'q=%E6%B5%8B%E8%AF%95%E8%AF%8D&page=3');
    expect(scripts.script, contains('encodeURIComponent(key)'));
    expect(scripts.library, '');
    expect(scripts.globals, {'key': '测试词', 'page': 3, 'baseUrl': source.id});
  });

  test('evaluates a pure @js search URL before planning', () async {
    late http.Request captured;
    final scripts = _EngineScriptRuntime()..result = '/search,{"method":"GET"}';
    final engine = SourceEngine(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '<div class="book"><a href="/book/1">地址脚本</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final source = importer
        .parse(jsonEncode(sourceJson(searchUrl: '@js:baseUrl + "/search"')))
        .single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '地址脚本');
    expect(captured.method, 'GET');
    expect(scripts.script, 'baseUrl + "/search"');

    final bridged = importer
        .parse(jsonEncode(sourceJson(searchUrl: '@js:java.ajax("/search")')))
        .single;
    await expectLater(
      engine.search(bridged, '词'),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          '书源请求脚本需要宿主接口，沙箱不能执行。',
        ),
      ),
    );
  });

  test('prepends a pure jsLib and leaves a host-bridge library out', () async {
    final scripts = _EngineScriptRuntime()..result = '/search,{"method":"GET"}';
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1">库搜索</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    const library = 'function helper() { return "/search"; }';
    final pure = importer
        .parse(
          jsonEncode(
            sourceJson(searchUrl: '<js>helper()</js>')..['jsLib'] = library,
          ),
        )
        .single;
    await engine.search(pure, '词');
    expect(scripts.library, library);

    final bridged = importer
        .parse(
          jsonEncode(
            sourceJson(searchUrl: '<js>"/search"</js>')
              ..['jsLib'] = 'java.get("private")',
          ),
        )
        .single;
    await engine.search(bridged, '词');
    expect(scripts.library, '');
    expect(pure.sandboxedJsLib, library);
    expect(bridged.sandboxedJsLib, isEmpty);
  });

  test('a bookList script may return JSON rows', () async {
    final body = '{"list":[{"name":"甲","url":"/book/1"}]}';
    final scripts = _EngineScriptRuntime()
      ..result = '[{"name":"甲","url":"/book/1"}]';
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          body,
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleSearch'] as Map)
      ..['bookList'] = '@js:JSON.stringify(JSON.parse(result).list)'
      ..['name'] = r'$.name'
      ..['bookUrl'] = r'$.url';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '甲');
    expect(books.single.url, 'https://books.example/book/1');
    expect(scripts.globals?['result'], body);
  });

  test('a search URL with several lines merges the rows', () async {
    final engine = SourceEngine(
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/missing') {
          return http.Response(
            'missing',
            404,
            headers: {'content-type': 'text/plain; charset=utf-8'},
          );
        }
        final title = path == '/search-b' ? '乙' : '甲';
        final href = path == '/search-b' ? '/book/b' : '/book/a';
        return http.Response(
          '<div class="book"><a href="$href">$title</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['searchUrl'] =
          '/missing?q={{key}}\n/search-a?q={{key}}\n/search-b?q={{key}}';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.map((book) => book.title), ['甲', '乙']);
  });

  test('a pure explore script becomes categories', () async {
    final scripts = _EngineScriptRuntime()..result = '热门::/hot\n完结::/end';
    final engine = SourceEngine(
      client: MockClient((_) async => http.Response('', 200)),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final pure = importer
        .parse(jsonEncode(sourceJson()..['exploreUrl'] = '@js:"热门::/hot"'))
        .single;

    final kinds = await engine.resolveExploreKinds(pure);

    expect(kinds.unsupportedReason, isNull);
    expect(kinds.loadableKinds.map((kind) => kind.title), ['热门', '完结']);
    expect(scripts.script, '"热门::/hot"');

    final blocked = _EngineScriptRuntime();
    final blockedEngine = SourceEngine(
      client: MockClient((_) async => http.Response('', 200)),
      scriptRuntime: blocked,
    );
    addTearDown(blockedEngine.close);
    final bridged = importer
        .parse(
          jsonEncode(sourceJson()..['exploreUrl'] = '@js:java.get("cookie")'),
        )
        .single;
    final refused = await blockedEngine.resolveExploreKinds(bridged);
    expect(refused.unsupportedReason, isNotNull);
    expect(blocked.script, isNull);
  });

  test('comment lines in a search URL are not requested', () async {
    var calls = 0;
    final engine = SourceEngine(
      client: MockClient((_) async {
        calls++;
        return http.Response(
          '<div class="book"><a href="/book/1">甲</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['searchUrl'] = '// 备用地址\n# 也是说明\n/search?q={{key}}';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '甲');
    expect(calls, 1);
  });

  test('an empty paid chapter says it will not be unlocked', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<p>没有正文规则能命中的页面</p>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final chapter = Chapter(
      id: 'paid',
      title: '付费章',
      url: 'https://books.example/chapter/1',
      vip: true,
    );

    await expectLater(
      engine.loadChapter(source, chapter),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          '这一章标记为付费，当前不会解锁。',
        ),
      ),
    );
  });

  test('search lastChapter becomes the book latest chapter', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1">书名</a>'
          '<span class="author">作者</span>'
          '<span class="last">第100章  完结</span></div>'
          '<div class="book"><a href="/book/2">另一本</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleSearch'] as Map)['lastChapter'] = '@CSS:.last@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '书');

    expect(books.first.latestChapter, '第100章 完结');
    expect(books.first.toJson()['latestChapter'], '第100章 完结');
    expect(Book.fromJson(books.first.toJson()).latestChapter, '第100章 完结');
    expect(books.last.latestChapter, isEmpty);
    expect(books.last.toJson().containsKey('latestChapter'), isFalse);
  });

  test('book info lastChapter replaces the previous title', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><span class="last">详情最新章</span>'
          '<div id="chapters"><a href="/chapter/1">第一章</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)
      ..['tocUrl'] = ''
      ..['lastChapter'] = '@CSS:.last@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final kept = await engine.loadBook(
      source,
      bookResult().copyWith(latestChapter: '搜索里的章节'),
    );
    expect(kept.latestChapter, '详情最新章');
    expect(kept.displayedLatestChapter, '第一章');

    final rawWithout = sourceJson();
    (rawWithout['ruleBookInfo'] as Map)['tocUrl'] = '';
    final untouched = importer.parse(jsonEncode(rawWithout)).single;
    final preserved = await engine.loadBook(
      untouched,
      bookResult().copyWith(latestChapter: '搜索里的章节'),
    );
    expect(preserved.latestChapter, '搜索里的章节');
  });

  test('book info init limits later fields to that scope', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>站名</h1><span class="author">站长</span>'
          '<div id="info"><h1>真正的书名</h1>'
          '<span class="author">作者甲</span>'
          '<span class="kind">玄幻</span></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)
      ..['init'] = '@CSS:#info'
      ..['kind'] = '@CSS:.kind@text'
      ..['author'] = '@CSS:.author@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.refreshBookInfo(source, bookResult());

    expect(book.title, '真正的书名');
    expect(book.author, '作者甲');
    expect(book.category, '玄幻');
  });

  test(
    'book info init that matches nothing keeps the previous title',
    () async {
      final engine = SourceEngine(
        client: MockClient(
          (_) async => http.Response(
            '<h1>站名</h1>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      addTearDown(engine.close);
      final raw = sourceJson();
      (raw['ruleBookInfo'] as Map)['init'] = '@CSS:#absent';
      final source = importer.parse(jsonEncode(raw)).single;

      final book = await engine.refreshBookInfo(source, bookResult());

      expect(book.title, '测试书');
    },
  );

  test('a host-bridge book info init does not change the page scope', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>站名</h1><div id="info"><h1>真正的书名</h1></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['init'] = '@js:java.getInfo()';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.refreshBookInfo(source, bookResult());

    expect(book.title, '站名');
  });

  test('search wordCount formats a number and keeps a label', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1">甲</a><span class="words">15000</span></div>'
          '<div class="book"><a href="/book/2">乙</a><span class="words">约12万</span></div>'
          '<div class="book"><a href="/book/3">丙</a><span class="words">10000</span></div>'
          '<div class="book"><a href="/book/4">丁</a><span class="words">0</span></div>'
          '<div class="book"><a href="/book/5">戊</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleSearch'] as Map)['wordCount'] = '@CSS:.words@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '书');

    expect(books.map((book) => book.wordCount), [
      '1.5万字',
      '约12万',
      '10000字',
      '',
      '',
    ]);
    expect(books.first.toJson()['wordCount'], '1.5万字');
    expect(Book.fromJson(books.first.toJson()).wordCount, '1.5万字');
    expect(books.last.toJson().containsKey('wordCount'), isFalse);
  });

  test('book info wordCount replaces a previous label', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><span class="words">9999</span>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['wordCount'] = '@CSS:.words@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final updated = await engine.refreshBookInfo(
      source,
      bookResult().copyWith(wordCount: '旧字数'),
    );
    expect(updated.wordCount, '9999字');

    final untouched = importer.parse(jsonEncode(sourceJson())).single;
    final preserved = await engine.refreshBookInfo(
      untouched,
      bookResult().copyWith(wordCount: '旧字数'),
    );
    expect(preserved.wordCount, '旧字数');
  });

  test('detail name stays when the source does not allow rename', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>详情书名</h1><div id="info"><a>详情作者</a></div>'
          '<div id="chapters"><a href="/chapter/1">第一章</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)
      ..remove('canReName')
      ..['tocUrl'] = '';
    final source = importer.parse(jsonEncode(raw)).single;

    final kept = await engine.loadBook(source, bookResult());
    expect(kept.title, '测试书');
    expect(kept.author, '作者');

    final filled = await engine.loadBook(
      source,
      bookResult().copyWith(title: '', author: '作者未提供'),
    );
    expect(filled.title, '详情书名');
    expect(filled.author, '详情作者');
  });

  test('detail name replaces the search name when canReName is set', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>详情书名</h1><div id="info"><a>详情作者</a></div>'
          '<p class="intro">详情简介</p>'
          '<div id="chapters"><a href="/chapter/1">第一章</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());
    expect(book.title, '详情书名');
    expect(book.author, '详情作者');
    expect(book.description, '详情简介');

    final refreshed = await engine.refreshBookInfo(
      source,
      bookResult(),
      canReName: false,
    );
    expect(refreshed.title, '测试书');
    expect(refreshed.author, '作者');
    expect(refreshed.description, '详情简介');
  });

  test('search updateTime becomes the book update label', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1">甲</a><span class="time">3小时前</span></div>'
          '<div class="book"><a href="/book/2">乙</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleSearch'] as Map)['updateTime'] = '@CSS:.time@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '书');

    expect(books.map((book) => book.updatedAt), ['3小时前', '']);
    expect(books.first.toJson()['updatedAt'], '3小时前');
    expect(Book.fromJson(books.first.toJson()).updatedAt, '3小时前');
    expect(books.last.toJson().containsKey('updatedAt'), isFalse);
  });

  test('book info updateTime replaces a previous label', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><span class="time">刚刚</span>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['updateTime'] = '@CSS:.time@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final updated = await engine.refreshBookInfo(
      source,
      bookResult().copyWith(updatedAt: '昨天'),
    );
    expect(updated.updatedAt, '刚刚');

    final untouched = importer.parse(jsonEncode(sourceJson())).single;
    final preserved = await engine.refreshBookInfo(
      untouched,
      bookResult().copyWith(updatedAt: '昨天'),
    );
    expect(preserved.updatedAt, '昨天');
  });

  test('subContent appends a text note from the chapter page', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<article><p>正文</p></article><p class="note">作者说</p>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['subContent'] = '@CSS:.note@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final chapter = await engine.loadChapter(
      source,
      Chapter(
        id: 'chapter-1',
        title: '第一章',
        url: 'https://books.example/chapter/1',
      ),
    );

    expect(chapter.paragraphs, ['正文', '作者说']);
  });

  test('subContent appends extra text and a same-origin note', () async {
    final requested = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url.toString());
        final body = request.url.path == '/note.txt'
            ? '附注一行'
            : '<article><p>正文</p></article>'
                  '<p class="note">https://books.example/note.txt</p>';
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['subContent'] = '@CSS:.note@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final chapter = await engine.loadChapter(
      source,
      Chapter(
        id: 'chapter-1',
        title: '第一章',
        url: 'https://books.example/chapter/1',
      ),
    );

    expect(chapter.paragraphs, ['正文', '附注一行']);
    expect(requested, contains('https://books.example/note.txt'));
  });

  test('subContent drops another host and a host-bridge rule', () async {
    final requested = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url.origin);
        return http.Response(
          '<article><p>正文</p></article>'
          '<p class="note">https://evil.example/note.txt</p>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['subContent'] = '@CSS:.note@text';
    final source = importer.parse(jsonEncode(raw)).single;
    final chapter = Chapter(
      id: 'chapter-1',
      title: '第一章',
      url: 'https://books.example/chapter/1',
    );

    final dropped = await engine.loadChapter(source, chapter);
    expect(dropped.paragraphs, ['正文']);
    expect(requested, ['https://books.example']);

    final bridged = importer
        .parse(
          jsonEncode(
            sourceJson()
              ..['ruleContent'] = {
                'content': '@CSS:article@html',
                'subContent': '@js:java.getNote()',
              },
          ),
        )
        .single;
    final plain = await engine.loadChapter(bridged, chapter);
    expect(plain.paragraphs, ['正文']);
    expect(requested, ['https://books.example', 'https://books.example']);
  });

  test('formatJs rewrites catalog titles from the sandboxed result', () async {
    final runtime = _EngineScriptRuntime()..result = '清洗后的标题';
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><div id="chapters">'
          '<a href="/chapter/1">第一章</a>'
          '<a href="/chapter/2">第二章</a>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
      scriptRuntime: runtime,
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
    (raw['ruleToc'] as Map)['formatJs'] = 'title.trim()';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.title), ['清洗后的标题', '清洗后的标题']);
    expect(runtime.script, 'title.trim()');
    expect(runtime.globals?['index'], 2);
    expect(runtime.globals?['title'], '第二章');
  });

  test(
    'formatJs keeps the title when the script is blank or bridged',
    () async {
      final runtime = _EngineScriptRuntime()..result = '   ';
      final engine = SourceEngine(
        client: MockClient(
          (_) async => http.Response(
            '<h1>书</h1><div id="chapters"><a href="/chapter/1">第一章</a></div>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
        scriptRuntime: runtime,
      );
      addTearDown(engine.close);
      final raw = sourceJson();
      (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
      (raw['ruleToc'] as Map)['formatJs'] = 'title';
      final source = importer.parse(jsonEncode(raw)).single;

      final kept = await engine.loadBook(source, bookResult());
      expect(kept.chapters.single.title, '第一章');

      runtime.script = null;
      final bridgedRaw = sourceJson();
      (bridgedRaw['ruleBookInfo'] as Map)['tocUrl'] = '';
      (bridgedRaw['ruleToc'] as Map)['formatJs'] = 'java.rename(title)';
      final bridged = importer.parse(jsonEncode(bridgedRaw)).single;
      final untouched = await engine.loadBook(bridged, bookResult());
      expect(untouched.chapters.single.title, '第一章');
      expect(runtime.script, isNull);
    },
  );

  test('toc updateTime is kept on the chapter', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><div id="chapters">'
          '<div class="row"><a href="/chapter/1">第一章</a>'
          '<span class="time">2024-01-02</span></div>'
          '<div class="row"><a href="/chapter/2">第二章</a></div>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
    (raw['ruleToc'] as Map)
      ..['chapterList'] = '@CSS:#chapters .row'
      ..['chapterName'] = '@CSS:a@text'
      ..['chapterUrl'] = '@CSS:a@href'
      ..['updateTime'] = '@CSS:.time@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.updatedAt), [
      '2024-01-02',
      '',
    ]);
    expect(book.chapters.first.catalogLabel, '第一章 · 2024-01-02');
    expect(book.chapters.first.toJson()['updatedAt'], '2024-01-02');
    expect(
      Chapter.fromJson(book.chapters.first.toJson()).updatedAt,
      '2024-01-02',
    );
    expect(
      book.chapters.first.withParagraphs(const ['正文']).updatedAt,
      '2024-01-02',
    );
    expect(book.chapters.last.toJson().containsKey('updatedAt'), isFalse);
  });

  test('a leading minus reverses the catalog', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><div id="chapters">'
          '<a href="/chapter/1">第一章</a>'
          '<a href="/chapter/2">第二章</a>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final reversed = sourceJson();
    (reversed['ruleBookInfo'] as Map)['tocUrl'] = '';
    (reversed['ruleToc'] as Map)['chapterList'] = '-@CSS:#chapters a';
    final backward = importer.parse(jsonEncode(reversed)).single;
    expect(
      (await engine.loadBook(
        backward,
        bookResult(),
      )).chapters.map((chapter) => chapter.title),
      ['第二章', '第一章'],
    );

    final kept = sourceJson();
    (kept['ruleBookInfo'] as Map)['tocUrl'] = '';
    (kept['ruleToc'] as Map)['chapterList'] = '+@CSS:#chapters a';
    final forward = importer.parse(jsonEncode(kept)).single;
    expect(
      (await engine.loadBook(
        forward,
        bookResult(),
      )).chapters.map((chapter) => chapter.title),
      ['第一章', '第二章'],
    );
  });

  test('search names drop a trailing author credit', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1">星河 作者：林晚</a>'
          '<span class="author">作者：林晚</span></div>'
          '<div class="book"><a href="/book/2">星河 林晚 著</a>'
          '<span class="author">林晚 著</span></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;

    final books = await engine.search(source, '星河');

    expect(books.map((book) => book.title), ['星河', '星河']);
    expect(books.map((book) => book.author), ['林晚', '林晚']);
  });

  test('book info names drop a trailing author credit', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>星河 作者：林晚</h1><div id="info"><a>作者：林晚</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;

    final book = await engine.refreshBookInfo(source, bookResult());

    expect(book.title, '星河');
    expect(book.author, '林晚');
  });

  test('kind joins every matched category', () async {
    final engine = SourceEngine(
      client: MockClient((request) async {
        final body = request.url.path == '/search'
            ? '<div class="book"><a href="/book/1">甲</a>'
                  '<span class="kind">玄幻</span><span class="kind">都市</span></div>'
            : '<h1>书</h1><span class="kind">历史</span><span class="kind">军事</span>';
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final searchRaw = sourceJson();
    (searchRaw['ruleSearch'] as Map)['kind'] = '@CSS:.kind@text';
    final searchSource = importer.parse(jsonEncode(searchRaw)).single;
    final found = await engine.search(searchSource, '书');
    expect(found.single.category, '玄幻,都市');

    final infoRaw = sourceJson();
    (infoRaw['ruleBookInfo'] as Map)['kind'] = '@CSS:.kind@text';
    final infoSource = importer.parse(jsonEncode(infoRaw)).single;
    final book = await engine.refreshBookInfo(infoSource, bookResult());
    expect(book.category, '历史,军事');
  });

  test('book info kind becomes the book category', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><span class="kind">玄幻</span>'
          '<div id="chapters"><a href="/chapter/1">第一章</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)
      ..['tocUrl'] = ''
      ..['kind'] = '@CSS:.kind@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.category, '玄幻');
  });

  test('content pagination stops at the next chapter', () async {
    final requested = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url.path);
        final body = request.url.path == '/chapter/1'
            ? '<article><p>第一页</p></article><a class="next" href="/chapter/2">下一章</a>'
            : '<article><p>下一章正文</p></article>';
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['nextContentUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;
    final chapter = Chapter(
      id: 'chapter-1',
      title: '第一章',
      url: 'https://books.example/chapter/1',
    );

    final stopped = await engine.loadChapter(
      source,
      chapter,
      nextChapterUrl: 'https://books.example/chapter/2',
    );
    expect(stopped.paragraphs, ['第一页']);
    expect(requested, ['/chapter/1']);

    requested.clear();
    final continued = await engine.loadChapter(source, chapter);
    expect(continued.paragraphs, ['第一页', '下一章正文']);
    expect(requested, ['/chapter/1', '/chapter/2']);
  });

  test('pagination stops at a fragment link to the next chapter', () async {
    final requested = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url);
        final body = switch ((request.url.path, request.url.query)) {
          ('/read/1', '') =>
            '<article><p>第一页正文</p></article>'
                '<a class="next" href="/pages/1?page=2">下一页</a>',
          ('/pages/1', 'page=2') =>
            '<article><p>第二页正文</p></article>'
                '<a class="next" href="../read/2?edition=1#main">下一章</a>',
          _ => '<article><p>下一章正文</p></article>',
        };
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['nextContentUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;
    final chapter = await engine.loadChapter(
      source,
      Chapter(id: '1', title: '第一章', url: 'https://books.example/read/1'),
      nextChapterUrl: '2?edition=1',
    );

    expect(chapter.paragraphs, ['第一页正文', '第二页正文']);
    expect(requested.map((uri) => uri.path), ['/read/1', '/pages/1']);
  });

  test(
    'pagination excludes text after a redirect to the next chapter',
    () async {
      final engine = SourceEngine(
        client: MockClient((request) async {
          if (request.url.path == '/more') {
            return http.Response('', 302, headers: {'location': '/chapter/2'});
          }
          return http.Response(
            request.url.path == '/chapter/1'
                ? '<article><p>本章正文</p></article>'
                      '<a class="next" href="/more">下一页</a>'
                : '<article><p>下一章正文</p></article>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      addTearDown(engine.close);
      final raw = sourceJson();
      (raw['ruleContent'] as Map)['nextContentUrl'] = '@CSS:a.next@href';
      final source = importer.parse(jsonEncode(raw)).single;
      final chapter = await engine.loadChapter(
        source,
        Chapter(id: '1', title: '第一章', url: 'https://books.example/chapter/1'),
        nextChapterUrl: 'https://books.example/chapter/2',
      );

      expect(chapter.paragraphs, ['本章正文']);
    },
  );

  test(
    'reads the first content page links in order within the chapter',
    () async {
      final requested = <String>[];
      final engine = SourceEngine(
        client: MockClient((request) async {
          final url = request.url;
          requested.add(url.toString());
          if (url.path == '/next-alias') {
            return http.Response(
              '',
              302,
              headers: {'location': '/chapter/2?edition=1#redirected'},
            );
          }
          final body = switch ((url.path, url.query)) {
            ('/chapter/1', '') => {
              'body': '第一页正文。',
              'heading': '第一页标题',
              'note': '第一页附注。',
              'pages': [
                '1?part=3',
                'https://books.example/chapter/1?part=3',
                '2?edition=1#main',
                '/next-alias',
                '2?edition=2',
              ],
            },
            ('/chapter/1', 'part=3') => {
              'body': '第三页正文。',
              'heading': '分页标题',
              'note': '分页附注。',
              'pages': ['1?part=4'],
            },
            ('/chapter/2', 'edition=1') => {'body': '下一章正文。'},
            ('/chapter/2', 'edition=2') => {'body': '最后一页正文。'},
            _ => fail('Unexpected request to $url'),
          };
          return http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      addTearDown(engine.close);
      final raw = sourceJson()
        ..['ruleContent'] = {
          'content': r'$.body',
          'nextContentUrl': r'$.pages',
          'title': r'$.heading',
          'subContent': r'$.note',
        };
      final source = importer.parse(jsonEncode(raw)).single;
      final chapter = await engine.loadChapter(
        source,
        Chapter(id: '1', title: '目录标题', url: 'https://books.example/chapter/1'),
        nextChapterUrl: '2?edition=1',
      );

      expect(chapter.title, '第一页标题');
      expect(chapter.paragraphs, ['第一页正文。', '第三页正文。', '最后一页正文。', '第一页附注。']);
      expect(requested, [
        'https://books.example/chapter/1',
        'https://books.example/chapter/1?part=3',
        'https://books.example/next-alias',
        'https://books.example/chapter/2?edition=1#redirected',
        'https://books.example/chapter/2?edition=2',
      ]);
    },
  );

  test('subContent skips a URL for the known next chapter', () async {
    final engine = SourceEngine(
      client: MockClient((request) async {
        if (request.url.path != '/chapter/1') {
          fail('Unexpected request to ${request.url}');
        }
        return http.Response(
          '<article><p>本章正文。</p></article>'
          '<p class="note">https://books.example/chapter/2?edition=1#note</p>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['subContent'] = '@CSS:.note@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final chapter = await engine.loadChapter(
      source,
      Chapter(id: '1', title: '第一章', url: 'https://books.example/chapter/1'),
      nextChapterUrl: '2?edition=1',
    );

    expect(chapter.paragraphs, ['本章正文。']);
  });

  test('the initial chapter cannot redirect to the next chapter', () async {
    final engine = SourceEngine(
      client: MockClient((request) async {
        if (request.url.path == '/chapter/1') {
          return http.Response('', 302, headers: {'location': '/chapter/2'});
        }
        return http.Response(
          '<article><p>下一章正文</p></article>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;

    await expectLater(
      engine.loadChapter(
        source,
        Chapter(id: '1', title: '第一章', url: 'https://books.example/chapter/1'),
        nextChapterUrl: 'https://books.example/chapter/2',
      ),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          contains('跳转到了下一章'),
        ),
      ),
    );
  });

  test('a volume row without a link stays in the catalog', () async {
    final requested = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url.path);
        return http.Response(
          '<h1>书</h1><div id="chapters">'
          '<div class="row"><a>第一卷</a><span class="volume">是</span></div>'
          '<div class="row"><a href="/chapter/1">第一章</a></div>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
    (raw['ruleToc'] as Map)
      ..['chapterList'] = '@CSS:#chapters .row'
      ..['chapterName'] = '@CSS:a@text'
      ..['chapterUrl'] = '@CSS:a@href'
      ..['isVolume'] = '@CSS:.volume@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.title), ['第一卷', '第一章']);
    expect(book.chapters.first.volume, isTrue);
    expect(book.chapters.first.url, isNull);
    expect(book.chapters.first.catalogLabel, contains('· 卷'));
    final before = requested.length;
    final opened = await engine.loadChapter(source, book.chapters.first);
    expect(opened.paragraphs, ['第一卷']);
    expect(requested, hasLength(before));
  });

  test('isVip marks a catalog chapter without removing it', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><div id="chapters">'
          '<a href="/chapter/0">第一卷<span class="volume">是</span></a>'
          '<a href="/chapter/1">第一章</a>'
          '<a href="/chapter/2">第二章<span class="vip">VIP</span></a>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
    (raw['ruleToc'] as Map)
      ..['isVip'] = '@CSS:.vip@text'
      ..['isVolume'] = '@CSS:.volume@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.volume), [
      true,
      false,
      false,
    ]);
    expect(book.chapters.map((chapter) => chapter.vip), [false, false, true]);
    expect(book.chapters.first.catalogLabel, contains('· 卷'));
    expect(book.chapters.last.catalogLabel, contains('· 付费'));
  });

  test('isPay marks a purchased chapter and unlocks a VIP label', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<h1>书</h1><div id="chapters">'
          '<a href="/chapter/1">第一章<span class="pay">已购</span></a>'
          '<a href="/chapter/2">第二章<span class="vip">VIP</span><span class="pay">1</span></a>'
          '<a href="/chapter/3">第三章<span class="vip">VIP</span></a>'
          '</div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['tocUrl'] = '';
    (raw['ruleToc'] as Map)
      ..['isVip'] = '@CSS:.vip@text'
      ..['isPay'] = '@CSS:.pay@text';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.paid), [true, true, false]);
    expect(book.chapters.map((chapter) => chapter.vip), [false, true, true]);
    expect(book.chapters[0].catalogLabel, contains('· 已购'));
    expect(book.chapters[1].catalogLabel, isNot(contains('付费')));
    expect(book.chapters[1].catalogLabel, contains('· 已购'));
    expect(book.chapters[2].catalogLabel, contains('· 付费'));
    expect(book.chapters[1].toJson()['paid'], isTrue);
    expect(Chapter.fromJson(book.chapters[1].toJson()).paid, isTrue);
  });

  test('a purchased VIP chapter is not refused as locked', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<p>没有正文规则能命中的页面</p>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final chapter = Chapter(
      id: 'bought',
      title: '已购章',
      url: 'https://books.example/chapter/1',
      vip: true,
      paid: true,
    );

    await expectLater(
      engine.loadChapter(source, chapter),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          isNot('这一章标记为付费，当前不会解锁。'),
        ),
      ),
    );
  });

  test('bookUrlPattern keeps only matching book links', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1">甲</a></div>'
          '<div class="book"><a href="/other/2">乙</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson()..['bookUrlPattern'] = r'/book/\d+';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.map((book) => book.title), ['甲']);
  });

  test('post-processes search names through the sandbox', () async {
    final scripts = _EngineScriptRuntime()..result = '清洗后的书名';
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<div class="book"><a href="/book/1"> 原始书名 </a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleSearch'] as Map)['name'] = '@CSS:a@text@js:result.trim()';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '清洗后的书名');
    expect(scripts.script, 'result.trim()');
    expect(scripts.globals?['result'], contains('原始书名'));
  });

  test('post-processes content through bounded script globals', () async {
    final scripts = _EngineScriptRuntime()..result = '清理后的正文';
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<article id="content">原始正文广告</article>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['ruleContent'] = {
        'content': '@CSS:#content@text@js:result.replace(/广告/g, "")',
      };
    final source = importer.parse(jsonEncode(raw)).single;

    final chapter = await engine.loadChapter(
      source,
      Chapter(
        id: 'chapter-1',
        title: '第一章',
        url: 'https://books.example/chapter/1',
      ),
    );

    expect(chapter.paragraphs, ['清理后的正文']);
    expect(scripts.globals, {
      'baseUrl': 'https://books.example',
      'result': '原始正文广告',
    });
  });

  test('normalizes chapter layout after content extraction', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<article><p>第一章</p><p>正文&nbsp; 内容</p>'
          '<p>正文&nbsp; 内容</p><p>广告也是故事的一部分</p></article>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;

    final chapter = await engine.loadChapter(
      source,
      Chapter(
        id: 'chapter-normalized',
        title: '第一章',
        url: 'https://books.example/chapter/normalized',
      ),
    );

    expect(chapter.paragraphs, ['正文 内容', '广告也是故事的一部分']);
  });

  test('refreshes book info and loads a same-origin image cover', () async {
    final engine = SourceEngine(
      client: MockClient((request) async {
        if (request.url.path == '/cover.png') {
          return http.Response.bytes(
            const [0x89, 0x50, 0x4e, 0x47],
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response(
          '<h1>刷新书名</h1><div id="info"><a>刷新作者</a></div>'
          '<p class="intro">刷新简介</p><img class="cover" src="/cover.png">',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleBookInfo'] as Map)['coverUrl'] = '@CSS:.cover@src';
    final source = importer.parse(jsonEncode(raw)).single;

    final refreshed = await engine.refreshBookInfo(source, bookResult());
    expect(refreshed.title, '刷新书名');
    expect(refreshed.coverUrl, 'https://books.example/cover.png');
    expect(await engine.loadCover(source, refreshed.coverUrl!), const [
      0x89,
      0x50,
      0x4e,
      0x47,
    ]);
  });

  test('rejects a non-image cover response', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          '<html>not an image</html>',
          200,
          headers: {'content-type': 'text/html'},
        ),
      ),
    );
    addTearDown(engine.close);
    final source = importer.parse(jsonEncode(sourceJson())).single;

    await expectLater(
      engine.loadCover(source, 'https://books.example/cover.png'),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          contains('图片'),
        ),
      ),
    );
  });

  test(
    'applies a bounded content replacement before paragraph normalization',
    () async {
      final engine = SourceEngine(
        client: MockClient(
          (_) async => http.Response(
            '<article><p>第一章</p><p>正文 广告词</p><p>第二段</p></article>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      addTearDown(engine.close);
      final raw = sourceJson()
        ..['ruleContent'] = {
          'content': '@CSS:article@html',
          'replaceRegex': r'广告词##',
        };
      final source = importer.parse(jsonEncode(raw)).single;

      final chapter = await engine.loadChapter(
        source,
        Chapter(
          id: 'chapter-replaced',
          title: '第一章',
          url: 'https://books.example/chapter/replaced',
        ),
      );

      expect(chapter.paragraphs, ['正文', '第二段']);
    },
  );

  test(
    'skips an unsafe content replacement and still returns chapter text',
    () async {
      final engine = SourceEngine(
        client: MockClient(
          (_) async => http.Response(
            '<article>正文</article>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      addTearDown(engine.close);
      final raw = sourceJson()
        ..['ruleContent'] = {
          'content': '@CSS:article@text',
          'replaceRegex': r'.*##',
        };
      final source = importer.parse(jsonEncode(raw)).single;

      final chapter = await engine.loadChapter(
        source,
        Chapter(
          id: 'chapter-unsafe-replacement',
          title: '第一章',
          url: 'https://books.example/chapter/unsafe-replacement',
        ),
      );

      expect(chapter.paragraphs, ['正文']);
    },
  );

  test(
    'loads chapter for id.nr1@textNodes## with ##delete replaceRegex',
    () async {
      final engine = SourceEngine(
        client: MockClient(
          (_) async => http.Response(
            '<div id="nr1">第一章正文<br>广告词<br>第二段</div>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      addTearDown(engine.close);
      final raw = sourceJson()
        ..['ruleContent'] = {
          'content': r'id.nr1@textNodes##',
          'replaceRegex': r'##广告词',
        };
      final source = importer.parse(jsonEncode(raw)).single;

      final chapter = await engine.loadChapter(
        source,
        Chapter(
          id: 'chapter-aiqi-shape',
          title: '第一章',
          url: 'https://books.example/chapter/aiqi-shape',
        ),
      );

      expect(chapter.paragraphs.join('\n'), contains('第一章正文'));
      expect(chapter.paragraphs.join('\n'), isNot(contains('广告词')));
    },
  );

  test('parses explore categories and loads a selected page', () async {
    late Uri requested;
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested = request.url;
        return http.Response(
          '<div class="item"><a href="/book/1">发现书籍</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['exploreUrl'] = '热门::/genre/{{page}}\n完结::/finished/{{page}}'
      ..['ruleExplore'] = {
        'bookList': '@CSS:.item',
        'name': '@CSS:a@text',
        'bookUrl': '@CSS:a@href',
      };
    final source = importer.parse(jsonEncode(raw)).single;

    final entries = source.exploreEntries;
    final books = await engine.explore(source, entries.first, page: 2);

    expect(entries.map((entry) => entry.title), ['热门', '完结']);
    expect(requested.path, '/genre/2');
    expect(books.single.title, '发现书籍');
  });

  test('explore extracts fields by their sibling position per row', () async {
    final raw = sourceJson()
      ..['exploreUrl'] = '馆藏::/shelves'
      ..['ruleExplore'] = {
        'bookList': 'article.slot',
        'bookUrl': 'section:nth-of-type(2) a@href',
        'name': 'section:nth-of-type(2) a@text',
        'author': 'section:nth-of-type(3)@text',
      };
    final source = importer.parse(jsonEncode(raw)).single;
    final engine = SourceEngine(
      client: MockClient((request) async {
        final body = request.url.path == '/shelves'
            ? '''<article class="slot"><section>分类</section><aside>备注</aside>
              <section><a href="/folio/east">东窗</a></section><section>林舟</section></article>
              <article class="slot"><section>分类</section>
              <section><a href="/folio/west">西窗</a></section><section>李弦</section></article>'''
            : '<h1>东窗随笔</h1><p class="intro">书房杂记</p>';
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final books = await engine.explore(source, source.exploreEntries.single);
    expect(books.map((book) => book.title), ['东窗', '西窗']);
    expect(books.map((book) => book.author), ['林舟', '李弦']);
    expect(books.first.url, 'https://books.example/folio/east');
    final detail = await engine.refreshBookInfo(source, books.first);
    expect(detail.title, '东窗随笔');
  });

  test(
    'explore reads a card link before its nested contributor link',
    () async {
      final raw = sourceJson()
        ..['exploreUrl'] = '随笔::/collection'
        ..['ruleExplore'] = {
          'bookList': 'a.card',
          'bookUrl': 'a@href',
          'name': 'strong@text',
        };
      final source = importer.parse(jsonEncode(raw)).single;
      final engine = SourceEngine(
        client: MockClient((request) async {
          final body = switch (request.url.path) {
            '/collection' =>
              '''<a class="card" href="/folio/summer"><strong>夏日</strong>
          <object><a href="/people/scribe">撰稿人</a></object></a>
          <a class="card" href="https://elsewhere.example/private"><strong>外站</strong></a>''',
            '/folio/summer' => '<h1>夏日书简</h1>',
            _ => fail('Unexpected detail path: ${request.url.path}'),
          };
          return http.Response(
            body,
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      addTearDown(engine.close);
      final books = await engine.explore(source, source.exploreEntries.single);
      expect(books.single.url, 'https://books.example/folio/summer');
      final detail = await engine.refreshBookInfo(source, books.single);
      expect(detail.title, '夏日书简');
    },
  );

  test('searches, resolves detail and TOC links, and extracts paragraphs', () async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      final body = switch (request.url.path) {
        '/search' =>
          '<div class="book"><a href="/book/1">测试书</a><span class="author">作者</span></div>',
        '/book/1' =>
          '<h1>完整书名</h1><div id="info"><a>完整作者</a><a>最新章节</a></div><p class="intro">内容介绍</p><a class="toc" href="/toc/1">目录</a>',
        '/toc/1' =>
          '<div id="chapters"><a href="../chapter/1">第一章</a><a href="/chapter/2">第二章</a></div>',
        '/chapter/1' =>
          '<article><p>第一段。</p><p>第二段。<br>换行。</p><script>危险代码</script><style>隐藏样式</style></article>',
        _ => '',
      };
      return http.Response(
        body,
        body.isEmpty ? 404 : 200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
    });
    final engine = SourceEngine(client: client);
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final results = await engine.search(source, '书 & 阅读');
    expect(results.single.title, '测试书');
    expect(requests.first.queryParameters['q'], '书 & 阅读');
    expect(requests.first.queryParameters['page'], '1');
    final book = await engine.loadBook(source, results.single);
    expect(book.title, '完整书名');
    expect(book.author, '完整作者');
    expect(book.chapters, hasLength(2));
    expect(book.chapters.first.url, 'https://books.example/chapter/1');
    final chapter = await engine.loadChapter(source, book.chapters.first);
    expect(chapter.paragraphs, ['第一段。', '第二段。', '换行。']);
    expect(chapter.paragraphs.join(), isNot(contains('危险代码')));
    expect(chapter.paragraphs.join(), isNot(contains('隐藏样式')));
  });

  test('explore builds detail links from scalar JSON fields only', () async {
    final raw = sourceJson()
      ..['exploreUrl'] = '诗集::/index'
      ..['ruleExplore'] = {
        'bookList': r'$.records[*]',
        'name': r'$.label',
        'bookUrl': r'/volumes/{{$.volume}}?edition={{$.edition}}',
      }
      ..['ruleBookInfo'] = {'name': r'$.fullTitle', 'canReName': 'true'};
    final source = importer.parse(jsonEncode(raw)).single;
    final requests = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requests.add(request.url);
        final body = request.url.path == '/index'
            ? {
                'records': [
                  {'label': '南风', 'volume': 21, 'edition': '甲&乙#初录'},
                  {'label': '缺编号', 'edition': '初录'},
                  {
                    'label': '非标量',
                    'volume': [1, 2],
                    'edition': '初录',
                  },
                  {'label': '不能替换成上级目录', 'volume': '..', 'edition': '初录'},
                ],
              }
            : {'fullTitle': '南风集'};
        return http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final books = await engine.explore(source, source.exploreEntries.single);
    expect(books.map((book) => book.title), ['南风']);
    expect((await engine.refreshBookInfo(source, books.single)).title, '南风集');
    expect(requests.last.path, '/volumes/21');
    expect(requests.last.queryParameters, {'edition': '甲&乙#初录'});
    expect(requests.last.fragment, isEmpty);
    for (final rule in [
      r'https://elsewhere.example/volumes/{{$.volume}}',
      r'https://{{$.edition}}/volumes/1',
      r'/volumes/{{$.volume}}/{{1+1}}',
      r'/volumes/{{$.volume.toString()}}',
    ]) {
      final invalid = source.withFields({
        'ruleExplore': {...source.exploreRules, 'bookUrl': rule},
      });
      expect(
        await engine.explore(invalid, invalid.exploreEntries.single),
        isEmpty,
        reason: rule,
      );
    }
    expect(requests.where((uri) => uri.path != '/index'), hasLength(1));
  });

  test('searches a JSON response with the safe JSONPath subset', () async {
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'books': [
              {'title': 'JSON 书籍', 'author': 'JSON 作者', 'url': '/book/json'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['ruleSearch'] = {
        'bookList': r'@Json:$.books[*]',
        'name': r'@Json:$.title',
        'author': r'@Json:$.author',
        'bookUrl': r'@Json:$.url',
      };
    final source = importer.parse(jsonEncode(raw)).single;

    final results = await engine.search(source, 'JSON');

    expect(results.single.title, 'JSON 书籍');
    expect(results.single.author, 'JSON 作者');
    expect(results.single.url, 'https://books.example/book/json');
  });

  test('runs the full reader workflow over JSONPath responses', () async {
    final requests = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requests.add(request.url);
        final payload = switch (request.url.path) {
          '/search' => {
            'books': [
              {'title': 'JSON 书籍', 'author': 'JSON 作者', 'url': '/book/json'},
            ],
          },
          '/book/json' => {
            'title': '完整 JSON 书名',
            'author': '完整作者',
            'intro': 'JSON 简介',
            'toc': '/toc/json',
          },
          '/toc/json' => {
            'chapters': [
              {'title': '第一章', 'url': '/chapter/1'},
            ],
          },
          '/chapter/1' => {'title': '第一章 · JSON', 'content': '第一段。\n第二段。'},
          _ => null,
        };
        return http.Response(
          payload == null ? '' : jsonEncode(payload),
          payload == null ? 404 : 200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['ruleSearch'] = {
        'bookList': r'@Json:$.books[*]',
        'name': r'@Json:$.title',
        'author': r'@Json:$.author',
        'bookUrl': r'@Json:$.url',
      }
      ..['ruleBookInfo'] = {
        'name': r'@Json:$.title',
        'author': r'@Json:$.author',
        'intro': r'@Json:$.intro',
        'tocUrl': r'@Json:$.toc',
        'canReName': 'true',
      }
      ..['ruleToc'] = {
        'chapterList': r'@Json:$.chapters[*]',
        'chapterName': r'@Json:$.title',
        'chapterUrl': r'@Json:$.url',
      }
      ..['ruleContent'] = {
        'title': r'@Json:$.title',
        'content': r'@Json:$.content',
      };
    final source = importer.parse(jsonEncode(raw)).single;

    final result = (await engine.search(source, 'JSON')).single;
    final book = await engine.loadBook(source, result);
    final chapter = await engine.loadChapter(source, book.chapters.single);

    expect(book.title, '完整 JSON 书名');
    expect(book.author, '完整作者');
    expect(book.description, 'JSON 简介');
    expect(chapter.title, '第一章 · JSON');
    expect(chapter.paragraphs, ['第一段。', '第二段。']);
    expect(requests.map((uri) => uri.path), [
      '/search',
      '/book/json',
      '/toc/json',
      '/chapter/1',
    ]);
  });

  test('evaluates an @js header before the request', () async {
    late http.Request captured;
    final scripts = _EngineScriptRuntime()
      ..result = '{"X-Reader":"from-at-js"}';
    final engine = SourceEngine(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '<div class="book"><a href="/book/1">前缀头</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final raw = sourceJson()..['header'] = '@js:({"X-Reader":"from-at-js"})';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '前缀头');
    expect(captured.headers['x-reader'], 'from-at-js');
    expect(scripts.script, isNot(contains('@js:')));
  });

  test('evaluates a <js> header before the request', () async {
    late http.Request captured;
    final scripts = _EngineScriptRuntime()
      ..result = '{"X-Reader":"from-script"}';
    final engine = SourceEngine(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '<div class="book"><a href="/book/1">脚本头</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
      scriptRuntime: scripts,
    );
    addTearDown(engine.close);
    final raw = sourceJson()
      ..['header'] = '<js>({"X-Reader":"from-script"})</js>';
    final source = importer.parse(jsonEncode(raw)).single;

    final books = await engine.search(source, '词');

    expect(books.single.title, '脚本头');
    expect(captured.headers['x-reader'], 'from-script');
    expect(scripts.script, contains('X-Reader'));
    expect(scripts.globals?['baseUrl'], source.id);
  });

  test(
    'applies static headers and a default user-agent to every workflow',
    () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        final body = switch (request.url.path) {
          '/search' => '<div class="book"><a href="/book/1">测试书</a></div>',
          '/book/1' => '<h1>测试书</h1><a class="toc" href="/toc/1">目录</a>',
          '/toc/1' => '<div id="chapters"><a href="/chapter/1">第一章</a></div>',
          '/chapter/1' => '<article><p>正文。</p></article>',
          _ => '',
        };
        return http.Response(
          body,
          body.isEmpty ? 404 : 200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });
      final raw = sourceJson()
        ..['header'] = {
          'Referer': 'https://books.example/',
          'X-Reader': 'enabled',
        };
      final source = importer.parse(jsonEncode(raw)).single;
      final engine = SourceEngine(client: client);
      addTearDown(engine.close);

      final result = (await engine.search(source, '测试')).single;
      final book = await engine.loadBook(source, result);
      await engine.loadChapter(source, book.chapters.single);

      expect(requests, hasLength(4));
      for (final request in requests) {
        expect(request.headers['referer'], 'https://books.example/');
        expect(request.headers['x-reader'], 'enabled');
        expect(request.headers['user-agent'], isNotEmpty);
      }
    },
  );

  test('executes POST search options through the public workflow', () async {
    late http.Request captured;
    final engine = SourceEngine(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '<div class="book"><a href="/book/1">POST 结果</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final source = importer
        .parse(
          jsonEncode(
            sourceJson(
              searchUrl: '/search,{"method":"POST","body":{"q":"{{key}}"}}',
            ),
          ),
        )
        .single;

    final results = await engine.search(source, '月 下');

    expect(results.single.title, 'POST 结果');
    expect(captured.method, 'POST');
    expect(captured.body, 'q=%E6%9C%88+%E4%B8%8B');
  });

  test('follows bounded TOC pagination and stops cycles', () async {
    final requested = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url);
        final body = switch (request.url.path) {
          '/book/1' => '<h1>分页目录书</h1><a class="toc" href="/toc/1">目录</a>',
          '/toc/1' =>
            '<div id="chapters"><a href="/chapter/1">第一章</a></div><a class="next" href="/toc/2">下一页</a>',
          '/toc/2' =>
            '<div id="chapters"><a href="/chapter/2">第二章</a></div><a class="next" href="/toc/1">上一页</a>',
          _ => '',
        };
        return http.Response(
          body,
          body.isEmpty ? 404 : 200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleToc'] as Map)['nextTocUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.title), ['第一章', '第二章']);
    expect(requested.map((uri) => uri.path), ['/book/1', '/toc/1', '/toc/2']);
  });

  test('reads the first TOC page links once in rule order', () async {
    final requested = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url.path);
        final body = switch (request.url.path) {
          '/book/1' => '<h1>分页目录书</h1><a class="toc" href="/toc/1">目录</a>',
          '/toc/1' =>
            '<div id="chapters"><a href="/chapter/1">第一章</a></div>'
                '<a class="next" href="3">第三页</a>'
                '<a class="next" href="https://books.example/toc/3">第三页</a>'
                '<a class="next" href="2">第二页</a>'
                '<a class="next" href="1">当前页</a>',
          '/toc/3' =>
            '<div id="chapters"><a href="/chapter/1">第一章</a>'
                '<a href="/chapter/3">第三章</a></div>'
                '<a class="next" href="4">额外页</a>',
          '/toc/2' => '<div id="chapters"><a href="/chapter/2">第二章</a></div>',
          '/toc/4' => '<div id="chapters"><a href="/chapter/4">第四章</a></div>',
          _ => fail('Unexpected request to ${request.url}'),
        };
        return http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleToc'] as Map)['nextTocUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.title), [
      '第一章',
      '第三章',
      '第二章',
    ]);
    expect(requested, ['/book/1', '/toc/1', '/toc/3', '/toc/2']);
  });

  test('keeps following a long TOC well past fifty pages', () async {
    // 真实书源（如某些长篇站）每页只列几十章，几百页目录很常见；旧上限 50 页会让
    // 这类书在「加入书架并阅读」时直接报错，连目录都拿不到。
    const pageCount = 120;
    const chaptersPerPage = 50;
    final requested = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url);
        final path = request.url.path;
        if (path == '/book/1') {
          return http.Response(
            '<h1>长篇目录书</h1><a class="toc" href="/toc/1">目录</a>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }
        final page = int.parse(path.split('/').last);
        final links = List.generate(
          chaptersPerPage,
          (i) =>
              '<a href="/chapter/${page * chaptersPerPage + i}">第 ${page * chaptersPerPage + i} 章</a>',
        ).join();
        final next = page < pageCount
            ? '<a class="next" href="/toc/${page + 1}">下一页</a>'
            : '';
        return http.Response(
          '<div id="chapters">$links</div>$next',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleToc'] as Map)['nextTocUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(requested, hasLength(1 + pageCount));
    expect(book.chapters, hasLength(pageCount * chaptersPerPage));
    // 第一页是 /toc/1，所以编号从第 50 章开始，最后一页到第 6049 章。
    expect(book.chapters.first.title, '第 $chaptersPerPage 章');
    expect(
      book.chapters.last.title,
      '第 ${(pageCount + 1) * chaptersPerPage - 1} 章',
    );
  });

  test('stops a TOC whose next page never yields new chapters', () async {
    // 有些书源会返回永不重复的“下一页”地址，但每页内容都一样。旧实现会一直翻到
    // 页数上限再整本报错；现在应当保留已解析目录并正常返回。
    final requested = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url);
        if (request.url.path == '/book/1') {
          return http.Response(
            '<h1>卡住目录书</h1><a class="toc" href="/toc/1">目录</a>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }
        final page = int.parse(request.url.pathSegments.last);
        return http.Response(
          '<div id="chapters"><a href="/chapter/1">第一章</a></div>'
          '<a class="next" href="/toc/${page + 1}">下一页</a>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleToc'] as Map)['nextTocUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;

    final book = await engine.loadBook(source, bookResult());

    expect(book.chapters.map((chapter) => chapter.title), ['第一章']);
    expect(requested.length, lessThan(20));
  });

  test('follows bounded content pagination and stops cycles', () async {
    final requested = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url);
        final body = switch (request.url.path) {
          '/chapter/1' =>
            '<article><p>第一页。</p></article><a class="next" href="/chapter/2">下一页</a>',
          '/chapter/2' =>
            '<article><p>第二页。</p></article><a class="next" href="/chapter/1">上一页</a>',
          _ => '',
        };
        return http.Response(
          body,
          body.isEmpty ? 404 : 200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    addTearDown(engine.close);
    final raw = sourceJson();
    (raw['ruleContent'] as Map)['nextContentUrl'] = '@CSS:a.next@href';
    final source = importer.parse(jsonEncode(raw)).single;

    final chapter = await engine.loadChapter(
      source,
      Chapter(
        id: 'chapter-1',
        title: '分页章',
        url: 'https://books.example/chapter/1',
      ),
    );

    expect(chapter.paragraphs, ['第一页。', '第二页。']);
    expect(requested.map((uri) => uri.path), ['/chapter/1', '/chapter/2']);
  });

  test(
    'stops content pagination at the safety cap and keeps what it read',
    () async {
      final requested = <Uri>[];
      final engine = SourceEngine(
        client: MockClient((request) async {
          requested.add(request.url);
          final page = int.parse(request.url.pathSegments.last);
          return http.Response(
            '<article><p>第 $page 页。</p></article>'
            '<a class="next" href="/chapter/${page + 1}">下一页</a>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      addTearDown(engine.close);
      final raw = sourceJson();
      (raw['ruleContent'] as Map)['nextContentUrl'] = '@CSS:a.next@href';
      final source = importer.parse(jsonEncode(raw)).single;

      final chapter = await engine.loadChapter(
        source,
        Chapter(
          id: 'chapter-1',
          title: '超长分页章',
          url: 'https://books.example/chapter/1',
        ),
      );

      // 停在上限而不是整章报错：正文保留已取到的页。
      expect(requested, hasLength(50));
      expect(chapter.paragraphs, hasLength(50));
      expect(chapter.paragraphs.first, '第 1 页。');
      expect(chapter.paragraphs.last, '第 50 页。');
    },
  );

  test(
    'formats html content rules even when a regex tail follows @html',
    () async {
      // 真实书源（五八书阁）的规则：`.TxtContent@html##<script.*?</script>|…`。
      // 选择器以 @html 结尾但整串不是，曾经导致整段 HTML 标签被当正文展示。
      final engine = SourceEngine(
        client: MockClient((request) async {
          return http.Response(
            '<html><body><div class="TxtContent"><p>　　第一段正文。</p><br/>'
            '　　第二段正文。</div>'
            '<a id="pt_next" href="/wuba/1/2_2.html">下一页</a></body></html>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );
      addTearDown(engine.close);
      final raw = sourceJson();
      (raw['ruleContent'] as Map)['content'] =
          '.TxtContent@html##<script.*?</script>|…[^<]*<br[^>]*>[\\s\\S]*'
          '|本章没完[\\s\\S]*|温馨提示[\\s\\S]*';
      (raw['ruleContent'] as Map)['nextContentUrl'] = 'text.下一页@href';
      final source = importer.parse(jsonEncode(raw)).single;

      final chapter = await engine.loadChapter(
        source,
        Chapter(
          id: 'chapter-1',
          title: '第一章',
          url: 'https://books.example/wuba/1/2_1.html',
        ),
      );

      expect(
        chapter.paragraphs.any((paragraph) => paragraph.contains('<')),
        isFalse,
        reason: 'raw tags leaked: ${chapter.paragraphs.take(3).toList()}',
      );
      expect(
        chapter.paragraphs.any((paragraph) => paragraph.contains('第一段正文')),
        isTrue,
      );
      expect(
        chapter.paragraphs.any((paragraph) => paragraph.contains('第二段正文')),
        isTrue,
      );
    },
  );

  test('does not promote javascript links into navigable books', () async {
    final client = MockClient(
      (_) async => http.Response(
        '<div class="book"><a href="javascript:alert(1)">坏链接</a></div>',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    final source = importer.parse(jsonEncode(sourceJson())).single;
    expect(await SourceEngine(client: client).search(source, '书'), isEmpty);
  });

  test('reports HTTP failures and limits response bytes', () async {
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final missing = SourceEngine(
      client: MockClient((_) async => http.Response('missing', 404)),
    );
    await expectLater(
      missing.search(source, '书'),
      throwsA(isA<SourceException>()),
    );
    final oversized = SourceEngine(
      client: MockClient((_) async => http.Response('x' * 2048, 200)),
      maxResponseBytes: 1024,
    );
    await expectLater(
      oversized.search(source, '书'),
      throwsA(isA<SourceException>()),
    );
  });

  test('redirects cannot escape the configured source origin', () async {
    final requested = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requested.add(request.url);
        return http.Response(
          '',
          302,
          headers: {'location': 'http://127.0.0.1:8080/private'},
        );
      }),
    );
    final source = importer.parse(jsonEncode(sourceJson())).single;
    await expectLater(
      engine.search(source, '书'),
      throwsA(isA<SourceException>()),
    );
    expect(requested, hasLength(1));
    expect(requested.single.host, 'books.example');
  });

  test('rejects excessive HTML nesting with a readable source error', () async {
    final body = '<article>${'<div>' * 1000}正文${'</div>' * 1000}</article>';
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response(
          body,
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        ),
      ),
    );
    final source = importer.parse(jsonEncode(sourceJson())).single;
    await expectLater(
      engine.loadChapter(
        source,
        Chapter(id: '1', title: '一', url: 'https://books.example/chapter/1'),
      ),
      throwsA(isA<SourceException>()),
    );
  });

  test(
    'expanded search URLs cannot leave the declared source origin',
    () async {
      final source = importer
          .parse(
            jsonEncode(
              sourceJson(origin: 'http://test', searchUrl: 'http://{{key}}/'),
            ),
          )
          .single;
      final requests = <Uri>[];
      final engine = SourceEngine(
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response('<html></html>', 200);
        }),
      );
      addTearDown(engine.close);
      await expectLater(
        engine.search(source, '127.0.0.1'),
        throwsA(isA<SourceException>()),
      );
      expect(requests, isEmpty);
    },
  );

  test(
    'book details are bound to the declared source origin before HTTP',
    () async {
      final source = importer.parse(jsonEncode(sourceJson())).single;
      final requests = <Uri>[];
      final engine = SourceEngine(
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response('<html></html>', 200);
        }),
      );
      addTearDown(engine.close);
      await expectLater(
        engine.loadBook(
          source,
          bookResult(url: 'https://other.example/book/1'),
        ),
        throwsA(isA<SourceException>()),
      );
      expect(requests, isEmpty);
    },
  );

  for (final url in [
    'https://other.example/chapter/1',
    'http://books.example/chapter/1',
    'https://books.example:8443/chapter/1',
  ]) {
    test('chapter origin is checked before HTTP: $url', () async {
      final source = importer.parse(jsonEncode(sourceJson())).single;
      final requests = <Uri>[];
      final engine = SourceEngine(
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response('<article><p>Content</p></article>', 200);
        }),
      );
      addTearDown(engine.close);
      await expectLater(
        engine.loadChapter(
          source,
          Chapter(id: 'c', title: 'Chapter', url: url),
        ),
        throwsA(isA<SourceException>()),
      );
      expect(requests, isEmpty);
    });
  }

  test('same-origin redirects remain supported', () async {
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final requests = <Uri>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url.path == '/search') {
          return http.Response('', 302, headers: {'location': '/results'});
        }
        return http.Response(
          '<div class="book"><a href="/book/1">Book</a></div>',
          200,
        );
      }),
    );
    addTearDown(engine.close);
    expect((await engine.search(source, 'Book')).single.title, 'Book');
    expect(requests.map((url) => url.path), ['/search', '/results']);
  });

  test('source base paths do not block same-origin chapters', () async {
    final source = importer
        .parse(jsonEncode(sourceJson(origin: 'https://books.example/library/')))
        .single;
    final engine = SourceEngine(
      client: MockClient(
        (_) async => http.Response('<article><p>Content</p></article>', 200),
      ),
    );
    addTearDown(engine.close);
    final chapter = await engine.loadChapter(
      source,
      Chapter(
        id: 'c',
        title: 'Chapter',
        url: 'https://books.example/chapter/1',
      ),
    );
    expect(chapter.paragraphs, ['Content']);
  });

  test('accepts the measured 7365-chapter, 29k-node TOC shape', () async {
    final body =
        '<div id="chapters">${List.generate(7365, (i) => '<a href="/c/$i"><span><em>Chapter $i</em></span></a>').join()}</div>';
    expect(utf8.encode(body).length, lessThan(2 * 1024 * 1024));
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final engine = SourceEngine(
      client: MockClient((_) async => http.Response(body, 200)),
    );
    addTearDown(engine.close);
    final book = await engine.loadBook(source, bookResult());
    expect(book.chapters, hasLength(7365));
    expect(book.chapters.last.url, 'https://books.example/c/7364');
  });

  test('rejects an oversized TOC instead of silently losing chapters', () async {
    final body =
        '<div id="chapters">${List.generate(10001, (i) => '<a href="/c/$i">Chapter $i</a>').join()}</div>';
    expect(utf8.encode(body).length, lessThan(2 * 1024 * 1024));
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final engine = SourceEngine(
      client: MockClient((_) async => http.Response(body, 200)),
    );
    addTearDown(engine.close);
    await expectLater(
      engine.loadBook(source, bookResult()),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'limit',
          contains('10000'),
        ),
      ),
    );
  });

  test('enabled accepts booleans and defaults only when omitted', () {
    final omitted = sourceJson()..remove('enabled');
    expect(importer.parse(jsonEncode(omitted)).single.enabled, isTrue);
    expect(
      importer
          .parse(jsonEncode(sourceJson()..['enabled'] = true))
          .single
          .enabled,
      isTrue,
    );
    expect(
      importer
          .parse(jsonEncode(sourceJson()..['enabled'] = false))
          .single
          .enabled,
      isFalse,
    );
  });

  for (final invalid in <Object?>['false', 'true', 0, 1, null, [], {}]) {
    test('rejects non-boolean enabled: ${jsonEncode(invalid)}', () {
      final raw = sourceJson()..['enabled'] = invalid;
      expect(
        () => importer.parse(jsonEncode(raw)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'field',
            contains('enabled'),
          ),
        ),
      );
    });
  }

  test('cancels search even when the HTTP client ignores abort', () async {
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final abort = Completer<void>();
    final engine = SourceEngine(
      client: MockClient((_) => Completer<http.Response>().future),
    );
    addTearDown(engine.close);

    final pending = engine.search(source, '书', abortTrigger: abort.future);
    abort.complete();

    await expectLater(
      pending.timeout(const Duration(milliseconds: 200)),
      throwsA(
        isA<SourceException>().having(
          (error) => error.message,
          'message',
          contains('取消'),
        ),
      ),
    );
  });

  test(
    'cancels catalog loading even when the HTTP client ignores abort',
    () async {
      final source = importer.parse(jsonEncode(sourceJson())).single;
      final abort = Completer<void>();
      final engine = SourceEngine(
        client: MockClient((_) => Completer<http.Response>().future),
      );
      addTearDown(engine.close);

      final pending = engine.loadBook(
        source,
        bookResult(),
        abortTrigger: abort.future,
      );
      abort.complete();

      await expectLater(
        pending.timeout(const Duration(milliseconds: 200)),
        throwsA(
          isA<SourceException>().having(
            (error) => error.message,
            'message',
            contains('取消'),
          ),
        ),
      );
    },
  );

  test(
    'cancels chapter loading even when the HTTP client ignores abort',
    () async {
      final source = importer.parse(jsonEncode(sourceJson())).single;
      final abort = Completer<void>();
      final engine = SourceEngine(
        client: MockClient((_) => Completer<http.Response>().future),
      );
      addTearDown(engine.close);

      final pending = engine.loadChapter(
        source,
        Chapter(
          id: 'chapter-1',
          title: '第一章',
          url: 'https://books.example/chapter/1',
        ),
        abortTrigger: abort.future,
      );
      abort.complete();

      await expectLater(
        pending.timeout(const Duration(milliseconds: 200)),
        throwsA(
          isA<SourceTransportException>().having(
            (error) => error.kind,
            'kind',
            SourceTransportErrorKind.cancelled,
          ),
        ),
      );
    },
  );

  test('times out rather than leaving search busy indefinitely', () async {
    final source = importer.parse(jsonEncode(sourceJson())).single;
    final engine = SourceEngine(
      client: MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 20),
    );
    await expectLater(
      engine.search(source, '书'),
      throwsA(isA<SourceException>()),
    );
  });
}
