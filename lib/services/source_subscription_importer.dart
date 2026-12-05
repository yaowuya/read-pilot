import 'dart:convert';
import 'dart:typed_data';

import '../domain/source_subscription.dart';
import 'local_json_depth.dart';

abstract final class SourceSubscriptionImporter {
  static const maxBytes = 1024 * 1024;
  static const maxBytesLabel = '1 MiB';
  static const maxDefinitions = 200;
  static const _sizeError = FormatException('订阅定义 JSON 不能超过 $maxBytesLabel。');

  static List<SourceSubscription> parse(String text) {
    if (text.length > maxBytes || utf8.encode(text).length > maxBytes) {
      throw _sizeError;
    }
    return _decode(text);
  }

  static Future<List<SourceSubscription>> readFile(
    Stream<List<int>>? stream, {
    required int declaredSize,
  }) async {
    if (declaredSize > maxBytes) throw _sizeError;
    if (stream == null) {
      throw const FormatException('无法以流式读取所选 JSON 文件。');
    }
    final bytes = BytesBuilder();
    await for (final chunk in stream) {
      if (chunk.length > maxBytes - bytes.length) throw _sizeError;
      bytes.add(chunk);
    }
    final String text;
    try {
      text = utf8.decode(bytes.takeBytes());
    } on FormatException {
      throw const FormatException('请选择 UTF-8 编码的 JSON 文件。');
    }
    return _decode(text);
  }

  static List<SourceSubscription> _decode(String text) {
    checkLocalJsonDepth(text, label: '订阅定义');
    final Object? decoded;
    try {
      final hasBom = text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF;
      decoded = jsonDecode(hasBom ? text.substring(1) : text);
    } on FormatException {
      throw const FormatException('订阅定义 JSON 格式无效。');
    }
    return decodeList(decoded);
  }

  static void validateCount(int count) {
    if (count > maxDefinitions) {
      throw const FormatException('订阅定义最多保存 $maxDefinitions 条。');
    }
  }

  static List<SourceSubscription> decodeList(Object? value) {
    if (value is! List) {
      throw const FormatException('订阅定义应为 JSON 数组。');
    }
    validateCount(value.length);
    final definitions = <SourceSubscription>[];
    for (var i = 0; i < value.length; i++) {
      try {
        definitions.add(SourceSubscription.fromJson(value[i]));
      } on FormatException catch (error) {
        throw FormatException('第 ${i + 1} 条订阅定义无效。${error.message}');
      }
    }
    return List.unmodifiable(definitions);
  }
}
