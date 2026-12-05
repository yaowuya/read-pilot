import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../domain/rss_source_definition.dart';
import '../domain/source_rule_support.dart';
import 'local_json_depth.dart';
import 'source_runtime/request_plan.dart';
import 'source_runtime/response_envelope.dart';
import 'source_runtime/rule_interpreter.dart';
import 'source_runtime/rule_tokenizer.dart';
import 'source_runtime/source_transport.dart';

part 'rss_rule_runtime.dart';

const _maxResponseBytes = 2 * 1024 * 1024;
const _maxUrlLength = 4096;
final _invalidUrl = RegExp(
  r'[\s\x00-\x1f\x7f{}<>"\\]|@(?:web)?js\s*:',
  caseSensitive: false,
);
final _pageSlot = RegExp(r'\{\{\s*page\s*\}\}');
// Accept the legacy separator before another category. Leave query ampersands intact.
final _categorySeparator = RegExp(r'\r\n?|\n|&&(?=[^\r\n&:/?#]{1,256}::)');

/// One subscription item. The title, date and summary are plain text.
class RssItem {
  const RssItem({
    required this.title,
    required this.link,
    required this.summary,
    this.published = '',
  });

  final String title;
  final String link;
  final String summary;
  final String published;
}

/// A named category declared by one saved source.
final class RssFeedCategory {
  const RssFeedCategory._(
    this.title,
    this._source,
    this._template,
    this._index,
  );

  final String title;
  final RssSourceDefinition _source;
  final String _template;
  final int _index;

  Uri _address(int page, Uri base) {
    final value = _template.replaceAll(_pageSlot, '$page');
    final uri = _rssUrl(value, base: base);
    if (uri == null) {
      throw FormatException(
        'RSS 分类“$title”的地址必须是同源 HTTP(S) 地址，只支持 {{page}} 数字模板。',
      );
    }
    return uri;
  }
}

/// Continues one source and category after a successful page load.
final class RssPageCursor {
  RssPageCursor._({
    required RssSourceDefinition source,
    required int? categoryIndex,
    required Uri uri,
    required int page,
    required Set<Uri> seenPages,
    required Set<Object> seenItems,
  }) : _source = source,
       _categoryIndex = categoryIndex,
       _uri = uri,
       _page = page,
       _seenPages = seenPages,
       _seenItems = seenItems;

  final RssSourceDefinition _source;
  final int? _categoryIndex;
  final Uri _uri;
  final int _page;
  final Set<Uri> _seenPages;
  final Set<Object> _seenItems;
  // A failed request releases the cursor for retry.
  bool _inUse = false;
}

/// A title and the items found on one page, with an optional continuation.
class RssFeed {
  const RssFeed({required this.title, required this.items, this.nextPage});

  static const maxItems = 100;

  final String title;
  final List<RssItem> items;
  final RssPageCursor? nextPage;

