import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'reader_paragraph.dart';
import 'reader_typography.dart';

/// A source-text slice retaining its paragraph index across page boundaries.
@immutable
final class ReaderPageFragment {
  const ReaderPageFragment({
    required this.paragraphIndex,
    required this.text,
    required this.isContinuation,
    this.pageBreak,
    required this.trailingSpacing,
  });

  final int paragraphIndex;
  final String text;
  final bool isContinuation;

  bool get indent => !isContinuation;
  final ReaderPageBreak? pageBreak;
  bool get endsParagraph => pageBreak == null;
  final double trailingSpacing;
}

/// A transient measured page; its anchors always refer to source paragraphs.
@immutable
final class ReaderPage {
  ReaderPage({
    required Iterable<ReaderPageFragment> fragments,
    required this.showsChapterHeader,
    required this.usedHeight,
  }) : fragments = List.unmodifiable(fragments);

  final List<ReaderPageFragment> fragments;
  final bool showsChapterHeader;
  final double usedHeight;

  int get anchorParagraphIndex =>
      fragments.isEmpty ? 0 : fragments.first.paragraphIndex;
}

/// Immutable layout generated from chapter text and the current viewport.
@immutable
final class ReaderPageLayout {
  ReaderPageLayout(Iterable<ReaderPage> pages)
    : pages = List.unmodifiable(pages);

  final List<ReaderPage> pages;

  /// Finds the first containing page, or the preceding page for skipped anchors.
  int pageForParagraph(int paragraphIndex) {
    final exact = pages.indexWhere(
      (page) => page.fragments.any(
        (fragment) => fragment.paragraphIndex == paragraphIndex,
      ),
    );
    if (exact >= 0) return exact;
    for (var index = pages.length - 1; index >= 0; index--) {
      if (pages[index].anchorParagraphIndex <= paragraphIndex) return index;
    }
    return 0;
  }

  /// Rejoins source fragments without adding display-only indentation or gaps.
  String textForParagraph(int paragraphIndex) => pages
      .expand((page) => page.fragments)
      .where((fragment) => fragment.paragraphIndex == paragraphIndex)
      .map((fragment) => fragment.text)
      .join();
}

/// Splits chapter paragraphs into measured pages without persisting page numbers.
abstract final class ReaderPaginator {
  static ReaderPageLayout paginate({
    required String title,
    required List<String> paragraphs,
    required double maxWidth,
    required double maxHeight,
    required TextStyle bodyStyle,
    required TextStyle titleStyle,
    required double firstPageChromeHeight,
    double paragraphSpacing = 20,
    TextDirection textDirection = TextDirection.ltr,
  }) => ReaderPageLayout(
    paginateSteps(
      title: title,
      paragraphs: paragraphs,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      bodyStyle: bodyStyle,
      titleStyle: titleStyle,
      firstPageChromeHeight: firstPageChromeHeight,
      paragraphSpacing: paragraphSpacing,
      textDirection: textDirection,
    ).whereType<ReaderPage>(),
  );

