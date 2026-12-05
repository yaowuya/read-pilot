import 'dart:convert';

import 'source_capability.dart';
import 'source_rule_support.dart';

const _ruleSetNames = {
  'ruleSearch',
  'ruleExplore',
  'ruleBookInfo',
  'ruleToc',
  'ruleContent',
  'ruleReview',
};

const _knownRuleFields = <String, Set<String>>{
  'ruleSearch': {
    'bookList',
    'name',
    'author',
    'intro',
    'kind',
    'lastChapter',
    'bookUrl',
    'coverUrl',
  },
  'ruleExplore': {
    'bookList',
    'name',
    'author',
    'intro',
    'kind',
    'lastChapter',
    'bookUrl',
    'coverUrl',
  },
  'ruleBookInfo': {
    'name',
    'author',
    'intro',
    'kind',
    'lastChapter',
    'coverUrl',
    'tocUrl',
  },
  'ruleToc': {'chapterList', 'chapterName', 'chapterUrl', 'nextTocUrl'},
  'ruleContent': {'title', 'content', 'nextContentUrl', 'replaceRegex'},
};

const _regexExtractionFields = <String, Set<String>>{
  'ruleSearch': {'name', 'author', 'intro', 'kind', 'bookUrl', 'coverUrl'},
  'ruleExplore': {'name', 'author', 'intro', 'kind', 'bookUrl', 'coverUrl'},
  'ruleBookInfo': {'name', 'author', 'intro', 'coverUrl', 'tocUrl'},
  'ruleToc': {'chapterName', 'chapterUrl', 'nextTocUrl'},
  'ruleContent': {'title', 'content', 'nextContentUrl'},
};

const _hopByHopHeaders = {
  'connection',
  'content-length',
  'host',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
};

const _coreProfiles = {'native-core', 'android-core', 'web-core'};

/// Splits `bookSourceGroup` exactly as legado's
/// `AppPattern.splitGroupRegex = Regex("[,;，；]")` does: commas and semicolons,
/// half-width or full-width, with surrounding blanks dropped and duplicates
/// collapsed in first-seen order.
final RegExp _groupSeparator = RegExp(r'[,;，；]');

List<String> splitSourceGroups(String? value) {
  if (value == null || value.trim().isEmpty) return const <String>[];
  final groups = <String>[];
  final seen = <String>{};
  for (final part in value.split(_groupSeparator)) {
    final name = part.trim();
    if (name.isEmpty) continue;
    if (!seen.add(name)) continue;
    groups.add(name);
  }
  return List.unmodifiable(groups);
}

/// Immutable, raw-preserving representation of one imported source definition.
///
/// Construction validates only format and transport-safe static headers. It does
/// not execute scripts, perform network requests, or claim runtime compatibility.
class SourceDefinition {
  SourceDefinition._({
    required Map<String, dynamic> rawJson,
    required this.id,
    required this.name,
    required this.type,
    required this.enabled,
    required this.searchUrl,
    required this.exploreUrl,
    required this.group,
    required this.enabledExplore,
    required this.comment,
    required this.customOrder,
    required this.concurrentRate,
    required this.respondTime,
    required this.lastUpdateTime,
    required Map<String, String> staticHeaders,
    required Map<String, Map<String, dynamic>> ruleSets,
    required List<SourceCapabilityRequirement> requirements,
  }) : _rawJson = Map.unmodifiable(rawJson),
       staticHeaders = Map.unmodifiable(staticHeaders),
       _ruleSets = Map.unmodifiable({
         for (final entry in ruleSets.entries)
           entry.key: Map<String, dynamic>.unmodifiable(entry.value),
       }),
       _requirements = List.unmodifiable(requirements);

