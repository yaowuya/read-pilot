import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'reader_paragraph.dart';

/// A source-text slice retaining its paragraph index across page boundaries.
@immutable
final class ReaderPageFragment {
  const ReaderPageFragment({
    required this.paragraphIndex,
    required this.text,
    required this.isContinuation,
    required this.indent,
    required this.endsParagraph,
    required this.trailingSpacing,
  });

  final int paragraphIndex;
  final String text;
  final bool isContinuation;

  /// 这一段的第一行是否需要两字缩进；由排版规则决定，渲染必须与测量一致。
  final bool indent;
  final bool endsParagraph;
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
  }) {
    if (maxWidth <= 0 || maxHeight <= 0) {
      throw ArgumentError('Reader viewport dimensions must be positive.');
    }

    final titleHeight = _measure(title, titleStyle, maxWidth, textDirection);
    final firstHeaderHeight = titleHeight + firstPageChromeHeight;
    final lineHeight = _measure('字', bodyStyle, maxWidth, textDirection);
    if (firstHeaderHeight + lineHeight > maxHeight || lineHeight > maxHeight) {
      throw ArgumentError('Reader viewport is too short for one line of text.');
    }

    final pages = <ReaderPage>[];
    var fragments = <ReaderPageFragment>[];
    var usedHeight = firstHeaderHeight;
    var showsHeader = true;
    var firstParagraph = true;

    void finishPage() {
      if (fragments.isEmpty && !showsHeader) return;
      // 页底不留段间距：段落间距只在同一页内的两段之间才有意义，
      // 留在页尾会变成正文与页脚之间的空白，让每页正文下沿忽高忽低。
      if (fragments.isNotEmpty) {
        final last = fragments.last;
        if (last.trailingSpacing != 0) {
          fragments[fragments.length - 1] = ReaderPageFragment(
            paragraphIndex: last.paragraphIndex,
            text: last.text,
            isContinuation: last.isContinuation,
            indent: last.indent,
            endsParagraph: last.endsParagraph,
            trailingSpacing: 0,
          );
          usedHeight -= last.trailingSpacing;
        }
      }
      pages.add(
        ReaderPage(
          fragments: fragments,
          showsChapterHeader: showsHeader,
          usedHeight: usedHeight,
        ),
      );
      fragments = <ReaderPageFragment>[];
      usedHeight = 0;
      showsHeader = false;
    }

    for (
      var paragraphIndex = 0;
      paragraphIndex < paragraphs.length;
      paragraphIndex++
    ) {
      final paragraph = paragraphs[paragraphIndex];
      final visibleParagraph = ReaderParagraph.withoutSourceIndent(paragraph);
      if (visibleParagraph.isEmpty) continue;
      final indentStart = !firstParagraph;
      firstParagraph = false;
      var offset = 0;
      while (offset < paragraph.length) {
        var available = maxHeight - usedHeight;
        if (available + 0.01 < lineHeight) {
          finishPage();
          available = maxHeight;
        }

        final remaining = paragraph.substring(offset);
        final visible = offset == 0 ? visibleParagraph : remaining;
        final indent = offset == 0 && indentStart;
        final remainingHeight = _measure(
          visible,
          bodyStyle,
          maxWidth,
          textDirection,
          indent: indent,
        );
        if (remainingHeight <= available + 0.01) {
          final spacing = math.min(
            paragraphSpacing,
            maxHeight - usedHeight - remainingHeight,
          );
          fragments.add(
            ReaderPageFragment(
              paragraphIndex: paragraphIndex,
              text: remaining,
              isContinuation: offset > 0,
              indent: indent,
              endsParagraph: true,
              trailingSpacing: math.max(0, spacing),
            ),
          );
          usedHeight += remainingHeight;
          offset = paragraph.length;
          if (spacing > 0) usedHeight += spacing;
          continue;
        }

        // The painter sees display text; offsets/anchors still refer to the
        // entire source, including any original leading spaces.
        final fitted = _largestFittingEnd(
          visible,
          available,
          bodyStyle,
          maxWidth,
          textDirection,
          indent,
        );
        final end = fitted == 0
            ? offset
            : offset + remaining.length - visible.length + fitted;
        if (end <= offset) {
          if (fragments.isNotEmpty || showsHeader) {
            finishPage();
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
            indent: indent,
            endsParagraph: false,
            trailingSpacing: 0,
          ),
        );
        usedHeight += _measure(
          visible.substring(0, fitted),
          bodyStyle,
          maxWidth,
          textDirection,
          indent: indent,
        );
        offset = end;
        finishPage();
      }
    }

    if (fragments.isNotEmpty || pages.isEmpty) finishPage();
    return ReaderPageLayout(pages);
  }

  static int _largestFittingEnd(
    String text,
    double availableHeight,
    TextStyle style,
    double width,
    TextDirection direction,
    bool indent,
  ) {
    final painter = ReaderParagraph.layout(
      text: text,
      style: style,
      width: width,
      direction: direction,
      indent: indent,
    );
    var best = 0;
    for (final line in painter.computeLineMetrics()) {
      if (line.baseline + line.descent > availableHeight + 0.01) break;
      final position = painter.getPositionForOffset(
        Offset(line.left + line.width / 2, line.baseline),
      );
      // The optional indent placeholder is not part of the source text.
      final end = painter.getLineBoundary(position).end - (indent ? 1 : 0);
      best = end.clamp(0, text.length);
    }
    painter.dispose();
    return best;
  }

  static double _measure(
    String text,
    TextStyle style,
    double width,
    TextDirection direction, {
    bool indent = false,
  }) {
    final painter = ReaderParagraph.layout(
      text: text,
      style: style,
      width: width,
      direction: direction,
      indent: indent,
    );
    final height = painter.height;
    painter.dispose();
    return height;
  }
}
