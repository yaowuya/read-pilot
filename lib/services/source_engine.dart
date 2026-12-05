import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

import '../domain/book.dart';
import '../domain/book_source.dart';
import '../domain/explore_kind.dart';
import '../domain/source_definition.dart';
import '../domain/source_rule_support.dart';
import 'source_importer.dart';
import 'source_runtime/concurrent_rate_limiter.dart';
import 'source_runtime/content_normalizer.dart';
import 'source_runtime/content_replacement.dart';
import 'source_runtime/request_plan.dart';
import 'source_runtime/request_planner.dart';
import 'source_runtime/rule_interpreter.dart';
import 'source_runtime/script_runtime.dart';
import 'source_runtime/source_health_retry.dart';
import 'source_runtime/source_transport.dart';

enum SourceFailureKind {
  other,

  /// The source's rules cannot produce this content: an unsupported script or
  /// selector, a missing rule, or an empty result. Another same-book source
  /// may still work, unlike a transport failure.
  unreadable,
  timeout,
  offline,
  loginRequired,
}

class SourceException implements Exception {
  const SourceException(this.message, {this.kind = SourceFailureKind.other});
  final String message;
  final SourceFailureKind kind;
  @override
  String toString() => message;
}

class SourceEngine {
  SourceEngine({
    http.Client? client,
    RequestPlanner? planner,
    RuleInterpreter? interpreter,
    SandboxedScriptRuntime? scriptRuntime,
    this.timeout = const Duration(seconds: 15),
    this.maxResponseBytes = 2 * 1024 * 1024,
  }) : _planner = planner ?? const RequestPlanner(),
       _interpreter = interpreter ?? RuleInterpreter(),
       _scriptRuntime = scriptRuntime ?? const SandboxedScriptRuntime(),
       _transport = SourceTransport(
         client: client,
         timeout: timeout,
         maxResponseBytes: maxResponseBytes,
       );

  static const _maxChapters = 10000;
  static const _maxDomNodes = 50000;

  /// 目录分页的请求次数上限。目录页通常只列几十章，500 页早已远超
  /// [_maxChapters] 能容纳的章节数，所以真实书源不会撞到它；它只用来兜住
  /// “下一页永远有新内容”的病态书源。到上限时保留已解析的目录继续阅读，
  /// 不再整本书报错——早先的固定页数上限会让长篇书籍无法加入书架。
  static const _maxTocPages = 500;

  /// 连续这么多页都没有解析到新章节，就认为目录已经走到尽头。有的书源会给出
  /// 不断变化的“下一页”链接却始终重复同样的内容，此时保留已解析的目录继续使用，
  /// 而不是让整本书因为目录翻不完而无法加入书架。
  static const _maxStalledTocPages = 10;

  /// 正文分页上限。Legado 只靠 URL 去重做保护，真实书源里一章被拆成十几页很常见，
  /// 所以这里给一个宽松的安全上限：到达上限就带着已取到的正文停下，而不是整章报错。
  static const _maxContentPages = 50;

  final RequestPlanner _planner;
  final RuleInterpreter _interpreter;
  final SandboxedScriptRuntime _scriptRuntime;
  final SourceTransport _transport;
  final ConcurrentRateLimiters _rateLimiters = ConcurrentRateLimiters();
  final Duration timeout;
  final int maxResponseBytes;

  void close() {
    _transport.close();
    unawaited(_scriptRuntime.close());
  }

  Future<List<Book>> search(
    BookSource source,
    String keyword, {
    int page = 1,
    Future<void>? abortTrigger,
  }) async {
    if (keyword.trim().isEmpty) return [];
    final interpreter = _interpreter.withFreshSession();
    if (source.searchUrl.isEmpty) {
      throw const SourceException('缺少必填字段 searchUrl。');
    }
    final rules = source.searchRules;
    _requireRules(rules, 'ruleSearch', const ['bookList', 'name', 'bookUrl']);
    final targets = _searchTargets(source.searchUrl);
    final variables = {'key': keyword.trim(), 'page': page};
    if (targets.length == 1) {
      final response = await _fetch(
        source,
        targets.single,
        variables: variables,
        abortTrigger: abortTrigger,
      );
      return _filterSearchKeyword(
        source,
        keyword,
        await _parseBookList(
          source,
          response,
          rules,
          interpreter: interpreter,
          ruleSetName: 'ruleSearch',
          fallbackCategory: '网络',
        ),
      );
    }

    final books = <String, Book>{};
    Object? firstError;
    var succeeded = 0;
    for (final target in targets) {
      await _throwIfCancelled(abortTrigger);
      try {
        final response = await _fetch(
          source,
          target,
          variables: variables,
          abortTrigger: abortTrigger,
        );
        final parsed = await _parseBookList(
          source,
          response,
          rules,
          interpreter: interpreter,
          ruleSetName: 'ruleSearch',
          fallbackCategory: '网络',
        );
        succeeded++;
        for (final book in parsed) {
          books.putIfAbsent(book.id, () => book);
        }
      } catch (error) {
        firstError ??= error;
      }
    }
    if (books.isEmpty && succeeded == 0 && firstError != null) {
      Error.throwWithStackTrace(firstError, StackTrace.current);
    }
    return _filterSearchKeyword(source, keyword, books.values.toList());
  }

  /// Legado drops unrelated hits when `checkKeyWord` is set. The field is only a
  /// switch here: the searched keyword is what the title must contain.
  List<Book> _filterSearchKeyword(
    BookSource source,
    String keyword,
    List<Book> books,
  ) {
    if (source.checkKeyWord.isEmpty) return books;
    final key = keyword.trim().toLowerCase();
    if (key.isEmpty) return books;
    return [
      for (final book in books)
        if (book.title.toLowerCase().contains(key)) book,
    ];
  }

