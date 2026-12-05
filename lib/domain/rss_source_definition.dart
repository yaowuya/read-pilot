/// A saved RSS source with optional declarative category and extraction rules.
final class RssSourceDefinition {
  const RssSourceDefinition._({
    required this.sourceUrl,
    required this.sourceName,
    required this.sourceGroup,
    required this.sourceComment,
    required this.customOrder,
    required this.sortUrl,
    required this.ruleArticles,
    required this.ruleTitle,
    required this.rulePubDate,
    required this.ruleDescription,
    required this.ruleLink,
    required this.ruleNextPage,
    required this.ruleContent,
  });

  factory RssSourceDefinition.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const FormatException('RSS 书源应为 JSON 对象。');
    }
    final address = _readText(json['sourceUrl'], '地址', _maxUrlLength);
    final uri = Uri.tryParse(address);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        _nonUrlCharacters.hasMatch(address)) {
      throw const FormatException('RSS 书源地址必须是无账号密码的 HTTP(S) 地址，不含请求选项。');
    }
    // Fragments do not identify separate HTTP resources. Keep the path and
    // query so distinct feeds on one site remain distinct catalogue entries.
    final url = (uri.path.isEmpty ? uri.replace(path: '/') : uri)
        .removeFragment()
        .toString();
    if (url.length > _maxUrlLength) {
      throw const FormatException('RSS 书源地址最多 $_maxUrlLength 个字符。');
    }
    final name = _readText(json['sourceName'], '名称', 256);
    if (name.isEmpty) throw const FormatException('RSS 书源缺少名称。');
    final order = json['customOrder'] ?? 0;
    if (order is! int || order < -2147483648 || order > 2147483647) {
      throw const FormatException('RSS 书源的排序值无效。');
    }
    return RssSourceDefinition._(
      sourceUrl: url,
      sourceName: name,
      sourceGroup: _readText(json['sourceGroup'], '分组', 256),
      sourceComment: _readText(json['sourceComment'], '说明', 1024),
      customOrder: order,
      sortUrl: _readText(json['sortUrl'], '分类', 16 * 1024),
      ruleArticles: _readRule(json, 'ruleArticles'),
      ruleTitle: _readRule(json, 'ruleTitle'),
      rulePubDate: _readRule(json, 'rulePubDate'),
      ruleDescription: _readRule(json, 'ruleDescription'),
      ruleLink: _readRule(json, 'ruleLink'),
      ruleNextPage: _readRule(json, 'ruleNextPage'),
      ruleContent: _readRule(json, 'ruleContent'),
    );
  }

  static const _maxUrlLength = 4096;
  static const _maxRuleLength = 4096;

  static String _readRule(Map<String, Object?> json, String field) =>
      _readText(json[field], '规则 $field', _maxRuleLength);

  // Reject Legado URL option syntax and characters Uri would silently escape.
  static final _nonUrlCharacters = RegExp(r'[\s\x00-\x1f\x7f{}<>\\]');

  static String _readText(Object? value, String label, int maxLength) {
    if (value == null) return '';
    if (value is! String) throw FormatException('RSS 书源的$label应为文本。');
    final text = value.trim();
    if (text.length > maxLength) {
      throw FormatException('RSS 书源的$label最多 $maxLength 个字符。');
    }
    return text;
  }

  final String sourceUrl;
  final String sourceName;
  final String sourceGroup;
  final String sourceComment;
  final int customOrder;
  final String sortUrl;
  final String ruleArticles;
  final String ruleTitle;
  final String rulePubDate;
  final String ruleDescription;
  final String ruleLink;
  final String ruleNextPage;
  final String ruleContent;

  bool get usesRules => ruleArticles.isNotEmpty;

  Map<String, Object?> toJson() => {
    'sourceUrl': sourceUrl,
    'sourceName': sourceName,
    'sourceGroup': sourceGroup,
    'sourceComment': sourceComment,
    'customOrder': customOrder,
    if (sortUrl.isNotEmpty) 'sortUrl': sortUrl,
    if (ruleArticles.isNotEmpty) 'ruleArticles': ruleArticles,
    if (ruleTitle.isNotEmpty) 'ruleTitle': ruleTitle,
    if (rulePubDate.isNotEmpty) 'rulePubDate': rulePubDate,
    if (ruleDescription.isNotEmpty) 'ruleDescription': ruleDescription,
    if (ruleLink.isNotEmpty) 'ruleLink': ruleLink,
    if (ruleNextPage.isNotEmpty) 'ruleNextPage': ruleNextPage,
    if (ruleContent.isNotEmpty) 'ruleContent': ruleContent,
  };
}
