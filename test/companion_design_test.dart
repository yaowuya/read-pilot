import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/application/local_reading_notes.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_mark.dart';
import 'package:read_pilot/domain/reader_settings.dart';
import 'package:read_pilot/services/note_export.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/components/reading_assistant_sheet.dart';
import 'package:read_pilot/ui/reader/reader_paragraph.dart';
import 'package:read_pilot/ui/screens/finish_screen.dart';
import 'package:read_pilot/ui/screens/notes_screen.dart';
import 'package:read_pilot/ui/screens/reader_screen.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const raw = 'first quoted evidence with unique words';
  Book fixture({String? source, String text = raw}) => Book(
    id: 'companion',
    title: '本地手记',
    author: '佚名',
    description: '',
    category: '',
    coverStyle: 1,
    sourceId: source,
    sourceLabel: '本机导入',
    addedAt: DateTime.utc(2025),
    chapters: [
      Chapter(
        id: 'chapter',
        title: '序章',
        paragraphs: [
          'opening',
          text,
          ...List.generate(16, (i) => 'Paragraph $i ${'word ' * 100}'),
        ],
      ),
    ],
  );
  late Database db;
  late AppController c;
  late Book book;
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'local-companion-${DateTime.now().microsecondsSinceEpoch}',
    );
    c = AppController(AppRepository(db), SourceEngine());
    await c.initialize();
    book = fixture();
    await c.addBook(book);
    await c.updateSettings(c.settings.copyWith(flow: ReaderFlow.paged));
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  test(
    'raw anchor refuses ambiguous excerpts, changed sources and changed paragraphs',
    () async {
      expect(
        LocalReadingAnchor.capture(
          fixture(text: 'echo echo'),
          0,
          1,
          selectedText: 'echo',
        ),
        isNull,
      );
      final a = LocalReadingAnchor.capture(
        book,
        0,
        1,
        selectedText: 'evidence',
      )!;
      expect(a.resolve(book), 0);
      expect(a.resolve(fixture(text: '$raw!')), isNull);
      expect(a.resolve(fixture(source: 'different')), isNull);
      await a.saveAnswer(c, '仅回顾本机摘录');
      final stored = Bookmark.fromJson(
        c.bookmarks.singleWhere((n) => n.bookId == book.id).toJson(),
      );
      expect(stored.paragraphIndex, 1);
      expect(stored.chapterId, 'chapter');
      expect(stored.paragraphFingerprint, ReaderMark.fingerprint(raw));
    },
  );

  test(
    'a queued book removal cannot leave an orphaned assistant answer',
    () async {
      final anchor = LocalReadingAnchor.capture(
        book,
        0,
        1,
        selectedText: 'evidence',
      )!;
      final removing = c.removeBook(book.id);
      final saving = anchor
          .saveAnswer(c, 'queued after removal')
          .then<Object?>((_) => null, onError: (Object error) => error);
      await removing;
      final failure = await saving;
      final persisted = await AppRepository(db).bookmarks();
      expect(persisted.where((n) => n.bookId == book.id), isEmpty);
      expect(c.bookmarks.where((n) => n.bookId == book.id), isEmpty);
      expect(failure, isA<StateError>());
    },
  );

  for (final change in [
    'source',
    'url',
    'chapter',
    'fingerprint',
    'missing paragraph',
  ]) {
    test(
      'a queued $change change prevents publishing a stale assistant answer',
      () async {
        final anchor = LocalReadingAnchor.capture(
          book,
          0,
          1,
          selectedText: 'evidence',
        )!;
        final replacement = switch (change) {
          'source' => fixture(source: 'new-source'),
          'url' => Book.fromJson({
            ...book.toJson(),
            'url': 'https://example.invalid/other-work',
          }),
          'chapter' => book.copyWith(
            chapters: [
              Chapter(
                id: 'new-chapter',
                title: '序章',
                paragraphs: book.chapters.single.paragraphs,
              ),
            ],
          ),
          'fingerprint' => fixture(text: '$raw!'), // The quote still exists.
          _ => book.copyWith(
            chapters: [
              book.chapters.single.withParagraphs(['opening']),
            ],
          ),
        };
        var published = false;
        c.addListener(() {
          published |= c.bookmarks.any((n) => n.bookId == book.id);
        });
        final replacing = c.repository.replaceBookSource(replacement, const []);
        final saving = expectLater(
          anchor.saveAnswer(c, 'never publish'),
          throwsStateError,
        );
        await replacing;
        await saving;
        expect(published, isFalse);
        expect(
          (await AppRepository(
            db,
          ).bookmarks()).where((n) => n.bookId == book.id),
          isEmpty,
        );
      },
    );
  }

  test(
    'legacy positional bookmarks still save without an original-text fingerprint',
    () async {
      final old = Bookmark.fromJson({
        'id': 'old-position',
        'bookId': book.id,
        'chapterIndex': 0,
        'paragraphIndex': 1,
        'quote': 'legacy excerpt',
        'note': '旧记录',
        'createdAt': '2025-01-01T00:00:00Z',
      });
      await c.addBookmark(old);
      final saved = (await c.repository.bookmarks()).singleWhere(
        (n) => n.id == old.id,
      );
      expect(saved.note, '旧记录');
      expect(saved.paragraphFingerprint, isNull);
      expect(saved.chapterIndex, 0);
      expect(saved.paragraphIndex, 1);
    },
  );

  test(
    'export writes reopenable UTF-8 text bytes to chosen .txt and distinguishes cancellation',
    () async {
      await LocalReadingAnchor.capture(
        book,
        0,
        1,
      )!.saveAnswer(c, '中文与 emoji 📚');
      final entries = localReadingNotes(c, bookId: book.id);
      final temp = await Directory.systemTemp.createTemp('read-pilot-test-');
      addTearDown(() => temp.delete(recursive: true));
      late File target;
      final status = await exportNotesText(
        entries,
        save: (name, bytes) async {
          expect(name, endsWith('.txt'));
          target = File('${temp.path}${Platform.pathSeparator}$name');
          await target.writeAsBytes(bytes, flush: true);
          return target.path;
        },
      );
      expect(status, contains('已导出 1 条'));
      final text = await target.readAsString(encoding: utf8);
      expect(text, contains('序章 · 第 2 段'));
      expect(text, contains('摘录：$raw'));
      expect(text, contains('想法：中文与 emoji 📚'));
      expect(
        await exportNotesText(entries, save: (_, _) async => null),
        contains('已取消'),
      );
    },
  );

  Future<void> tap(WidgetTester t, Key key) async {
    final f = find.byKey(key);
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'paged hold-and-drag selects a specific paragraph without stealing edge taps or horizontal swipes',
    (t) async {
      await t.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: ReaderScreen(controller: c, bookId: book.id),
        ),
      );
      await t.pumpAndSettle();
      final paged = find.byType(PageView);
      final pages = t.widget<PageView>(paged).controller!;
      final rect = t.getRect(paged);
      await t.tapAt(Offset(rect.right - 8, rect.center.dy));
      await t.pumpAndSettle();
      expect(pages.page, 1);
      await t.drag(paged, const Offset(350, 0));
      await t.pumpAndSettle();
      expect(pages.page, 0);
      Future<void> hold() async {
        final p = find.byWidgetPredicate(
          (w) => w is ReaderParagraph && w.text == raw,
        );
        final r = t.renderObject<RenderParagraph>(
          find.descendant(of: p, matching: find.byType(RichText)).first,
        );
        // One placeholder offset for the indent, then actual characters.
        final start = r
            .getBoxesForSelection(
              const TextSelection(baseOffset: 7, extentOffset: 8),
            )
            .first
            .toRect()
            .center;
        final end = r
            .getBoxesForSelection(
              const TextSelection(baseOffset: 16, extentOffset: 17),
            )
            .first
            .toRect()
            .center;
        final gesture = await t.startGesture(r.localToGlobal(start));
        await t.pump(const Duration(milliseconds: 650));
        await gesture.moveTo(r.localToGlobal(end));
        await t.pump();
        await gesture.up();
        await t.pumpAndSettle();
        expect(find.byKey(const Key('reader-selection-bar')), findsOneWidget);
      }

      await hold();
      await t.tap(find.byKey(const Key('reader-selected-mark')));
      await t.pumpAndSettle();
      final mark = c.readerMarks(book.id).single;
      expect(mark.selectedText, 'quoted evidence');
      expect(mark.paragraphIndex, 1);
      expect(mark.paragraphFingerprint, ReaderMark.fingerprint(raw));
      expect(find.byKey(const Key('selected-note-input')), findsNothing);
      await hold();
      await t.tap(find.byKey(const Key('reader-selected-note')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('selected-note-input')), '我的想法');
      await tap(t, const Key('selected-note-save'));
      expect(c.readerMarks(book.id).single.note, '我的想法');
      expect(pages.page, 0);
      expect(c.book(book.id)!.chapters.single.paragraphs[1], raw);
    },
  );

  testWidgets(
    'assistant uses actual local answer, persists one note and opens its paragraph',
    (t) async {
      var opened = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => ReadingAssistantSheet.forAnchor(
                    controller: c,
                    book: book,
                    chapterIndex: 0,
                    paragraphIndex: 1,
                    selectedText: 'evidence',
                    onOpenReference: () => opened++,
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('打开'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.byKey(const Key('assistant-input')));
      await t.enterText(find.byKey(const Key('assistant-input')), '后文发生了什么？');
      await tap(t, const Key('assistant-send'));
      await tap(t, const Key('assistant-save'));
      final note = c.bookmarks.singleWhere((n) => n.bookId == book.id);
      expect(note.note, contains('后文发生了什么？'));
      expect(note.note, contains('不能推断'));
      expect(note.quote, 'evidence');
      expect(note.paragraphIndex, 1);
      expect(
        t.widget<IconButton>(find.byKey(const Key('assistant-save'))).onPressed,
        isNull,
      );
      await t.ensureVisible(find.text('序章 · 第 2 段'));
      await t.tap(find.text('序章 · 第 2 段'));
      await t.pumpAndSettle();
      expect(opened, 1);
      expect(find.byType(ReadingAssistantSheet), findsNothing);
    },
  );

  testWidgets(
    'notes search, source jump and delete work across highlights and saved answers; finish honors preference',
    (t) async {
      final mark = await t.runAsync(
        () => c.addReaderMark(
          book.id,
          0,
          1,
          color: ReaderMarkColor.mint,
          selectedText: 'evidence',
          note: '独有想法',
        ),
      );
      await t.runAsync(
        () => LocalReadingAnchor.capture(book, 0, 0)!.saveAnswer(c, '保存的回答'),
      );
      Bookmark? jumped;
      await t.pumpWidget(
        MaterialApp(
          home: FinishScreen(
            controller: c,
            book: book,
            onShelf: () {},
            onOpenNote: (n) => jumped = n,
          ),
        ),
      );
      expect(find.text('2'), findsOneWidget);
      await t.runAsync(
        () => c.updateSettings(c.settings.copyWith(assistantEnabled: false)),
      );
      await t.pump();
      expect(
        t
            .widget<OutlinedButton>(find.byKey(const Key('finish-assistant')))
            .onPressed,
        isNull,
      );
      await tap(t, const Key('finish-notes'));
      expect(find.byType(NotesScreen), findsOneWidget);
      await t.enterText(find.byKey(const Key('notes-search-field')), '独有');
      await t.pump();
      expect(find.textContaining('1 条笔记'), findsOneWidget);
      await tap(t, Key('note-jump-${mark!.id}'));
      expect(jumped?.paragraphIndex, 1);
      await tap(t, Key('note-delete-${mark.id}'));
      await t.tap(find.widgetWithText(TextButton, '确认移除'));
      await t.pumpAndSettle();
      expect(c.readerMarks(book.id), isEmpty);
      expect(localReadingNotes(c, bookId: book.id).single.note.note, '保存的回答');
    },
  );
}