  /// One search URL per line. A whole-value script stays one target.
  List<String> _searchTargets(String searchUrl) {
    if (SourceDefinition.requestScriptOf(searchUrl) != null) {
      return [searchUrl];
    }
    final lines = [
      for (final line in searchUrl.split(RegExp(r'\r?\n')))
        if (line.trim().isNotEmpty && !_isSearchComment(line)) line.trim(),
    ];
    if (lines.isEmpty) {
      throw const SourceException('缺少必填字段 searchUrl。');
    }
    if (lines.length > 8) {
      throw const SourceException('搜索地址最多 8 条。');
    }
    return lines;
  }

  bool _isSearchComment(String line) {
    final trimmed = line.trimLeft();
    return trimmed.startsWith('//') || trimmed.startsWith('#');
  }

  /// Loads one page of an explore category.
  ///
  /// [exploreInfo] carries the values a source's own form items collected (text
  /// fields, toggles, selects), which legado threads into the category URL as
  /// `{{name}}` placeholders. It is sent as request variables rather than as a
  /// script context because this runtime has no script engine.
  Future<List<Book>> explore(
    BookSource source,
    SourceExploreEntry entry, {
    int page = 1,
    Map<String, String> exploreInfo = const {},
    Future<void>? abortTrigger,
  }) async {
    final interpreter = _interpreter.withFreshSession();
    final rules = source.exploreRules;
    _requireRules(rules, 'ruleExplore', const ['bookList', 'name', 'bookUrl']);
    final response = await _fetch(
      source,
      entry.url,
      variables: {'page': page, ...exploreInfo},
      abortTrigger: abortTrigger,
    );
    return await _parseBookList(
      source,
      response,
      rules,
      interpreter: interpreter,
      ruleSetName: 'ruleExplore',
      fallbackCategory: entry.title,
    );
  }

  /// Resolves a pure `@js:` / `<js>` explore URL, then parses the categories.
  ///
  /// Host-bridge scripts are not run. Static explore URLs are parsed as they
  /// stand.
  Future<ExploreKindSet> resolveExploreKinds(BookSource source) async {
    final url = source.definition.exploreUrl ?? '';
    final script = SourceDefinition.requestScriptOf(url);
    if (script == null || !SourceDefinition.isSandboxedLibrary(script)) {
      return source.exploreKindSet;
    }
    try {
      final result = await _scriptRuntime.evaluate(
        script,
        globals: {'baseUrl': source.id},
        library: source.sandboxedJsLib,
      );
      final text = switch (result) {
        null => '',
        String() => result,
        Map() || List() => jsonEncode(result),
        _ => result.toString(),
      };
      if (text.trim().isEmpty) {
        return const ExploreKindSet(unsupportedReason: '发现脚本没有返回分类。');
      }
      return parseExploreKinds(text, sourceName: source.name);
    } on SourceScriptException catch (error) {
      return ExploreKindSet(unsupportedReason: error.message);
    }
  }

  void _requireRules(
    Map<String, String> rules,
    String setName,
    List<String> fields,
  ) {
    for (final field in fields) {
      _requiredRule(rules, setName, field);
    }
  }

  String _requiredRule(
    Map<String, String> rules,
    String setName,
    String field,
  ) {
    final value = rules[field];
    if (value == null || value.trim().isEmpty) {
      throw SourceException(
        '缺少必填规则 $setName.$field。',
        kind: SourceFailureKind.unreadable,
      );
    }
    return value;
  }

  /// A selector outside the safe subset is a rule failure, not a transport one.
  String _extractBookUrl(
    RuleNode element,
    String? rule,
    RuleInterpreter interpreter,
  ) {
    try {
      return interpreter.extractBookUrl(element, rule);
    } on FormatException catch (error) {
      throw SourceException(error.message, kind: SourceFailureKind.unreadable);
    }
  }

