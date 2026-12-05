import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/services/book_text_rules.dart';
import 'package:read_pilot/services/global_text_rule_import.dart';

Matcher _formatExceptionContaining(String message) => isA<FormatException>()
    .having((error) => error.message, 'message', contains(message));

void main() {
  const importer = GlobalTextRuleImporter();

  test('keeps literal rules and counts regex and malformed entries', () {
    final preview = importer.parse(r'''
      [
        {
          "id": 317,
          "pattern": "[通知].*",
          "replacement": " 乙 ",
          "name": " 开头替换 ",
          "group": " 组一 ",
          "scope": " 某书 | https://example.test ",
          "excludeScope": " 旧名 || 某来源 ",
          "scopeTitle": true,
          "scopeContent": false,
          "isEnabled": false,
          "isRegex": false
        },
        {"isRegex": true, "pattern": "("},
        {"pattern": "defaults to regex"},
        {"isRegex": "false", "pattern": "wrong flag type"},
        {"isRegex": null, "pattern": "null flag"},
        {"isRegex": false, "pattern": 7},
        {"isRegex": false, "pattern": "wrong replacement", "replacement": false},
        {"isRegex": false, "pattern": "wrong scope", "scope": 7},
        {"isRegex": false, "pattern": "wrong title flag", "scopeTitle": 1},
        {"isRegex": false, "pattern": "first\nsecond"},
        false,
        {"id": "317", "isRegex": false, "pattern": "有效"}
      ]
    ''');

    expect(preview.skipped, 10);
    expect(preview.skippedRegex, 2);
    expect(preview.rules.map((rule) => rule.id), ['import-0', 'import-11']);
    expect(preview.rules.last.needle, '有效');

    final rule = preview.rules.first;
    expect(rule.needle, '[通知].*');
    expect(rule.replacement, ' 乙 ');
    expect(rule.name, ' 开头替换 ');
    expect(rule.group, ' 组一 ');
    expect(rule.scope, ' 某书 | https://example.test ');
    expect(rule.scopeExclude, ' 旧名 || 某来源 ');
    expect(rule.scopeMatch, GlobalTextScopeMatch.legado);
    expect(rule.scopeTitle, isTrue);
    expect(rule.scopeContent, isFalse);
    expect(rule.enabled, isFalse);
  });

  test('accepts one object with Legado defaults in an immutable preview', () {
    final preview = importer.parse('{"pattern":"删除","isRegex":false}');
    final rule = preview.rules.single;

    expect(preview.skipped, 0);
    expect(preview.skippedRegex, 0);
    expect(rule.needle, '删除');
    expect(rule.replacement, isEmpty);
    expect(rule.name, isEmpty);
    expect(rule.group, isEmpty);
    expect(rule.scope, isEmpty);
    expect(rule.scopeExclude, isEmpty);
    expect(rule.scopeTitle, isFalse);
    expect(rule.scopeContent, isTrue);
    expect(rule.enabled, isTrue);
    expect(() => preview.rules.clear(), throwsUnsupportedError);
  });

  test('normalizes nullable Legado group and scopes to empty strings', () {
    final rule = importer
        .parse('''
      {"pattern":"提示","isRegex":false,"group":null,"scope":null,"excludeScope":null}
    ''')
        .rules
        .single;

    expect(rule.group, isEmpty);
    expect(rule.scope, isEmpty);
    expect(rule.scopeExclude, isEmpty);
  });

  test('sorts by numeric order and keeps payload order for ties', () {
    final preview = importer.parse('''
      [
        {"pattern":"first zero","isRegex":false,"order":0},
        {"pattern":"negative","isRegex":false,"order":-3.5},
        {"pattern":"alias","isRegex":false,"sortOrder":0},
        {"pattern":"default order","isRegex":false},
        {"pattern":"last zero","isRegex":false,"order":-0.0},
        {"pattern":"positive","isRegex":false,"order":2,"sortOrder":-4}
      ]
    ''');

    expect(preview.rules.map((rule) => rule.id), [
      'import-3',
      'import-1',
      'import-0',
      'import-2',
      'import-4',
      'import-5',
    ]);
  });

  test(
    'regex import is explicit and skips patterns outside the display subset',
    () {
      const input = r'''
      [
        {"pattern":"^第([0-9]+)章","replacement":"第$1节","isRegex":true,"order":2},
        {"pattern":"公告.*","replacement":"","order":1},
        {"pattern":"(?=公告)公告","isRegex":true},
        {"pattern":"[公告]","isRegex":false,"order":3}
      ]
    ''';
      final defaults = importer.parse(input);
      expect(defaults.rules.single.needle, '[公告]');
      expect(defaults.skippedRegex, 3);

      final optedIn = importer.parse(input, includeRegex: true);
      expect(optedIn.rules.map((rule) => rule.needle), [
        '公告.*',
        r'^第([0-9]+)章',
        '[公告]',
      ]);
      expect(optedIn.rules.map((rule) => rule.isRegex), [true, true, false]);
      expect(optedIn.skipped, 1);
      expect(optedIn.skippedRegex, 1);
    },
  );

  test('reports an empty preview when every entry is skipped', () {
    final preview = importer.parse('[{"pattern":"missing isRegex"},null]');

    expect(preview.rules, isEmpty);
    expect(preview.skipped, 2);
    expect(preview.skippedRegex, 1);
  });

  test('rejects malformed JSON and primitive top-level values', () {
    for (final input in ['', '{"pattern":', 'null', 'true', '7', '"text"']) {
      expect(
        () => importer.parse(input),
        throwsA(_formatExceptionContaining('替换规则')),
        reason: input,
      );
    }
  });

  test('enforces the byte limit before decoding', () {
    const maxBytes = GlobalTextRuleImporter.maxBytes;
    const rule = '{"pattern":"x","isRegex":false}';
    final atLimit = rule.padRight(maxBytes);
    final multibyte = jsonEncode({
      'pattern': 'x',
      'isRegex': false,
      'unused': '字' * (maxBytes ~/ 3),
    });

    expect(importer.parse(atLimit).rules.single.needle, 'x');
    expect(multibyte.length, lessThan(maxBytes));
    expect(utf8.encode(multibyte).length, greaterThan(maxBytes));
    for (final input in [' ' * (maxBytes + 1), multibyte]) {
      expect(
        () => importer.parse(input),
        throwsA(_formatExceptionContaining('128 KiB')),
      );
    }
  });

  test('counts every array entry toward the rule limit', () {
    const maxRules = GlobalTextRuleImporter.maxRules;
    final entries = List<Object?>.filled(maxRules, {
      'pattern': '字',
      'isRegex': false,
    });

    expect(importer.parse(jsonEncode(entries)).rules, hasLength(maxRules));
    expect(
      () => importer.parse(jsonEncode([...entries, null])),
      throwsA(_formatExceptionContaining('100')),
    );
  });

  test('caps nesting and handles escaped strings during the depth check', () {
    final nested = '${'[' * 1000}0${']' * 1000}';
    const needle = r'["\{';
    final quotedDelimiters = jsonEncode({
      'pattern': needle,
      'isRegex': false,
      'unused': r'"\' + '{' * 100,
    });

    expect(
      () => importer.parse(nested),
      throwsA(_formatExceptionContaining('嵌套')),
    );
    expect(importer.parse(quotedDelimiters).rules.single.needle, needle);
  });
}