  factory SourceDefinition.fromJson(Map<String, dynamic> input) {
    final rawJson = _copyJson(input);
    final id = _requiredString(rawJson, 'bookSourceUrl');
    final uri = Uri.tryParse(id);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('bookSourceUrl 必须是无账号密码的 HTTP(S) 地址。');
    }
    final name = _requiredString(rawJson, 'bookSourceName');
    final typeValue = rawJson['bookSourceType'] ?? 0;
    if (typeValue is! num ||
        typeValue.toInt() != typeValue ||
        typeValue < 0 ||
        typeValue > 4) {
      throw const FormatException('bookSourceType 必须是 0–4 的整数。');
    }
    final enabledValue = rawJson.containsKey('enabled')
        ? rawJson['enabled']
        : true;
    if (enabledValue is! bool) {
      throw const FormatException('enabled 必须是布尔值 true 或 false。');
    }
    final searchValue = rawJson['searchUrl'];
    final searchEntries = searchUrlEntries(searchValue);
    // Older databases kept empty search strings (including encoded `[]`).
    // They lack search, not necessarily discovery, catalog or content rules.
    // Keep rawJson intact, and only reject an explicitly empty new array.
    if (searchValue is List && searchEntries.isEmpty) {
      throw const FormatException('searchUrl 数组至少需要一条搜索地址。');
    }
    if (searchEntries.length > 8) {
      throw const FormatException('搜索地址最多 8 条。');
    }
    final exploreValue = rawJson['exploreUrl'];
    if (exploreValue != null && exploreValue is! String) {
      throw const FormatException('exploreUrl 必须是字符串。');
    }
    final groupValue = rawJson['bookSourceGroup'];
    if (groupValue != null && groupValue is! String) {
      throw const FormatException('bookSourceGroup 必须是字符串。');
    }
    final enabledExploreValue = rawJson['enabledExplore'] ?? true;
    if (enabledExploreValue is! bool &&
        enabledExploreValue != 0 &&
        enabledExploreValue != 1) {
      throw const FormatException('enabledExplore 必须是布尔值。');
    }
    final commentValue = rawJson['bookSourceComment'];
    if (commentValue != null && commentValue is! String) {
      throw const FormatException('bookSourceComment 必须是字符串。');
    }
    final jsLibValue = rawJson['jsLib'];
    if (jsLibValue != null && jsLibValue is! String) {
      throw const FormatException('jsLib 必须是字符串。');
    }

    final requirements = <SourceCapabilityRequirement>[];
    final staticHeaders = _parseHeaders(rawJson['header'], requirements);
    final ruleSets = <String, Map<String, dynamic>>{};
    for (final name in _ruleSetNames) {
      final rules = _parseRuleSet(rawJson[name], name);
      for (final field in _knownRuleFields[name] ?? const <String>{}) {
        if (rules.containsKey(field) && rules[field] is! String) {
          throw FormatException('$name.$field 必须是字符串。');
        }
      }
      ruleSets[name] = rules;
    }
    _scanCapabilities(rawJson, ruleSets, requirements);

