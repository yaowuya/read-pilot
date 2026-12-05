/// A saved RuleSub definition for user-initiated import. Update flags are metadata.
final class SourceSubscription {
  const SourceSubscription._({
    required this.id,
    required this.name,
    required this.url,
    required this.type,
    required this.customOrder,
    required this.autoUpdate,
    required this.update,
  });

  factory SourceSubscription.local({
    required int id,
    required String name,
    required String url,
    required int type,
    required int customOrder,
  }) => SourceSubscription.fromJson({
    'id': id,
    'name': name.trim(),
    'url': url.trim(),
    'type': type,
    'customOrder': customOrder,
    'autoUpdate': false,
    'update': 0,
  });

  factory SourceSubscription.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const FormatException('订阅定义应为 JSON 对象。');
    }
    final id = json['id'];
    final name = json['name'];
    final url = json['url'];
    final type = json['type'];
    final customOrder = json['customOrder'];
    final autoUpdate = json['autoUpdate'];
    final update = json['update'];
    if (id is! int ||
        name is! String ||
        url is! String ||
        type is! int ||
        type < 0 ||
        type > 3 ||
        customOrder is! int ||
        customOrder < -2147483648 ||
        customOrder > maxCustomOrder ||
        autoUpdate is! bool ||
        update is! int) {
      throw const FormatException('订阅定义的字段类型或数值范围无效。');
    }
    if (_isWeb && (!_fitsWebInteger(id) || !_fitsWebInteger(update))) {
      throw const FormatException('这条订阅定义的 ID 或更新时间超出 Web 可精确保留的整数范围。');
    }
    if (name.length > _maxNameLength || url.length > _maxUrlLength) {
      throw const FormatException(
        '订阅名称最多 $_maxNameLength 个字符，地址最多 $_maxUrlLength 个字符。',
      );
    }
    return SourceSubscription._(
      id: id,
      name: name,
      url: url,
      type: type,
      customOrder: customOrder,
      autoUpdate: autoUpdate,
      update: update,
    );
  }

  static const _isWeb = bool.fromEnvironment('dart.library.js_interop');
  static const _maxWebInteger = 9007199254740991;
  static bool _fitsWebInteger(int value) =>
      value >= -_maxWebInteger && value <= _maxWebInteger;

  static const _maxNameLength = 256;
  static const _maxUrlLength = 4096;
  static const maxCustomOrder = 2147483647;

  final int id;
  final String name;
  final String url;
  final int type;
  final int customOrder;
  final bool autoUpdate;
  final int update;

  SourceSubscription copyWith({
    String? name,
    String? url,
    int? type,
    int? customOrder,
  }) => SourceSubscription.fromJson({
    ...toJson(),
    'name': name?.trim() ?? this.name,
    'url': url?.trim() ?? this.url,
    'type': type ?? this.type,
    'customOrder': customOrder ?? this.customOrder,
  });

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'type': type,
    'customOrder': customOrder,
    'autoUpdate': autoUpdate,
    'update': update,
  };
}
