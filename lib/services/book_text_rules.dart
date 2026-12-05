import '../domain/book.dart';
import '../domain/source_rule_support.dart';
import 'source_runtime/content_replacement.dart';

final class BookTextRule {
  const BookTextRule({
    required this.id,
    required this.needle,
    required this.replacement,
    this.enabled = true,
  });

  final String id;
  final String needle;
  final String replacement;
  final bool enabled;

  BookTextRule copyWith({String? needle, String? replacement, bool? enabled}) =>
      BookTextRule(
        id: id,
        needle: needle ?? this.needle,
        replacement: replacement ?? this.replacement,
        enabled: enabled ?? this.enabled,
      );

  factory BookTextRule.fromJson(Map<String, dynamic> json) => BookTextRule(
    id: json['id'] as String,
    needle: json['needle'] as String,
    replacement: json['replacement'] as String,
    enabled: json['enabled'] as bool? ?? true,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'needle': needle,
    'replacement': replacement,
    'enabled': enabled,
  };
}

enum GlobalTextScopeMatch { exact, legado }

/// A display rule, optionally limited to books or origins.
/// Range matching does not execute any expression, script or database query.
final class GlobalTextRule extends BookTextRule {
  GlobalTextRule({
    required super.id,
    required super.needle,
    required super.replacement,
    super.enabled,
    this.name = '',
    this.scope = '',
    this.scopeExclude = '',
    this.group = '',
    this.scopeTitle = false,
    this.scopeContent = true,
    this.scopeMatch = GlobalTextScopeMatch.exact,
    this.isRegex = false,
  }) : _included = _scopeTerms(scope, scopeMatch),
       _excluded = _scopeTerms(scopeExclude, scopeMatch) {
    _expression = BookTextRules._validateExpression(
      needle,
      replacement,
      isRegex: isRegex,
    );
    if (!scopeTitle && !scopeContent) {
      throw const FormatException('至少选择章名或正文之一。');
    }
    if (name.length > maxNameCharacters || BookTextRules._hasLineBreak(name)) {
      throw const FormatException('规则名称最多 64 字，不能换行。');
    }
    if (group.length > maxGroupCharacters ||
        BookTextRules._hasLineBreak(group)) {
      throw const FormatException('规则分组最多 32 字，不能换行。');
    }
  }

  static const maxScopeCharacters = 2048;
  static const maxScopeTerms = 32;
  static const maxGroupCharacters = 32;
  static const maxNameCharacters = 64;
  static const _maxLikeSteps = 65536;
  static final _separator = RegExp(r'[,，、;；\r\n]+');
  static final _asciiUpper = RegExp(r'[A-Z]');

  final String name;
  final String scope;
  final String scopeExclude;
  final String group;
  final bool scopeTitle;
  final bool scopeContent;
  final GlobalTextScopeMatch scopeMatch;
  final bool isRegex;
  late final RegExp? _expression;
  final Set<String> _included;
  final Set<String> _excluded;

  static Set<String> _scopeTerms(
    String value,
    GlobalTextScopeMatch scopeMatch,
  ) {
    if (value.length > maxScopeCharacters) {
      throw const FormatException('规则范围文字过长。');
    }
    if (scopeMatch == GlobalTextScopeMatch.legado) return const {};
    final terms = {
      for (final term in value.split(_separator))
        if (term.trim().isNotEmpty) term.trim(),
    };
    if (terms.length > maxScopeTerms) {
      throw const FormatException('每个范围最多 32 个书名或书源地址。');
    }
    if (terms.isEmpty && value.trim().isNotEmpty) {
      throw const FormatException('范围不能只有分隔符，请填写词条或留空。');
    }
    return Set.unmodifiable(terms);
  }

  static void validateScope(
    String value, {
    GlobalTextScopeMatch scopeMatch = GlobalTextScopeMatch.exact,
  }) => _scopeTerms(value, scopeMatch);

