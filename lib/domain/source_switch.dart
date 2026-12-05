import 'dart:math' as math;

import 'book.dart';
import 'change_source_settings.dart';

/// Immutable book and bookmark values ready for one atomic source switch.
final class SourceSwitchPlan {
  SourceSwitchPlan({required this.book, required Iterable<Bookmark> bookmarks})
    : bookmarks = List.unmodifiable(bookmarks);

  final Book book;
  final List<Bookmark> bookmarks;
}

/// Maps logical reading anchors between two independently loaded source catalogs.
final class SourceSwitchMapper {
  const SourceSwitchMapper();

  /// Maps this book's anchors onto a nonempty remote catalog with a book URL.
  /// Unique full titles win. Otherwise a same chapter number in a nearby window,
  /// then a distinctive title suffix in that window, then the old index.
  /// Unique cached text refines paragraph anchors; ambiguous/uncached text retains indexes.
  /// Invalid replacements throw ArgumentError; other books' bookmarks pass through.
  SourceSwitchPlan plan({
    required Book current,
    required Book replacement,
    required Iterable<Bookmark> bookmarks,
  }) {
    final chapters = replacement.chapters;
    bool hasContentRow(Chapter chapter) =>
        !chapter.volume || chapter.url?.isNotEmpty == true;
    final firstReadable = chapters.indexWhere(hasContentRow);
    if (firstReadable < 0) {
      throw ArgumentError.value(
        replacement,
        'replacement',
        'must contain a readable chapter',
      );
    }
    final fullIndexes = <String, int?>{};
    // A null entry marks ambiguity: repeated titles must not pick the first match.
    void addUnique(Map<String, int?> indexes, String key, int index) {
      if (key.isNotEmpty) {
        indexes.update(key, (_) => null, ifAbsent: () => index);
      }
    }

    for (var index = 0; index < replacement.chapters.length; index++) {
      addUnique(
        fullIndexes,
        _fullChapterKey(replacement.chapters[index].title),
        index,
      );
    }

    int afterVolume(int index) {
      if (!chapters[index].volume) return index;
      for (var next = index + 1; next < chapters.length; next++) {
        if (!chapters[next].volume) return next;
      }
      if (hasContentRow(chapters[index])) return index;
      // A trailing heading is not text we can cache on the destination book.
      for (var previous = index - 1; previous >= 0; previous--) {
        if (hasContentRow(chapters[previous])) return previous;
      }
      return firstReadable;
    }

    int mapChapter(int oldIndex) {
      if (current.chapters.isEmpty) return firstReadable;
      final safeOld = oldIndex.clamp(0, current.chapters.length - 1);
      final title = current.chapters[safeOld].title;
      final exact = fullIndexes[_fullChapterKey(title)];
      if (exact != null) return afterVolume(exact);
      // Different sources often insert a short preface, so the same chapter
      // sits a few slots away. A distant suffix must not override that.
      final nearby = _nearbyChapter(
        oldIndex: safeOld,
        oldLength: current.chapters.length,
        title: title,
        chapters: replacement.chapters,
      );
      return afterVolume(nearby ?? safeOld.clamp(0, chapters.length - 1));
    }

    int mapParagraph(
      int oldChapterIndex,
      int oldParagraphIndex,
      int newChapterIndex, {
      String? quote,
    }) {
      final target = replacement.chapters[newChapterIndex].paragraphs;
      // Uncached note chapters cannot yet bound the anchor; do not reset it to zero.
      if (target.isEmpty) return math.max(0, oldParagraphIndex);
      String? anchor;
      if (quote != null && quote.trim().isNotEmpty) {
        anchor = quote;
      } else if (current.chapters.isNotEmpty) {
        final safeChapter = oldChapterIndex.clamp(
          0,
          current.chapters.length - 1,
        );
        final sourceParagraphs = current.chapters[safeChapter].paragraphs;
        if (sourceParagraphs.isNotEmpty) {
          anchor =
              sourceParagraphs[oldParagraphIndex.clamp(
                0,
                sourceParagraphs.length - 1,
              )];
        }
      }
      final anchorKey = anchor == null ? '' : _paragraphKey(anchor);
      if (anchorKey.isNotEmpty) {
        // Repeated text cannot identify one logical occurrence; retain the index.
        int? uniqueMatch(bool Function(String) matches) {
          int? found;
          for (var index = 0; index < target.length; index++) {
            if (!matches(target[index])) continue;
            if (found != null) return null;
            found = index;
          }
          return found;
        }

        final exact = uniqueMatch(
          (paragraph) => _paragraphKey(paragraph) == anchorKey,
        );
        if (exact != null) return exact;
        if (quote != null) {
          final containing = uniqueMatch(
            (paragraph) => _paragraphKey(paragraph).contains(anchorKey),
          );
          if (containing != null) return containing;
        }
      }
      return oldParagraphIndex.clamp(0, target.length - 1);
    }

    final newChapterIndex = mapChapter(current.position.chapterIndex);
    final newPosition = ReadingPosition(
      chapterIndex: newChapterIndex,
      paragraphIndex: mapParagraph(
        current.position.chapterIndex,
        current.position.paragraphIndex,
        newChapterIndex,
      ),
    );
    final mappedBookmarks = <Bookmark>[
      for (final bookmark in bookmarks)
        if (bookmark.bookId != current.id)
          bookmark
        else
          () {
            final chapterIndex = mapChapter(bookmark.chapterIndex);
            return bookmark.copyWithPosition(
              chapterIndex: chapterIndex,
              paragraphIndex: mapParagraph(
                bookmark.chapterIndex,
                bookmark.paragraphIndex,
                chapterIndex,
                quote: bookmark.quote,
              ),
            );
          }(),
    ];
    return SourceSwitchPlan(
      book: current.rebindSource(replacement, position: newPosition),
      bookmarks: mappedBookmarks,
    );
  }