  /// Parses standard RSS or Atom, resolving same-origin article links when
  /// [base] is the response address. The item cap counts distinct entries.
  static RssFeed parse(String xml, {Uri? base}) {
    final trimmed = xml.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('订阅内容是空的。');
    }
    if (trimmed.length > _maxResponseBytes) {
      throw const FormatException('订阅内容过大。');
    }
    final XmlDocument document;
    try {
      document = XmlDocument.parse(trimmed);
    } on XmlException {
      throw const FormatException('订阅内容不是有效的 XML。');
    }
    final channel = _first(document, 'channel');
    if (channel != null) return _fromRss(channel, base);
    final feed = _first(document, 'feed');
    if (feed != null) return _fromAtom(feed, base);
    throw const FormatException('不是 RSS 或 Atom 订阅。');
  }

  static RssFeed _fromRss(XmlElement channel, Uri? base) => RssFeed(
    title: _rssPlainText(_childText(channel, 'title'), 200),
    items: _takeUniqueRssItems(_rssEntries(channel, base), {}).items,
  );

  static Iterable<RssItem> _rssEntries(XmlElement channel, Uri? base) sync* {
    for (final item in channel.childElements) {
      if (item.name.local != 'item') continue;
      final title = _rssPlainText(_childText(item, 'title'), 200);
      if (title.isEmpty) continue;
      yield RssItem(
        title: title,
        link: _entryLink(_childText(item, 'link'), base),
        summary: _rssPlainText(_childText(item, 'description'), 2000),
        published: _rssPlainText(_childText(item, 'pubDate'), 200),
      );
    }
  }

  static RssFeed _fromAtom(XmlElement feed, Uri? base) => RssFeed(
    title: _rssPlainText(_childText(feed, 'title'), 200),
    items: _takeUniqueRssItems(_atomEntries(feed, base), {}).items,
  );

  static Iterable<RssItem> _atomEntries(XmlElement feed, Uri? base) sync* {
    for (final entry in feed.childElements) {
      if (entry.name.local != 'entry') continue;
      final title = _rssPlainText(_childText(entry, 'title'), 200);
      if (title.isEmpty) continue;
      final summary = _childText(entry, 'summary');
      final content = summary.isEmpty ? _childText(entry, 'content') : summary;
      final published = _childText(entry, 'published');
      yield RssItem(
        title: title,
        link: _entryLink(_atomLink(entry), base),
        summary: _rssPlainText(content, 2000),
        published: _rssPlainText(
          published.isEmpty ? _childText(entry, 'updated') : published,
          200,
        ),
      );
    }
  }

  static String _entryLink(String link, Uri? base) =>
      base == null ? link : (_rssUrl(link, base: base)?.toString() ?? '');

  static XmlElement? _first(XmlDocument document, String local) {
    for (final element in document.descendantElements) {
      if (element.name.local == local) return element;
    }
    return null;
  }

  static String _childText(XmlElement parent, String local) {
    for (final child in parent.childElements) {
      if (child.name.local == local) return child.innerText.trim();
    }
    return '';
  }

  static String _atomLink(XmlElement entry) {
    String? fallback;
    for (final child in entry.childElements) {
      if (child.name.local != 'link') continue;
      final href = child.getAttribute('href')?.trim() ?? '';
      if (href.isEmpty) continue;
      final rel = child.getAttribute('rel') ?? 'alternate';
      if (rel == 'alternate') return href;
      fallback ??= href;
    }
    return fallback ?? '';
  }
}

/// Loads subscription pages and explicitly requested articles through SourceTransport.
class RssFeedLoader {
  RssFeedLoader({SourceTransport? transport})
    : _transport =
          transport ?? SourceTransport(maxResponseBytes: _maxResponseBytes);

  static const _maxPages = 10;
  static const _maxCategories = 100;
  final SourceTransport _transport;

  void close() => _transport.close();

  /// Reads static categories without contacting the source. Invalid or
  /// unsupported declarations fail before the user can request them.
  List<RssFeedCategory> categories(RssSourceDefinition source) {
    if (source.sortUrl.isEmpty) return const [];
    final base = _sourceUrl(source);
    final result = <RssFeedCategory>[];
    for (final declaration in source.sortUrl.split(_categorySeparator)) {
      final line = declaration.trim();
      if (line.isEmpty) continue;
      if (result.length >= _maxCategories) {
        throw const FormatException('RSS 分类最多 $_maxCategories 个。');
      }
      if (_scriptRule.hasMatch(line)) {
        throw const FormatException('RSS 分类不支持脚本。');
      }
      final separator = line.indexOf('::');
      if (separator <= 0 || line.startsWith('[')) {
        throw const FormatException('RSS 分类须使用“名称::地址”，每行一个。');
      }
      final title = line.substring(0, separator).trim();
      if (title.isEmpty || title.length > 256) {
        throw const FormatException('RSS 分类名称须为 1 至 256 个字符。');
      }
      final category = RssFeedCategory._(
        title,
        source,
        line.substring(separator + 2),
        result.length,
      );
      category._address(1, base);
      if (_pageSlot.hasMatch(category._template)) {
        category._address(_maxPages, base);
      }
      result.add(category);
    }
    return List.unmodifiable(result);
  }