  bool appliesTo(Book book) {
    final origin = book.sourceId;
    if (scopeMatch == GlobalTextScopeMatch.legado) {
      final keys = [book.title, ?origin].where((key) => key.isNotEmpty);
      // Legado uses `scope LIKE '%' || name || '%'` (and likewise for origin).
      // Missing IDs are not patterns. An over-budget exclusion fails closed.
      if (scopeExclude.isNotEmpty &&
          keys.any((key) => _likeContains(scopeExclude, key) != false)) {
        return false;
      }
      return scope.isEmpty ||
          keys.any((key) => _likeContains(scope, key) == true);
    }
    final title = book.title.trim();
    if (_excluded.contains(title) || _excluded.contains(origin)) return false;
    return _included.isEmpty ||
        _included.contains(title) ||
        _included.contains(origin);
  }

  static String _foldAscii(String text) =>
      text.replaceAllMapped(_asciiUpper, (match) => match[0]!.toLowerCase());

  /// Bounded LIKE comparison, where % and _ come from the identifier. Other
  /// characters (including regex metacharacters) remain literal. Null means
  /// the comparison ran out of budget, not that the rule should match.
  static bool? _likeContains(String field, String identifier) {
    if (!identifier.contains('%') && !identifier.contains('_')) {
      return identifier.length <= field.length &&
          _foldAscii(field).contains(_foldAscii(identifier));
    }
    if (identifier.length > maxScopeCharacters) return null;
    const many = 0x25;
    const one = 0x5f;
    final text = _foldAscii(field).runes.toList();
    final pattern = [many, ..._foldAscii(identifier).runes, many];
    var i = 0, j = 0, lastMany = -1, retry = 0, steps = 0;
    while (i < text.length) {
      if (++steps > _maxLikeSteps) return null;
      if (j < pattern.length && pattern[j] == many) {
        lastMany = j++;
        retry = i;
      } else if (j < pattern.length &&
          (pattern[j] == one || pattern[j] == text[i])) {
        i++;
        j++;
      } else if (lastMany >= 0) {
        i = ++retry;
        j = lastMany + 1;
      } else {
        return false;
      }
    }
    while (j < pattern.length && pattern[j] == many) {
      j++;
    }
    return j == pattern.length;
  }

  @override
  GlobalTextRule copyWith({
    String? id,
    String? needle,
    String? replacement,
    bool? enabled,
    String? name,
    String? scope,
    String? scopeExclude,
    String? group,
    bool? scopeTitle,
    bool? scopeContent,
    GlobalTextScopeMatch? scopeMatch,
    bool? isRegex,
  }) => GlobalTextRule(
    id: id ?? this.id,
    needle: needle ?? this.needle,
    replacement: replacement ?? this.replacement,
    enabled: enabled ?? this.enabled,
    name: name ?? this.name,
    scope: scope ?? this.scope,
    scopeExclude: scopeExclude ?? this.scopeExclude,
    group: group ?? this.group,
    scopeTitle: scopeTitle ?? this.scopeTitle,
    scopeContent: scopeContent ?? this.scopeContent,
    scopeMatch: scopeMatch ?? this.scopeMatch,
    isRegex: isRegex ?? this.isRegex,
  );

  factory GlobalTextRule.fromJson(Map<String, dynamic> json) => GlobalTextRule(
    id: json['id'] as String,
    needle: json['needle'] as String,
    replacement: json['replacement'] as String,
    enabled: json['enabled'] as bool? ?? true,
    name: json['name'] as String? ?? '',
    scope: json['scope'] as String? ?? '',
    scopeExclude: json['scopeExclude'] as String? ?? '',
    group: json['group'] as String? ?? '',
    scopeTitle: json['scopeTitle'] as bool? ?? false,
    scopeContent: json['scopeContent'] as bool? ?? true,
    isRegex: json['isRegex'] as bool? ?? false,
    scopeMatch: switch (json['scopeMatch']) {
      null || 'exact' => GlobalTextScopeMatch.exact,
      'legado' => GlobalTextScopeMatch.legado,
      _ => throw const FormatException('无法识别规则的范围匹配方式。'),
    },
  );

