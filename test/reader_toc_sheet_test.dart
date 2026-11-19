import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/reader_mark.dart';
import 'package:read_pilot/ui/components/reader_toc_sheet.dart';
import 'package:read_pilot/ui/design_icons.dart';

Book _book() => Book(
  id: 'toc-fixture',
  title: '目录测试',
  author: '测试作者',
  description: '',
  category: '测试',
  coverStyle: 0,
  sourceLabel: '本地',
  addedAt: DateTime.utc(2026),
  chapters: [
    Chapter(id: 'first', title: '第一章', paragraphs: ['甲']),
    Chapter(id: 'second', title: '第二章'),
    Chapter(id: 'third', title: '第三章', paragraphs: ['丙']),
  ],
);

Future<void> _open(
  WidgetTester tester, {
  Book? book,
  int currentChapterIndex = 1,
  bool descending = false,
  Future<void> Function(bool)? onOrderChanged,
  ValueChanged<int>? onChapterSelected,
  List<Bookmark> bookmarks = const [],
  ValueChanged<Bookmark>? onBookmarkSelected,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: ReaderTocSheet(
        book: book ?? _book(),
        currentChapterIndex: currentChapterIndex,
        descending: descending,
        onOrderChanged: onOrderChanged ?? (_) async {},
        onChapterSelected: onChapterSelected ?? (_) {},
        bookmarks: bookmarks,
        onBookmarkSelected: onBookmarkSelected,
      ),
    ),
  ),
);

List<String?> _titles(WidgetTester tester) {
  final indices = <int>[];
  for (var i = 0; i < 32; i++) {
    if (find.byKey(ValueKey('toc-chapter-$i')).evaluate().isNotEmpty) {
      indices.add(i);
    }
  }
  double top(int index) =>
      tester.getTopLeft(find.byKey(ValueKey('toc-chapter-$index'))).dy;
  indices.sort((a, b) => top(a).compareTo(top(b)));
  return [
    for (final index in indices)
      tester
          .widget<Text>(
            find.descendant(
              of: find.byKey(ValueKey('toc-chapter-$index')),
              matching: find.byWidgetPredicate(
                (widget) => widget is Text && widget.style?.fontSize == 14,
              ),
            ),
          )
          .data,
  ];
}

void _expectCurrentChapter(WidgetTester tester, int index) {
  expect(
    find.descendant(
      of: find.byKey(ValueKey('toc-chapter-$index')),
      matching: find.byIcon(DesignIcons.audioLines),
    ),
    findsOneWidget,
  );
}