    return SourceDefinition._(
      rawJson: rawJson,
      id: id,
      name: name,
      type: typeValue.toInt(),
      enabled: enabledValue,
      searchUrl: searchEntries.isEmpty ? null : searchEntries.join('\n'),
      exploreUrl: (exploreValue as String?)?.trim(),
      group: (groupValue as String?)?.trim(),
      enabledExplore: enabledExploreValue == true || enabledExploreValue == 1,
      comment: (commentValue as String?)?.trim(),
      customOrder: _parseOrder(rawJson['customOrder']),
      concurrentRate: _parseConcurrentRate(rawJson['concurrentRate']),
      respondTime: _parseOrder(rawJson['respondTime']),
      lastUpdateTime: _parseOrder(rawJson['lastUpdateTime']),
      staticHeaders: staticHeaders,
      ruleSets: ruleSets,
      requirements: requirements,
    );
  }

  /// Legado stores ordering as either a number or a numeric string, and an
  /// unparseable value falls back to `0` (the default order) rather than
  /// rejecting an otherwise usable source.
  static int _parseOrder(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  /// `concurrentRate` is documented as a string but hand-written sources
  /// sometimes ship a bare number, so both forms are accepted.
  static String? _parseConcurrentRate(dynamic value) {
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (value is num) return '$value';
    return null;
  }

  final Map<String, dynamic> _rawJson;
  final Map<String, Map<String, dynamic>> _ruleSets;
  final List<SourceCapabilityRequirement> _requirements;

  final String id;
  final String name;
  final int type;
  final bool enabled;
  final String? searchUrl;
  final String? exploreUrl;

  /// Raw `bookSourceGroup` text, e.g. `玄幻,都市`. Legado keeps group membership
  /// on the source itself and derives the group list by splitting every source's
  /// value, so this stays a string rather than a relation.
  final String? group;

  /// Whether the source takes part in the discover page. Legado separates this
  /// from [enabled], which governs search and 换源.
  final bool enabledExplore;

  final String? comment;

  /// Legado's `customOrder`: lower sorts first, and `0` means "default order".
  final int customOrder;

  /// Legado's `weight`. Missing or unparseable values sort as `0`.
  int get weight => _parseOrder(_rawJson['weight']);

  /// Legado's `concurrentRate`, e.g. `"3/1000"` or `"500"`.
  ///
  /// Kept as the raw string because Legado documents it that way in source
  /// comments and users paste those comments into their sources; parsing
  /// belongs to the limiter, not to the model.
  final String? concurrentRate;

  /// Wall-clock milliseconds Legado stores for the last successful response.
  ///
  /// `0` means "never measured"; the source list sorts on it and the health
  /// check writes it, exactly like Legado's `respondTime`.
  final int respondTime;

  /// Legado's `lastUpdateTime`, used by the importer to decide whether an
  /// incoming entry is newer than the stored one.
  final int lastUpdateTime;

  final Map<String, String> staticHeaders;

  /// Inner source of a `<js>` header that can run in the Android sandbox.
  ///
  /// A header that names `java`, `Packages`, or `fetch` stays null so the
  /// request proceeds without it instead of calling a host bridge.
  String? get headerScript {
    final value = _rawJson['header'];
    if (value is! String) return null;
    final script = headerScriptOf(value);
    if (script == null || !isSandboxedLibrary(script)) return null;
    return script;
  }

  /// Inner script when [value] is only `<js>...</js>` or `@js:...`.
  ///
  /// Same grammar as a header script. `@webjs:` is not included.
  static String? requestScriptOf(String value) => headerScriptOf(value);

  static String? headerScriptOf(String value) {
    final text = value.trim();
    final match = _headerScript.firstMatch(text);
    if (match != null) {
      final script = match.group(1)?.trim() ?? '';
      return script.isEmpty ? null : script;
    }
    if (!text.toLowerCase().startsWith('@js:')) return null;
    if (RegExp(r'@webjs:|<webjs>', caseSensitive: false).hasMatch(text)) {
      return null;
    }
    final script = text.substring(4).trim();
    return script.isEmpty ? null : script;
  }

  /// Validates one header object. Names are stored in lower case.
  static Map<String, String> headerFields(Map<Object?, Object?> decoded) {
    final headers = <String, String>{};
    for (final entry in decoded.entries) {
      final name = entry.key.toString().trim();
      final lowerName = name.toLowerCase();
      final headerValue = entry.value;
      if (name.isEmpty || name.contains(RegExp(r'[\r\n]'))) {
        throw const FormatException('header 名称不能为空或包含换行。');
      }
      if (_hopByHopHeaders.contains(lowerName)) {
        throw FormatException('header.$name 不允许由书源设置。');
      }
      if (headerValue == null || headerValue is Map || headerValue is List) {
        throw FormatException('header.$name 必须是字符串、数字或布尔值。');
      }
      final text = headerValue.toString();
      if (text.contains(RegExp(r'[\r\n]'))) {
        throw FormatException('header.$name 不能包含换行。');
      }
      headers[lowerName] = text;
    }
    return headers;
  }

  static final _headerScript = RegExp(
    r'^\s*<js>([\s\S]*)</js>\s*$',
    caseSensitive: false,
  );

  /// Trimmed `jsLib`. Blank when the field is missing or not text.
  String get jsLib {
    final value = _rawJson['jsLib'];
    if (value is! String) return '';
    return value.trim();
  }

  /// Helper library the Android sandbox may prepend to a rule script.
  ///
  /// A library that names a host bridge, or that exceeds the 64 KiB script cap,
  /// stays empty so it is neither executed nor reported as implemented.
  String get sandboxedJsLib => isSandboxedLibrary(jsLib) ? jsLib : '';

  /// Non-empty `checkKeyWord` means search titles must contain the keyword.
  ///
  /// The stored text is not executed.
  String get checkKeyWord {
    final value = _rawJson['checkKeyWord'];
    return value is String ? value.trim() : '';
  }

  /// Legado's `bookUrlPattern`. Empty when missing or not text.
  String get bookUrlPattern {
    final value = _rawJson['bookUrlPattern'];
    if (value is! String) return '';
    return value.trim();
  }

  /// Group names after splitting [group] the way legado does, in declaration
  /// order and without duplicates.
  List<String> get groups => splitSourceGroups(group);

  Set<SourceCapability> get requiredCapabilities => Set.unmodifiable(
    _requirements.map((requirement) => requirement.capability),
  );

  Map<String, dynamic> rules(String name) => _ruleSets[name] ?? const {};

  SourceCapabilityReport capabilitiesFor(SourceRuntimeProfile profile) =>
      SourceCapabilityReport(profile: profile, requirements: _requirements);

  Map<String, dynamic> toJson() => _copyJson(_rawJson);

  static String _requiredString(Map<String, dynamic> json, String field) {
    final value = json[field];
    if (value is! String || value.trim().isEmpty) {
      throw FormatException('缺少必填字段 $field。');
    }
    return value.trim();
  }

  static Map<String, String> _parseHeaders(
    dynamic value,
    List<SourceCapabilityRequirement> requirements,
  ) {
    if (value == null || value == '') return {};
    dynamic decoded = value;
    if (value is String) {
      final text = value.trim();
      if (_containsScript(text)) {
        final body = headerScriptOf(text);
        final sandboxed = body != null && isSandboxedLibrary(body);
        requirements.add(
          SourceCapabilityRequirement(
            path: 'header',
            capability: SourceCapability.javascript,
            message: sandboxed ? 'header 在 Android 沙箱中求值。' : 'header 需要脚本求值。',
            implementedProfiles: sandboxed ? const {'android-core'} : const {},
            permittedProfiles: sandboxed ? const {'android-core'} : const {},
          ),
        );
        return {};
      }
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        throw const FormatException('header 必须是 JSON 对象或编码后的 JSON 对象。');
      }
    }
    if (decoded is! Map) {
      throw const FormatException('header 必须是 JSON 对象或编码后的 JSON 对象。');
    }
    final headers = headerFields(Map<Object?, Object?>.from(decoded));
    if (headers.isNotEmpty) {
      requirements.add(
        const SourceCapabilityRequirement(
          path: 'header',
          capability: SourceCapability.staticHeaders,
          message: '书源声明了静态请求头。',
        ),
      );
    }
    return headers;
  }

  static Map<String, dynamic> _parseRuleSet(dynamic value, String path) {
    if (value == null || value == '') return {};
    // Some Legado feeds encode an absent review rule as an empty array.
    if (path == 'ruleReview' && value is List && value.isEmpty) return {};
    dynamic decoded = value;
    if (value is String) {
      try {
        decoded = jsonDecode(value);
      } on FormatException {
        throw FormatException('$path 必须是对象或编码后的 JSON 对象。');
      }
    }
    if (decoded is! Map) {
      throw FormatException('$path 必须是对象或编码后的 JSON 对象。');
    }
    return {
      for (final entry in decoded.entries)
        entry.key.toString(): _copyValue(entry.value),
    };
  }

  static void _scanCapabilities(
    Map<String, dynamic> rawJson,
    Map<String, Map<String, dynamic>> ruleSets,
    List<SourceCapabilityRequirement> requirements,
  ) {
    void add(
      String path,
      SourceCapability capability,
      String message, {
      Set<String> implementedProfiles = const {},
      Set<String> permittedProfiles = const {},
    }) {
      if (requirements.any(
        (item) => item.path == path && item.capability == capability,
      )) {
        return;
      }
      requirements.add(
        SourceCapabilityRequirement(
          path: path,
          capability: capability,
          message: message,
          implementedProfiles: implementedProfiles,
          permittedProfiles: permittedProfiles,
        ),
      );
    }

    for (final field in ['jsLib', 'loginCheckJs', 'coverDecodeJs']) {
      if (!_hasValue(rawJson[field])) continue;
      if (field == 'jsLib') {
        final text = rawJson[field];
        if (text is String && text.trim().isEmpty) continue;
        final sandboxed = text is String && isSandboxedLibrary(text);
        add(
          field,
          SourceCapability.javascript,
          sandboxed ? 'jsLib 在 Android 沙箱中作为纯函数库执行。' : '$field 需要 JavaScript。',
          implementedProfiles: sandboxed ? const {'android-core'} : const {},
          permittedProfiles: sandboxed ? const {'android-core'} : const {},
        );
        continue;
      }
      add(field, SourceCapability.javascript, '$field 需要 JavaScript。');
    }
    for (final field in ['loginUrl', 'loginUi']) {
      if (_hasValue(rawJson[field])) {
        add(field, SourceCapability.login, '$field 需要登录能力。');
      }
    }
    if (rawJson['enabledCookieJar'] == true) {
      add('enabledCookieJar', SourceCapability.cookieJar, '书源需要持久 Cookie。');
    }
    if (_hasValue(rawJson['exploreUrl']) || _hasValue(rawJson['ruleExplore'])) {
      add('exploreUrl', SourceCapability.explore, '书源声明了发现 workflow。');
    }
    for (final searchUrl in searchUrlEntries(rawJson['searchUrl'])) {
      if (_containsScript(searchUrl)) {
        final body = requestScriptOf(searchUrl);
        final sandboxed = body != null && isSandboxedLibrary(body);
        add(
          'searchUrl',
          SourceCapability.javascript,
          'searchUrl 需要 JavaScript 求值。',
          implementedProfiles: sandboxed ? const {'android-core'} : const {},
          permittedProfiles: sandboxed ? const {'android-core'} : const {},
        );
      }
      final expressions = [
        for (final match in RegExp(r'\{\{(.*?)\}\}').allMatches(searchUrl))
          match[1]!.trim(),
      ].where((expr) => expr.isNotEmpty && !isPlainTemplateName(expr));
      if (expressions.isNotEmpty) {
        final sandboxed = expressions.every(isSandboxedLibrary);
        add(
          'searchUrl',
          SourceCapability.javascript,
          sandboxed ? 'searchUrl 的模板表达式在 Android 沙箱中求值。' : 'searchUrl 包含动态表达式。',
          implementedProfiles: sandboxed ? const {'android-core'} : const {},
          permittedProfiles: sandboxed ? const {'android-core'} : const {},
        );
      }
    }

    final bookUrlPattern = rawJson['bookUrlPattern'];
    if (bookUrlPattern is String && bookUrlPattern.trim().isNotEmpty) {
      final safe = SourceRuleSupport.isSafeRegex(bookUrlPattern.trim(), '');
      add(
        'bookUrlPattern',
        SourceCapability.regex,
        safe ? 'bookUrlPattern 使用安全正则。' : 'bookUrlPattern 使用了不受支持的正则。',
        implementedProfiles: safe ? _coreProfiles : const {},
        permittedProfiles: safe ? _coreProfiles : const {},
      );
    }

    final typeCapability = switch (rawJson['bookSourceType'] ?? 0) {
      1 => SourceCapability.audio,
      2 => SourceCapability.image,
      3 => SourceCapability.download,
      4 => SourceCapability.video,
      _ => null,
    };
    if (typeCapability != null) {
      add('bookSourceType', typeCapability, '当前阅读器不支持该媒体类型。');
    }

    for (final set in ruleSets.entries) {
      for (final rule in set.value.entries) {
        final path = '${set.key}.${rule.key}';
        final text = rule.value?.toString() ?? '';
        if (text.isEmpty) continue;
        final hasScript =
            _containsScript(text) ||
            RegExp(r'\{\{.*?\}\}').hasMatch(text) ||
            rule.key.toString().toLowerCase().endsWith('js');
        if (hasScript) {
          final sandboxedPostProcess = isSandboxedPostProcessField(
            set.key,
            rule.key.toString(),
            text,
          );
          add(
            path,
            SourceCapability.javascript,
            '$path 需要 JavaScript。',
            implementedProfiles: sandboxedPostProcess
                ? const {'android-core'}
                : const {},
            permittedProfiles: sandboxedPostProcess
                ? const {'android-core'}
                : const {},
          );
        }
        if (SourceRuleSupport.containsXPathBranch(text)) {
          final supported = SourceRuleSupport.isSafeXPath(text);
          add(
            path,
            SourceCapability.xpath,
            '$path 使用 XPath。',
            implementedProfiles: supported ? _coreProfiles : const {},
            permittedProfiles: supported ? _coreProfiles : const {},
          );
        }
        final usesJsonPath = RegExp(
          r'@json:|\$\.|\$\[',
          caseSensitive: false,
        ).hasMatch(text);
        if (usesJsonPath) {
          add(path, SourceCapability.jsonPath, '$path 使用 JSONPath。');
          if (RegExp(
            r'\b(?:match|search)\s*\(',
            caseSensitive: false,
          ).hasMatch(text)) {
            add(path, SourceCapability.regex, '$path 使用了受限的 JSONPath 正则函数。');
          }
        }
        if (text.contains('##') ||
            rule.key.toString().toLowerCase().contains('regex')) {
          final isContentReplacement =
              set.key == 'ruleContent' && rule.key == 'replaceRegex';
          final supported =
              text.contains('##') &&
              ((isContentReplacement &&
                      SourceRuleSupport.isSafeContentReplacement(text)) ||
                  (_regexExtractionFields[set.key]?.contains(rule.key) ??
                          false) &&
                      SourceRuleSupport.isSafeRegexRule(text));
          add(
            path,
            SourceCapability.regex,
            '$path 使用正则规则。',
            implementedProfiles: supported ? _coreProfiles : const {},
            permittedProfiles: supported ? _coreProfiles : const {},
          );
        }
      }
    }
    if (_hasValue(ruleSets['ruleContent']?['nextContentUrl'])) {
      add(
        'ruleContent.nextContentUrl',
        SourceCapability.contentPagination,
        '正文需要分页获取。',
      );
    }
  }

  /// Rule fields whose `@js:` tail runs in the Android sandbox.
  ///
  /// A list script must return JSON, an HTML fragment, or one item per line.
  /// `@webjs:` and `<js>` blocks inside a field stay out.
  static const sandboxedPostProcessFields = {
    'ruleSearch': {
      'bookList',
      'name',
      'author',
      'kind',
      'intro',
      'bookUrl',
      'coverUrl',
    },
    'ruleExplore': {
      'bookList',
      'name',
      'author',
      'kind',
      'intro',
      'bookUrl',
      'coverUrl',
    },
    'ruleBookInfo': {'name', 'author', 'intro', 'coverUrl', 'tocUrl'},
    'ruleToc': {
      'chapterList',
      'chapterName',
      'chapterUrl',
      'nextTocUrl',
      'isVip',
      'isPay',
      'isVolume',
      'updateTime',
    },
    'ruleContent': {'content', 'title', 'nextContentUrl', 'subContent'},
  };

  /// One search target per string. A JSON array string is expanded here.
  static List<String> searchUrlEntries(dynamic value) {
    if (value == null) return const [];
    if (value is List) {
      final entries = <String>[];
      for (final item in value) {
        if (item is! String || item.trim().isEmpty) {
          throw const FormatException('searchUrl 数组里的每一项都必须是非空字符串。');
        }
        entries.add(item.trim());
      }
      return entries;
    }
    if (value is! String) {
      throw const FormatException('searchUrl 必须是字符串或字符串数组。');
    }
    final text = value.trim();
    if (text.startsWith('[')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is List) return searchUrlEntries(decoded);
      } on FormatException {
        // A search URL may itself start with '['. Keep the original text.
      }
    }
    return text.isEmpty ? const [] : [text];
  }

  /// A `{{name}}` slot the request planner fills from variables, not a script.
  static bool isPlainTemplateName(String value) =>
      RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(value);

  /// Plain `variable` entries a request may substitute. `key`, `page` and
  /// `baseUrl` stay owned by the call. Bad names and newlines are dropped.
  Map<String, String> get sourceVariables =>
      parseSourceVariables(_rawJson['variable']);

  static Map<String, String> parseSourceVariables(dynamic raw) {
    final map = <String, String>{};
    void add(String key, Object? value) {
      if (map.length >= 32) return;
      final name = key.trim();
      if (!isPlainTemplateName(name)) return;
      if (name == 'key' || name == 'page' || name == 'baseUrl') return;
      if (value == null || value is Map || value is List) return;
      final text = value.toString().trim();
      if (text.isEmpty ||
          text.length > 512 ||
          text.contains(RegExp(r'[\r\n]'))) {
        return;
      }
      map[name] = text;
    }

    if (raw is Map) {
      for (final entry in raw.entries) {
        add(entry.key.toString(), entry.value);
      }
      return map;
    }
    if (raw is! String) return map;
    final text = raw.trim();
    if (text.isEmpty) return map;
    if (text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            add(entry.key.toString(), entry.value);
          }
          return map;
        }
      } on FormatException {
        // Fall through to line form.
      }
    }
    for (final line in text.split('\n')) {
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      add(line.substring(0, eq), line.substring(eq + 1));
    }
    return map;
  }

  static bool isSandboxedPostProcess(String? rule) {
    if (rule == null) return false;
    final marker = rule.toLowerCase().indexOf('@js:');
    if (marker < 0) return false;
    return !RegExp(
          r'@webjs:|<js>|<webjs>',
          caseSensitive: false,
        ).hasMatch(rule) &&
        isSandboxedLibrary(rule.substring(marker + 4));
  }

  static bool isSandboxedPostProcessField(
    String ruleSet,
    String field,
    String rule,
  ) =>
      sandboxedPostProcessFields[ruleSet]?.contains(field) == true &&
      isSandboxedPostProcess(rule);

  /// True when [value] is small enough to prepend and does not name a host bridge.
  ///
  /// The sandbox already removes `fetch`, `Java` and `Packages`. This check only
  /// decides whether the library is the restricted subset we claim to run, so a
  /// top-level `java.*` call is not prepended onto unrelated rules.
  static bool isSandboxedLibrary(String value) {
    final text = value.trim();
    if (text.isEmpty || text.length > _maxSandboxedLibraryBytes) {
      return false;
    }
    return !_hostBridge.hasMatch(text);
  }

  static const _maxSandboxedLibraryBytes = 64 * 1024;

  static final _hostBridge = RegExp(
    r'@webjs:|<webjs>|\b(?:java|Packages|fetch|XMLHttpRequest|WebSocket)\b',
    caseSensitive: false,
  );

  static bool _containsScript(String value) => RegExp(
    r'@js:|<js>|</js>|@webjs:|<webjs>',
    caseSensitive: false,
  ).hasMatch(value);

  static bool _hasValue(dynamic value) =>
      value != null &&
      value != '' &&
      value != false &&
      !(value is Map && value.isEmpty) &&
      !(value is List && value.isEmpty);

  static Map<String, dynamic> _copyJson(Map<String, dynamic> json) =>
      jsonDecode(jsonEncode(json)) as Map<String, dynamic>;

  static dynamic _copyValue(dynamic value) => jsonDecode(jsonEncode(value));
}
