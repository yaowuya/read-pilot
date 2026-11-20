part of 'reader_screen.dart';

typedef _PageGeometry = ({
  double width,
  double height,
  TextStyle body,
  TextStyle title,
  double spacing,
  int rules,
  String? source,
  String? url,
});

// A window entry owns a single resumable walk. The head is final as soon as
// its first page is yielded; the tail is final only after the walk completes.
class _ChapterPages {
  _ChapterPages(this._display, this.geometry);

  final Chapter Function() _display;
  final _PageGeometry geometry;
  late final Chapter display = _display();
  late final _steps = ReaderPaginator.paginateSteps(
    title: display.title,
    paragraphs: display.paragraphs,
    maxWidth: geometry.width,
    maxHeight: geometry.height,
    bodyStyle: geometry.body,
    titleStyle: geometry.title,
    firstPageChromeHeight: _titleBodyGap,
    paragraphSpacing: geometry.spacing,
  ).iterator;
  final _partial = <ReaderPage>[];
  ReaderPageLayout? _complete;
  ArgumentError? _unpageable;

  bool get pending => _complete == null && _unpageable == null;
  bool get hasOpeningSpread => _partial.length >= 2;
  List<ReaderPage> get pages => _complete?.pages ?? _partial;

  int landingPage(int paragraph, {required bool atEnd}) {
    // A forward turn only needs the canonical opening plus its next page.
    // Tail and paragraph jumps still resolve against the complete layout.
    if (!atEnd && paragraph == 0 && hasOpeningSpread) return 0;
    final layout = finish();
    return atEnd ? layout.pages.length - 1 : layout.pageForParagraph(paragraph);
  }

  void advance() {
    if (!pending) return;
    try {
      if (_steps.moveNext()) {
        if (_steps.current case final page?) _partial.add(page);
      } else {
        _complete = ReaderPageLayout(_partial);
        _partial.clear();
      }
    } on ArgumentError catch (error) {
      // A neighbor's large title can exceed this viewport. Its own build
      // selects the normal scrolling fallback before requesting a page layout.
      _unpageable = error;
      _partial.clear();
    }
  }

  ReaderPageLayout finish() {
    while (pending) {
      advance();
    }
    if (_unpageable case final error?) throw error;
    return _complete!;
  }

  ReaderPage? edge({required bool previous}) {
    final complete = _complete;
    if (complete != null) {
      return previous ? complete.pages.last : complete.pages.first;
    }
    return previous || _partial.isEmpty ? null : _partial.first;
  }
}

// Cold reverse swipes cannot know the canonical last page without laying out
// everything preceding it. Show an excerpt from the actual end, not a spinner
// or an entire freshly paginated chapter. The normal warm path never uses this.
class _ColdPageEdge extends StatelessWidget {
  const _ColdPageEdge({
    required this.chapter,
    required this.previous,
    required this.inset,
    required this.titleStyle,
    required this.bodyStyle,
    required this.spacing,
  });

  final Chapter chapter;
  final bool previous;
  final double inset, spacing;
  final TextStyle titleStyle, bodyStyle;

  @override
  Widget build(BuildContext context) {
    final paragraphs = chapter.paragraphs;
    final fragments = <Widget>[];
    // Bound both widgets and the text one RenderParagraph can shape on a cold
    // frame (one giant imported paragraph can span hundreds of pages).
    for (var offset = 0; offset < math.min(12, paragraphs.length); offset++) {
      final i = previous ? paragraphs.length - offset - 1 : offset;
      final raw = paragraphs[i];
      const maxUnits = 1024;
      var start = previous ? math.max(0, raw.length - maxUnits) : 0;
      var end = previous ? raw.length : math.min(raw.length, maxUnits);
      // Do not split a surrogate pair at the excerpt boundary.
      if (start > 0 && (raw.codeUnitAt(start) & 0xfc00) == 0xdc00) start++;
      if (end < raw.length && (raw.codeUnitAt(end) & 0xfc00) == 0xdc00) end--;
      final text = raw.substring(start, end);
      if (text.trim().isEmpty) continue;
      final fragment = ReaderParagraph(
        text: text,
        style: bodyStyle,
        isContinuation: start > 0,
      );
      fragments.add(fragment);
      if (fragments.length == 3 || text.length != raw.length) break;
    }
    final ordered = previous ? fragments.reversed : fragments;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(
          padding: EdgeInsets.fromLTRB(inset, _paperTop, inset, _paperBottom),
          child: SingleChildScrollView(
            primary: false,
            reverse: previous,
            physics: const NeverScrollableScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!previous || ordered.isEmpty) ...[
                  Text(
                    chapter.title,
                    style: titleStyle,
                    textScaler: TextScaler.noScaling,
                  ),
                  const SizedBox(height: _titleBodyGap),
                ],
                for (final fragment in ordered) ...[
                  if (fragment != ordered.first) SizedBox(height: spacing),
                  fragment,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