void main() {
  testWidgets('opening a 10,000 chapter directory builds only visible rows', (
    tester,
  ) async {
    await _open(
      tester,
      book: _book().copyWith(
        chapters: [
          for (var index = 0; index < 10000; index++)
            Chapter(id: '$index', title: '测试第 $index 章'),
        ],
      ),
    );
    expect(find.byKey(const ValueKey('toc-chapter-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('toc-chapter-9999')), findsNothing);
    final builtRows = find.byWidgetPredicate(
      (widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('toc-chapter-'),
    );
    expect(builtRows.evaluate().length, lessThan(100));
  });

  testWidgets('descending display preserves original indices and markers', (
    tester,
  ) async {
    final book = _book();
    int? selected;
    await _open(
      tester,
      book: book,
      descending: true,
      onChapterSelected: (index) => selected = index,
    );
    expect(_titles(tester), ['第三章', '第二章', '第一章']);
    _expectCurrentChapter(tester, 1);
    expect(find.byIcon(DesignIcons.circleCheck), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('toc-chapter-2')));
    expect(selected, 2);
    expect(book.chapters.map((chapter) => chapter.id), [
      'first',
      'second',
      'third',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the directory order toggles and saves once per action', (
    tester,
  ) async {
    final saved = <bool>[];
    await _open(tester, onOrderChanged: (value) async => saved.add(value));
    final order = find.byKey(const Key('reader-toc-order'));
    expect(_titles(tester), ['第一章', '第二章', '第三章']);
    await tester.tap(order);
    await tester.pumpAndSettle();
    expect(_titles(tester), ['第三章', '第二章', '第一章']);
    await tester.tap(order);
    await tester.pumpAndSettle();
    expect(_titles(tester), ['第一章', '第二章', '第三章']);
    expect(saved, [true, false]);
  });

  testWidgets('failed order saves roll back and can be retried', (
    tester,
  ) async {
    var fail = true;
    await _open(
      tester,
      onOrderChanged: (_) async {
        if (fail) throw StateError('保存目录失败');
      },
    );
    final order = find.byKey(const Key('reader-toc-order'));
    await tester.tap(order);
    await tester.pumpAndSettle();
    expect(_titles(tester), ['第一章', '第二章', '第三章']);
    expect(find.textContaining('保存目录失败'), findsOneWidget);
    fail = false;
    await tester.tap(order);
    await tester.pumpAndSettle();
    expect(_titles(tester), ['第三章', '第二章', '第一章']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'pending saves disable actions and completion after closing is safe',
    (tester) async {
      final pending = Completer<void>();
      await _open(tester, onOrderChanged: (_) => pending.future);
      final order = find.byKey(const Key('reader-toc-order'));
      await tester.tap(order);
      await tester.pump();
      expect(tester.widget<IconButton>(order).onPressed, isNull);
      expect(
        tester.widget<InkWell>(find.byKey(const Key('toc-chapter-0'))).onTap,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
      pending.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an external order change updates the visible directory', (
    tester,
  ) async {
    await _open(tester);
    await _open(tester, descending: true);
    expect(_titles(tester), ['第三章', '第二章', '第一章']);
  });

  testWidgets('empty directories remain usable without index errors', (
    tester,
  ) async {
    await _open(tester, book: _book().copyWith(chapters: []));
    expect(find.text('还没有章节'), findsOneWidget);
    expect(
      tester.widget<InkWell>(find.byKey(const Key('toc-current'))).onTap,
      isNull,
    );
    await tester.tap(find.byKey(const Key('reader-toc-order')));
    await tester.pumpAndSettle();
    expect(find.text('还没有章节'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bookmarks show only this book and retain the paragraph anchor', (
    tester,
  ) async {
    final book = _book().copyWith(
      chapters: [
        Chapter(id: 'one', title: '章节', paragraphs: ['一', '二', '三']),
      ],
    );
    Bookmark mark(String bookId) => Bookmark(
      id: 'mark-$bookId',
      bookId: bookId,
      chapterIndex: 0,
      paragraphIndex: 2,
      quote: '三',
      note: '笔记：$bookId',
      createdAt: DateTime.utc(2026),
    );
    Bookmark? selected;
    await _open(
      tester,
      book: book,
      currentChapterIndex: 0,
      bookmarks: [mark('other'), mark(book.id)],
      onChapterSelected: (_) =>
          fail('A bookmark must not reset to the first paragraph'),
      onBookmarkSelected: (value) => selected = value,
    );
    await tester.tap(find.byKey(const Key('toc-tab-bookmarks')));
    await tester.pumpAndSettle();
    expect(find.text('笔记：other'), findsNothing);
    await tester.tap(find.text('笔记：${book.id}'));
    expect(selected?.bookId, book.id);
    expect(selected?.chapterIndex, 0);
    expect(selected?.paragraphIndex, 2);
  });

  testWidgets('bookmark rows verify chapter identity and raw text', (
    tester,
  ) async {
    final book = _book();
    Bookmark mark(String id, String? fingerprint) => Bookmark(
      id: id,
      bookId: book.id,
      chapterIndex: 0, // The chapter has moved to index 2.
      chapterId: 'third',
      paragraphIndex: 0,
      quote: '丙',
      paragraphFingerprint: fingerprint,
      note: id,
      createdAt: DateTime.utc(2026),
    );
    Bookmark? selected;
    await _open(
      tester,
      book: book,
      bookmarks: [
        mark('changed', ReaderMark.fingerprint('丙的旧原文')),
        mark('incomplete', null),
        mark('valid', ReaderMark.fingerprint('丙')),
      ],
      onBookmarkSelected: (value) => selected = value,
    );
    await tester.tap(find.byKey(const Key('toc-tab-bookmarks')));
    await tester.pumpAndSettle();
    for (final id in ['changed', 'incomplete']) {
      await tester.tap(find.text(id));
      expect(selected, isNull, reason: id);
    }
    await tester.tap(find.text('valid'));
    expect(selected?.chapterIndex, 2);
    expect(selected?.paragraphIndex, 0);
  });

  testWidgets('opens near the current chapter and searches all titles', (
    tester,
  ) async {
    int? chosen;
    await _open(
      tester,
      currentChapterIndex: 8000,
      book: _book().copyWith(
        chapters: [
          for (var index = 0; index < 10000; index++)
            Chapter(id: '$index', title: 'Chapter $index'),
        ],
      ),
      onChapterSelected: (index) => chosen = index,
    );
    final current = find.byKey(const Key('toc-chapter-8000'));
    expect(current.hitTestable(), findsOneWidget);
    _expectCurrentChapter(tester, 8000);
    expect(find.byKey(const Key('toc-chapter-0')), findsNothing);
    await tester.enterText(
      find.byKey(const Key('toc-search-field')),
      '  CHAPTER 9999 ',
    );
    await tester.pumpAndSettle();
    final result = find.byKey(const Key('toc-chapter-9999'));
    expect(result.hitTestable(), findsOneWidget);
    expect(current, findsNothing);
    await tester.tap(result);
    expect(chosen, 9999);
  });
}
