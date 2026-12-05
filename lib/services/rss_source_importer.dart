import 'dart:convert';

import '../domain/rss_source_definition.dart';
import 'local_json_depth.dart';

/// Parses catalogue data without contacting or interpreting any source.
abstract final class RssSourceImporter {
  static const maxBytes = 1024 * 1024;
  static const maxDefinitions = 200;

  static List<RssSourceDefinition> parse(String text) {
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw const FormatException('RSS 书源 JSON 不能超过 1 MiB。');
    }
    checkLocalJsonDepth(text, label: 'RSS 书源');
    final Object? decoded;
    try {
      final hasBom = text.isNotEmpty && text.codeUnitAt(0) == 0xfeff;
      decoded = jsonDecode(hasBom ? text.substring(1) : text);
    } on FormatException {
      throw const FormatException('RSS 书源 JSON 格式无效。');
    }
    final List<Object?> rows;
    if (decoded is List<Object?>) {
      rows = decoded;
    } else if (decoded is Map<String, Object?>) {
      rows = [decoded];
    } else {
      throw const FormatException('RSS 书源应为 JSON 对象或数组。');
    }
    validateCount(rows.length);
    final byUrl = <String, RssSourceDefinition>{};
    for (final (index, row) in rows.indexed) {
      try {
        final source = RssSourceDefinition.fromJson(row);
        byUrl[source.sourceUrl] = source;
      } on FormatException catch (error) {
        throw FormatException('第 ${index + 1} 条 RSS 书源无效。${error.message}');
      }
    }
    return List.unmodifiable(byUrl.values);
  }

  static void validateCount(int count) {
    if (count > maxDefinitions) {
      throw const FormatException('RSS 书源最多 $maxDefinitions 条。');
    }
  }
}
