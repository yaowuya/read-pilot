import '../../domain/source_rule_support.dart';

/// Applies one bounded whole-chapter cleanup rule to complete chapter text.
///
/// Accepted forms (Legado-observable):
/// - `pattern##replacement` — replace matches
/// - `pattern##` — delete matches
/// - `##pattern` — delete matches (empty selector + pattern)
/// - `##pattern##replacement` — replace matches
/// - a `###` suffix after the replacement — keep only the first match and
///   apply the replacement within it
final class ContentReplacement {
  const ContentReplacement();

  static const maxInputCharacters = 256 * 1024;
  static const maxOutputCharacters = 2 * 1024 * 1024;
  static const maxMatches = 10000;

  static bool isSupported(String rule) => _rules(rule).isNotEmpty;

  static Iterable<String> _rules(String rule) sync* {
    for (final raw in rule.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty ||
          line.startsWith('//') ||
          (line.startsWith('#') && !line.startsWith('##'))) {
        continue;
      }
      if (SourceRuleSupport.isSafeContentReplacement(line)) yield line;
    }
  }

  /// Returns a complete result or throws; never publishes truncated output.
  ///
  /// Several rules can be written one per line. Comment lines and unsafe
  /// lines are skipped. A rule with no safe line still throws.
  String apply(String input, String rule) {
    final rules = _rules(rule).toList();
    if (rules.isEmpty) {
      throw const FormatException('replaceRegex 必须使用安全的“正则##替换文本”格式。');
    }
    var current = input;
    for (final line in rules) {
      current = _applyOne(current, line);
    }
    return current;
  }

  String _applyOne(String input, String rule) {
    final parsed = SourceRuleSupport.parseContentReplacement(rule);
    if (parsed == null) {
      throw const FormatException('replaceRegex 必须使用安全的“正则##替换文本”格式。');
    }
    return applyRegex(
      input,
      parsed.pattern,
      parsed.replacement,
      firstMatchOnly: parsed.firstMatchOnly,
    );
  }

  static final _groupReference = RegExp(r'\$(\d+)');

  /// Applies the bounded regex cleanup used by fields and complete chapters.
  static String applyRegex(
    String input,
    String pattern,
    String replacement, {
    required bool firstMatchOnly,
    int outputLimit = maxOutputCharacters,
    bool rejectEmptyMatches = false,
  }) {
    if (!SourceRuleSupport.isSafeRegex(pattern, replacement)) {
      throw const FormatException('replaceRegex 必须使用安全的“正则##替换文本”格式。');
    }
    if (input.length > maxInputCharacters) {
      throw const FormatException(
        'replaceRegex 输入超过 262144 个 UTF-16 代码单元安全限制。',
      );
    }

    final expression = RegExp(pattern);
    var text = input;
    if (firstMatchOnly) {
      final first = expression.firstMatch(input);
      if (first == null) return '';
      if (first.start == first.end) {
        throw const FormatException('replaceRegex 匹配不能为空。');
      }
      // The rule is evaluated again within the isolated match. Assertions
      // can behave differently once the surrounding text is gone.
      text = first[0]!;
    }
    final matches = expression.allMatches(text);
    return replaceMatches(
      text,
      firstMatchOnly ? matches.take(1) : matches,
      replacement,
      outputLimit: outputLimit,
      rejectEmptyMatches: firstMatchOnly || rejectEmptyMatches,
    );
  }

  /// Renders numbered capture replacements for matches from a checked pattern.
  static String replaceMatches(
    String text,
    Iterable<RegExpMatch> matches,
    String replacement, {
    required int outputLimit,
    int matchLimit = maxMatches,
    bool rejectEmptyMatches = false,
  }) {
    final output = StringBuffer();
    var cursor = 0;
    var count = 0;

    void write(String value) {
      if (output.length + value.length > outputLimit) {
        throw const FormatException('replaceRegex 结果超过安全限制。');
      }
      output.write(value);
    }

    for (final match in matches) {
      if (++count > matchLimit) {
        throw const FormatException('replaceRegex 匹配次数超过安全限制。');
      }
      if (rejectEmptyMatches && match.start == match.end) {
        throw const FormatException('replaceRegex 匹配不能为空。');
      }
      write(text.substring(cursor, match.start));
      var replacementCursor = 0;
      for (final reference in _groupReference.allMatches(replacement)) {
        write(replacement.substring(replacementCursor, reference.start));
        final group = int.parse(reference[1]!);
        if (group <= match.groupCount) write(match.group(group) ?? '');
        replacementCursor = reference.end;
      }
      write(replacement.substring(replacementCursor));
      cursor = match.end;
    }
    write(text.substring(cursor));
    return output.toString();
  }
}