  /// Retrieves one standard feed from an explicit HTTP(S) address.
  Future<RssFeed> load(Uri uri, {Future<void>? abortTrigger}) async {
    final address = _rssUrl(uri.toString());
    if (address == null) {
      throw const FormatException('订阅地址必须是无账号密码的 HTTP(S) 地址。');
    }
    final response = await _fetch(
      address,
      xml: true,
      abortTrigger: abortTrigger,
    );
    return RssFeed.parse(response.text, base: _responseUrl(response, address));
  }

  /// Retrieves one selected category page. A continuation is single-use on
  /// success and must belong to the same source and category.
  Future<RssFeed> loadSource(
    RssSourceDefinition source, {
    RssFeedCategory? category,
    RssPageCursor? cursor,
    Future<void>? abortTrigger,
  }) async {
    final base = _sourceUrl(source);
    final selected = category ?? categories(source).firstOrNull;
    if (selected != null && !identical(selected._source, source)) {
      throw const FormatException('RSS 分类不属于此书源。');
    }
    if (cursor != null &&
        (!identical(cursor._source, source) ||
            cursor._categoryIndex != selected?._index)) {
      throw const FormatException('RSS 分页只能用于原书源和分类。');
    }
    if (cursor?._inUse ?? false) {
      throw const FormatException('此 RSS 分页已读取或正在读取。');
    }
    if (source.usesRules) _RssRuleRuntime.validateList(source);

    final uri = cursor?._uri ?? selected?._address(1, base) ?? base;
    cursor?._inUse = true;
    try {
      final response = await _fetch(
        uri,
        xml: !source.usesRules,
        abortTrigger: abortTrigger,
      );
      final finalUrl = _responseUrl(response, base);
      final fetched = <Uri>{uri, finalUrl};
      for (final redirect in response.redirects) {
        final url = _rssUrl(redirect.toString(), base: base);
        if (url != null) fetched.add(url);
      }
      final seenPages = cursor?._seenPages ?? const <Uri>{};
      if (fetched.any(seenPages.contains)) {
        return RssFeed(title: source.sourceName, items: const []);
      }
      fetched.addAll(seenPages);

      final runtime = source.usesRules
          ? _RssRuleRuntime(response, _RssRuleRuntime.listSelector(source))
          : null;
      if (runtime == null) {
        return RssFeed.parse(response.text, base: finalUrl);
      }
      final seenItems = <Object>{...?cursor?._seenItems};
      final (:items, :hadCandidates) = _takeUniqueRssItems(
        runtime.items(source, finalUrl, allowEmpty: cursor != null),
        seenItems,
      );
      final page = cursor?._page ?? 1;
      // An empty page ends the feed, but a page of repeated items need not
      // be the last one. Continue those pages under the normal hard cap.
      final next =
          hadCandidates &&
              page < _maxPages &&
              seenItems.length < RssFeed.maxItems
          ? _nextPageUrl(source, selected, runtime, page + 1, base, finalUrl)
          : null;
      return RssFeed(
        title: source.sourceName,
        items: items,
        nextPage: next == null || fetched.contains(next)
            ? null
            : RssPageCursor._(
                source: source,
                categoryIndex: selected?._index,
                uri: next,
                page: page + 1,
                seenPages: fetched,
                seenItems: seenItems,
              ),
      );
    } catch (_) {
      cursor?._inUse = false;
      rethrow;
    }
  }

