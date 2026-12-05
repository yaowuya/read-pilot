import 'dart:collection';
import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:json_path/json_path.dart';

import '../../domain/source_definition.dart';
import '../../domain/source_rule_support.dart';
import 'content_replacement.dart';
import 'rule_session.dart';
import 'rule_tokenizer.dart';
import 'script_runtime.dart';

/// Opaque value passed between source-rule stages.
final class RuleNode {
  const RuleNode._(this._value);

  factory RuleNode.html(dom.Element element) => RuleNode._(element);
  factory RuleNode.json(Object? value) => RuleNode._(_JsonRuleValue(value));

  final Object? _value;
}

final class _JsonRuleValue {
  const _JsonRuleValue(this.value);

  final Object? value;
}

final class _XPathQuery {
  const _XPathQuery({
    required this.steps,
    required this.accessor,
    required this.absolute,
  });

  final List<_XPathStep> steps;
  final String accessor;
  final bool absolute;
}

final class _XPathStep {
  const _XPathStep({
    required this.selector,
    required this.descendant,
    this.position,
  });

  final String selector;
  final bool descendant;
  final int? position;
}

final class _XPathSegment {
  const _XPathSegment(this.value, {required this.descendant});

  final String value;
  final bool descendant;
}

final class _LegacyTextQuery {
  const _LegacyTextQuery({required this.text, required this.accessor});

  final String text;
  final String accessor;
}

/// Evaluates the safe declarative subset of imported source rules.
class RuleInterpreter {
  RuleInterpreter({
    this.maxOutputCharacters = 2 * 1024 * 1024,
    RuleTokenizer tokenizer = const RuleTokenizer(),
    RuleSession? session,
  }) : _tokenizer = tokenizer,
       session = session ?? RuleSession();

  final int maxOutputCharacters;
  final RuleTokenizer _tokenizer;

  /// Variables for the current engine workflow call (`@put:` / `@get:`).
  final RuleSession session;

  /// Keeps the same rule limits but gives a concurrent workflow fresh variables.
  RuleInterpreter withFreshSession() => RuleInterpreter(
    maxOutputCharacters: maxOutputCharacters,
    tokenizer: _tokenizer,
    session: RuleSession(
      maxEntries: session.maxEntries,
      maxKeyCharacters: session.maxKeyCharacters,
      maxValueCharacters: session.maxValueCharacters,
    ),
  );

  static final _putPattern = RegExp(r'@put:(\{[^}]*\})', caseSensitive: false);
  static final _getPattern = RegExp(r'@get:\{([^}]*)\}', caseSensitive: false);

  bool isJsonRule(String? rule) => rule != null && _isJsonRule(rule);

  List<RuleNode> select(RuleNode input, String rule) {
    final prepared = _interpolateGets(_applyPuts(input, rule));
    return _selectCombined(input, prepared, allowThrow: true);
  }

  /// Limits later rules to the nodes [rule] selects.
  ///
  /// One match is used as-is. Several HTML matches are cloned under a fresh
  /// parent so descendant selectors still see only that set. No match yields an
  /// empty node, which keeps the rest of the page from leaking through.
  RuleNode scope(RuleNode input, String rule) {
    final matches = select(input, rule);
    if (matches.length == 1) return matches.single;
    if (matches.isEmpty) {
      return input._value is _JsonRuleValue
          ? RuleNode.json(null)
          : RuleNode.html(dom.Element.tag('div'));
    }
    final parent = dom.Element.tag('div');
    final jsonValues = <Object?>[];
    for (final match in matches) {
      final value = match._value;
      if (value is dom.Element) {
        parent.append(value.clone(true));
      } else if (value is _JsonRuleValue) {
        jsonValues.add(value.value);
      }
    }
    if (parent.children.isNotEmpty) return RuleNode.html(parent);
    if (jsonValues.isNotEmpty) return RuleNode.json(jsonValues);
    return matches.first;
  }

  List<RuleNode> _selectCombined(
    RuleNode input,
    String rule, {
    required bool allowThrow,
  }) {
    final (operator, branches) = _splitCombine(rule);
    if (branches.length == 1) {
      return List.unmodifiable(
        _selectSingle(
          input,
          branches.single.trim(),
          swallowErrors: !allowThrow,
        ),
      );
    }

    final results = <List<RuleNode>>[];
    for (final rawBranch in branches) {
      final branch = rawBranch.trim();
      // Nested combines swallow branch errors so `||` / `&&` can continue.
      final nodes = _selectCombined(input, branch, allowThrow: false);
      if (nodes.isEmpty) continue;
      results.add(nodes);
      if (operator == '||') break;
    }
    if (results.isEmpty) return const [];
    if (operator == '%%') {
      return List.unmodifiable(_interleave(results));
    }
    return List.unmodifiable([for (final group in results) ...group]);
  }

