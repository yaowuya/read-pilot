import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/services/source_runtime/content_replacement.dart';

void main() {
  test('replaces complete chapter text with a safe pattern', () {
    final result = const ContentReplacement().apply('第12章\n广告词\n正文', r'广告词##');
    expect(result, '第12章\n\n正文');
  });

  test('applies each safe replace line and skips comments', () {
    final result = const ContentReplacement().apply(
      '甲乙',
      '// 说明\n甲##\n# 跳过\n乙##丙',
    );
    expect(result, '丙');
    expect(ContentReplacement.isSupported('// 只有说明\n.*##'), isFalse);
  });

  test('expands capture groups in replacement text', () {
    final result = const ContentReplacement().apply('第12章', r'第(\d+)章##章节-$1');
    expect(result, '章节-12');
  });

  test('### keeps only the first match from complete chapter text', () {
    const cleanup = ContentReplacement();
    const input = 'preface\nitem-12\nitem-34\nend';
    for (final rule in [r'##item-(\d+)###$1###', r'item-(\d+)###$1###']) {
      expect(ContentReplacement.isSupported(rule), isTrue);
      expect(cleanup.apply(input, rule), '#12');
      expect(cleanup.apply('preface\nend', rule), isEmpty);
    }
    expect(cleanup.apply(input, r'##item-\d+#####'), isEmpty);
  });

  test('ordinary chapter replacements preserve literal hashes', () {
    const cleanup = ContentReplacement();
    expect(cleanup.apply('preface item end', '##item###'), 'preface # end');
    expect(
      cleanup.apply('preface item end', 'item##a###b##'),
      'preface a###b## end',
    );
  });

  test('first-match chapter cleanup enforces its input and output limits', () {
    const cleanup = ContentReplacement();
    final input = 'a' * ContentReplacement.maxInputCharacters;
    expect(() => cleanup.apply('${input}a', 'a##b###'), throwsFormatException);
    expect(
      () => cleanup.apply(input, '##(a+)##${r'$1' * 9}###'),
      throwsFormatException,
    );
  });

  test('rejects unsafe empty matching patterns', () {
    expect(
      () => const ContentReplacement().apply('正文', r'.*##'),
      throwsFormatException,
    );
  });

  test('input limits report UTF-16 units rather than bytes', () {
    expect(
      () => const ContentReplacement().apply(
        '文' * (ContentReplacement.maxInputCharacters + 1),
        '广告##',
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('UTF-16'),
        ),
      ),
    );
  });

  test('rejects excessive output without silently truncating', () {
    expect(
      () => const ContentReplacement().apply('a' * 600, 'a##${'字' * 4096}'),
      throwsFormatException,
    );
  });

  test('rejects excessive matches without silently truncating', () {
    expect(
      () => const ContentReplacement().apply(
        'a' * (ContentReplacement.maxMatches + 1),
        'a##b',
      ),
      throwsFormatException,
    );
  });

  test('rejects rules without a pattern separator', () {
    expect(
      () => const ContentReplacement().apply('正文', '广告词'),
      throwsFormatException,
    );
  });

  test('accepts ##pattern delete form', () {
    expect(ContentReplacement.isSupported(r'##广告词'), isTrue);
    expect(
      const ContentReplacement().apply('第12章\n广告词\n正文', r'##广告词'),
      '第12章\n\n正文',
    );
  });

  test('accepts ##pattern##replacement form', () {
    expect(const ContentReplacement().apply('第12章广告', r'##广告##'), '第12章');
  });
}
