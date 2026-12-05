import 'dart:convert';

import 'book_text_rules.dart';
import 'local_json_depth.dart';

final class GlobalTextRuleImportPreview {
  GlobalTextRuleImportPreview._({
    required Iterable<GlobalTextRule> rules,
    required this.skipped,
    required this.skippedRegex,
  }) : rules = List.unmodifiable(rules);

  final List<GlobalTextRule> rules;
  final int skipped;
  final int skippedRegex;
}

/// Prepares a preview from local Legado replacement rule JSON.
final class GlobalTextRuleImporter {
  const GlobalTextRuleImporter();

  static const maxBytes = 128 * 1024;
  static const maxRules = 100;
  static const _defaultOrder = -2147483648; // Legado's Int.MIN_VALUE.

  GlobalTextRuleImportPreview parse(String json, {bool includeRegex = false}) {
    final entries = switch (_decode(json)) {
      final List<Object?> items => items,
      final Map<String, Object?> item => [item],
      _ => throw const FormatException('替换规则 JSON 必须是对象或数组。'),
    };
    if (entries.length > maxRules) {
      throw const FormatException('一次最多导入 $maxRules 条替换规则。');
    }

    final ordered = <({int index, num order, GlobalTextRule rule})>[];
    var skippedRegex = 0;
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      if (entry is! Map<String, Object?>) continue;
      var isRegex = false;
      try {
        isRegex = _field(entry, 'isRegex', true);
        if (isRegex && !includeRegex) {
          skippedRegex++;
          continue;
        }
        final order = _field<num>(
          entry,
          entry.containsKey('order') ? 'order' : 'sortOrder',
          _defaultOrder,
        );
        if (!order.isFinite) throw const FormatException('替换规则排序无效。');
        final rule = GlobalTextRule(
          id: 'import-$index',
          needle: _field(entry, 'pattern', ''),
          replacement: _field(entry, 'replacement', ''),
          name: _field(entry, 'name', ''),
          group: _field<String?>(entry, 'group', null) ?? '',
          scope: _field<String?>(entry, 'scope', null) ?? '',
          scopeExclude: _field<String?>(entry, 'excludeScope', null) ?? '',
          scopeTitle: _field(entry, 'scopeTitle', false),
          scopeContent: _field(entry, 'scopeContent', true),
          enabled: _field(entry, 'isEnabled', true),
          scopeMatch: GlobalTextScopeMatch.legado,
          isRegex: isRegex,
        );
        ordered.add((index: index, order: order, rule: rule));
      } on FormatException {
        if (isRegex) skippedRegex++;
      }
    }
    ordered.sort((a, b) {
      if (a.order == b.order) return a.index.compareTo(b.index);
      return a.order.compareTo(b.order);
    });

    return GlobalTextRuleImportPreview._(
      rules: ordered.map((entry) => entry.rule),
      skipped: entries.length - ordered.length,
      skippedRegex: skippedRegex,
    );
  }

  static T _field<T>(Map<String, Object?> entry, String key, T fallback) {
    if (!entry.containsKey(key)) return fallback;
    final value = entry[key];
    if (value is T) return value;
    throw const FormatException('替换规则字段类型无效。');
  }

  static Object? _decode(String json) {
    if (json.length > maxBytes || utf8.encode(json).length > maxBytes) {
      throw const FormatException('替换规则 JSON 不能超过 ${maxBytes ~/ 1024} KiB。');
    }
    checkLocalJsonDepth(json, label: '替换规则');
    try {
      return jsonDecode(json);
    } on FormatException {
      throw const FormatException('不是有效的 JSON，请使用完整的替换规则对象或数组。');
    }
  }
}