  /// Resume the same typesetter a fragment at a time. A non-null value is a
  /// finished page; null is a checkpoint within a page. Abandon the iterator
  /// to cancel; no native painter is held across a yield. [onLayout] observes
  /// UTF-16 input lengths for deterministic work measurements (not glyphs).
  static Iterable<ReaderPage?> paginateSteps({
    required String title,
    required List<String> paragraphs,
    required double maxWidth,
    required double maxHeight,
    required TextStyle bodyStyle,
    required TextStyle titleStyle,
    required double firstPageChromeHeight,
    double paragraphSpacing = 20,
    TextDirection textDirection = TextDirection.ltr,
    void Function(int)? onLayout,
  }) sync* {
    if (maxWidth <= 0 || maxHeight <= 0) {
      throw ArgumentError('Reader viewport dimensions must be positive.');
    }

    TextPainter layout(String text, TextStyle style, {bool indent = false}) {
      onLayout?.call(text.length);
      return ReaderParagraph.layout(
        text: text,
        style: style,
        width: maxWidth,
        direction: textDirection,
        indent: indent,
      );
    }

    final titleHeight = _height(layout(title, titleStyle));
    final firstHeaderHeight = titleHeight + firstPageChromeHeight;
    final lineHeight = _height(layout('字', bodyStyle));
    if (firstHeaderHeight + lineHeight > maxHeight || lineHeight > maxHeight) {
      throw ArgumentError('Reader viewport is too short for one line of text.');
    }

    // Custom OpenType features or fonts can have contextual substitutions.
    // Do not assume a bounded shaping context for styles the reader doesn't use.
    final canWindow =
        textDirection == TextDirection.ltr &&
        bodyStyle.fontFeatures == null &&
        bodyStyle.fontVariations == null &&
        bodyStyle.fontFamilyFallback == null &&
        (bodyStyle.fontFamily == null ||
            bodyStyle.fontFamily == ReaderTypography.family(false) ||
            bodyStyle.fontFamily == ReaderTypography.family(true));
    var fragments = <ReaderPageFragment>[];
    var usedHeight = firstHeaderHeight;
    var showsHeader = true;

    ReaderPage finishPage() {
      // 页底不留段间距：段落间距只在同一页内的两段之间才有意义，
      // 留在页尾会变成正文与页脚之间的空白，让每页正文下沿忽高忽低。
      if (fragments.isNotEmpty) {
        final last = fragments.last;
        if (last.trailingSpacing != 0) {
          fragments[fragments.length - 1] = ReaderPageFragment(
            paragraphIndex: last.paragraphIndex,
            text: last.text,
            isContinuation: last.isContinuation,
            pageBreak: last.pageBreak,
            trailingSpacing: 0,
          );
          usedHeight -= last.trailingSpacing;
        }
      }
      final page = ReaderPage(
        fragments: fragments,
        showsChapterHeader: showsHeader,
        usedHeight: usedHeight,
      );
      fragments = <ReaderPageFragment>[];
      usedHeight = 0;
      showsHeader = false;
      return page;
    }

    for (
      var paragraphIndex = 0;
      paragraphIndex < paragraphs.length;
      paragraphIndex++
    ) {
      final paragraph = paragraphs[paragraphIndex];
      final visibleParagraph = ReaderParagraph.withoutSourceIndent(paragraph);
      if (visibleParagraph.isEmpty) {
        yield null;
        continue;
      }
      final visibleStart = paragraph.length - visibleParagraph.length;
      // Scan once per paragraph. This alphabet contains only BMP LTR text and
      // neutral punctuation. Bidi controls, combining characters, hard breaks
      // and emoji must keep their entire suffix as shaping context.
      final windowed =
          visibleParagraph.length > 1024 &&
          canWindow &&
          !_notSimpleHan.hasMatch(visibleParagraph);
      var sampleLength = 512;
      var offset = 0;
      while (offset < paragraph.length) {
        var available = maxHeight - usedHeight;
        if (available + 0.01 < lineHeight) {
          yield finishPage();
          available = maxHeight;
        }

        final start = offset == 0 ? visibleStart : offset;
        final indent = offset == 0;
        final fit = _fit(
          paragraph,
          start,
          available,
          windowed ? sampleLength : null,
          indent,
          (text) => layout(text, bodyStyle, indent: indent),
        );
        if (fit.end == paragraph.length) {
          final remainingHeight = fit.height;
          final spacing = math.min(
            paragraphSpacing,
            maxHeight - usedHeight - remainingHeight,
          );
          fragments.add(
            ReaderPageFragment(
              paragraphIndex: paragraphIndex,
              text: paragraph.substring(offset),
              isContinuation: offset > 0,
              trailingSpacing: math.max(0, spacing),
            ),
          );
          usedHeight += remainingHeight;
          offset = paragraph.length;
          if (spacing > 0) usedHeight += spacing;
          yield null;
          continue;
        }

        final end = fit.end;
        if (end <= start) {
          if (fragments.isNotEmpty || showsHeader) {
            yield finishPage();
            continue;
          }
          throw ArgumentError('Reader viewport is too short for chapter text.');
        }
        final text = paragraph.substring(offset, end);
        fragments.add(
          ReaderPageFragment(
            paragraphIndex: paragraphIndex,
            text: text,
            isContinuation: offset > 0,
            pageBreak: fit.pageBreak,
            trailingSpacing: 0,
          ),
        );
        usedHeight += fit.height;
        if (windowed) sampleLength = math.max(128, (end - start) * 3 ~/ 2);
        offset = end;
        yield finishPage();
      }
    }

    if (fragments.isNotEmpty || showsHeader) yield finishPage();
  }

  static final _notSimpleHan = RegExp(
    r'[^\u4e00-\u9fff，。、！？；：“”‘’《》（）【】…—\x20-\x7e]',
  );

  static bool _han(int ch) => ch >= 0x4e00 && ch <= 0x9fff;

  static ({int end, double height, ReaderPageBreak? pageBreak}) _fit(
    String source,
    int start,
    double available,
    int? window,
    bool indent,
    TextPainter Function(String text) layout,
  ) {
    final length = source.length - start;
    var count = math.min(window ?? length, length);
    while (true) {
      // Only truncate between two adjacent Han ideographs: a real line-break
      // opportunity with strong LTR context on both sides. Never cut through a
      // word or quote run to size the probe. If there is no nearby opportunity,
      // fall back to the full suffix instead of guessing.
      if (count < length) {
        final limit = math.min(length, count + 64);
        while (count < limit &&
            !(_han(source.codeUnitAt(start + count - 1)) &&
                _han(source.codeUnitAt(start + count)))) {
          count++;
        }
        if (count == limit) count = length;
      }
      final text = source.substring(start, start + count);
      final painter = layout(text);
      try {
        if (count == length && painter.height <= available + 0.01) {
          return (end: source.length, height: painter.height, pageBreak: null);
        }
        final lines = painter.computeLineMetrics();
        var n = 0;
        // The complete paragraph height above decides whether its last line
        // fits. A split must always leave at least one overflow line.
        while (n + 1 < lines.length &&
            lines[n].baseline + lines[n].descent <= available + 0.01) {
          n++;
        }
        // Disregard the artificial last line of a window. Demand at least one
        // complete overflow line as evidence *before* that line, or grow and
        // ask the engine again. The estimate never chooses a text boundary.
        if (count == length || n + 1 < lines.length) {
          if (n == 0) return (end: start, height: 0.0, pageBreak: null);
          int lineEnd(int index) {
            final line = lines[index];
            final position = painter.getPositionForOffset(
              Offset(line.left + line.width / 2, line.baseline),
            );
            return (painter.getLineBoundary(position).end - (indent ? 1 : 0))
                .clamp(0, count);
          }

          final end = lineEnd(n - 1);
          final line = lines[n - 1];
          // Retain one overflow line, not another full suffix. Without that
          // shaping context Skia treats the page edge as a real paragraph end.
          return (
            end: start + end,
            height: line.baseline + line.descent,
            pageBreak: (
              visibleLines: n,
              lookahead: text.substring(end, lineEnd(n)),
            ),
          );
        }
      } finally {
        painter.dispose();
      }
      count = math.min(length, count * 2);
    }
  }

  static double _height(TextPainter painter) {
    try {
      return painter.height;
    } finally {
      painter.dispose();
    }
  }
}
