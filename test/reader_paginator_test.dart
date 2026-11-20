import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/ui/reader/reader_paginator.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bodyStyle = TextStyle(fontSize: 22, height: 1.9);
  const titleStyle = TextStyle(fontSize: 26, height: 1.6);

  test('splits long paragraphs without losing text or exceeding a page', () {
    final longParagraph = '尘世浊浪翻滚。' * 180;
    final layout = ReaderPaginator.paginate(
      title: '第一章',
      paragraphs: ['第一段。', longParagraph],
      maxWidth: 280,
      maxHeight: 420,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 72,
    );

    expect(layout.pages.length, greaterThan(2));
    expect(layout.textForParagraph(0), '第一段。');
    expect(layout.textForParagraph(1), longParagraph);
    expect(layout.pages.every((page) => page.usedHeight <= 420.01), isTrue);
    expect(layout.pages.first.showsChapterHeader, isTrue);
    expect(
      layout.pages.skip(1).every((page) => !page.showsChapterHeader),
      isTrue,
    );
  });

  test(
    'punctuation does not leave usable lines empty before a continuation',
    () {
      final input = '${'甲' * 8}。${'乙' * 31}' * 30;
      const width = 220.0;
      const height = 300.0;
      final layout = ReaderPaginator.paginate(
        title: '第一章',
        paragraphs: [input],
        maxWidth: width,
        maxHeight: height,
        bodyStyle: bodyStyle,
        titleStyle: titleStyle,
        firstPageChromeHeight: 20,
      );
      for (var index = 0; index < layout.pages.length - 1; index++) {
        final page = layout.pages[index];
        expect(page.fragments.last.endsParagraph, isFalse);
        expect(
          height - page.usedHeight,
          lessThan(bodyStyle.fontSize! * bodyStyle.height!),
          reason:
              'Page $index must fill its available lines before continuing.',
        );
      }
      expect(layout.textForParagraph(0), input);
    },
  );

  test(
    'page breaks follow measured lines rather than sentence punctuation',
    () {
      final input = '${'甲' * 8}。${'乙' * 31}' * 30;
      final layout = ReaderPaginator.paginate(
        title: '第一章',
        paragraphs: [input],
        maxWidth: 220,
        maxHeight: 300,
        bodyStyle: bodyStyle,
        titleStyle: titleStyle,
        firstPageChromeHeight: 20,
      );
      var offset = 0;
      for (final fragment in layout.pages.expand((page) => page.fragments)) {
        // 渲染缩进必须与排版测量使用同一规则，章节首段也缩进两字。
        final indent = fragment.indent;
        final painter = ReaderParagraph.layout(
          text: input.substring(offset),
          style: bodyStyle,
          width: 220,
          direction: TextDirection.ltr,
          indent: indent,
        );
        final lineEnds = painter.computeLineMetrics().map((line) {
          final position = painter.getPositionForOffset(
            Offset(line.left + line.width / 2, line.baseline),
          );
          return painter.getLineBoundary(position).end - (indent ? 1 : 0);
        }).toSet();
        expect(
          lineEnds,
          contains(fragment.text.length),
          reason: 'A continued page must end on a real typeset line.',
        );
        painter.dispose();
        offset += fragment.text.length;
      }
      expect(offset, input.length);
    },
  );

  test(
    'continued pages preserve source indent, words and grapheme clusters',
    () {
      for (final input in [
        '﻿　 \t${'带有原始缩进的中文正文。' * 80}',
        'A sentence with several different word lengths. ' * 80,
        '👨‍👩‍👧‍👦🇨🇳é' * 80,
      ]) {
        final layout = ReaderPaginator.paginate(
          title: '排版',
          paragraphs: [input],
          maxWidth: 220,
          maxHeight: 300,
          bodyStyle: bodyStyle,
          titleStyle: titleStyle,
          firstPageChromeHeight: 20,
        );
        final fragments = layout.pages
            .expand((page) => page.fragments)
            .toList();
        expect(layout.textForParagraph(0), input);
        expect(fragments.first.isContinuation, isFalse);
        expect(fragments.skip(1).every((part) => part.isContinuation), isTrue);
        expect(fragments.last.endsParagraph, isTrue);
        final clusterEnds = <int>{};
        var clusterEnd = 0;
        for (final cluster in input.characters) {
          clusterEnd += cluster.length;
          clusterEnds.add(clusterEnd);
        }
        var offset = 0;
        for (final fragment in fragments) {
          offset += fragment.text.length;
          expect(clusterEnds, contains(offset));
          if (!fragment.endsParagraph) expect(fragment.trailingSpacing, 0);
        }
        if (input.startsWith('A sentence')) {
          expect(
            fragments
                .take(fragments.length - 1)
                .every((part) => RegExp(r'\s$').hasMatch(part.text)),
            isTrue,
          );
        }
      }
    },
  );

  test('bold and paragraph spacing combinations preserve measured text', () {
    final paragraphs = ['第一段。' * 20, '带有标点的长段正文。😀' * 100, '最后一段。' * 15];
    for (final spacing in [0.0, 40.0]) {
      for (final weight in [FontWeight.w400, FontWeight.bold]) {
        final layout = ReaderPaginator.paginate(
          title: '排版组合',
          paragraphs: paragraphs,
          maxWidth: 280,
          maxHeight: 420,
          bodyStyle: bodyStyle.copyWith(fontWeight: weight),
          titleStyle: titleStyle,
          firstPageChromeHeight: 20,
          paragraphSpacing: spacing,
        );
        expect(layout.pages.every((page) => page.usedHeight <= 420.01), isTrue);
        for (var index = 0; index < paragraphs.length; index++) {
          expect(layout.textForParagraph(index), paragraphs[index]);
        }
        for (final fragment in layout.pages.expand((page) => page.fragments)) {
          expect(fragment.trailingSpacing, inInclusiveRange(0, spacing));
          if (!fragment.endsParagraph) expect(fragment.trailingSpacing, 0);
        }
      }
    }
  });

  test('pages never end with a paragraph gap under the last line', () {
    // 页尾的段间距会变成正文与页脚之间的空白，让每页正文下沿忽高忽低；
    // 分页器必须把它归零，只保留页内两段之间的间距。
    final paragraphs = List.generate(30, (index) => '第 $index 段正文。' * 12);
    final layout = ReaderPaginator.paginate(
      title: '页尾间距',
      paragraphs: paragraphs,
      maxWidth: 312,
      maxHeight: 480,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 16,
      paragraphSpacing: 20,
    );

    expect(layout.pages.length, greaterThan(2));
    for (final page in layout.pages) {
      expect(page.fragments.last.trailingSpacing, 0);
    }
    for (var index = 0; index < paragraphs.length; index++) {
      expect(layout.textForParagraph(index), paragraphs[index]);
    }
  });

  test('keeps a real gap between two paragraphs sharing a page', () {
    // 页内两段之间的间距不能被一起抹掉，否则正文会挤成一整段。
    final layout = ReaderPaginator.paginate(
      title: '页内间距',
      paragraphs: ['短段落一。', '短段落二。'],
      maxWidth: 312,
      maxHeight: 480,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 16,
      paragraphSpacing: 20,
    );

    final firstPage = layout.pages.single;
    expect(firstPage.fragments, hasLength(2));
    expect(firstPage.fragments.first.trailingSpacing, 20);
    expect(firstPage.fragments.last.trailingSpacing, 0);
  });

  test('maps a paragraph anchor to a stable page', () {
    final layout = ReaderPaginator.paginate(
      title: '第二章',
      paragraphs: List.generate(24, (index) => '第 $index 段。' * 8),
      maxWidth: 320,
      maxHeight: 500,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 72,
    );

    final page = layout.pageForParagraph(12);
    expect(page, inInclusiveRange(0, layout.pages.length - 1));
    expect(
      layout.pages[page].fragments.any(
        (fragment) => fragment.paragraphIndex == 12,
      ),
      isTrue,
    );
  });

  test('emoji paragraphs terminate and preserve surrogate pairs', () {
    final input = '😀' * 180;
    final layout = ReaderPaginator.paginate(
      title: '表情',
      paragraphs: [input],
      maxWidth: 120,
      maxHeight: 180,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 20,
    );
    expect(layout.textForParagraph(0), input);
    for (final fragment in layout.pages.expand((page) => page.fragments)) {
      expect(fragment.text.runes.every((rune) => rune == 0x1f600), isTrue);
    }
  });

  test('long Han paragraph does not shape its whole tail on each page', () {
    final input = '清晨山路雨初歇，松间溪水缓缓流。' * 1024;
    var work = 0;
    final steps = ReaderPaginator.paginateSteps(
      title: '试读章节',
      paragraphs: [input],
      maxWidth: 360,
      maxHeight: 640,
      bodyStyle: const TextStyle(fontSize: 20, height: 1.7),
      titleStyle: titleStyle,
      firstPageChromeHeight: 32,
      onLayout: (units) => work += units,
    );
    final iterator = steps.iterator;
    expect(work, 0);
    expect(iterator.moveNext(), isTrue);
    expect(
      work,
      lessThan(input.length),
      reason: 'First page need not shape the entire chapter.',
    );
    final pages = <ReaderPage>[?iterator.current];
    while (iterator.moveNext()) {
      if (iterator.current case final page?) pages.add(page);
    }
    expect(ReaderPageLayout(pages).textForParagraph(0), input);
    expect(work, lessThan(input.length * 5)); // UTF-16 units, not wall time.
  });

  test(
    'windowed and context-sensitive page ends match full-suffix shaping',
    () {
      const title = '原文断行';
      for (final (input, width, height, style, direction) in [
        (
          '\uFEFF　${'甲乙，山河。天？！' * 400}',
          264.5,
          416.0,
          bodyStyle.copyWith(letterSpacing: 1.3),
          TextDirection.ltr,
        ),
        (
          '${'山；' * 320}${'，！' * 350}${'川流不息。' * 180}',
          520.0,
          890.0,
          const TextStyle(
            fontSize: 15,
            height: 1.3,
            fontWeight: FontWeight.bold,
          ),
          TextDirection.ltr,
        ),
        (
          '他说：“Hello world，我又回来了。”然后翻开《大山》。' * 110,
          278.5,
          440.0,
          bodyStyle,
          TextDirection.ltr,
        ),
        (
          '  ${'Mixed مرحبا 👩‍🔬 e\u0301\t𠮷 🇨🇳 Hebrew עברית. ' * 50}',
          284.0,
          420.0,
          bodyStyle,
          TextDirection.rtl,
        ),
      ]) {
        TextPainter paint(String text, TextStyle s, {bool indent = false}) =>
            ReaderParagraph.layout(
              text: text,
              style: s,
              width: width,
              direction: direction,
              indent: indent,
            );
        double measured(String text, TextStyle s, {bool indent = false}) {
          final p = paint(text, s, indent: indent);
          final h = p.height;
          p.dispose();
          return h;
        }

        final layout = ReaderPaginator.paginate(
          title: title,
          paragraphs: ['序', input],
          maxWidth: width,
          maxHeight: height,
          bodyStyle: style,
          titleStyle: titleStyle,
          firstPageChromeHeight: 16,
          textDirection: direction,
        );
        final trimmed = ReaderParagraph.withoutSourceIndent(input);
        var offset = 0;
        for (final page in layout.pages) {
          var used = page.showsChapterHeader
              ? measured(title, titleStyle) + 16
              : 0.0;
          for (final fragment in page.fragments) {
            if (fragment.paragraphIndex == 0) {
              used += measured('序', style) + fragment.trailingSpacing;
              continue;
            }
            final indent = offset == 0;
            final sourceStart = indent ? input.length - trimmed.length : offset;
            final suffix = input.substring(sourceStart);
            final oracle = paint(suffix, style, indent: indent);
            var end = input.length;
            if (oracle.height > height - used + 0.01) {
              final line = oracle.computeLineMetrics().lastWhere(
                (l) => l.baseline + l.descent <= height - used + 0.01,
              );
              final pt = oracle.getPositionForOffset(
                Offset(line.left + line.width / 2, line.baseline),
              );
              end =
                  sourceStart +
                  oracle.getLineBoundary(pt).end -
                  (indent ? 1 : 0);
            }
            oracle.dispose();
            expect(fragment.indent, indent);
            expect(fragment.text, input.substring(offset, end));
            expect(fragment.endsParagraph, end == input.length);
            used +=
                measured(
                  input.substring(sourceStart, end),
                  style,
                  indent: indent,
                ) +
                fragment.trailingSpacing;
            offset = end;
          }
          expect(page.usedHeight, closeTo(used, 0.01));
        }
        expect(offset, input.length);
      }
    },
  );

  test('incremental cursor can pause inside a page of short paragraphs', () {
    final input = List.filled(100, '短段。');
    var calls = 0;
    final cursor = ReaderPaginator.paginateSteps(
      title: '短段',
      paragraphs: input,
      maxWidth: 320,
      maxHeight: 480,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 16,
      onLayout: (_) => calls++,
    ).iterator;
    expect(calls, 0);
    expect(cursor.moveNext(), isTrue);
    expect(cursor.current, isNull);
    expect(
      calls,
      3,
    ); // Header, one-line height, just the first short paragraph.
    final pages = <ReaderPage>[];
    while (cursor.moveNext()) {
      if (cursor.current case final page?) pages.add(page);
    }
    final result = ReaderPageLayout(pages);
    for (var i = 0; i < input.length; i++) {
      expect(result.textForParagraph(i), input[i]);
    }
  });

  test('narrower viewports produce at least as many pages', () {
    final paragraphs = List.generate(16, (index) => '排版测试第 $index 段。' * 10);
    ReaderPageLayout paginate(double width) => ReaderPaginator.paginate(
      title: '第三章',
      paragraphs: paragraphs,
      maxWidth: width,
      maxHeight: 560,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: 72,
    );

    expect(paginate(260).pages.length, greaterThan(paginate(520).pages.length));
  });
}
