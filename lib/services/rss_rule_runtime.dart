part of 'rss_feed.dart';

const _maxRuleNodes = 25000;
const _maxRuleDepth = 128;
const _maxArticleCharacters = 256 * 1024;

final _scriptRule = RegExp(
  r'@(?:web)?js\s*:|<\s*/?\s*(?:web)?js(?:\s|>)',
  caseSensitive: false,
);
final _variableRule = RegExp(
  r'@(?:put|get)\s*:|\{\{|\}\}',
  caseSensitive: false,
);
final _emptyRulePrefix = RegExp(
  r'^@(?:css|json|xpath):\s*$',
  caseSensitive: false,
);
final _markupStart = RegExp(r'<[a-zA-Z!]');
final _whiteSpace = RegExp(r'\s+');
const _hiddenTags = {'script', 'style', 'noscript', 'template'};
const _blockTags = {
  'article',
  'blockquote',
  'br',
  'div',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'li',
  'main',
  'p',
  'pre',
  'section',
  'td',
  'tr',
};

void _requireRssRule(String field, String rule, {bool optional = false}) {
  if (rule.isEmpty) {
    if (optional) return;
    throw FormatException('RSS 书源缺少必需的 $field 规则。');
  }
  if (_scriptRule.hasMatch(rule) || _variableRule.hasMatch(rule)) {
    throw FormatException('RSS 规则 $field 不支持脚本、变量或模板。');
  }
  if (_emptyRulePrefix.hasMatch(rule)) {
    throw FormatException('RSS 规则 $field 缺少选择表达式。');
  }
  const tokenizer = RuleTokenizer();
  var branches = [rule];
  for (final operator in const ['||', '&&', '%%']) {
    branches = [
      for (final branch in branches)
        ...tokenizer.splitTopLevel(branch, operator),
    ];
    if (branches.length > 17) {
      throw FormatException('RSS 规则 $field 的组合分支过多。');
    }
  }
  if (field == 'ruleArticles') return;
  for (final branch in branches) {
    final parts = SourceRuleSupport.parseFieldRegexRule(branch);
    final pattern = parts.pattern;
    if (pattern != null &&
        !SourceRuleSupport.isSafeRegex(pattern, parts.replacement)) {
      throw FormatException('RSS 规则 $field 的正则表达式无效或超出安全范围。');
    }
  }
}

/// Owns one freshly parsed document and interpreter for a feed page or article.
class _RssRuleRuntime {
  _RssRuleRuntime(ResponseEnvelope response, String rootRule) {
    final mediaType = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    final json =
        _interpreter.isJsonRule(rootRule) ||
        mediaType == 'application/json' ||
        (mediaType?.endsWith('+json') ?? false);
    final text = response.text;
    if (text.trim().isEmpty) throw const FormatException('RSS 规则收到的页面是空的。');
    if (json) {
      _root = _jsonRoot(text);
    } else {
      _checkMarkupSize(text);
      final document = html.parse(text);
      _boundAndCleanMarkup(document);
      _root = RuleNode.html(document.documentElement!);
    }
  }

  final _interpreter = RuleInterpreter(
    maxOutputCharacters: _maxArticleCharacters,
  );
  late final RuleNode _root;

  static String listSelector(RssSourceDefinition source) =>
      source.ruleArticles.startsWith('-')
      ? source.ruleArticles.substring(1).trimLeft()
      : source.ruleArticles;

  static void validateList(RssSourceDefinition source) {
    _requireRssRule('ruleArticles', listSelector(source));
    _requireRssRule('ruleTitle', source.ruleTitle);
    _requireRssRule('ruleLink', source.ruleLink);
    _requireRssRule('rulePubDate', source.rulePubDate, optional: true);
    _requireRssRule('ruleDescription', source.ruleDescription, optional: true);
    _requireRssRule('ruleNextPage', source.ruleNextPage, optional: true);
  }

