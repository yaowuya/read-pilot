import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

final class ReaderTextHighlight {
  const ReaderTextHighlight({required this.text, required this.color});

  final String text;
  final Color color;
}

/// Context for painting a soft page break. Only `visibleLines` belong to this
/// page; `lookahead` lets the shaper see why the last visible line wrapped.
typedef ReaderPageBreak = ({int visibleLines, String lookahead});

/// Indents natural paragraphs (not continuation slices) by two em. A paged
/// slice preserves the original line wrapping without selecting its lookahead.
class ReaderParagraph extends StatelessWidget {
  const ReaderParagraph({
    super.key,
    required this.text,
    required this.style,
    this.isContinuation = false,
    this.pageBreak,
    this.selectable = false,
    this.selectOnHold = false,
    this.highlights = const [],
    this.onSelectionChanged,
  });

  final String text;
  final TextStyle style;
  final bool isContinuation;

  final ReaderPageBreak? pageBreak;
  final bool selectable;
  final bool selectOnHold;
  final List<ReaderTextHighlight> highlights;
  final ValueChanged<String?>? onSelectionChanged;

  static double indentWidth(TextStyle style) => (style.fontSize ?? 14) * 2;

  static String withoutSourceIndent(String text) =>
      text.replaceFirst(RegExp(r'^[\s   -​  　﻿]+'), '');

  static TextSpan textSpan(
    String text,
    TextStyle style, {
    required bool indent,
    Iterable<ReaderTextHighlight> highlights = const [],
    String lookahead = '',
  }) {
    final visibleText = indent ? withoutSourceIndent(text) : text;
    return TextSpan(
      style: style,
      children: [
        if (indent)
          WidgetSpan(
            alignment: PlaceholderAlignment.bottom,
            child: SizedBox(width: indentWidth(style), height: 0),
          ),
        ..._highlightedTextSpans(visibleText, style, highlights),
        if (lookahead.isNotEmpty) TextSpan(text: lookahead),
      ],
    );
  }

  static List<InlineSpan> _highlightedTextSpans(
    String text,
    TextStyle style,
    Iterable<ReaderTextHighlight> highlights,
  ) {
    final ranges = <({int start, int end, Color color})>[];
    for (final highlight in highlights) {
      if (highlight.text.isEmpty) continue;
      final start = text.indexOf(highlight.text);
      if (start < 0 || text.indexOf(highlight.text, start + 1) >= 0) continue;
      ranges.add((
        start: start,
        end: start + highlight.text.length,
        color: highlight.color,
      ));
    }
    ranges.sort((left, right) => left.start.compareTo(right.start));

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final range in ranges) {
      if (range.start < cursor) continue;
      if (range.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, range.start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(range.start, range.end),
          style: style.copyWith(
            backgroundColor: range.color.withValues(alpha: .45),
          ),
        ),
      );
      cursor = range.end;
    }
    if (cursor < text.length || spans.isEmpty) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return spans;
  }

  /// The caller owns the painter and must dispose it after measuring.
  static TextPainter layout({
    required String text,
    required TextStyle style,
    required double width,
    required TextDirection direction,
    required bool indent,
  }) {
    final painter = TextPainter(
      text: textSpan(text, style, indent: indent),
      textAlign: TextAlign.justify,
      textDirection: direction,
      textScaler: TextScaler.noScaling,
    );
    if (indent) {
      painter.setPlaceholderDimensions([
        PlaceholderDimensions(
          size: Size(indentWidth(style), 0),
          alignment: PlaceholderAlignment.bottom,
        ),
      ]);
    }
    painter.layout(maxWidth: width);
    return painter;
  }

  @override
  Widget build(BuildContext context) {
    final indented = !isContinuation;
    // Only a true paragraph start normalizes whitespace; a continuation may
    // legitimately start with a space that belongs to the source text.
    final visible = indented ? withoutSourceIndent(text) : text;
    final paragraph = Text.rich(
      textSpan(
        visible,
        style,
        indent: indented,
        highlights: highlights,
        lookahead: pageBreak?.lookahead ?? '',
      ),
      maxLines: pageBreak?.visibleLines,
      overflow: TextOverflow.clip,
      style: style,
      textAlign: TextAlign.justify,
      textScaler: TextScaler.noScaling,
      semanticsLabel: visible,
    );
    if (selectOnHold) {
      return _HoldSelection(
        text: visible,
        indent: indented,
        onSelectionChanged: onSelectionChanged,
        child: paragraph,
      );
    }
    return selectable
        ? SelectionArea(
            // The reader owns the four-action menu; keep the native handles.
            contextMenuBuilder: (_, _) => const SizedBox.shrink(),
            onSelectionChanged: (content) =>
                onSelectionChanged?.call(content?.plainText),
            child: paragraph,
          )
        : paragraph;
  }
}

/// SelectionArea also claims horizontal drags and can reveal a different page
/// by focusing it. In a paged viewport only a *completed hold* may select;
/// dragging after the hold extends that word within this measured fragment.
class _HoldSelection extends StatefulWidget {
  const _HoldSelection({
    required this.text,
    required this.indent,
    required this.onSelectionChanged,
    required this.child,
  });
  final String text;
  final bool indent;
  final ValueChanged<String?>? onSelectionChanged;
  final Widget child;
  @override
  State<_HoldSelection> createState() => _HoldSelectionState();
}

class _HoldSelectionState extends State<_HoldSelection> {
  final _paragraphKey = GlobalKey();
  TextRange? _origin;

  void _select(Offset position, {required bool start}) {
    RenderParagraph? findText(RenderObject? object) {
      if (object is RenderParagraph) return object;
      RenderParagraph? result;
      object?.visitChildren((child) => result ??= findText(child));
      return result;
    }

    final paragraph = findText(
      _paragraphKey.currentContext?.findRenderObject(),
    );
    if (paragraph == null || widget.text.isEmpty) return;
    final caret = paragraph.getPositionForOffset(
      paragraph.globalToLocal(position),
    );
    final word = paragraph.getWordBoundary(caret);
    if (start) _origin = word;
    final origin = _origin;
    if (origin == null || !word.isValid) return;
    // The first-line indent is a WidgetSpan: it occupies one text offset but
    // is not part of the raw text (and must never enter a fingerprint).
    final indent = widget.indent ? 1 : 0;
    final left =
        ((word.start < origin.start ? word.start : origin.start) - indent)
            .clamp(0, widget.text.length);
    final right = ((word.end > origin.end ? word.end : origin.end) - indent)
        .clamp(left, widget.text.length);
    widget.onSelectionChanged?.call(widget.text.substring(left, right));
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onLongPressStart: (details) => _select(details.globalPosition, start: true),
    onLongPressMoveUpdate: (details) =>
        _select(details.globalPosition, start: false),
    onLongPressEnd: (_) => _origin = null,
    child: KeyedSubtree(key: _paragraphKey, child: widget.child),
  );
}
