import '../domain/book.dart';
import '../domain/reader_mark.dart';
import 'app_controller.dart';

/// A snapshot of a *raw* paragraph. Never derive a position from a rendered
/// fragment, a filtered list, a chapter title or a guess at repeated text.
final class LocalReadingAnchor {
  const LocalReadingAnchor._(
    this.bookId,
    this.sourceId,
    this.chapterId,
    this.chapterTitle,
    this.paragraphIndex,
    this.fingerprint,
    this.quote,
  );

  final String bookId, chapterId, chapterTitle, fingerprint, quote;
  final String? sourceId;
  final int paragraphIndex;

  static LocalReadingAnchor? capture(
    Book book,
    int chapterIndex,
    int paragraphIndex, {
    String? selectedText,
  }) {
    if (chapterIndex < 0 || chapterIndex >= book.chapters.length) return null;
    final chapter = book.chapters[chapterIndex];
    if (paragraphIndex < 0 || paragraphIndex >= chapter.paragraphs.length) {
      return null;
    }
    final raw = chapter.paragraphs[paragraphIndex];
    if (raw.trim().isEmpty ||
        (selectedText != null &&
            (selectedText.isEmpty ||
                !ReaderMark.hasUniqueOccurrence(raw, selectedText)))) {
      return null;
    }
    return LocalReadingAnchor._(
      book.id,
      book.sourceId,
      chapter.id,
      chapter.title,
      paragraphIndex,
      ReaderMark.fingerprint(raw),
      selectedText ?? raw,
    );
  }

  int? resolve(Book? book) {
    if (book == null || book.id != bookId || book.sourceId != sourceId) {
      return null;
    }
    final index = book.chapters.indexWhere((c) => c.id == chapterId);
    if (index < 0) return null;
    final paragraphs = book.chapters[index].paragraphs;
    if (paragraphIndex >= paragraphs.length ||
        ReaderMark.fingerprint(paragraphs[paragraphIndex]) != fingerprint ||
        !paragraphs[paragraphIndex].contains(quote)) {
      return null;
    }
    return index;
  }

  Future<void> saveAnswer(AppController controller, String answer) async {
    final index = resolve(controller.book(bookId));
    if (index == null) throw StateError('原文或书源已变化，未保存。');
    final now = DateTime.now();
    await controller.addBookmark(
      Bookmark(
        id: 'answer-${now.microsecondsSinceEpoch}',
        bookId: bookId,
        chapterIndex: index,
        paragraphIndex: paragraphIndex,
        chapterId: chapterId,
        sourceId: sourceId,
        paragraphFingerprint: fingerprint,
        quote: quote,
        note: answer,
        createdAt: now,
      ),
    );
  }
}

/// A read-only union of legacy bookmarks and anchored highlights. Both remain
/// in their original stores; projecting a mark never creates a second record.
final class LocalNoteEntry {
  const LocalNoteEntry(
    this.note,
    this.bookTitle,
    this.chapterTitle, {
    required this.canLocate,
    this.mark,
  });

  /// Resolves a stored bookmark against current raw text without changing it.
  /// Only legacy bookmarks with no identity fields may rely on position and quote.
  factory LocalNoteEntry.forBookmark(Bookmark note, Book? current) {
    final book = current?.id == note.bookId ? current : null;
    final legacy =
        note.chapterId == null &&
        note.sourceId == null &&
        note.paragraphFingerprint == null;
    final index = legacy
        ? note.chapterIndex
        : book?.chapters.indexWhere((c) => c.id == note.chapterId) ?? -1;
    final chapter = book != null && index >= 0 && index < book.chapters.length
        ? book.chapters[index]
        : null;
    final raw =
        chapter != null &&
            note.paragraphIndex >= 0 &&
            note.paragraphIndex < chapter.paragraphs.length
        ? chapter.paragraphs[note.paragraphIndex]
        : null;
    final valid =
        raw != null &&
        note.quote.isNotEmpty &&
        raw.contains(note.quote) &&
        (legacy ||
            (book?.sourceId == note.sourceId &&
                ReaderMark.fingerprint(raw) == note.paragraphFingerprint));
    return LocalNoteEntry(
      valid && index != note.chapterIndex
          ? note.copyWithPosition(
              chapterIndex: index,
              paragraphIndex: note.paragraphIndex,
            )
          : note,
      book?.title ?? '已移除的书籍',
      valid ? chapter!.title : '无法定位原文',
      canLocate: valid,
    );
  }

  final Bookmark note;
  final String bookTitle, chapterTitle;
  final bool canLocate;
  final ReaderMark? mark;

  bool matches(String query) => [
    bookTitle,
    chapterTitle,
    note.quote,
    note.note,
  ].any((field) => field.toLowerCase().contains(query.trim().toLowerCase()));

  Future<void> delete(AppController controller) => mark == null
      ? controller.deleteBookmark(note.id)
      : controller.deleteReaderMark(mark!.id);
}

List<LocalNoteEntry> localReadingNotes(
  AppController controller, {
  String? bookId,
}) {
  final result = <LocalNoteEntry>[];
  for (final note in controller.bookmarks) {
    if (bookId != null && note.bookId != bookId) continue;
    result.add(LocalNoteEntry.forBookmark(note, controller.book(note.bookId)));
  }
  for (final book in controller.books) {
    if (bookId != null && book.id != bookId) continue;
    for (final mark in controller.readerMarks(book.id)) {
      final loc = controller.readerMarkLocation(mark);
      result.add(
        LocalNoteEntry(
          Bookmark(
            id: mark.id,
            bookId: book.id,
            sourceId: mark.sourceId,
            chapterId: mark.chapterId,
            paragraphFingerprint: mark.paragraphFingerprint,
            chapterIndex: loc?.chapterIndex ?? -1,
            paragraphIndex: mark.paragraphIndex,
            note: mark.note,
            quote: mark.selectedText ?? loc?.paragraph ?? '（本机没有可核对的原文）',
            createdAt: mark.createdAt,
          ),
          book.title,
          loc?.chapterTitle ?? '无法定位原文',
          canLocate: loc != null,
          mark: mark,
        ),
      );
    }
  }
  return result..sort((a, b) => b.note.createdAt.compareTo(a.note.createdAt));
}