  Future<List<Book>> _parseBookList(
    BookSource source,
    _Page response,
    Map<String, String> rules, {
    required RuleInterpreter interpreter,
    required String ruleSetName,
    required String fallbackCategory,
  }) async {
    final root = _ruleRoot(response.body, rules.values, interpreter);
    final books = <String, Book>{};
    final items = await _selectList(
      root,
      _requiredRule(rules, ruleSetName, 'bookList'),
      source: source,
      interpreter: interpreter,
      raw: response.body,
      ruleSet: ruleSetName,
      field: 'bookList',
    );
    for (final element in items) {
      final title = _bookName(
        await _extractRule(
          element,
          rules['name'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        ),
      );
      final rawUrl = SourceDefinition.isSandboxedPostProcess(rules['bookUrl'])
          ? await _extractRule(
              element,
              rules['bookUrl'],
              source: source,
              interpreter: interpreter,
              firstOnly: true,
            )
          : _extractBookUrl(element, rules['bookUrl'], interpreter);
      final url = _link(response.url, rawUrl);
      if (title.isEmpty || url == null || !_allowsBookUrl(source, url)) {
        continue;
      }
      final author = _bookAuthor(
        await _extractRule(
          element,
          rules['author'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        ),
      );
      final category = _kindList(
        await _extractRule(
          element,
          rules['kind'],
          source: source,
          interpreter: interpreter,
        ),
      );
      final intro = await _extractRule(
        element,
        rules['intro'],
        source: source,
        interpreter: interpreter,
      );
      final cover = await _extractRule(
        element,
        rules['coverUrl'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      );
      final latestChapter = _latestChapter(
        await _extractRule(
          element,
          rules['lastChapter'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        ),
      );
      final wordCount = _wordCount(
        await _extractRule(
          element,
          rules['wordCount'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        ),
      );
      final updatedAt = _chapterUpdatedAt(
        await _extractRule(
          element,
          rules['updateTime'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        ),
      );
      final id = '${source.id}::$url';
      books[id] = Book(
        id: id,
        title: title,
        author: author.isEmpty ? '作者未提供' : author,
        description: intro,
        category: category.isEmpty ? fallbackCategory : category,
        coverStyle: books.length % 6,
        sourceLabel: source.name,
        sourceId: source.id,
        url: url.toString(),
        coverUrl: _link(response.url, cover)?.toString(),
        latestChapter: latestChapter,
        wordCount: wordCount,
        updatedAt: updatedAt,
        provenance: '来自你导入的书源 ${source.name}，请确认内容使用授权。',
        addedAt: DateTime.now(),
      );
    }
    return books.values.toList();
  }

  /// Refreshes descriptive fields without loading or replacing the chapter list.
  ///
  /// [canReName] follows Legado: a cover refresh passes false so an existing
  /// title and author stay put even when the source allows renaming.
  Future<Book> refreshBookInfo(
    BookSource source,
    Book result, {
    bool canReName = true,
  }) async {
    final interpreter = _interpreter.withFreshSession();
    return (await _loadBookInfo(
      source,
      result,
      interpreter: interpreter,
      canReName: canReName,
    )).book;
  }

  /// Loads a same-origin image through the source transport security policy.
  Future<Uint8List> loadCover(
    BookSource source,
    String coverUrl, {
    Future<void>? abortTrigger,
  }) async {
    final declared = Uri.tryParse(source.id);
    final requested = declared == null ? null : _link(declared, coverUrl);
    if (declared == null || requested == null) {
      throw const SourceException('封面地址必须是与书源同源的 HTTP(S) 链接。');
    }
    try {
      // Covers hit the same host, so they share the source's rate budget.
      await _rateLimiters.acquire(source.id, source.concurrentRate);
      final headerOverride = await _resolveHeaderScript(source, const {});
      final response = await _transport.execute(
        _planner.plan(
          source,
          requested.toString(),
          headerOverride: headerOverride,
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {declared.origin}),
        abortTrigger: abortTrigger,
        decodeText: false,
      );
      final mediaType = response.headers['content-type']
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (response.bytes.isEmpty || mediaType?.startsWith('image/') != true) {
        throw const SourceException('书源封面响应不是有效的图片。');
      }
      return Uint8List.fromList(response.bytes);
    } on SourceException {
      rethrow;
    } on SourceRuntimeException catch (error) {
      throw SourceException(error.message);
    } on SourceTransportException catch (error) {
      throw SourceException(error.message);
    } on FormatException {
      throw const SourceException('封面请求地址或选项格式无效。');
    }
  }

  /// Loads a book's catalog, cancelling in-flight source transport when asked.
  Future<Book> loadBook(
    BookSource source,
    Book result, {
    Future<void>? abortTrigger,
  }) async {
    final interpreter = _interpreter.withFreshSession();
    final info = await _loadBookInfo(
      source,
      result,
      interpreter: interpreter,
      abortTrigger: abortTrigger,
    );
    final tocRules = source.tocRules;
    _requireRules(tocRules, 'ruleToc', const [
      'chapterList',
      'chapterName',
      'chapterUrl',
    ]);
    final tocLink = await _extractRule(
      info.root,
      source.infoRules['tocUrl'],
      source: source,
      interpreter: interpreter,
      firstOnly: true,
    );
    final tocUri = tocLink.isEmpty
        ? info.detail.url
        : _link(info.detail.url, tocLink);
    if (tocUri == null) throw const SourceException('目录地址不是有效的 HTTP(S) 链接。');
    // 目录规则以 - 开头时倒序，以 + 开头时明确保持原序。这和 Legado 在
    // 默认不反转书架目录时的最终顺序一致。
    final tocOrder = _tocOrder(
      _requiredRule(tocRules, 'ruleToc', 'chapterList'),
    );
    final chapters = <String, Chapter>{};
    final visitedTocPages = <Uri>{};
    var pages = [tocUri].iterator;
    var readNextLinks = true;
    var stalledPages = 0;
    for (var page = 0; pages.moveNext(); page++) {
      await _throwIfCancelled(abortTrigger);
      final nextTocUri = pages.current;
      if (!visitedTocPages.add(nextTocUri)) break;
      // 到请求次数上限时保留已解析的目录：长篇书籍的目录可能有上百页，截断这里
      // 会整本书加不进书架，而丢掉尾部章节比“完全无法阅读”要好得多。
      if (page >= _maxTocPages) break;
      final toc = nextTocUri == info.detail.url
          ? info.detail
          : await _fetch(
              source,
              nextTocUri.toString(),
              abortTrigger: abortTrigger,
            );
      final tocRoot = _ruleRoot(toc.body, tocRules.values, interpreter);
      final knownChapters = chapters.length;
      final items = await _selectList(
        tocRoot,
        tocOrder.rule,
        source: source,
        interpreter: interpreter,
        raw: toc.body,
        ruleSet: 'ruleToc',
        field: 'chapterList',
      );
      for (final element in items) {
        final title = await _extractRule(
          element,
          tocRules['chapterName'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        );
        final rawUrl = await _extractRule(
          element,
          tocRules['chapterUrl'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        );
        final url = _link(toc.url, rawUrl);
        if (title.isEmpty) continue;
        final vipFlag = await _extractRule(
          element,
          tocRules['isVip'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        );
        final volumeFlag = await _extractRule(
          element,
          tocRules['isVolume'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        );
        final volume = _isSetFlag(volumeFlag);
        // 分卷常常没有链接。Legado 仍把它留在目录里，而不是整行丢掉。
        if (url == null && !volume) continue;
        final payFlag = await _extractRule(
          element,
          tocRules['isPay'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        );
        final updatedAt = _chapterUpdatedAt(
          await _extractRule(
            element,
            tocRules['updateTime'],
            source: source,
            interpreter: interpreter,
            firstOnly: true,
          ),
        );
        final key = url?.toString() ?? 'volume:${chapters.length}:$title';
        chapters[key] = Chapter(
          id: key,
          title: title,
          url: url?.toString(),
          vip: _isSetFlag(vipFlag),
          paid: _isSetFlag(payFlag),
          volume: volume,
          updatedAt: updatedAt,
        );
        if (chapters.length > _maxChapters) {
          throw const SourceException('目录超过 $_maxChapters 章，已停止导入，未保存截断结果。');
        }
      }
      stalledPages = chapters.length == knownChapters ? stalledPages + 1 : 0;
      // 书源可能给出永不重复的“下一页”地址却一直返回相同内容，此时同样保留
      // 已解析的目录，避免为了一个坏掉的翻页规则让整本书无法阅读。
      if (stalledPages >= _maxStalledTocPages) break;
      if (!readNextLinks) continue;
      final nextValue = await _extractRule(
        tocRoot,
        tocRules['nextTocUrl'],
        source: source,
        interpreter: interpreter,
        firstOnly: page > 0,
      );
      final links = _paginationLinks(
        toc,
        nextValue,
        firstPage: page == 0,
        invalidLinkMessage: '目录下一页地址不是有效的同源 HTTP(S) 链接。',
      );
      // Only a single first-page link starts a chain.
      readNextLinks = links.length == 1;
      pages = links.iterator;
    }
    if (chapters.isEmpty) {
      throw const SourceException(
        '没有解析到章节。请检查书源目录规则或网站是否需要登录。',
        kind: SourceFailureKind.unreadable,
      );
    }
    final ordered = tocOrder.reverse
        ? chapters.values.toList().reversed.toList()
        : chapters.values.toList();
    final formatted = await _formatChapterTitles(source, ordered);
    return info.book.copyWith(chapters: formatted);
  }

  static ({String rule, bool reverse}) _tocOrder(String rule) {
    final trimmed = rule.trimLeft();
    if (trimmed.startsWith('-')) {
      return (rule: trimmed.substring(1).trimLeft(), reverse: true);
    }
    if (trimmed.startsWith('+')) {
      return (rule: trimmed.substring(1).trimLeft(), reverse: false);
    }
    return (rule: rule, reverse: false);
  }

  /// Rewrites catalog titles with a pure `formatJs`. A script that names
  /// `java`, `Packages`, or `fetch` is skipped. A blank result keeps the title.
  Future<List<Chapter>> _formatChapterTitles(
    BookSource source,
    List<Chapter> chapters,
  ) async {
    final script = source.tocRules['formatJs']?.trim() ?? '';
    if (script.isEmpty || !SourceDefinition.isSandboxedLibrary(script)) {
      return chapters;
    }
    final formatted = <Chapter>[];
    for (var index = 0; index < chapters.length; index++) {
      final chapter = chapters[index];
      String? next;
      try {
        final result = await _scriptRuntime.evaluate(
          script,
          globals: {
            'index': index + 1,
            'title': chapter.title,
            'baseUrl': source.id,
          },
          library: source.sandboxedJsLib,
        );
        if (result is String) {
          final trimmed = result.trim();
          if (trimmed.isNotEmpty && trimmed != chapter.title) {
            next = trimmed.length <= 200 ? trimmed : trimmed.substring(0, 200);
          }
        }
      } on SourceScriptException {
        next = null;
      }
      formatted.add(
        next == null
            ? chapter
            : Chapter(
                id: chapter.id,
                title: next,
                url: chapter.url,
                vip: chapter.vip,
                paid: chapter.paid,
                volume: chapter.volume,
                updatedAt: chapter.updatedAt,
              ),
      );
    }
    return formatted;
  }

  Future<({Book book, _Page detail, RuleNode root})> _loadBookInfo(
    BookSource source,
    Book result, {
    required RuleInterpreter interpreter,
    Future<void>? abortTrigger,
    bool canReName = true,
  }) async {
    if (result.url == null) throw const SourceException('这本书没有可用的详情地址。');
    final detail = await _fetch(
      source,
      result.url!,
      abortTrigger: abortTrigger,
    );
    final rules = source.infoRules;
    var root = _ruleRoot(detail.body, rules.values, interpreter);
    final initRule = rules['init']?.trim() ?? '';
    // 详情 init 把后面的书名、作者、目录链接收进同一范围。带脚本或宿主桥的
    // init 不执行，范围保持整页。
    if (initRule.isNotEmpty &&
        SourceDefinition.isSandboxedLibrary(initRule) &&
        !_infoInitScript.hasMatch(initRule)) {
      root = interpreter.scope(root, initRule);
    }
    final title = _bookName(
      await _extractRule(
        root,
        rules['name'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      ),
    );
    final author = _bookAuthor(
      await _extractRule(
        root,
        rules['author'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      ),
    );
    final intro = await _extractRule(
      root,
      rules['intro'],
      source: source,
      interpreter: interpreter,
    );
    final kind = _kindList(
      await _extractRule(
        root,
        rules['kind'],
        source: source,
        interpreter: interpreter,
      ),
    );
    final coverUrl = _link(
      detail.url,
      await _extractRule(
        root,
        rules['coverUrl'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      ),
    )?.toString();
    final latestChapter = _latestChapter(
      await _extractRule(
        root,
        rules['lastChapter'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      ),
    );
    final wordCount = _wordCount(
      await _extractRule(
        root,
        rules['wordCount'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      ),
    );
    final updatedAt = _chapterUpdatedAt(
      await _extractRule(
        root,
        rules['updateTime'],
        source: source,
        interpreter: interpreter,
        firstOnly: true,
      ),
    );
    // canReName 是书源上的开关，不是从页面里取的值。没写时保留搜索得到的书名和作者。
    final allowRename =
        canReName && (rules['canReName']?.trim().isNotEmpty ?? false);
    return (
      book: result.copyWith(
        title: _renamedField(title, result.title, allowRename: allowRename),
        author: _renamedField(
          author,
          result.author,
          allowRename: allowRename,
          placeholder: result.author == '作者未提供',
        ),
        description: intro.isEmpty ? null : intro,
        category: kind.isEmpty ? null : kind,
        coverUrl: coverUrl,
        latestChapter: latestChapter.isEmpty ? null : latestChapter,
        wordCount: wordCount.isEmpty ? null : wordCount,
        updatedAt: updatedAt.isEmpty ? null : updatedAt,
      ),
      detail: detail,
      root: root,
    );
  }

  /// Loads chapter content, cancelling in-flight source transport when asked.
  /// [nextChapterUrl] marks where pagination must stop, not a URL to fetch.
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) async {
    final interpreter = _interpreter.withFreshSession();
    if (chapter.volume && chapter.url == null) {
      final note = chapter.updatedAt.trim();
      return Chapter(
        id: chapter.id,
        title: chapter.title,
        vip: chapter.vip,
        paid: chapter.paid,
        volume: true,
        updatedAt: chapter.updatedAt,
        paragraphs: [note.isEmpty ? chapter.title : note],
      );
    }
    if (chapter.url == null) throw const SourceException('章节没有正文地址。');
    final rules = source.contentRules;
    final contentRule = _requiredRule(rules, 'ruleContent', 'content');
    // Unsupported replaceRegex must not block reading: skip the cleanup rule and
    // still return extracted paragraphs. Source editors already flag unsafe rules.
    final nextRule = rules['nextContentUrl'];
    // 只看选择器部分是否以 @html 结尾：规则常常写成
    // `.TxtContent@html##<script.*?</script>|…`，整串去比对会漏判，
    // 把 HTML 标签当成正文塞进阅读器。Legado 则无条件走 HtmlFormatter，
    // 这里在 @html 之外再兜一层「像标签就按 HTML 处理」。
    final selectorPart = contentRule.contains('##')
        ? contentRule.substring(0, contentRule.indexOf('##'))
        : contentRule;
    final isHtml =
        selectorPart.toLowerCase().trimRight().endsWith('@html') ||
        RegExp(r'</?[a-zA-Z][^>]*>').hasMatch(contentRule);
    final paragraphs = <String>[];
    final visited = <String>{};
    var pages = [chapter.url!].iterator;
    var readNextLinks = true;
    var resolvedTitle = '';
    RuleNode? firstRoot;
    Uri? firstPageUrl;
    Uri? nextChapterBoundary;

    for (var page = 0; pages.moveNext(); page++) {
      await _throwIfCancelled(abortTrigger);
      final nextUrl = pages.current;
      if (!visited.add(nextUrl)) break;
      // 达到安全上限时保留已经取到的正文停下，而不是丢掉整章。真实书源里一章
      // 被拆成十几二十页很常见，Legado 本身也只靠 URL 去重来防止死循环。
      if (page >= _maxContentPages) break;
      final response = await _fetch(
        source,
        nextUrl,
        abortTrigger: abortTrigger,
      );
      if (page == 0 && nextChapterUrl != null) {
        nextChapterBoundary = _link(
          response.url,
          nextChapterUrl,
        )?.removeFragment();
      }
      // An alias may redirect a chapter or pagination link to the next chapter.
      if (response.url.removeFragment() == nextChapterBoundary) {
        if (page > 0) continue;
        if (response.requestUrl.removeFragment() != nextChapterBoundary) {
          throw const SourceException('章节链接跳转到了下一章，未保存正文。');
        }
      }
      final root = _ruleRoot(response.body, rules.values, interpreter);
      if (page == 0) {
        firstRoot = root;
        firstPageUrl = response.url;
      }
      final extracted = await _extractRule(
        root,
        contentRule,
        source: source,
        interpreter: interpreter,
      );
      paragraphs.addAll(
        isHtml
            ? _paragraphs(_fragment(extracted))
            : extracted
                  .split(RegExp(r'\n+'))
                  .map((line) => line.trim())
                  .where((line) => line.isNotEmpty),
      );
      if (resolvedTitle.isEmpty) {
        resolvedTitle = await _extractRule(
          root,
          rules['title'],
          source: source,
          interpreter: interpreter,
          firstOnly: true,
        );
      }
      if (!readNextLinks) continue;
      final nextValue = await _extractRule(
        root,
        nextRule,
        source: source,
        interpreter: interpreter,
        firstOnly: page > 0,
      );
      final links = _paginationLinks(
        response,
        nextValue,
        firstPage: page == 0,
        invalidLinkMessage: '正文下一页地址不是有效的同源 HTTP(S) 链接。',
      );
      // Count the next-chapter link when choosing the pagination mode.
      readNextLinks = links.length == 1;
      // 不拼入下一章：同一正文地址可能带不同的页面锚点，查询参数仍有效。
      pages = links
          .where((uri) => uri.removeFragment() != nextChapterBoundary)
          .map((uri) => uri.toString())
          .iterator;
    }

    final subRule = rules['subContent']?.trim() ?? '';
    final subRoot = firstRoot;
    final subPage = firstPageUrl;
    // 副文跟在正文后面。取到 http(s) 地址时只请求同源页面；带 java、Packages
    // 或 fetch 的规则不执行。
    if (subRoot != null &&
        subPage != null &&
        subRule.isNotEmpty &&
        SourceDefinition.isSandboxedLibrary(subRule)) {
      final raw = (await _extractRule(
        subRoot,
        subRule,
        source: source,
        interpreter: interpreter,
      )).trim();
      if (raw.isNotEmpty) {
        paragraphs.addAll(
          await _subContentParagraphs(
            source,
            subPage,
            raw,
            nextChapterBoundary: nextChapterBoundary,
            abortTrigger: abortTrigger,
          ),
        );
      }
    }

    final title = resolvedTitle.isEmpty ? chapter.title : resolvedTitle;
    final replacementRule = rules['replaceRegex'];
    late final Iterable<String> replacementInput;
    if (replacementRule == null ||
        replacementRule.trim().isEmpty ||
        !ContentReplacement.isSupported(replacementRule)) {
      replacementInput = paragraphs;
    } else {
      try {
        replacementInput = [
          const ContentReplacement().apply(
            paragraphs.join('\n'),
            replacementRule,
          ),
        ];
      } on FormatException {
        // Bounds/runtime failures also fall back to raw paragraphs so one bad
        // cleanup rule cannot strand the reader on the load-error screen.
        replacementInput = paragraphs;
      }
    }
    final normalized = const ContentNormalizer().normalize(
      replacementInput,
      chapterTitle: title,
    );
    if (normalized.isEmpty) {
      throw SourceException(
        chapter.vip && !chapter.paid
            ? '这一章标记为付费，当前不会解锁。'
            : '没有解析到正文。请检查规则；不支持需要脚本或付费解锁的章节。',
        kind: SourceFailureKind.unreadable,
      );
    }
    return Chapter(
      id: chapter.id,
      title: title,
      url: chapter.url,
      paragraphs: normalized,
      vip: chapter.vip,
      paid: chapter.paid,
      volume: chapter.volume,
      updatedAt: chapter.updatedAt,
    );
  }

  Future<List<RuleNode>> _selectList(
    RuleNode root,
    String rule, {
    required BookSource source,
    required RuleInterpreter interpreter,
    required String raw,
    required String ruleSet,
    required String field,
  }) async {
    if (!SourceDefinition.isSandboxedPostProcessField(ruleSet, field, rule)) {
      try {
        return interpreter.select(root, rule);
      } on FormatException catch (error) {
        throw SourceException(
          error.message,
          kind: SourceFailureKind.unreadable,
        );
      }
    }
    final value = await _extractRule(
      root,
      rule,
      source: source,
      interpreter: interpreter,
      rawSource: raw,
    );
    try {
      return interpreter.nodesFromScriptList(value);
    } on FormatException catch (error) {
      throw SourceException(error.message, kind: SourceFailureKind.unreadable);
    }
  }

  Future<String> _extractRule(
    RuleNode input,
    String? rule, {
    required BookSource source,
    required RuleInterpreter interpreter,
    bool firstOnly = false,
    String rawSource = '',
  }) async {
    try {
      return await interpreter.extractWithScripts(
        input,
        rule,
        scriptRuntime: _scriptRuntime,
        globals: {'baseUrl': source.id},
        library: source.sandboxedJsLib,
        rawSource: rawSource,
        firstOnly: firstOnly,
      );
    } on SourceScriptException catch (error) {
      throw SourceException(error.message, kind: SourceFailureKind.unreadable);
    } on FormatException catch (error) {
      // A selector outside the safe subset is a source rule failure, not a
      // reason to abandon an automatic same-book switch.
      throw SourceException(error.message, kind: SourceFailureKind.unreadable);
    }
  }

  Future<void> _throwIfCancelled(Future<void>? abortTrigger) async {
    if (abortTrigger == null) return;
    final cancelled = await Future.any<bool>([
      abortTrigger.then((_) => true, onError: (_) => true),
      Future<bool>.delayed(Duration.zero, () => false),
    ]);
    if (cancelled) {
      throw const SourceTransportException(
        SourceTransportErrorKind.cancelled,
        '书源请求已取消。',
      );
    }
  }

  Future<Map<String, String>?> _resolveHeaderScript(
    BookSource source,
    Map<String, Object?> variables,
  ) async {
    final script = source.headerScript;
    if (script == null) return null;
    final result = await _scriptRuntime.evaluate(
      script,
      globals: {...variables, 'baseUrl': source.id},
      library: source.sandboxedJsLib,
    );
    final Object? decoded;
    try {
      decoded = switch (result) {
        Map() => result,
        String() => jsonDecode(result),
        _ => null,
      };
    } on FormatException {
      throw const SourceScriptException(
        SourceScriptErrorKind.evaluation,
        '书源请求头脚本没有返回对象。',
      );
    }
    if (decoded is! Map) {
      throw const SourceScriptException(
        SourceScriptErrorKind.evaluation,
        '书源请求头脚本没有返回对象。',
      );
    }
    try {
      return SourceDefinition.headerFields(Map<Object?, Object?>.from(decoded));
    } on FormatException catch (error) {
      throw SourceScriptException(
        SourceScriptErrorKind.evaluation,
        error.message,
      );
    }
  }

  Future<({String template, Map<String, Object?> variables})>
  _resolveTemplateExpressions(
    BookSource source,
    String template,
    Map<String, Object?> variables,
  ) async {
    final matches = RegExp(r'\{\{(.*?)\}\}').allMatches(template).toList();
    var text = template;
    final extra = <String, Object?>{};
    var index = 0;
    for (final match in matches.reversed) {
      final expr = match[1]!.trim();
      if (expr.isEmpty || SourceDefinition.isPlainTemplateName(expr)) continue;
      if (!SourceDefinition.isSandboxedLibrary(expr)) {
        throw const SourceScriptException(
          SourceScriptErrorKind.unsupported,
          '模板表达式需要宿主接口，沙箱不能执行。',
        );
      }
      final value = await _scriptRuntime.evaluate(
        expr,
        globals: {...variables, 'baseUrl': source.id},
        library: source.sandboxedJsLib,
      );
      final rendered = switch (value) {
        null => '',
        String() => value,
        num() || bool() => value.toString(),
        Map() || List() => jsonEncode(value),
        _ => value.toString(),
      };
      if (rendered.length > 8192) {
        throw const SourceScriptException(
          SourceScriptErrorKind.invalidInput,
          '模板表达式结果过大。',
        );
      }
      final name = '__expr$index';
      index++;
      extra[name] = rendered;
      text = text.replaceRange(match.start, match.end, '{{$name}}');
    }
    return (template: text, variables: {...variables, ...extra});
  }

  Future<String> _resolveRequestTemplate(
    BookSource source,
    String template,
    Map<String, Object?> variables,
  ) async {
    final script = SourceDefinition.requestScriptOf(template);
    if (script == null) return template;
    if (!SourceDefinition.isSandboxedLibrary(script)) {
      throw const SourceScriptException(
        SourceScriptErrorKind.unsupported,
        '书源请求脚本需要宿主接口，沙箱不能执行。',
      );
    }
    final result = await _scriptRuntime.evaluate(
      script,
      globals: {...variables, 'baseUrl': source.id},
      library: source.sandboxedJsLib,
    );
    if (result is! String || result.trim().isEmpty) {
      throw const SourceScriptException(
        SourceScriptErrorKind.evaluation,
        '书源请求脚本没有返回 URL。',
      );
    }
    return result.trim();
  }

  Future<_Page> _fetch(
    BookSource source,
    String template, {
    Map<String, Object?> variables = const {},
    Future<void>? abortTrigger,
  }) async {
    final merged = <String, Object?>{...source.sourceVariables, ...variables};
    final declared = Uri.tryParse(source.id);
    if (declared == null ||
        !SourceImporter.isHttpUrl(declared) ||
        declared.userInfo.isNotEmpty) {
      throw const SourceException('书源声明的地址必须是无账号密码的 HTTP(S) 地址。');
    }
    try {
      await _throwIfCancelled(abortTrigger);
      // Legado honors a source's own `concurrentRate` on every request it makes,
      // so a source that asks for 3 请求/秒 gets at most that even when a
      // 16-source 换源 search is running concurrently. Waiting happens before the
      // template is resolved so a queued request never holds a resolved URL that
      // could go stale while it waits.
      final healthRequests = SourceHealthRequestScope.forRequest(abortTrigger);
      Future<void> acquire() => _rateLimiters.acquire(
        source.id,
        source.concurrentRate,
        isStopped: healthRequests == null
            ? null
            : () => healthRequests.isStopped,
      );
      await acquire();
      await _throwIfCancelled(abortTrigger);
      final resolvedTemplate = await _resolveRequestTemplate(
        source,
        template,
        merged,
      );
      final expanded = await _resolveTemplateExpressions(
        source,
        resolvedTemplate,
        merged,
      );
      final headerOverride = await _resolveHeaderScript(source, merged);
      final plan = _planner.plan(
        source,
        expanded.template,
        variables: expanded.variables,
        headerOverride: headerOverride,
      );
      final policy = SourceNetworkPolicy(allowedOrigins: {declared.origin});
      final response = healthRequests == null
          ? await _transport.execute(
              plan,
              policy: policy,
              abortTrigger: abortTrigger,
            )
          : await healthRequests.execute(
              _transport,
              plan,
              policy: policy,
              acquire: acquire,
            );
      return _Page(
        response.finalUri,
        response.text,
        requestUrl: response.requestUri,
      );
    } on SourceScriptException catch (error) {
      throw SourceException(error.message, kind: SourceFailureKind.unreadable);
    } on SourceRuntimeException catch (error) {
      throw SourceException(error.message);
    } on SourceTransportException catch (error) {
      final kind = switch ((error.kind, error.statusCode)) {
        (SourceTransportErrorKind.timeout, _) ||
        (
          SourceTransportErrorKind.httpStatus,
          408 || 504,
        ) => SourceFailureKind.timeout,
        (SourceTransportErrorKind.offline, _) => SourceFailureKind.offline,
        (SourceTransportErrorKind.httpStatus, 401) =>
          SourceFailureKind.loginRequired,
        _ => SourceFailureKind.other,
      };
      throw SourceException(switch (error.kind) {
        SourceTransportErrorKind.timeout => '书源响应超时，请稍后重试。离线书籍仍可阅读。',
        SourceTransportErrorKind.invalidEncoding => '书源返回的正文不是 UTF-8，请更换来源。',
        SourceTransportErrorKind.network =>
          '无法连接书源。请检查网络；Web 版还需要来源允许跨域访问（CORS）。',
        _ => error.message,
      }, kind: kind);
    } on FormatException {
      throw const SourceException('书源请求地址或选项格式无效。');
    }
  }

  RuleNode _ruleRoot(
    String content,
    Iterable<String> rules,
    RuleInterpreter interpreter,
  ) {
    if (rules.any(interpreter.isJsonRule)) {
      try {
        final decoded = jsonDecode(content);
        _checkJsonTree(decoded);
        return RuleNode.json(decoded);
      } on FormatException {
        throw const SourceException('书源返回的内容不是有效的 JSON。');
      }
    }
    return RuleNode.html(_document(content).documentElement!);
  }

  void _checkJsonTree(Object? root) {
    final pending = <(Object?, int)>[(root, 0)];
    var visited = 0;
    while (pending.isNotEmpty) {
      final (value, depth) = pending.removeLast();
      if (++visited > 25000 || depth > 128) {
        throw const FormatException('JSON 结构过深或节点过多。');
      }
      if (value is Map) {
        for (final child in value.values) {
          pending.add((child, depth + 1));
        }
      } else if (value is List) {
        for (final child in value) {
          pending.add((child, depth + 1));
        }
      }
    }
  }

  dom.Document _document(String content) {
    _checkMarkup(content);
    final document = html.parse(content);
    _checkTree(document);
    return document;
  }

  dom.DocumentFragment _fragment(String content) {
    _checkMarkup(content);
    final fragment = html.parseFragment(content);
    _checkTree(fragment);
    return fragment;
  }

  void _checkMarkup(String content) {
    if (content.length > maxResponseBytes ||
        RegExp(r'<[a-zA-Z]').allMatches(content).take(_maxDomNodes + 1).length >
            _maxDomNodes) {
      throw const SourceException('书源页面结构过大，已停止解析。');
    }
  }

  void _checkTree(dom.Node root) {
    final pending = <(dom.Node, int)>[(root, 0)];
    var visited = 0;
    while (pending.isNotEmpty) {
      final (node, depth) = pending.removeLast();
      if (++visited > _maxDomNodes || depth > 128) {
        throw const SourceException('书源页面结构过深或节点过多，已停止解析。');
      }
      for (final child in node.nodes) {
        pending.add((child, depth + 1));
      }
    }
  }

  static final _infoInitScript = RegExp(
    r'@js:|<js>|</js>|@webjs:|<webjs>',
    caseSensitive: false,
  );

  static final _bookNameNoise = RegExp(r'\s+作\s*者.*|\s+\S+\s+著');
  static final _bookAuthorNoise = RegExp(r'^\s*作\s*者[:：\s]+|\s+著');

  /// Drops a trailing author credit from a book title, matching Legado.
  static String _bookName(String value) =>
      value.replaceAll(_bookNameNoise, '').trim();

  /// Drops a leading 作者 label or a trailing 著 from an author name.
  static String _bookAuthor(String value) =>
      value.replaceAll(_bookAuthorNoise, '').trim();

  /// Joins every category the rule matched. Legado keeps at most 1000 characters.
  static String _kindList(String value) {
    final parts = [
      for (final raw in value.split(RegExp(r'\r?\n')))
        if (raw.trim().isNotEmpty) raw.trim(),
    ];
    if (parts.isEmpty) return '';
    final joined = parts.join(',');
    if (joined.length <= 1000) return joined;
    return joined.substring(0, 1000);
  }

  /// Keeps a chapter title short enough to show on a result row.
  static String _latestChapter(String value) {
    final trimmed = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    const maxLength = 120;
    if (trimmed.length <= maxLength) return trimmed;
    return trimmed.substring(0, maxLength);
  }

  /// Appends Legado's `subContent`. A same-origin URL is fetched; anything else
  /// is extra text. Another host is dropped instead of being requested.
  Future<List<String>> _subContentParagraphs(
    BookSource source,
    Uri pageUrl,
    String raw, {
    required Uri? nextChapterBoundary,
    Future<void>? abortTrigger,
  }) async {
    final lower = raw.toLowerCase();
    var text = raw;
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final uri = _link(pageUrl, raw);
      if (uri == null || uri.removeFragment() == nextChapterBoundary) {
        return const [];
      }
      final response = await _fetch(
        source,
        uri.toString(),
        abortTrigger: abortTrigger,
      );
      if (response.url.removeFragment() == nextChapterBoundary) return const [];
      text = response.body;
    }
    if (RegExp(r'</?[a-zA-Z][^>]*>').hasMatch(text)) {
      return _paragraphs(_fragment(text));
    }
    return text
        .split(RegExp(r'\n+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
  }

  /// Keeps a toc update-time label short enough for a catalog row.
  static String _chapterUpdatedAt(String value) {
    final trimmed = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    const maxLength = 40;
    if (trimmed.length <= maxLength) return trimmed;
    return trimmed.substring(0, maxLength);
  }

  /// Returns [extracted] when it may replace [current], otherwise null.
  static String? _renamedField(
    String extracted,
    String current, {
    required bool allowRename,
    bool placeholder = false,
  }) {
    final next = extracted.trim();
    if (next.isEmpty) return null;
    if (placeholder || current.trim().isEmpty) return next;
    return allowRename ? next : null;
  }

  /// Legado shows a pure number as 字 / 万字 and keeps any other label as-is.
  static String _wordCount(String value) {
    final trimmed = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) return '';
    if (RegExp(r'^[0-9]+$').hasMatch(trimmed)) {
      final words = int.tryParse(trimmed);
      if (words == null || words <= 0) return '';
      if (words > 10000) {
        final text = (words / 10000).toStringAsFixed(1);
        final compact = text.endsWith('.0')
            ? text.substring(0, text.length - 2)
            : text;
        return '$compact万字';
      }
      return '$words字';
    }
    const maxLength = 40;
    if (trimmed.length <= maxLength) return trimmed;
    return trimmed.substring(0, maxLength);
  }

  bool _isSetFlag(String value) {
    final flag = value.trim().toLowerCase();
    return flag.isNotEmpty && flag != '0' && flag != 'false' && flag != '否';
  }

  bool _allowsBookUrl(BookSource source, Uri url) {
    final pattern = source.bookUrlPattern;
    if (pattern.isEmpty || !SourceRuleSupport.isSafeRegex(pattern, '')) {
      return true;
    }
    try {
      return RegExp(pattern).hasMatch(url.toString());
    } on FormatException {
      return true;
    }
  }

  Set<Uri> _paginationLinks(
    _Page page,
    String value, {
    required bool firstPage,
    required String invalidLinkMessage,
  }) {
    Iterable<String> values = LineSplitter.split(value);
    final trimmed = value.trimLeft();
    if (trimmed.startsWith('[')) {
      try {
        // JSONPath and sandboxed scripts can return an array of URLs.
        final decoded = jsonDecode(trimmed);
        if (decoded is List && decoded.every((item) => item is String)) {
          values = decoded.cast<String>();
        }
      } on FormatException {
        // The first relative URL can also start with '['.
      }
    }
    final links = <Uri>{};
    for (final raw in values) {
      if (raw.trim().isEmpty) continue;
      final link = _link(page.url, raw);
      if (link == null) throw SourceException(invalidLinkMessage);
      links.add(link);
      if (!firstPage) break;
    }
    if (firstPage) {
      links.remove(page.requestUrl);
      links.remove(page.url);
    }
    return links;
  }

  Uri? _link(Uri base, String value) {
    if (value.trim().isEmpty) return null;
    try {
      final uri = base.resolve(value.trim());
      return SourceImporter.isHttpUrl(uri) &&
              uri.userInfo.isEmpty &&
              uri.origin == base.origin
          ? uri
          : null;
    } on FormatException {
      return null;
    }
  }

  List<String> _paragraphs(dom.Node root) {
    final buffer = StringBuffer();
    const blocks = {
      'p',
      'div',
      'br',
      'li',
      'h1',
      'h2',
      'h3',
      'section',
      'article',
      'blockquote',
    };
    void visit(dom.Node node) {
      if (node is dom.Text) {
        buffer.write(node.data);
        return;
      }
      if (node is dom.Element && {'script', 'style'}.contains(node.localName)) {
        return;
      }
      final isBlock = node is dom.Element && blocks.contains(node.localName);
      if (isBlock) buffer.writeln();
      for (final child in node.nodes) {
        visit(child);
      }
      if (isBlock) buffer.writeln();
    }

    visit(root);
    return buffer
        .toString()
        .split(RegExp(r'\n+'))
        .map((text) => text.replaceAll(RegExp(r'[\t  ]+'), ' ').trim())
        .where((text) => text.isNotEmpty)
        .toList();
  }
}

class _Page {
  const _Page(this.url, this.body, {required this.requestUrl});
  final Uri url;
  final Uri requestUrl;
  final String body;
}
