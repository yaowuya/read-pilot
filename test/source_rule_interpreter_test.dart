import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:read_pilot/services/source_runtime/rule_interpreter.dart';
import 'package:read_pilot/services/source_runtime/rule_session.dart';
import 'package:read_pilot/services/source_runtime/rule_tokenizer.dart';
import 'package:read_pilot/services/source_runtime/script_runtime.dart';

class _RecordingScriptRuntime extends SandboxedScriptRuntime {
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
  test('tokenizer splits operators only at the top level', () {
    const tokenizer = RuleTokenizer();

    expect(
      tokenizer.splitTopLevel(
        '@CSS:a[href="x&&y"]@text&&@CSS:.author@text',
        '&&',
      ),
      ['@CSS:a[href="x&&y"]@text', '@CSS:.author@text'],
    );
    expect(
      tokenizer.splitTopLevel(
        r'@Json:$.books[?(@.name=="A||B")]||@Json:$.fallback',
        '||',
      ),
      [r'@Json:$.books[?(@.name=="A||B")]', r'@Json:$.fallback'],
    );
  });

  test(
    'concurrent chapter interpreters isolate their variables and keep limits',
    () {
      final parent = RuleInterpreter(
        maxOutputCharacters: 120,
        session: RuleSession(
          maxEntries: 1,
          maxKeyCharacters: 4,
          maxValueCharacters: 8,
        ),
      );
      parent.session.put('name', '先前工作');
      final reading = parent.withFreshSession();
      final prefetch = parent.withFreshSession();
      reading.session.put('name', '正文');
      expect(prefetch.session.get('name'), isEmpty);
      prefetch.session.put('name', '预取');
      expect(reading.session.get('name'), '正文');
      expect(parent.session.get('name'), '先前工作');
      expect(prefetch.maxOutputCharacters, 120);
      expect(() => prefetch.session.put('more', '1'), throwsFormatException);
      expect(
        () => reading.session.put('name', '123456789'),
        throwsFormatException,
      );
    },
  );