  @override
  Map<String, dynamic> toJson() => {
    ...super.toJson(),
    if (name.isNotEmpty) 'name': name,
    if (scope.isNotEmpty) 'scope': scope,
    if (scopeExclude.isNotEmpty) 'scopeExclude': scopeExclude,
    if (group.isNotEmpty) 'group': group,
    if (scopeTitle) 'scopeTitle': true,
    if (!scopeContent) 'scopeContent': false,
    if (isRegex) 'isRegex': true,
    if (scopeMatch != GlobalTextScopeMatch.exact) 'scopeMatch': scopeMatch.name,
  };
}

abstract final class BookTextRules {
  static const maxRulesPerBook = 10;
  static const maxGlobalRules = 10;
  static const _maxEffectiveRules = maxRulesPerBook + maxGlobalRules;
  static const maxNeedleCharacters = 64;
  static const maxReplacementCharacters = 128;
  static const maxOutputCharacters = 131072;
  static const maxChapterOutputCharacters = 2 * 1024 * 1024;
  static const maxMatchesPerRule = 1024;
  static final _lineBreaks = [
    '\r',
    '\n',
    String.fromCharCode(0x0085),
    String.fromCharCode(0x2028),
    String.fromCharCode(0x2029),
  ];

  static bool _hasLineBreak(String text) =>
      _lineBreaks.any((character) => text.contains(character));

  static const _maxRegexInput = 4096;
  static const _maxRegexRepetition = 32;
  static final _regexAtom = RegExp(
    r'\[(?:\\.|[^\]\\])*\]|\\(?:u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|.)',
  );
  static final _regexRepetition = RegExp(r'[*+?]|\{([0-9]+)(?:,([0-9]*))?\}');
  static final _regexCapture = RegExp(r'\$([0-9])(?![0-9])');

  static void validate(
    String needle,
    String replacement, {
    bool isRegex = false,
  }) {
    _validateExpression(needle, replacement, isRegex: isRegex);
  }

  static RegExp? _validateExpression(
    String needle,
    String replacement, {
    required bool isRegex,
  }) {
    if (needle.trim().isEmpty ||
        needle.length > maxNeedleCharacters ||
        replacement.length > maxReplacementCharacters ||
        _hasLineBreak(needle) ||
        _hasLineBreak(replacement)) {
      throw const FormatException('查找 1–64 字，替换最多 128 字，均须在一行内。');
    }
    if (!isRegex) return null;

    // Treat character classes and escaped characters as one atom when
    // inspecting the pattern structure. Boundary assertions stay zero-width.
    final structure = needle.replaceAllMapped(_regexAtom, (match) {
      final atom = match[0]!;
      if (atom.startsWith('[') &&
          (atom.contains('&&') || atom.contains('[', 1))) {
        throw const FormatException('正则显示替换支持普通字符类。字符类交集和嵌套超出兼容范围。');
      }
      return atom == r'\b' || atom == r'\B' ? '^' : 'x';
    });
    if (structure.contains('|') || structure.contains('(?')) {
      throw const FormatException('正则显示替换支持普通捕获组和字符类。分支、断言组和内联选项超出兼容范围。');
    }
    final repetitions = _regexRepetition.allMatches(structure).toList();
    const repetitionError = FormatException(
      '正则显示替换支持单个字符或字符类的重复，有界重复最多 32 次。无界重复需从行首匹配或放在模式末尾。',
    );
    if (repetitions.length > 1) throw repetitionError;
    if (repetitions.isNotEmpty) {
      final repeat = repetitions.single;
      final lower = repeat[1];
      final upper = repeat[2] ?? lower;
      bool exceedsLimit(String? count) =>
          count != null &&
          count.isNotEmpty &&
          (int.tryParse(count) ?? _maxRegexRepetition + 1) >
              _maxRegexRepetition;
      final unbounded = repeat[0] == '*' || repeat[0] == '+' || upper == '';
      if (repeat.start == 0 ||
          structure[repeat.start - 1] == ')' ||
          exceedsLimit(lower) ||
          exceedsLimit(upper) ||
          (unbounded &&
              !needle.startsWith('^') &&
              structure
                  .substring(repeat.end)
                  .codeUnits
                  .any((unit) => unit != 0x29))) {
        throw repetitionError;
      }
    }
    if (!SourceRuleSupport.isSafeRegex(needle, replacement)) {
      throw const FormatException('正则表达式无效、可能匹配空文本或超出兼容范围。');
    }
    final groupCount = '('.allMatches(structure).length;
    final captures = _regexCapture.allMatches(replacement).toList();
    if (replacement.contains('\\') ||
        captures.length != r'$'.allMatches(replacement).length ||
        captures.any((match) => int.parse(match[1]!) > groupCount)) {
      throw const FormatException(r'正则替换支持 $0–$9 的有效捕获引用和普通文本。');
    }
    return RegExp(needle, unicode: true);
  }