  /// 按 Legado 换源开关，决定新书保留旧书的哪些字段。
  ///
  /// 分组跟随书籍 id，不在这里改。阅读排版是全书架共用的，没有按书迁移。
  SourceSwitchPlan applyMigration(
    SourceSwitchPlan planned, {
    required Book previous,
    required ChangeSourceSettings settings,
  }) {
    final chapters = settings.deleteCachedChapters
        ? [
            for (final chapter in planned.book.chapters)
              Chapter(
                id: chapter.id,
                title: chapter.title,
                url: chapter.url,
                paragraphCount: chapter.paragraphCount,
              ),
          ]
        : null;
    return SourceSwitchPlan(
      book: planned.book.copyWith(
        author: settings.migrateAuthor ? previous.author : null,
        description: settings.migrateRemark ? previous.description : null,
        category: settings.migrateCategory ? previous.category : null,
        coverUrl: settings.migrateCover
            ? (previous.coverUrl ?? planned.book.coverUrl)
            : null,
        chapters: chapters,
        position: settings.migrateReadingProgress
            ? null
            : const ReadingPosition(),
      ),
      bookmarks: planned.bookmarks,
    );
  }

  static String _fullChapterKey(String value) => value.toLowerCase().replaceAll(
    RegExp(r'[\s 　，。！？；：、,.!?;:\-—_《》【】()\[\]]+'),
    '',
  );

  // Numbering differs across sources; discard it only for an unambiguous fallback.
  static String _chapterKey(String value) => _fullChapterKey(
    value.replaceFirst(
      RegExp(r'^\s*第\s*[零〇一二三四五六七八九十百千万两0-9]+\s*[章节卷回部集篇]\s*'),
      '',
    ),
  );

  /// Same chapter number, else a suffix that occurs once, inside a short window.
  ///
  /// The window covers the old index and the length-scaled index, plus 12
  /// chapters on either side. Twelve covers a preface or a short inserted
  /// block without scanning a distant duplicate.
  static int? _nearbyChapter({
    required int oldIndex,
    required int oldLength,
    required String title,
    required List<Chapter> chapters,
  }) {
    if (chapters.isEmpty) return null;
    final number = _chapterNumber(title);
    final suffix = _chapterKey(title);
    final scaled = oldLength == 0
        ? 0
        : (oldIndex * chapters.length) ~/ oldLength;
    final low = math.min(oldIndex, scaled);
    final high = math.max(oldIndex, scaled);
    const margin = 12;
    final start = math.max(0, low - margin);
    final end = math.min(chapters.length - 1, high + margin);
    int? numberHit;
    var numberAmbiguous = false;
    int? suffixHit;
    var suffixAmbiguous = false;
    for (var index = start; index <= end; index++) {
      final candidate = chapters[index].title;
      if (number != null && _chapterNumber(candidate) == number) {
        if (numberHit != null) {
          numberAmbiguous = true;
        } else {
          numberHit = index;
        }
      }
      if (suffix.isNotEmpty && _chapterKey(candidate) == suffix) {
        if (suffixHit != null) {
          suffixAmbiguous = true;
        } else {
          suffixHit = index;
        }
      }
    }
    if (numberHit != null && !numberAmbiguous) return numberHit;
    if (suffixHit != null && !suffixAmbiguous) return suffixHit;
    return null;
  }

  static int? _chapterNumber(String title) {
    final match = RegExp(
      r'第\s*([0-9]+|[零〇一二三四五六七八九十百千万两]+)\s*[章节卷回部集篇]',
    ).firstMatch(title);
    if (match == null) return null;
    final raw = match.group(1)!;
    return int.tryParse(raw) ?? _chineseNumber(raw);
  }

  static int? _chineseNumber(String raw) {
    const digits = {
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    const units = {'十': 10, '百': 100, '千': 1000, '万': 10000};
    var total = 0;
    var current = 0;
    var seen = false;
    for (final char in raw.split('')) {
      final digit = digits[char];
      if (digit != null) {
        current = digit;
        seen = true;
        continue;
      }
      final unit = units[char];
      if (unit == null) return null;
      if (unit == 10000) {
        final head = total + current;
        total = (head == 0 ? 1 : head) * unit;
      } else {
        total += (current == 0 ? 1 : current) * unit;
      }
      current = 0;
      seen = true;
    }
    return seen ? total + current : null;
  }

  static String _paragraphKey(String value) => value.toLowerCase().replaceAll(
    RegExp(r'''[\s 　，。！？；：、,.!?;:\-—_《》【】()\[\]“”"']+'''),
    '',
  );
}