  test('interpreter preserves existing CSS selection and accessors', () {
    final root = RuleNode.html(
      html.parse('''
            <main>
              <div class="book"><a href="/1">第一本</a><span>附注</span></div>
              <div class="book"><a href="/2">第二本<script>隐藏</script></a></div>
            </main>
          ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    final books = interpreter.select(root, '@CSS:.book');

    expect(books, hasLength(2));
    expect(interpreter.extract(books.first, '@CSS:a@text'), '第一本');
    expect(interpreter.extractFirst(root, '@CSS:.book a@text'), '第一本');
    expect(interpreter.extract(books.first, '@CSS:a@href'), '/1');
    expect(interpreter.extract(books.first, '@CSS:@ownText'), '');
    expect(interpreter.extract(books.last, '@CSS:a@text'), '第二本');
    expect(interpreter.extract(books.first, '@CSS:a@html'), contains('<a'));
  });

  test('only a bare linked-card book URL may address the anchor itself', () {
    final item = RuleNode.html(
      html
          .parseFragment('''
      <a href="/work"><object><a href="/editor">编者</a></object></a>
    ''')
          .children
          .single,
    );
    final interpreter = RuleInterpreter();
    expect(interpreter.extractBookUrl(item, 'a@href'), '/work');
    expect(interpreter.extractBookUrl(item, '@CSS:a@href'), '/editor');
    expect(interpreter.extractFirst(item, 'a@href'), '/editor');
  });

  test('JSON link substitutions respect field, slot and output budgets', () {
    final bounded = RuleInterpreter(maxOutputCharacters: 32);
    final row = RuleNode.json({'code': 'a', 'wide': 'x' * 513});
    expect(bounded.extractBookUrl(row, r'/read/{{$.code}}'), '/read/a');
    expect(bounded.extractBookUrl(row, r'/read/{{$.wide}}'), isEmpty);
    expect(bounded.extractBookUrl(row, '/${r'{{$.code}}' * 17}'), isEmpty);
    expect(
      bounded.extractBookUrl(row, '/${'a' * 31}${r'{{$.code}}'}'),
      isEmpty,
    );
  });

  test('a selector the engine cannot parse matches nothing', () {
    // package:html throws UnimplementedError (an Error, not an Exception) for
    // more complex CSS — `:nth-of-type(An+B)`, `:not(...)` of a selector
    // list, `:has`. Real书源 use them, and letting the error escape turned a
    // selector the engine simply cannot run into "网站失效" on the source and a
    // `// Error:` note in its comment.
    final root = RuleNode.html(
      html
          .parse('<div><p class="a">一</p><p class="a">二</p></div>')
          .documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(
      () => interpreter.select(root, '@CSS:p:nth-of-type(2n)'),
      returnsNormally,
    );
    expect(interpreter.select(root, '@CSS:p:nth-of-type(2n)'), isEmpty);
    expect(interpreter.extractFirst(root, '@CSS:p:nth-of-type(2n)@text'), '');
    // A later fallback branch still wins, which is the whole point.
    expect(
      interpreter.extract(root, '@CSS:p:nth-of-type(2n)@text||@CSS:.a@text'),
      '一\n二',
    );
  });

  test('interpreter uses the first non-empty fallback branch', () {
    final root = RuleNode.html(
      html.parse('<div><h1 class="title">月下读书</h1></div>').documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(
      interpreter.extract(root, '@CSS:.missing@text||@CSS:.title@text'),
      '月下读书',
    );
    expect(
      interpreter.select(root, '@CSS:.missing||@CSS:.title'),
      hasLength(1),
    );
  });

  test('interpreter translates common legacy selector chains', () {
    final root = RuleNode.html(
      html.parse('''
        <section id="catalog">
          <div class="book"><a href="/1">第一本</a></div>
          <div class="book"><a href="/2">第二本</a></div>
        </section>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(interpreter.select(root, 'id.catalog@tag.div'), hasLength(2));
    expect(interpreter.extract(root, 'class.book@tag.a@text'), '第一本\n第二本');
    expect(interpreter.extract(root, 'class.book@tag.a@href'), '/1\n/2');
  });

  test('interpreter handles bare accessors and exact-text legacy links', () {
    final root = RuleNode.html(
      html.parse('''
        <div id="list"><a href="/chapter/1">第一章</a></div>
        <nav><a href="/chapter/2">下一页</a></nav>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();
    final chapter = interpreter.select(root, '@CSS:#list a').single;

    expect(interpreter.extract(chapter, 'text'), '第一章');
    expect(interpreter.extract(chapter, 'href'), '/chapter/1');
    expect(interpreter.extract(root, 'text.下一页@href'), '/chapter/2');
  });

  test('interpreter evaluates the safe HTML XPath subset', () {
    final root = RuleNode.html(
      html.parse('''
        <main>
          <h1>目录</h1>
          <div class="book featured"><a href="/1">第一本</a></div>
          <div class="book"><a href="/2">第二本</a></div>
          <ul><li>A1</li><li>A2</li></ul>
          <ul><li>B1</li><li>B2</li></ul>
          <section id="axes"><a id="direct">直系</a><div><a id="nested">后代</a></div></section>
          <div class="outer"><div class="inner"><a id="shared">共享后代</a></div></div>
        </main>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    final books = interpreter.select(
      root,
      r'@XPath://div[contains(@class,"book")]',
    );

    expect(books, hasLength(2));
    expect(interpreter.extract(root, r'@XPath://h1/text()'), '目录');
    expect(interpreter.extract(books.first, r'@XPath:.//a/@href'), '/1');
    expect(
      interpreter.extract(root, r'@XPath://div[@class="book"][1]//a/text()'),
      '第二本',
    );
    expect(interpreter.extract(root, r'@XPath://ul/li[1]/text()'), 'A1\nB1');
    expect(
      interpreter.extract(root, r'@XPath://section[@id="axes"]/a/@id'),
      'direct',
    );
    expect(
      interpreter.extract(root, r'@XPath://section[@id="axes"]//a/@id'),
      'direct\nnested',
    );
    expect(
      interpreter.extract(root, r'@XPath:/html/body/main/h1/text()'),
      '目录',
    );
    expect(
      interpreter.extract(root, r'@XPath://html/body/main/h1/text()'),
      '目录',
    );
    expect(
      interpreter.extract(root, r'@XPath://div//a[@id="shared"]/@id'),
      'shared',
    );
    expect(
      () => interpreter.select(root, r'@XPath://div[starts-with(@class,"b")]'),
      throwsFormatException,
    );
  });

  test('interpreter selects JSONPath fields, indices and wildcards', () {
    final root = RuleNode.json(
      jsonDecode('''
        {
          "books": [
            {"name": "第一本", "tags": ["古典", "短篇"]},
            {"name": "第二本", "tags": ["现代"]}
          ]
        }
      '''),
    );
    final interpreter = RuleInterpreter();

    final books = interpreter.select(root, r'@Json:$.books[*]');

    expect(books, hasLength(2));
    expect(interpreter.extract(books.first, r'@Json:$.name'), '第一本');
    expect(interpreter.extract(root, r'@Json:$.books[1].name'), '第二本');
    expect(interpreter.extract(root, r'@Json:$.books[0].tags[*]'), '古典\n短篇');
  });

  test('interpreter supports RFC JSONPath filter selectors', () {
    final root = RuleNode.json(
      jsonDecode('''
        {
          "books": [
            {"name": "短篇", "score": 7},
            {"name": "长篇", "score": 9},
            {"name": "经典", "score": 10}
          ]
        }
      '''),
    );
    final interpreter = RuleInterpreter();

    expect(
      interpreter.extract(root, r'@Json:$.books[?@.score >= 8].name'),
      '长篇\n经典',
    );
  });

  test(
    'interpreter sends only extracted result to post-processing JS',
    () async {
      final root = RuleNode.html(
        html.parse('<article id="content">正文广告</article>').documentElement!,
      );
      final runtime = _RecordingScriptRuntime()..result = '正文';
      final interpreter = RuleInterpreter();

      final value = await interpreter.extractWithScripts(
        root,
        '@CSS:#content@text@js:result.replace(/广告/g, "")',
        scriptRuntime: runtime,
      );

      expect(value, '正文');
      expect(runtime.script, 'result.replace(/广告/g, "")');
      expect(runtime.library, '');
      expect(runtime.globals, {'result': '正文广告'});
    },
  );

  test('a list script result becomes JSON rows or HTML children', () {
    final interpreter = RuleInterpreter();

    final rows = interpreter.nodesFromScriptList('[{"name":"甲","url":"/1"}]');
    expect(rows, hasLength(1));
    expect(interpreter.extractFirst(rows.single, r'$.name'), '甲');

    final cards = interpreter.nodesFromScriptList(
      '<div class="book"><a href="/1">甲</a></div>',
    );
    expect(interpreter.extractFirst(cards.single, '@CSS:a@text'), '甲');
    expect(interpreter.extractFirst(cards.single, '@CSS:a@href'), '/1');

    expect(
      () => interpreter.nodesFromScriptList(List.filled(10001, '甲').join('\n')),
      throwsFormatException,
    );
  });

  test('interpreter forwards a pure helper library to the sandbox', () async {
    final root = RuleNode.html(
      html.parse('<article id="content">正文</article>').documentElement!,
    );
    final runtime = _RecordingScriptRuntime()..result = '正文';
    const library = 'function helper(value) { return value.trim(); }';

    await RuleInterpreter().extractWithScripts(
      root,
      '@CSS:#content@text@js:helper(result)',
      scriptRuntime: runtime,
      library: library,
    );

    expect(runtime.script, 'helper(result)');
    expect(runtime.library, library);
  });

  test(
    'field post-processing refuses host APIs before sandbox evaluation',
    () async {
      final root = RuleNode.html(
        html.parse('<article>正文</article>').documentElement!,
      );
      final interpreter = RuleInterpreter();
      for (final script in [
        'java.getText()',
        'Packages.example',
        'typeof fetch',
      ]) {
        final runtime = _RecordingScriptRuntime()..result = '不应求值';
        await expectLater(
          interpreter.extractWithScripts(
            root,
            '@CSS:article@text@js:$script',
            scriptRuntime: runtime,
          ),
          throwsA(
            isA<SourceScriptException>().having(
              (error) => error.kind,
              'kind',
              SourceScriptErrorKind.unsupported,
            ),
          ),
          reason: script,
        );
        expect(runtime.script, isNull);
      }
    },
  );

  test('interpreter applies bounded regex replacement rules', () {
    final root = RuleNode.html(
      html.parse('<h1 class="title">月   下 阅读</h1>').documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(interpreter.extract(root, r'@CSS:.title@text##\s+## '), '月 下 阅读');
    // Unsafe / empty cleanup rules keep the CSS extraction instead of failing.
    expect(
      interpreter.extract(root, r'@CSS:.title@text##(a+)+$##'),
      '月   下 阅读',
    );
    expect(interpreter.extract(root, r'@CSS:.title@text##x?##y'), '月   下 阅读');
    expect(
      interpreter.extract(root, '@CSS:.title@text##月##${'y' * 4097}'),
      '月   下 阅读',
    );
    final ambiguous =
        '^${List.filled(80, 'a?').join()}'
        '${List.filled(80, 'a').join()}b\$';
    expect(
      interpreter.extract(
        RuleNode.html(html.parse('<h1>${'a' * 80}</h1>').documentElement!),
        '@CSS:h1@text##$ambiguous##x',
      ),
      'a' * 80,
    );
    expect(interpreter.extract(root, r'@CSS:.title@text##'), '月   下 阅读');
  });

  test('### replaces only the first matched field substring', () {
    final root = RuleNode.html(
      html
          .parse('<h1 id="title">before item-12 and item-34 after</h1>')
          .documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(
      interpreter.extract(root, r'@CSS:#title@text##item-(\d+)##item#$1###'),
      'item#12',
    );
  });

  test('a first-match miss returns empty and allows a fallback', () {
    final root = RuleNode.json({'text': 'preface', 'backup': 'other title'});
    final interpreter = RuleInterpreter();
    const rule = r'$.text##item-\d+##found###';

    expect(interpreter.extract(root, rule), isEmpty);
    expect(interpreter.extract(root, '$rule || \$.backup'), 'other title');
  });

  test('first-match replacement runs inside the matched substring', () {
    final root = RuleNode.json({'text': 'before item: after'});

    expect(
      RuleInterpreter().extract(root, r'$.text##item(?=:)##tag###'),
      'item',
    );
  });

  test('an empty first-match replacement returns empty', () {
    final root = RuleNode.json({'text': 'before item after'});

    expect(RuleInterpreter().extract(root, r'$.text##item#####'), isEmpty);
  });

  test('ordinary field replacements preserve literal hashes', () {
    final root = RuleNode.json({'text': 'before item after'});
    final interpreter = RuleInterpreter();

    expect(interpreter.extract(root, r'$.text##item###'), 'before # after');
    expect(
      interpreter.extract(root, r'$.text##item##a###b##'),
      'before a###b## after',
    );
  });

  test('invalid first-match cleanup keeps the field text', () {
    final root = RuleNode.json({'text': 'before item after'});
    final interpreter = RuleInterpreter();

    for (final rule in [
      r'$.text##(a+)+##tag###',
      r'$.text##[##tag###',
      r'$.text##(?=item)##tag###',
      r'$.text####tag###',
    ]) {
      expect(
        interpreter.extract(root, rule),
        'before item after',
        reason: rule,
      );
    }
  });

  test('first-match field cleanup keeps its input and output limits', () {
    final text = 'a' * (256 * 1024 + 1);
    expect(
      RuleInterpreter().extract(
        RuleNode.json({'text': text}),
        r'$.text##a##b###',
      ),
      text,
    );
    expect(
      RuleInterpreter(
        maxOutputCharacters: 8,
      ).extract(RuleNode.json({'text': 'a and a'}), r'$.text##a##012345678###'),
      'a and a',
    );
  });

  test('first-match field cleanup stops before excess later matches', () {
    final root = RuleNode.json({'text': 'a' * 10001});
    final interpreter = RuleInterpreter();

    expect(interpreter.extract(root, r'$.text##a##b###'), 'b');
    expect(interpreter.extract(root, r'$.text##a##b'), 'a' * 10001);
  });

  test('interpreter resolves legacy positional selector suffixes', () {
    final root = RuleNode.html(
      html.parse('''
        <div class="options">
          <span>一</span><span>二</span><span>三</span>
        </div>
        <div class="book"><a href="/1">第一本</a></div>
        <div class="book"><a href="/2">第二本</a></div>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    // `span.0` 是 Legado 的下标写法：先选中全部 span，再取第 0 个。
    expect(interpreter.extract(root, '@CSS:.options span.0@text'), '一');
    expect(interpreter.extract(root, '@CSS:.options span.2@text'), '三');
    expect(interpreter.extract(root, '@CSS:.options span.-1@text'), '三');
    expect(
      interpreter.extract(root, '@CSS:.options span.10@text'),
      isEmpty,
      reason: '越界下标应返回空值而不是抛错',
    );
    // 老式 class./tag. 语法同样支持下标。
    expect(interpreter.extract(root, 'class.book.1@tag.a@text'), '第二本');
    expect(interpreter.extract(root, 'class.book.1@tag.a@href'), '/2');
    // 选择阶段的下标只保留命中的元素。
    expect(interpreter.select(root, '@CSS:.options span.1'), hasLength(1));
    expect(interpreter.select(root, '@CSS:.options span.1').first, isNotNull);
  });

  test('interpreter contains selector parse errors inside a branch', () {
    final root = RuleNode.html(
      html.parse('<div class="title"><h1>月下读书</h1></div>').documentElement!,
    );
    final interpreter = RuleInterpreter();

    // 无法解析的选择器不应把英文解析错误抛给阅读界面。
    expect(interpreter.extract(root, '@CSS:span.0.@text'), isEmpty);
    expect(interpreter.extract(root, '@CSS:.a..b@text'), isEmpty);
    // 损坏的分支应回退到后面的分支。
    expect(
      interpreter.extract(root, '@CSS:span.0.@text||@CSS:.title h1@text'),
      '月下读书',
    );
    expect(
      interpreter.select(root, '@CSS:span.0.||@CSS:.title h1'),
      hasLength(1),
    );
  });

  test('interpreter keeps comma selectors working with indexes', () {
    final root = RuleNode.html(
      html.parse('''
        <ul>
          <li class="a">一</li><li class="a">二</li>
          <li class="b">三</li><li class="b">四</li>
        </ul>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(interpreter.extract(root, '@CSS:.a@text'), '一\n二');
    expect(interpreter.extract(root, '@CSS:.a.1@text'), '二');
    expect(interpreter.extract(root, '@CSS:.a, .b@text'), '一\n二\n三\n四');
    // 逗号两侧分别按下标取，再按文档顺序合并。
    expect(interpreter.extract(root, '@CSS:.a.0, .b.1@text'), '一\n四');
  });

  test('&& concatenates select and extract branches', () {
    final root = RuleNode.html(
      html.parse('''
        <main>
          <a class="title" href="/t">书名</a>
          <span class="author">作者甲</span>
        </main>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    final nodes = interpreter.select(root, '@CSS:.title&&@CSS:.author');
    expect(nodes, hasLength(2));
    expect(
      interpreter.extract(root, '@CSS:.title@text&&@CSS:.author@text'),
      '书名\n作者甲',
    );
    expect(
      interpreter.extract(root, '@CSS:.missing@text&&@CSS:.author@text'),
      '作者甲',
    );
  });

  test('%% interleaves branch results by index', () {
    final root = RuleNode.html(
      html.parse('''
        <ul>
          <li class="a">A1</li><li class="a">A2</li>
          <li class="b">B1</li><li class="b">B2</li><li class="b">B3</li>
        </ul>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    final nodes = interpreter.select(root, '@CSS:.a%%@CSS:.b');
    expect(nodes, hasLength(4));
    expect(
      [for (final n in nodes) interpreter.extract(n, 'text')],
      ['A1', 'B1', 'A2', 'B2'],
    );
    expect(
      interpreter.extract(root, '@CSS:.a@text%%@CSS:.b@text'),
      'A1\nB1\nA2\nB2',
    );
  });

  test('first top-level || still short-circuits before later combines', () {
    final root = RuleNode.html(
      html
          .parse('<div><h1 class="title">月下</h1><p class="sub">副标题</p></div>')
          .documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(
      interpreter.extract(
        root,
        '@CSS:.title@text||@CSS:.sub@text&&@CSS:.missing@text',
      ),
      '月下',
    );
    expect(
      interpreter.extract(
        root,
        '@CSS:.missing@text||@CSS:.title@text&&@CSS:.sub@text',
      ),
      '月下\n副标题',
    );
  });

  test('put stores extracted values for later get in the same session', () {
    final root = RuleNode.html(
      html.parse('''
        <div>
          <span class="author">李白</span>
          <h1 class="title">静夜思</h1>
        </div>
      ''').documentElement!,
    );
    final interpreter = RuleInterpreter();

    expect(
      interpreter.extract(
        root,
        '@put:{"author":"@CSS:.author@text"}@CSS:.title@text',
      ),
      '静夜思',
    );
    expect(interpreter.session.get('author'), '李白');
    expect(
      interpreter.extract(
        root,
        '@put:{"label":"夜"}@CSS:.title@text##@get:{label}##*',
      ),
      '静*思',
    );
  });

  test('standalone get returns stored text without evaluating it', () async {
    const stored = '@js:1 + 1';
    final root = RuleNode.json({'snippet': stored});
    final interpreter = RuleInterpreter(maxOutputCharacters: stored.length);
    final runtime = _RecordingScriptRuntime()..result = 2;

    final value = await interpreter.extractWithScripts(
      root,
      r'@put:{"saved":"$.snippet"} @GET:{ saved } ',
      scriptRuntime: runtime,
      firstOnly: true,
    );

    expect(value, stored);
    expect(runtime.script, isNull);
    expect(interpreter.extract(root, '@get:{saved}'), stored);
    expect(interpreter.extractFirst(root, '@get:{saved}'), stored);
    expect(interpreter.extract(root, '@get:{missing}'), isEmpty);
    expect(
      interpreter.extract(root, '@put:{"long":"0123456789"}@get:{long}'),
      isEmpty,
    );
  });

  test('put rejects oversized keys and session entry caps', () {
    final root = RuleNode.html(
      html.parse('<div class="t">值</div>').documentElement!,
    );
    final interpreter = RuleInterpreter(session: RuleSession(maxEntries: 1));
    final hugeKey = 'k' * 65;

    expect(
      () => interpreter.extract(root, '@put:{"$hugeKey":"x"}@CSS:.t@text'),
      throwsFormatException,
    );
    expect(
      interpreter.extract(root, '@put:{"a":"@CSS:.t@text"}@CSS:.t@text'),
      '值',
    );
    expect(
      () => interpreter.extract(root, '@put:{"b":"@CSS:.t@text"}@CSS:.t@text'),
      throwsFormatException,
    );
  });
}