  static String apply(
    String paragraph,
    Iterable<BookTextRule> rules, {
    int outputLimit = maxOutputCharacters,
    bool keepNonBlank = false,
  }) {
    if (paragraph.length > outputLimit) return paragraph;
    var result = paragraph;
    for (final rule in rules.take(_maxEffectiveRules)) {
      if (!rule.enabled ||
          rule.needle.isEmpty ||
          rule.needle.length > maxNeedleCharacters ||
          rule.replacement.length > maxReplacementCharacters ||
          _hasLineBreak(rule.needle) ||
          _hasLineBreak(rule.replacement)) {
        continue;
      }
      final expression = rule is GlobalTextRule ? rule._expression : null;
      final String next;
      if (expression != null) {
        if (result.length > _maxRegexInput) continue;
        try {
          next = ContentReplacement.replaceMatches(
            result,
            expression.allMatches(result),
            rule.replacement,
            outputLimit: outputLimit,
            matchLimit: maxMatchesPerRule,
            rejectEmptyMatches: true,
          );
        } on FormatException {
          continue;
        }
      } else {
        var count = 0;
        var offset = 0;
        while (true) {
          final match = result.indexOf(rule.needle, offset);
          if (match < 0) break;
          count++;
          if (count > maxMatchesPerRule) break;
          offset = match + rule.needle.length;
        }
        if (count == 0 || count > maxMatchesPerRule) continue;
        final length =
            result.length +
            count * (rule.replacement.length - rule.needle.length);
        if (length > outputLimit) continue;
        next = result.replaceAll(rule.needle, rule.replacement);
      }
      if (!keepNonBlank || next.trim().isNotEmpty) result = next;
    }
    return result;
  }

  static List<String> applyChapter(
    List<String> paragraphs,
    Iterable<BookTextRule> rules,
  ) {
    final enabled = rules
        .take(_maxEffectiveRules)
        .where((rule) => rule.enabled)
        .toList();
    if (enabled.isEmpty) return paragraphs;
    var rawCharacters = 0;
    for (final paragraph in paragraphs) {
      rawCharacters += paragraph.length;
      if (rawCharacters > maxChapterOutputCharacters) return paragraphs;
    }

    final transformed = <String>[];
    var totalCharacters = 0;
    var changed = false;
    for (final paragraph in paragraphs) {
      final display = apply(paragraph, enabled);
      totalCharacters += display.length;
      if (totalCharacters > maxChapterOutputCharacters) return paragraphs;
      transformed.add(display);
      changed |= display != paragraph;
    }
    return changed ? List<String>.unmodifiable(transformed) : paragraphs;
  }
}