  Iterable<RssItem> items(
    RssSourceDefinition source,
    Uri base, {
    required bool allowEmpty,
  }) sync* {
    final List<RuleNode> rows;
    try {
      rows = _interpreter.select(_root, listSelector(source));
    } on FormatException catch (error) {
      throw FormatException('RSS 规则 ruleArticles 无法处理。${error.message}');
    }
    if (rows.isEmpty) {
      // An empty continuation is a normal end, not a first-page rule error.
      if (allowEmpty) return;
      throw const FormatException('RSS 规则 ruleArticles 未匹配到文章，请检查列表规则。');
    }
    var foundTitle = false;
    var foundLink = false;
    for (final row
        in source.ruleArticles.startsWith('-') ? rows.reversed : rows) {
      final title = _rssPlainText(
        _interpreter.extractFirst(row, source.ruleTitle),
        200,
      );
      if (title.isEmpty) continue;
      foundTitle = true;
      final rawLink = _interpreter.extractBookUrl(row, source.ruleLink);
      final link = _rssUrl(rawLink, base: base);
      if (link == null) continue;
      foundLink = true;
      yield RssItem(
        title: title,
        link: link.toString(),
        published: _rssPlainText(
          _interpreter.extractFirst(row, source.rulePubDate),
          200,
        ),
        summary: _rssPlainText(
          _interpreter.extract(row, source.ruleDescription),
          2000,
        ),
      );
    }
    if (!foundTitle) {
      throw const FormatException('RSS 规则 ruleTitle 未提取到文章标题。');
    }
    if (!foundLink) {
      throw const FormatException('RSS 规则 ruleLink 未提取到文章地址。');
    }
  }

  String nextLink(String rule) => _interpreter.extractFirst(_root, rule);

  String article(String rule) {
    final text = _rssPlainText(
      _interpreter.extract(_root, rule),
      _maxArticleCharacters,
    );
    if (text.isEmpty) {
      throw const FormatException('RSS 规则 ruleContent 未提取到正文。');
    }
    return text;
  }

  static RuleNode _jsonRoot(String text) {
    checkLocalJsonDepth(text, label: 'RSS 响应');
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const FormatException('RSS 规则收到的页面不是有效的 JSON。');
    }
    if (decoded is! Map && decoded is! List) {
      throw const FormatException('RSS 规则需要 JSON 对象或数组。');
    }
    final pending = <Object?>[decoded];
    var visited = 0;
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      visited++;
      final children = switch (node) {
        Map() => node.values,
        List() => node,
        _ => const <Object?>[],
      };
      if (visited + pending.length + children.length > _maxRuleNodes) {
        throw const FormatException('RSS 规则的 JSON 节点过多。');
      }
      pending.addAll(children);
    }
    return RuleNode.json(decoded);
  }
}

void _checkMarkupSize(String text) {
  if (_markupStart.allMatches(text).take(_maxRuleNodes + 1).length >
      _maxRuleNodes) {
    throw const FormatException('RSS 规则的 HTML 节点过多。');
  }
}

void _boundAndCleanMarkup(dom.Node root) {
  final pending = [(root, 0)];
  var visited = 0;
  while (pending.isNotEmpty) {
    final (node, depth) = pending.removeLast();
    if (++visited > _maxRuleNodes || depth > _maxRuleDepth) {
      throw const FormatException('RSS 规则的 HTML 结构过深或节点过多。');
    }
    for (final child in node.nodes) {
      pending.add((child, depth + 1));
    }
    if (node is dom.Element && _hiddenTags.contains(node.localName)) {
      node.remove();
    }
  }
}

String _rssPlainText(String value, int limit) {
  var text = value;
  if (value.contains('<') || value.contains('&')) {
    _checkMarkupSize(value);
    final fragment = html.parseFragment(value);
    _boundAndCleanMarkup(fragment);
    final output = StringBuffer();
    void write(dom.Node node) {
      if (node is dom.Text) {
        output.write(node.data);
        return;
      }
      final block = node is dom.Element && _blockTags.contains(node.localName);
      if (block) output.write(' ');
      for (final child in node.nodes) {
        write(child);
      }
      if (block) output.write(' ');
    }

    write(fragment);
    text = output.toString();
  }
  final normalized = text.replaceAll(_whiteSpace, ' ').trim();
  if (normalized.length <= limit) return normalized;
  final last = normalized.codeUnitAt(limit - 1);
  return normalized.substring(
    0,
    last >= 0xd800 && last <= 0xdbff ? limit - 1 : limit,
  );
}
