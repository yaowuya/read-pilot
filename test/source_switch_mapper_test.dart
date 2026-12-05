import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/change_source_settings.dart';
import 'package:read_pilot/domain/source_switch.dart';

Book _book({
  required String id,
  required String sourceId,
  required String sourceLabel,
  required List<Chapter> chapters,
  ReadingPosition position = const ReadingPosition(),
  String? coverUrl,
}) => Book(
  id: id,
  title: '测试书',
  author: '测试作者',
  description: '简介',
  category: '文学',
  coverStyle: 1,
  sourceLabel: sourceLabel,
  sourceId: sourceId,
  url: '$sourceId/book',
  coverUrl: coverUrl,
  chapters: chapters,
  position: position,
  addedAt: DateTime.utc(2026, 1, 1),
  lastOpenedAt: DateTime.utc(2026, 2, 1),
);

Chapter _chapter(
  String id,
  String title, [
  List<String> paragraphs = const [],
  bool volume = false,
]) => Chapter(
  id: id,
  title: title,
  url: 'https://chapter.example/$id',
  paragraphs: paragraphs,
  volume: volume,
);

void main() {
  test(
    'maps normalized chapter and paragraph text while preserving identity',
    () {
      final current = _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        position: const ReadingPosition(chapterIndex: 1, paragraphIndex: 1),
        coverUrl: 'https://old.example/cover.jpg',
        chapters: [
          _chapter('old-9', '第 9 章 前奏', ['前奏']),
          _chapter('old-10', '第 10 章 归来', ['旧段', '目标段落', '尾段']),
        ],
      );
      final replacement = _book(
        id: 'search-result',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: [
          _chapter('new-10', '第十章 归来', ['新段', '目标段落', '新尾段']),
          _chapter('new-11', '第十一章 继续'),
        ],
      );
      final bookmarks = [
        Bookmark(
          id: 'bookmark-1',
          bookId: current.id,
          chapterIndex: 1,
          paragraphIndex: 1,
          quote: '目标段落',
          note: '保留',
          createdAt: DateTime.utc(2026, 2, 2),
        ),
      ];

      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: replacement,
        bookmarks: bookmarks,
      );

      expect(plan.book.id, current.id);
      expect(plan.book.sourceId, 'https://new.example');
      expect(plan.book.sourceLabel, '新源');
      expect(plan.book.coverUrl, 'https://old.example/cover.jpg');
      expect(plan.book.position.chapterIndex, 0);
      expect(plan.book.position.paragraphIndex, 1);
      expect(plan.book.addedAt, current.addedAt);
      expect(plan.book.lastOpenedAt, current.lastOpenedAt);
      expect(plan.bookmarks.single.id, 'bookmark-1');
      expect(plan.bookmarks.single.bookId, current.id);
      expect(plan.bookmarks.single.chapterIndex, 0);
      expect(plan.bookmarks.single.paragraphIndex, 1);
    },
  );

  for (final scenario in [
    (
      name: 'duplicate suffixes retain distinct numbered chapters',
      currentTitles: ['第一章 开始', '第二章 无题', '第三章 无题'],
      replacementTitles: ['第一章 开始', '第二章 无题', '第三章 无题'],
      oldPosition: 2,
      oldBookmark: 2,
      newPosition: 2,
      newBookmark: 2,
    ),
    (
      name: 'full numbered titles follow catalog insertion and reordering',
      currentTitles: ['第一章 开始', '第二章 无题', '第三章 无题'],
      replacementTitles: ['第三章 无题', '新增序言', '第一章 开始', '第二章 无题'],
      oldPosition: 2,
      oldBookmark: 1,
      newPosition: 0,
      newBookmark: 3,
    ),
    (
      name: 'ambiguous full titles and suffixes fall back to clamped indexes',
      currentTitles: ['第一章 无题', '第二章 无题', '第三章 无题', '第四章 无题', '第五章 无题'],
      replacementTitles: ['第一章 无题', '第五章 无题', '第五章 无题'],
      oldPosition: 4,
      oldBookmark: 1,
      newPosition: 2,
      newBookmark: 1,
    ),
    (
      name: 'unique number-only titles follow reordered chapters',
      currentTitles: ['第九章', '第十章'],
      replacementTitles: ['第十章', '第九章'],
      oldPosition: 1,
      oldBookmark: 0,
      newPosition: 0,
      newBookmark: 1,
    ),
  ]) {
    test(scenario.name, () {
      final current = _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        position: ReadingPosition(
          chapterIndex: scenario.oldPosition,
          paragraphIndex: 1,
        ),
        chapters: [
          for (var index = 0; index < scenario.currentTitles.length; index++)
            _chapter('old-$index', scenario.currentTitles[index], [
              '首段',
              '目标段落',
            ]),
        ],
      );
      final replacement = _book(
        id: 'replacement',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: [
          for (
            var index = 0;
            index < scenario.replacementTitles.length;
            index++
          )
            _chapter('new-$index', scenario.replacementTitles[index], [
              '首段',
              '目标段落',
            ]),
        ],
      );
      final bookmark = Bookmark(
        id: 'mapped-note',
        bookId: current.id,
        chapterIndex: scenario.oldBookmark,
        paragraphIndex: 1,
        quote: '目标段落',
        note: '保留',
        createdAt: DateTime.utc(2026),
      );

      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: replacement,
        bookmarks: [bookmark],
      );

      expect(plan.book.position.chapterIndex, scenario.newPosition);
      expect(plan.book.position.paragraphIndex, 1);
      expect(plan.bookmarks.single.chapterIndex, scenario.newBookmark);
      expect(plan.bookmarks.single.paragraphIndex, 1);
    });
  }

  test('falls back to a clamped chapter and paragraph index', () {
    final current = _book(
      id: 'shelf-book',
      sourceId: 'https://old.example',
      sourceLabel: '旧源',
      position: const ReadingPosition(chapterIndex: 4, paragraphIndex: 9),
      chapters: List.generate(
        5,
        (index) => _chapter('old-$index', '旧章节 $index', ['旧正文']),
      ),
    );
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      chapters: [
        _chapter('new-0', '完全不同', ['一', '二']),
        _chapter('new-1', '仍然不同', ['三']),
      ],
    );

    final plan = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: const [],
    );

    expect(plan.book.position.chapterIndex, 1);
    expect(plan.book.position.paragraphIndex, 0);
  });

  test('number-only chapter titles use the neighboring index fallback', () {
    final current = _book(
      id: 'shelf-book',
      sourceId: 'https://old.example',
      sourceLabel: '旧源',
      position: const ReadingPosition(chapterIndex: 1),
      chapters: [
        _chapter('old-1', '第 98 章', ['一']),
        _chapter('old-2', '第 99 章', ['二']),
      ],
    );
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      chapters: [
        _chapter('new-1', '第一章', ['一']),
        _chapter('new-2', '第二章', ['二']),
      ],
    );

    final plan = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: const [],
    );

    expect(plan.book.position.chapterIndex, 1);
  });

  test(
    'repeated paragraph text keeps progress and notes near their original index',
    () {
      final paragraphs = ['开头', '重复句', '过渡', '重复句'];
      final current = _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        position: const ReadingPosition(paragraphIndex: 3),
        chapters: [_chapter('old', '第一章', paragraphs)],
      );
      final replacement = _book(
        id: 'replacement',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: [_chapter('new', '第一章', paragraphs)],
      );
      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: replacement,
        bookmarks: [
          Bookmark(
            id: 'repeat-note',
            bookId: current.id,
            chapterIndex: 0,
            paragraphIndex: 3,
            quote: '重复句',
            note: '',
            createdAt: DateTime.utc(2026),
          ),
        ],
      );
      expect(plan.book.position.paragraphIndex, 3);
      expect(plan.bookmarks.single.paragraphIndex, 3);
    },
  );

  test(
    'ambiguous quote fragments do not select the first containing paragraph',
    () {
      final paragraphs = ['开头', '他说重复句', '过渡', '又说重复句'];
      final current = _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        position: const ReadingPosition(paragraphIndex: 3),
        chapters: [_chapter('old', '第一章', paragraphs)],
      );
      final replacement = _book(
        id: 'replacement',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: [_chapter('new', '第一章', paragraphs)],
      );
      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: replacement,
        bookmarks: [
          Bookmark(
            id: 'partial-note',
            bookId: current.id,
            chapterIndex: 0,
            paragraphIndex: 3,
            quote: '重复句',
            note: '',
            createdAt: DateTime.utc(2026),
          ),
        ],
      );
      expect(plan.bookmarks.single.paragraphIndex, 3);
    },
  );

  test('nearby chapter number beats a distant unique title suffix', () {
    final current = _book(
      id: 'shelf-book',
      sourceId: 'https://old.example',
      sourceLabel: '旧源',
      position: const ReadingPosition(chapterIndex: 8),
      chapters: [
        for (var index = 0; index < 8; index++)
          _chapter('old-$index', '第${213 + index}章 过场'),
        _chapter('old-8', '第221章 不拘一格'),
        _chapter('old-9', '第222章 收束'),
      ],
    );
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      chapters: [
        _chapter('decoy', '第1章 不拘一格'),
        for (var index = 0; index < 10; index++)
          _chapter('pad-$index', '第${index + 1}章 垫章'),
        _chapter('target', '第221章 别名'),
        _chapter('after', '第222章 收束'),
      ],
    );

    final plan = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: const [],
    );

    expect(plan.book.position.chapterIndex, 11);
  });

  test('dissimilar nearby titles keep the old chapter index', () {
    final current = _book(
      id: 'shelf-book',
      sourceId: 'https://old.example',
      sourceLabel: '旧源',
      position: const ReadingPosition(chapterIndex: 2),
      chapters: [
        _chapter('old-0', '第1章 甲'),
        _chapter('old-1', '第2章 乙'),
        _chapter('old-2', '第3章 丙'),
      ],
    );
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      chapters: [
        _chapter('new-0', '序'),
        _chapter('new-1', '楔子'),
        _chapter('new-2', '后记'),
        _chapter('new-3', '附录'),
      ],
    );

    final plan = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: const [],
    );

    expect(plan.book.position.chapterIndex, 2);
  });

  test('owns immutable copies of replacement chapters and bookmarks', () {
    final chapters = [
      _chapter('new', '第一章', ['正文']),
    ];
    final bookmarks = <Bookmark>[];
    final plan = const SourceSwitchMapper().plan(
      current: _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        chapters: [
          _chapter('old', '第一章', ['旧正文']),
        ],
      ),
      replacement: _book(
        id: 'replacement',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: chapters,
      ),
      bookmarks: bookmarks,
    );

    chapters.clear();
    bookmarks.add(
      Bookmark(
        id: 'late',
        bookId: 'shelf-book',
        chapterIndex: 0,
        paragraphIndex: 0,
        quote: '',
        note: '',
        createdAt: DateTime.utc(2026),
      ),
    );
    expect(plan.book.chapters, hasLength(1));
    expect(plan.bookmarks, isEmpty);
    expect(() => plan.bookmarks.add(bookmarks.single), throwsUnsupportedError);
  });

  test('migration keeps the old fields and can drop cached chapter text', () {
    final current = _book(
      id: 'shelf-book',
      sourceId: 'https://old.example',
      sourceLabel: '旧源',
      coverUrl: 'https://old.example/cover',
      chapters: [
        _chapter('old', '第一章', ['旧正文']),
      ],
    ).copyWith(author: '旧作者', description: '旧简介', category: '旧类');
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      coverUrl: 'https://new.example/cover',
      chapters: [
        _chapter('new', '第一章', ['新正文']),
      ],
    ).copyWith(author: '新作者', description: '新简介', category: '新类');
    final planned = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: const [],
    );

    final kept = const SourceSwitchMapper().applyMigration(
      planned,
      previous: current,
      settings: const ChangeSourceSettings(),
    );
    expect(kept.book.author, '旧作者');
    expect(kept.book.description, '旧简介');
    expect(kept.book.category, '旧类');
    expect(kept.book.coverUrl, 'https://old.example/cover');
    expect(kept.book.chapters.single.paragraphs, ['新正文']);

    final cleared = const SourceSwitchMapper().applyMigration(
      planned,
      previous: current,
      settings: const ChangeSourceSettings(
        migrateAuthor: false,
        migrateCover: false,
        migrateReadingProgress: false,
        deleteCachedChapters: true,
      ),
    );
    expect(cleared.book.author, '新作者');
    expect(cleared.book.coverUrl, 'https://new.example/cover');
    expect(cleared.book.position.chapterIndex, 0);
    expect(cleared.book.chapters.single.paragraphs, isEmpty);
    expect(cleared.book.chapters.single.paragraphCount, 1);
  });

  test(
    'a trailing unlinked volume falls back to the last readable chapter',
    () {
      final current = _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        position: const ReadingPosition(chapterIndex: 1),
        chapters: [_chapter('old-0', '第一章'), _chapter('old-1', '第二卷')],
      );
      final replacement = _book(
        id: 'replacement',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: [
          _chapter('new-0', '第一章'),
          Chapter(id: 'heading', title: '第二卷', volume: true),
        ],
      );
      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: replacement,
        bookmarks: const [],
      );

      expect(plan.book.position.chapterIndex, 0);
    },
  );

  test(
    'switching before a catalog is loaded starts at the first readable row',
    () {
      final current = _book(
        id: 'shelf-book',
        sourceId: 'https://old.example',
        sourceLabel: '旧源',
        chapters: [],
      );
      final replacement = _book(
        id: 'replacement',
        sourceId: 'https://new.example',
        sourceLabel: '新源',
        chapters: [
          Chapter(id: 'heading', title: '第一卷', volume: true),
          _chapter('new-0', '第一章'),
        ],
      );
      final plan = const SourceSwitchMapper().plan(
        current: current,
        replacement: replacement,
        bookmarks: const [],
      );

      expect(plan.book.position.chapterIndex, 1);
    },
  );

  test('a catalog of only unlinked volumes is not a switch target', () {
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      chapters: [Chapter(id: 'heading', title: '第一卷', volume: true)],
    );

    expect(
      () => const SourceSwitchMapper().plan(
        current: _book(
          id: 'shelf-book',
          sourceId: 'https://old.example',
          sourceLabel: '旧源',
          chapters: [_chapter('old-0', '第一章')],
        ),
        replacement: replacement,
        bookmarks: const [],
      ),
      throwsArgumentError,
    );
  });

  test('a mapped volume row moves to the following chapter', () {
    final current = _book(
      id: 'shelf-book',
      sourceId: 'https://old.example',
      sourceLabel: '旧源',
      position: const ReadingPosition(chapterIndex: 0),
      chapters: [
        _chapter('old-0', '第一章', ['正文']),
      ],
    );
    final replacement = _book(
      id: 'replacement',
      sourceId: 'https://new.example',
      sourceLabel: '新源',
      chapters: [
        _chapter('new-0', '第一章', const [], true),
        _chapter('new-1', '第一章 正文', ['下一段']),
      ],
    );

    final plan = const SourceSwitchMapper().plan(
      current: current,
      replacement: replacement,
      bookmarks: const [],
    );

    expect(plan.book.position.chapterIndex, 1);
  });
}