  String extract(RuleNode input, String? rule) => _extract(input, rule);

  String extractFirst(RuleNode input, String? rule) =>
      _extract(input, rule, firstOnly: true);

  static final _linkField = RegExp(
    r'\{\{\$\.([a-zA-Z_][a-zA-Z0-9_]{0,63})\}\}',
  );
  static final _fixedLinkPrefix = RegExp(
    r'^(?:/(?!/)|https?://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?/)',
  );
  static final _invalidLinkLiteral = RegExp(
    r'[{}<>\s\\\x00-\x1f]|##|@js:',
    caseSensitive: false,
  );

  /// Extracts a declared list-item link; the engine enforces its usual URL policy.
  /// A linked HTML card can name itself with a bare `a@href`; explicit CSS
  /// stays descendant-only. JSON templates substitute data, never expressions.
  String extractBookUrl(RuleNode input, String? rule) {
    final template = rule?.trim() ?? '';
    final node = input._value;
    if (node is dom.Element &&
        node.localName == 'a' &&
        template.toLowerCase() == 'a@href') {
      return extractFirst(input, 'href');
    }
    if (node is! _JsonRuleValue || !template.contains('{{')) {
      return extractFirst(input, rule);
    }
    final row = node.value;
    if (row is! Map ||
        template.length > 4096 ||
        !_fixedLinkPrefix.hasMatch(template)) {
      return '';
    }
    final out = StringBuffer();
    var cursor = 0;
    var count = 0;
    for (final slot in _linkField.allMatches(template)) {
      final field = row[slot[1]];
      if (++count > 16 || !(field is String || field is num || field is bool)) {
        return '';
      }
      final value = field.toString();
      if (value.trim().isEmpty ||
          value.length > 512 ||
          value == '.' ||
          value == '..') {
        return '';
      }
      out.write(template.substring(cursor, slot.start));
      out.write(Uri.encodeComponent(value));
      if (out.length > 8192 || out.length > maxOutputCharacters) return '';
      cursor = slot.end;
    }
    out.write(template.substring(cursor));
    if (count == 0 || out.length > 8192 || out.length > maxOutputCharacters) {
      return '';
    }
    final url = out.toString();
    // Unmatched braces (including request options and all other expressions)
    // are not part of this subset. Encoded field values cannot introduce them.
    return _invalidLinkLiteral.hasMatch(url) ? '' : url;
  }

  String _extract(RuleNode input, String? rule, {bool firstOnly = false}) {
    if (rule == null || rule.isEmpty) return '';
    final remainingRule = _applyPuts(input, rule);
    final storedText = _readStandaloneGet(remainingRule);
    if (storedText != null) return storedText;
    final prepared = _interpolateGets(remainingRule);
    final (operator, branches) = _splitCombine(prepared);
    if (branches.length == 1) {
      return _extractSingle(input, branches.single, firstOnly: firstOnly);
    }

    final values = <String>[];
    for (final rawBranch in branches) {
      // Recurse so a later `||` branch may still contain `&&` / `%%`.
      final value = _extract(input, rawBranch, firstOnly: firstOnly);
      if (value.isEmpty) continue;
      values.add(value);
      if (operator == '||') break;
    }
    if (values.isEmpty) return '';
    if (operator == '%%') {
      final parts = [for (final value in values) value.split('\n')];
      return _interleave(parts).join('\n');
    }
    return values.join('\n');
  }

  Future<String> extractWithScripts(
    RuleNode input,
    String? rule, {
    required SandboxedScriptRuntime scriptRuntime,
    Map<String, Object?> globals = const {},
    String library = '',
    String rawSource = '',
    bool firstOnly = false,
  }) async {
    if (rule == null || rule.isEmpty) return '';
    final remainingRule = _applyPuts(input, rule);
    final storedText = _readStandaloneGet(remainingRule);
    if (storedText != null) return storedText;
    final prepared = _interpolateGets(remainingRule);
    final marker = _tokenizer.indexOfTopLevel(prepared.toLowerCase(), '@js:');
    if (marker < 0) {
      return firstOnly
          ? extractFirst(input, prepared)
          : extract(input, prepared);
    }
    final baseRule = prepared.substring(0, marker);
    final script = prepared.substring(marker + 4).trim();
    if (script.isEmpty) {
      throw const FormatException('JavaScript 后处理规则不能为空。');
    }
    if (!SourceDefinition.isSandboxedLibrary(script) ||
        (library.trim().isNotEmpty &&
            !SourceDefinition.isSandboxedLibrary(library))) {
      throw const SourceScriptException(
        SourceScriptErrorKind.unsupported,
        '书源规则脚本依赖不支持的宿主接口，或超过沙箱限制。',
      );
    }
    final extracted = baseRule.trim().isEmpty
        ? rawSource
        : firstOnly
        ? extractFirst(input, baseRule)
        : extract(input, baseRule);
    final result = await scriptRuntime.evaluate(
      script,
      globals: {...globals, 'result': extracted},
      library: library,
    );
    final value = switch (result) {
      null => '',
      String() => result,
      Map() || List() => jsonEncode(result),
      _ => result.toString(),
    };
    if (value.length > maxOutputCharacters) {
      throw const FormatException('脚本处理结果过大。');
    }
    return value;
  }

