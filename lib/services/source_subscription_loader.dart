import 'dart:convert';

import '../domain/rss_source_definition.dart';
import '../domain/source_import.dart';
import '../domain/source_subscription.dart';
import 'global_text_rule_import.dart';
import 'local_json_depth.dart';
import 'rss_source_importer.dart';
import 'source_import_service.dart';

sealed class SourceSubscriptionPayload {
  const SourceSubscriptionPayload();
}

final class BookSourceSubscriptionPayload extends SourceSubscriptionPayload {
  const BookSourceSubscriptionPayload(this.preview);

  final SourceImportPreview preview;
}

final class RssSourceSubscriptionPayload extends SourceSubscriptionPayload {
  const RssSourceSubscriptionPayload(this.sources);

  final List<RssSourceDefinition> sources;
}

final class TextRuleSubscriptionPayload extends SourceSubscriptionPayload {
  const TextRuleSubscriptionPayload(this.json);

  final String json;
}

/// Retrieves one selected subscription and prepares it for user review.
final class SourceSubscriptionLoader {
  const SourceSubscriptionLoader(this._service);

  final SourceImportService _service;

  Future<SourceSubscriptionPayload> prepare(
    SourceSubscription subscription, {
    Future<void>? abortTrigger,
  }) async {
    final uri = Uri.tryParse(subscription.url.trim());
    if (uri == null) {
      throw const SourceImportException(
        SourceImportErrorKind.invalidUrl,
        '订阅地址必须是有效的 HTTP(S) URL。',
      );
    }

    final document = await _service.downloadJson(
      uri,
      abortTrigger: abortTrigger,
      maxBytes: _byteLimit(subscription.type),
    );
    try {
      final type = subscription.type == 3
          ? _detectType(document.text)
          : subscription.type;
      final limit = _byteLimit(type);
      if (limit != null && document.provenance.responseBytes > limit) {
        throw SourceImportException(
          SourceImportErrorKind.tooLarge,
          '订阅内容不能超过 ${limit ~/ 1024} KiB。',
        );
      }
      return switch (type) {
        0 => BookSourceSubscriptionPayload(
          _service.previewBookSources(document.text, document.provenance),
        ),
        1 => RssSourceSubscriptionPayload(
          RssSourceImporter.parse(document.text),
        ),
        // The existing rule preview parses this with the user's regex setting.
        2 => TextRuleSubscriptionPayload(document.text),
        _ => throw StateError('Invalid subscription type: $type'),
      };
    } on FormatException catch (error) {
      throw SourceImportException(
        SourceImportErrorKind.invalidJson,
        error.message,
      );
    }
  }

  static int? _byteLimit(int type) => switch (type) {
    1 => RssSourceImporter.maxBytes,
    2 => GlobalTextRuleImporter.maxBytes,
    _ => null,
  };

  static int _detectType(String json) {
    checkLocalJsonDepth(json, label: '订阅');
    final root = jsonDecode(json);
    final first = root is List ? (root.isEmpty ? null : root.first) : root;
    if (first is Map<String, Object?>) {
      if (first.containsKey('bookSourceUrl')) return 0;
      if (first.containsKey('sourceUrl')) return 1;
      if (first.containsKey('pattern')) return 2;
    }
    throw const FormatException('无法识别订阅类型，请使用书源、RSS 源或替换规则 JSON。');
  }
}