  /// Retrieves an article from the source's origin and returns only plain text.
  Future<String> loadArticle(
    RssSourceDefinition source,
    RssItem item, {
    Future<void>? abortTrigger,
  }) async {
    _requireRssRule('ruleContent', source.ruleContent);
    final base = _sourceUrl(source);
    final uri = _rssUrl(item.link);
    if (uri == null || uri.origin != base.origin) {
      throw const FormatException('只能读取同源文章的正文。');
    }
    final response = await _fetch(uri, abortTrigger: abortTrigger);
    _responseUrl(response, base);
    return _RssRuleRuntime(
      response,
      source.ruleContent,
    ).article(source.ruleContent);
  }

  static Uri? _nextPageUrl(
    RssSourceDefinition source,
    RssFeedCategory? category,
    _RssRuleRuntime runtime,
    int page,
    Uri base,
    Uri finalUrl,
  ) {
    if (source.ruleNextPage.toUpperCase() == 'PAGE') {
      return category != null && _pageSlot.hasMatch(category._template)
          ? category._address(page, base)
          : null;
    }
    return _rssUrl(runtime.nextLink(source.ruleNextPage), base: finalUrl);
  }

  Future<ResponseEnvelope> _fetch(
    Uri uri, {
    bool xml = false,
    Future<void>? abortTrigger,
  }) async {
    if (const bool.fromEnvironment('dart.library.js_interop')) {
      final app = Uri.base;
      // BrowserClient's default Fetch credentials mode is same-origin. Do
      // not let a subscription receive ambient cookies from the app's origin.
      if ((app.scheme == 'http' || app.scheme == 'https') &&
          uri.origin == app.origin) {
        throw const FormatException('Web 不读取与应用同源的 RSS 地址，以免附带浏览器凭据。');
      }
    }
    final response = await _transport.execute(
      RequestPlan(
        uri: uri,
        method: 'GET',
        headers: xml
            ? const {
                'accept': 'application/rss+xml, application/atom+xml, text/xml',
              }
            : const {},
      ),
      policy: SourceNetworkPolicy(allowedOrigins: {uri.origin}),
      abortTrigger: abortTrigger,
    );
    if (response.bytes.length > _maxResponseBytes) {
      throw const FormatException('订阅内容过大。');
    }
    return response;
  }

  static Uri _sourceUrl(RssSourceDefinition source) {
    final uri = _rssUrl(source.sourceUrl);
    if (uri == null) throw const FormatException('RSS 书源地址无效。');
    return uri;
  }

  static Uri _responseUrl(ResponseEnvelope response, Uri base) {
    final uri = _rssUrl(response.finalUri.toString(), base: base);
    if (uri == null) throw const FormatException('订阅响应的最终地址无效。');
    return uri;
  }
}

({List<RssItem> items, bool hadCandidates}) _takeUniqueRssItems(
  Iterable<RssItem> incoming,
  Set<Object> seen,
) {
  final items = <RssItem>[];
  var hadCandidates = false;
  for (final item in incoming) {
    hadCandidates = true;
    final key = item.link.isEmpty
        ? (item.title, item.published, item.summary)
        : item.link;
    if (!seen.add(key)) continue;
    items.add(item);
    if (seen.length >= RssFeed.maxItems) break;
  }
  return (items: List.unmodifiable(items), hadCandidates: hadCandidates);
}

Uri? _rssUrl(String value, {Uri? base}) {
  final text = value.trim();
  if (text.isEmpty ||
      text.length > _maxUrlLength ||
      _invalidUrl.hasMatch(text)) {
    return null;
  }
  try {
    final uri = base == null ? Uri.parse(text) : base.resolve(text);
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        (base != null && uri.origin != base.origin)) {
      return null;
    }
    final normalized = (uri.path.isEmpty ? uri.replace(path: '/') : uri)
        .removeFragment()
        .normalizePath();
    return normalized.toString().length <= _maxUrlLength ? normalized : null;
  } on FormatException {
    return null;
  }
}