  /// Turns a sandboxed list-script result into row nodes.
  ///
  /// A JSON array or object becomes JSON rows. Markup becomes the fragment's
  /// element children. Anything else is one JSON string per non-empty line.
  List<RuleNode> nodesFromScriptList(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return const [];
    if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) return _jsonRows(decoded);
        if (decoded is Map) return List.unmodifiable([RuleNode.json(decoded)]);
      } on FormatException {
        // Not JSON; fall through to markup or lines.
      }
    }
    if (trimmed.startsWith('<')) {
      final children = html_parser.parse(trimmed).body?.children ?? const [];
      if (children.length > _maxScriptListItems) {
        throw const FormatException('脚本列表超过 10000 项。');
      }
      if (children.isNotEmpty) {
        return List.unmodifiable([
          for (final child in children) RuleNode.html(child),
        ]);
      }
    }
    final lines = [
      for (final line in trimmed.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];
    if (lines.length > _maxScriptListItems) {
      throw const FormatException('脚本列表超过 10000 项。');
    }
    return List.unmodifiable([for (final line in lines) RuleNode.json(line)]);
  }

  List<RuleNode> _jsonRows(List<Object?> rows) {
    if (rows.length > _maxScriptListItems) {
      throw const FormatException('脚本列表超过 10000 项。');
    }
    return List.unmodifiable([for (final row in rows) RuleNode.json(row)]);
  }

  static const _maxScriptListItems = 10000;

  List<RuleNode> _selectSingle(
    RuleNode input,
    String branch, {
    bool swallowErrors = true,
  }) {
    if (branch.isEmpty) return const [];
    try {
      return _isJsonRule(branch)
          ? _jsonValues(input, branch).map(RuleNode.json).toList()
          : _isXPathRule(branch)
          ? _selectXPath(input, branch)
          : _selectCss(input, branch);
    } on FormatException {
      if (!swallowErrors) rethrow;
      return const [];
    }
  }

  String _extractSingle(
    RuleNode input,
    String rawBranch, {
    bool firstOnly = false,
  }) {
    final parts = SourceRuleSupport.parseFieldRegexRule(rawBranch);
    final baseRule = parts.baseRule;
    if (baseRule.trim().isEmpty) return '';
    String value;
    try {
      value = _isJsonRule(baseRule)
          ? _extractJson(input, baseRule, firstOnly: firstOnly)
          : _isXPathRule(baseRule)
          ? _extractXPath(input, baseRule, firstOnly: firstOnly)
          : _extractCss(input, baseRule, firstOnly: firstOnly);
    } on FormatException {
      return '';
    }
    final pattern = parts.pattern;
    if (pattern != null && pattern.isNotEmpty && value.isNotEmpty) {
      try {
        value = ContentReplacement.applyRegex(
          value,
          pattern,
          parts.replacement,
          firstMatchOnly: parts.firstMatchOnly,
          outputLimit: maxOutputCharacters,
          rejectEmptyMatches: true,
        );
      } on FormatException {
        // Invalid cleanup and budget failures leave the extracted value intact.
      }
    }
    return value;
  }

  /// Stores `@put:{...}` assignments and removes them from the rule.
  String _applyPuts(RuleNode input, String rule) {
    var current = rule;
    for (final match in _putPattern.allMatches(rule).toList().reversed) {
      current = current.replaceRange(match.start, match.end, '');
      final raw = match[1];
      if (raw == null) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        // Malformed @put JSON is ignored; the surrounding rule may still run.
        continue;
      }
      if (decoded is! Map) continue;
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        final valueRule = entry.value?.toString() ?? '';
        final extracted = valueRule.trim().isEmpty
            ? ''
            : _extractSingle(input, valueRule);
        // Bounds failures must surface; only JSON shape errors are skipped.
        session.put(
          key,
          extracted.isNotEmpty || _looksLikeRule(valueRule)
              ? extracted
              : valueRule,
        );
      }
    }
    return current;
  }

  String _interpolateGets(String rule) =>
      rule.replaceAllMapped(_getPattern, (match) {
        return session.get(match[1]!.trim());
      });

  String? _readStandaloneGet(String rule) {
    final trimmed = rule.trim();
    final match = _getPattern.matchAsPrefix(trimmed);
    if (match == null || match.end != trimmed.length) return null;
    final value = session.get(match[1]!.trim());
    return value.length <= maxOutputCharacters ? value : '';
  }

  static bool _looksLikeRule(String value) {
    final trimmed = value.trimLeft().toLowerCase();
    return trimmed.startsWith('@') ||
        trimmed.startsWith(r'$') ||
        trimmed.startsWith('/') ||
        trimmed.startsWith('class.') ||
        trimmed.startsWith('id.') ||
        trimmed.startsWith('tag.') ||
        trimmed.startsWith('text.');
  }

  /// Picks the first top-level `&&` / `||` / `%%` and splits on that operator.
  (String?, List<String>) _splitCombine(String rule) {
    final andAt = _tokenizer.indexOfTopLevel(rule, '&&');
    final orAt = _tokenizer.indexOfTopLevel(rule, '||');
    final pctAt = _tokenizer.indexOfTopLevel(rule, '%%');
    final candidates = <(int, String)>[
      if (andAt >= 0) (andAt, '&&'),
      if (orAt >= 0) (orAt, '||'),
      if (pctAt >= 0) (pctAt, '%%'),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (candidates.isEmpty) return (null, [rule]);
    final operator = candidates.first.$2;
    return (operator, _tokenizer.splitTopLevel(rule, operator));
  }

  static List<T> _interleave<T>(List<List<T>> groups) {
    if (groups.isEmpty) return const [];
    final output = <T>[];
    final width = groups.first.length;
    for (var index = 0; index < width; index++) {
      for (final group in groups) {
        if (index < group.length) output.add(group[index]);
      }
    }
    return output;
  }

  List<RuleNode> _selectXPath(RuleNode input, String rule) {
    final root = _html(input);
    final query = _parseXPath(rule);
    return _xpathElements(root, query).map(RuleNode.html).toList();
  }

  String _extractXPath(RuleNode input, String rule, {bool firstOnly = false}) {
    final root = _html(input);
    final query = _parseXPath(rule);
    final output = StringBuffer();
    final elements = _xpathElements(root, query);
    for (final element in firstOnly ? elements.take(1) : elements) {
      final value = _elementValue(element, query.accessor);
      if (value.isEmpty) continue;
      if (output.length + value.length > maxOutputCharacters) {
        throw const FormatException('规则提取出的内容过大，请缩小选择范围。');
      }
      if (output.isNotEmpty) output.writeln();
      output.write(value);
    }
    return output.toString();
  }

  static List<dom.Element> _xpathElements(dom.Element root, _XPathQuery query) {
    var current = <dom.Element>[root];
    for (var stepIndex = 0; stepIndex < query.steps.length; stepIndex++) {
      final step = query.steps[stepIndex];
      final next = LinkedHashSet<dom.Element>.identity();
      for (final context in current) {
        final matches = <dom.Element>[
          if (stepIndex == 0 &&
              query.absolute &&
              _matchesSelector(context, step.selector))
            context,
          ..._querySelectorAll(
            context,
            step.selector,
          ).where((element) => step.descendant || element.parent == context),
        ];
        final position = step.position;
        if (position == null) {
          next.addAll(matches);
        } else if (matches.isNotEmpty && position == -1) {
          next.add(matches.last);
        } else if (position > 0 && position <= matches.length) {
          next.add(matches[position - 1]);
        }
      }
      current = next.toList();
    }
    return current;
  }

  static bool _matchesSelector(dom.Element element, String selector) {
    final parent = element.parent;
    if (parent != null) {
      return _querySelectorAll(
        parent,
        selector,
      ).any((item) => identical(item, element));
    }
    final clone = element.clone(true);
    final wrapper = dom.Element.tag('div')..append(clone);
    return _querySelectorAll(
      wrapper,
      selector,
    ).any((item) => identical(item, clone));
  }

  static _XPathQuery _parseXPath(String rule) {
    if (!SourceRuleSupport.isSafeXPath(rule)) {
      throw const FormatException('XPath 表达式超出安全子集。');
    }
    var path = rule
        .replaceFirst(RegExp(r'^@xpath:', caseSensitive: false), '')
        .trim();
    final absolute = path.startsWith('/');
    var accessor = 'text';
    final textAccessor = RegExp(r'/text\(\)$', caseSensitive: false);
    final attributeAccessor = RegExp(r'/@([A-Za-z_][\w:.-]*)$');
    if (textAccessor.hasMatch(path)) {
      path = path.replaceFirst(textAccessor, '');
    } else {
      final match = attributeAccessor.firstMatch(path);
      if (match != null) {
        accessor = match[1]!;
        path = path.substring(0, match.start);
      }
    }
    final segments = _splitXPathSegments(path);
    if (segments.isEmpty) {
      throw const FormatException('XPath 缺少元素路径。');
    }
    return _XPathQuery(
      steps: List.unmodifiable(segments.map(_parseXPathStep)),
      accessor: accessor,
      absolute: absolute,
    );
  }

  static List<_XPathSegment> _splitXPathSegments(String path) {
    final segments = <_XPathSegment>[];
    var index = 0;
    var descendant = true;
    if (path.startsWith('.//')) {
      index = 3;
    } else if (path.startsWith('//')) {
      index = 2;
    } else if (path.startsWith('/')) {
      index = 1;
      descendant = false;
    }

    while (index < path.length) {
      final start = index;
      var brackets = 0;
      int? quote;
      var escaped = false;
      while (index < path.length) {
        final code = path.codeUnitAt(index);
        if (quote != null) {
          if (escaped) {
            escaped = false;
          } else if (code == 0x5c) {
            escaped = true;
          } else if (code == quote) {
            quote = null;
          }
        } else if (code == 0x22 || code == 0x27) {
          quote = code;
        } else if (code == 0x5b) {
          brackets++;
        } else if (code == 0x5d) {
          if (brackets == 0) {
            throw const FormatException('XPath 方括号不匹配。');
          }
          brackets--;
        } else if (code == 0x2f && brackets == 0) {
          break;
        }
        index++;
      }
      if (quote != null || brackets != 0) {
        throw const FormatException('XPath 引号或方括号不匹配。');
      }
      final value = path.substring(start, index).trim();
      if (value.isNotEmpty && value != '.') {
        segments.add(_XPathSegment(value, descendant: descendant));
      }
      if (index >= path.length) break;
      if (path.startsWith('//', index)) {
        descendant = true;
        index += 2;
      } else {
        descendant = false;
        index++;
      }
    }
    return segments;
  }

  static _XPathStep _parseXPathStep(_XPathSegment segment) {
    final value = segment.value;
    final tag = RegExp(r'^([A-Za-z_][\w-]*|\*)').firstMatch(value);
    if (tag == null) throw FormatException('不支持的 XPath 片段：$value。');
    var selector = tag[1]!;
    int? position;
    var rest = value.substring(tag.end);
    while (rest.isNotEmpty) {
      if (!rest.startsWith('[')) {
        throw FormatException('不支持的 XPath 片段：$value。');
      }
      final close = _xpathPredicateEnd(rest);
      final predicate = rest.substring(1, close).trim();
      rest = rest.substring(close + 1);
      final numeric = int.tryParse(predicate);
      if (numeric != null) {
        if (numeric <= 0 || position != null) {
          throw const FormatException('XPath 位置必须是唯一的正整数。');
        }
        position = numeric;
        continue;
      }
      if (predicate.toLowerCase() == 'last()') {
        if (position != null) throw const FormatException('XPath 位置条件重复。');
        position = -1;
        continue;
      }
      if (predicate.startsWith('@')) {
        final equals = predicate.indexOf('=');
        if (equals <= 1) throw FormatException('不支持的 XPath 条件：$predicate。');
        final name = predicate.substring(1, equals).trim();
        final value = _xpathLiteral(predicate.substring(equals + 1).trim());
        selector += '[$name="${_cssString(value)}"]';
        continue;
      }
      final contains = RegExp(
        r'^contains\((.*)\)$',
        caseSensitive: false,
      ).firstMatch(predicate);
      if (contains != null) {
        final arguments = contains[1]!;
        final comma = arguments.indexOf(',');
        if (comma <= 1) {
          throw FormatException('不支持的 XPath contains：$predicate。');
        }
        final attribute = arguments.substring(0, comma).trim();
        if (!attribute.startsWith('@')) {
          throw FormatException('XPath contains 仅支持属性：$predicate。');
        }
        final name = attribute.substring(1).trim();
        final value = _xpathLiteral(arguments.substring(comma + 1).trim());
        selector += '[$name*="${_cssString(value)}"]';
        continue;
      }
      throw FormatException('不支持的 XPath 条件：$predicate。');
    }
    return _XPathStep(
      selector: selector,
      descendant: segment.descendant,
      position: position,
    );
  }

  static int _xpathPredicateEnd(String value) {
    int? quote;
    var escaped = false;
    for (var index = 1; index < value.length; index++) {
      final code = value.codeUnitAt(index);
      if (quote != null) {
        if (escaped) {
          escaped = false;
        } else if (code == 0x5c) {
          escaped = true;
        } else if (code == quote) {
          quote = null;
        }
      } else if (code == 0x22 || code == 0x27) {
        quote = code;
      } else if (code == 0x5d) {
        return index;
      }
    }
    throw const FormatException('XPath 条件缺少右方括号。');
  }

  static String _xpathLiteral(String value) {
    if (value.length < 2 ||
        !((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      throw FormatException('XPath 属性值必须使用引号：$value。');
    }
    return value
        .substring(1, value.length - 1)
        .replaceAll(r'\"', '"')
        .replaceAll(r"\'", "'")
        .replaceAll(r'\\', r'\');
  }

  static String _cssString(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  static bool _isXPathRule(String rule) {
    final value = rule.trimLeft().toLowerCase();
    return value.startsWith('@xpath:') ||
        value.startsWith('//') ||
        value.startsWith('.//') ||
        value.startsWith('/');
  }

  List<RuleNode> _selectCss(RuleNode input, String rule) {
    final root = _html(input);
    final legacyText = _legacyTextQuery(rule, forSelection: true);
    if (legacyText != null) {
      return _legacyTextElements(
        root,
        legacyText.text,
      ).map(RuleNode.html).toList();
    }
    final (selector, _, legacySteps) = _cssParts(rule, forSelection: true);
    final elements = legacySteps != null
        ? _selectLegacyChain(root, legacySteps)
        : selector.isEmpty
        ? <dom.Element>[root]
        : _querySelectorAllSafe(root, selector);
    return elements.map(RuleNode.html).toList();
  }

  String _extractCss(RuleNode input, String rule, {bool firstOnly = false}) {
    final root = _html(input);
    final legacyText = _legacyTextQuery(rule);
    final (selector, accessor, legacySteps) = legacyText == null
        ? _cssParts(rule)
        : ('', legacyText.accessor, null);
    final elements = legacyText != null
        ? _legacyTextElements(root, legacyText.text)
        : legacySteps != null
        ? _selectLegacyChain(root, legacySteps)
        : selector.isEmpty
        ? <dom.Element>[root]
        : _querySelectorAllSafe(root, selector);
    final output = StringBuffer();
    for (final element in firstOnly ? elements.take(1) : elements) {
      final value = _elementValue(element, accessor);
      if (value.isEmpty) continue;
      if (output.length + value.length > maxOutputCharacters) {
        throw const FormatException('规则提取出的内容过大，请缩小选择范围。');
      }
      if (output.isNotEmpty) output.writeln();
      output.write(value);
    }
    return output.toString();
  }

  String _extractJson(RuleNode input, String rule, {bool firstOnly = false}) {
    final output = StringBuffer();
    final values = _jsonValues(input, rule);
    for (final value in firstOnly ? values.take(1) : values) {
      final text = switch (value) {
        null => '',
        Map() || List() => jsonEncode(value),
        _ => value.toString(),
      };
      if (text.isEmpty) continue;
      if (output.length + text.length > maxOutputCharacters) {
        throw const FormatException('规则提取出的内容过大，请缩小选择范围。');
      }
      if (output.isNotEmpty) output.writeln();
      output.write(text);
    }
    return output.toString();
  }

  static List<Object?> _jsonValues(RuleNode input, String rule) {
    final wrapped = input._value;
    if (wrapped is! _JsonRuleValue) {
      throw const FormatException('当前规则需要 JSON 输入。');
    }
    final path = rule.replaceFirst(
      RegExp(r'^@json:', caseSensitive: false),
      '',
    );
    if (!path.startsWith(r'$')) {
      throw const FormatException('JSONPath 必须从根节点 \$ 开始。');
    }
    if (path.length > 4096 ||
        RegExp(
          r'\b(?:match|search)\s*\(',
          caseSensitive: false,
        ).hasMatch(path)) {
      throw const FormatException('JSONPath 超出安全子集。');
    }
    try {
      return [
        for (final match in JsonPath(path).read(wrapped.value)) match.value,
      ];
    } catch (_) {
      throw const FormatException('JSONPath 表达式无效或不受支持。');
    }
  }

  static bool _isJsonRule(String rule) {
    final lower = rule.trimLeft().toLowerCase();
    return lower.startsWith('@json:') || lower.startsWith(r'$');
  }

  static dom.Element _html(RuleNode input) {
    final value = input._value;
    if (value is dom.Element) return value;
    throw const FormatException('当前规则需要 HTML 输入。');
  }

  static _LegacyTextQuery? _legacyTextQuery(
    String rule, {
    bool forSelection = false,
  }) {
    final trimmed = rule.trim();
    if (trimmed.startsWith('@')) return null;
    final accessorAt = trimmed.lastIndexOf('@');
    final selector = accessorAt < 0
        ? trimmed
        : trimmed.substring(0, accessorAt).trim();
    if (!selector.toLowerCase().startsWith('text.') || selector.length <= 5) {
      return null;
    }
    return _LegacyTextQuery(
      text: selector.substring(5),
      accessor: forSelection || accessorAt < 0
          ? 'text'
          : trimmed.substring(accessorAt + 1).trim(),
    );
  }

  static List<dom.Element> _legacyTextElements(
    dom.Element root,
    String expected,
  ) => [
    for (final element in <dom.Element>[root, ...root.querySelectorAll('*')])
      if (_elementValue(element, 'text') == expected) element,
  ];

  /// Trailing positional suffix of the legacy rule grammar (`tag.a.0`).
  ///
  /// A valid CSS selector never ends with `.<digits>` because identifiers may
  /// not start with a number, so the suffix is unambiguous. Negative indexes
  /// count from the end, as in Legado.
  static final RegExp _trailingIndex = RegExp(r'\.(-?\d+)$');

  /// Queries [root] with [selector], honouring legacy positional suffixes.
  ///
  /// Real-world sources write `span.0` (or `class.book.2`) to mean "the N-th
  /// match", which CSS cannot express. Those suffixes are stripped and applied
  /// as 0-based indexes over the matches, mirroring Legado's `indexDefault`
  /// (negative indexes count from the end). A part that fails to parse yields
  /// nothing instead of aborting the whole rule, so a following `||` branch can
  /// still supply a value.
  List<dom.Element> _querySelectorAllSafe(dom.Element root, String selector) {
    final parts = <(String, List<int>)>[];
    var hasIndexSuffix = false;
    for (final rawPart in _tokenizer.splitTopLevel(selector, ',')) {
      final part = rawPart.trim();
      if (part.isEmpty) continue;
      final (base, indexes) = _splitIndexes(part);
      if (indexes.isNotEmpty) hasIndexSuffix = true;
      parts.add((base, indexes));
    }
    if (!hasIndexSuffix) {
      return _querySelectorAll(root, selector);
    }
    final selected = LinkedHashSet<dom.Element>.identity();
    for (final (base, indexes) in parts) {
      selected.addAll(_applyIndexes(_querySelectorAll(root, base), indexes));
    }
    return List.unmodifiable(selected);
  }

  /// Resolves a legacy rule chain step by step, so each `@` segment can carry
  /// its own positional suffix (`class.book.1@tag.a`).
  List<dom.Element> _selectLegacyChain(dom.Element root, List<String> steps) {
    var current = <dom.Element>[root];
    for (final step in steps) {
      if (current.isEmpty) return const <dom.Element>[];
      final (base, indexes) = _splitIndexes(_legacySelector(step));
      final matches = LinkedHashSet<dom.Element>.identity();
      for (final element in current) {
        if (base.isEmpty) {
          matches.add(element);
          continue;
        }
        matches.addAll(_querySelectorAll(element, base));
      }
      current = _applyIndexes(matches.toList(), indexes);
    }
    return List.unmodifiable(current);
  }

  /// Splits a compound selector into its base and trailing positional indexes.
  static (String, List<int>) _splitIndexes(String selector) {
    var base = selector.trim();
    final indexes = <int>[];
    while (true) {
      final match = _trailingIndex.firstMatch(base);
      if (match == null) break;
      indexes.insert(0, int.parse(match.group(1)!));
      base = base.substring(0, match.start).trim();
    }
    return (base, indexes);
  }

  /// Picks the requested positions (0-based, negative from the end) in order.
  static List<dom.Element> _applyIndexes(
    List<dom.Element> matches,
    List<int> indexes,
  ) {
    if (indexes.isEmpty) return matches;
    final picked = <dom.Element>[];
    for (final index in indexes) {
      final resolved = index < 0 ? matches.length + index : index;
      if (resolved >= 0 && resolved < matches.length) {
        picked.add(matches[resolved]);
      }
    }
    return picked;
  }

  // A deliberately small standard CSS shape not implemented by package:html:
  // a positive type position, optionally followed by a descendant tag.
  static final _typePosition = RegExp(
    r'^([a-z][a-z0-9-]*):nth-of-type\(\s*([1-9][0-9]{0,4})\s*\)'
    r'(?:\s+([a-z][a-z0-9-]*))?$',
    caseSensitive: false,
  );

  static List<dom.Element> _atTypePosition(dom.Element root, Match spec) {
    final tag = spec[1]!.toLowerCase();
    final position = int.parse(spec[2]!);
    final descendant = spec[3]?.toLowerCase();
    final counts = Map<dom.Node?, int>.identity();
    final result = LinkedHashSet<dom.Element>.identity();
    // Matches arrive in document order. Count each sibling set once instead
    // of rescanning all preceding siblings for every candidate.
    for (final item in root.getElementsByTagName(tag)) {
      final seen = counts.update(
        item.parentNode,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
      if (seen != position) continue;
      if (descendant == null) {
        result.add(item);
      } else {
        result.addAll(item.getElementsByTagName(descendant));
      }
    }
    return result.toList();
  }

  /// Runs a single CSS selector, turning engine failures into no matches.
  ///
  /// Sources in the wild contain selectors that no CSS engine accepts, and the
  /// engine here rejects a good deal of standard CSS by throwing
  /// [UnimplementedError] rather than [FormatException] (`package:html` has no
  /// general `:nth-of-type`, `:not(...)` of a selector list, `:has`, …). Both are the
  /// same thing to a reader: this selector matched nothing. The fallback branch
  /// machinery in [select]/[extract] handles an empty result, so containment
  /// here keeps such rules working instead of surfacing an English parser error
  /// as if the site were broken.
  static List<dom.Element> _querySelectorAll(
    dom.Element root,
    String selector,
  ) {
    if (selector.isEmpty) return <dom.Element>[root];
    try {
      final position = _typePosition.firstMatch(selector);
      if (position != null) return _atTypePosition(root, position);
      return root.querySelectorAll(selector);
    } on Exception {
      return const <dom.Element>[];
    } on Error {
      return const <dom.Element>[];
    }
  }

  static bool _isBareAccessor(String rule) => RegExp(
    r'^(?:text|ownText|textNodes|html|href|src|data-[\w-]+|aria-[\w-]+)$',
  ).hasMatch(rule);

  static (String, String, List<String>?) _cssParts(
    String rule, {
    bool forSelection = false,
  }) {
    final trimmed = rule.trim();
    if (!forSelection && _isBareAccessor(trimmed)) return ('', trimmed, null);
    final explicitCss = RegExp(r'^@css:', caseSensitive: false).hasMatch(rule);
    if (!explicitCss) {
      final parts = rule.split('@');
      final legacy = parts.any((part) {
        final lower = part.toLowerCase();
        return lower.startsWith('class.') ||
            lower.startsWith('id.') ||
            lower.startsWith('tag.');
      });
      if (legacy) {
        final selectorParts = [
          for (final part in parts)
            if (part.trim().isNotEmpty) part.trim(),
        ];
        final accessor = forSelection || selectorParts.length == 1
            ? 'text'
            : selectorParts.removeLast();
        return ('', accessor.trim(), selectorParts);
      }
    }

    var selector = rule.replaceFirst(
      RegExp(r'^@css:', caseSensitive: false),
      '',
    );
    if (forSelection) return (selector.trim(), 'text', null);
    final index = selector.lastIndexOf('@');
    final accessor = index < 0 ? 'text' : selector.substring(index + 1);
    if (index >= 0) selector = selector.substring(0, index);
    return (selector.trim(), accessor.trim(), null);
  }

  static String _legacySelector(String raw) {
    final part = raw.trim();
    final lower = part.toLowerCase();
    if (lower.startsWith('class.')) return '.${part.substring(6)}';
    if (lower.startsWith('id.')) return '#${part.substring(3)}';
    if (lower.startsWith('tag.')) return part.substring(4);
    return part;
  }

  static String _elementValue(dom.Element element, String accessor) {
    final clean = element.clone(true);
    for (final node in clean.querySelectorAll('script, style')) {
      node.remove();
    }
    return switch (accessor) {
      'text' => clean.text.trim(),
      'ownText' =>
        clean.nodes
            .whereType<dom.Text>()
            .map((node) => node.data)
            .join(' ')
            .trim(),
      'textNodes' =>
        clean.nodes
            .whereType<dom.Text>()
            .map((node) => node.data.trim())
            .where((value) => value.isNotEmpty)
            .join('\n'),
      'html' => clean.outerHtml,
      _ => clean.attributes[accessor]?.trim() ?? '',
    };
  }
}
