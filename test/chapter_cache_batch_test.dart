import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_io.dart';

class _BatchEngine extends SourceEngine {
  final requests = <String>[];
  final catalogs = <String>[];
  final failures = <String>{};
  Completer<Chapter>? heldFirst;
  Completer<void>? started;

  @override
  Future<Book> loadBook(
    BookSource source,
    Book result, {
    Future<void>? abortTrigger,
  }) async {
    catalogs.add(source.id);
    return result;
  }

  @override
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) {
    requests.add(chapter.id);
    if (failures.contains(chapter.id)) {
      return Future.error(const SourceException('章节暂时不可用'));
    }
    if (requests.length == 1 && heldFirst != null) {
      started?.complete();
      return heldFirst!.future;
    }
    return Future.value(chapter.withParagraphs(['正文 ${chapter.id}']));
  }
}

Book _remoteBook({
  String id = 'cache-batch',
  String sourceId = 'https://source.example',
  int chapterCount = 7,
}) => Book(
  id: id,
  title: '测试书',
  author: '作者',
  description: '',
  category: '文学',
  coverStyle: 0,
  sourceLabel: '已授权书源',
  sourceId: sourceId,
  url: '$sourceId/book',
  addedAt: DateTime.utc(2026),
  chapters: [
    for (var index = 0; index < chapterCount; index++)
      Chapter(
        id: 'chapter-$index',
        title: '第${index + 1}章',
        url: '$sourceId/chapter/$index',
        paragraphs: index == 1 ? const ['已缓存'] : const [],
      ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String dbPath;
  late Database database;
  late AppController controller;
  late _BatchEngine engine;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('chapter-batch-');
    dbPath = '${directory.path}/shelf.db';
    database = await databaseFactoryIo.openDatabase(dbPath);
    engine = _BatchEngine();
    controller = AppController(AppRepository(database), engine);
    await controller.initialize();
    await controller.importSources(
      jsonEncode({
        'bookSourceUrl': 'https://source.example',
        'bookSourceName': '已授权书源',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {
          'bookList': '@CSS:.book',
          'name': '@CSS:a@text',
          'bookUrl': '@CSS:a@href',
        },
        'ruleToc': {
          'chapterList': '@CSS:a',
          'chapterName': '@text',
          'chapterUrl': '@href',
        },
        'ruleContent': {'content': '@CSS:article@html'},
      }),
    );
    await controller.addBook(_remoteBook());
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
    await directory.delete(recursive: true);
  });

  test(
    'reading window warms ten fixed neighbors, shares reads and survives reopen',
    () async {
      const bookId = 'long-book';
      await controller.addBook(_remoteBook(id: bookId, chapterCount: 20));
      engine
        ..heldFirst = Completer<Chapter>()
        ..started = Completer<void>();

      Future<void> warm() =>
          controller.prefetchReadingWindow(bookId, 2, isActive: () => true);
      final warming = warm();
      await engine.started!.future;
      final duplicate = warm();
      final reading = controller.chapter(bookId, 3);
      expect(engine.requests, [
        'chapter-3',
      ]); // Nothing else queued in transport.
      final chapter = controller.book(bookId)!.chapters[3];
      await controller.savePosition(
        bookId,
        const ReadingPosition(chapterIndex: 8),
      );
      engine.heldFirst!.complete(chapter.withParagraphs(['预取正文']));
      expect((await reading).paragraphs, ['预取正文']);
      await Future.wait([warming, duplicate]);
      await warm();

      // Chapter 1 already occupies its slot; do not crawl to chapter 12.
      expect(engine.requests, [
        for (var n in [3, 4, 5, 6, 7, 8, 9, 10, 11]) 'chapter-$n',
      ]);
      final saved = controller.book(bookId)!;
      expect(saved.cachedChapters, 10);
      expect(saved.chapters[2].isCached, isFalse); // No request for current.
      expect(saved.chapters[12].isCached, isFalse);

      // Close and reopen the actual database, then read offline.
      controller.dispose();
      await database.close();
      database = await databaseFactoryIo.openDatabase(dbPath);
      engine = _BatchEngine();
      controller = AppController(AppRepository(database), engine);
      await controller.initialize();
      final restored = controller.book(bookId)!;
      expect(
        restored.chapters.map((item) => item.id),
        saved.chapters.map((item) => item.id),
      );
      expect(restored.cachedChapters, 10);
      expect(restored.position.chapterIndex, 8);
      expect((await controller.chapter(bookId, 3)).paragraphs, ['预取正文']);
      expect(engine.requests, isEmpty);
      expect(engine.catalogs, isEmpty);
    },
  );

  for (final (current, expected) in [
    (0, [2, 3, 4, 5, 6, 7, 8, 9, 10]), // Chapter 1 already cached.
    (5, [6, 4, 7, 8, 9, 10, 11, 12, 13, 14]),
    (14, [15, 13, 12, 11, 10, 9, 8, 7, 6, 5]),
    (15, [14, 13, 12, 11, 10, 9, 8, 7, 6, 5]),
  ]) {
    test(
      'chapter $current in a 16-chapter TOC gets only its ten neighbors',
      () async {
        const bookId = 'edge-book';
        await controller.addBook(_remoteBook(id: bookId, chapterCount: 16));
        await controller.prefetchReadingWindow(
          bookId,
          current,
          isActive: () => true,
        );
        expect(engine.requests, [for (final n in expected) 'chapter-$n']);
        final stored = (await controller.repository.books()).singleWhere(
          (b) => b.id == bookId,
        );
        expect(stored.cachedChapters, expected.length + 1);
        expect(stored.chapters[current].isCached, isFalse);
      },
    );
  }

  test(
    'an inactive window never starts; leaving stops queued work but not a foreground jump',
    () async {
      const bookId = 'cache-batch';
      var active = false;
      Future<void> warm() =>
          controller.prefetchReadingWindow(bookId, 1, isActive: () => active);
      await warm();
      expect(engine.requests, isEmpty);
      active = true;
      engine
        ..heldFirst = Completer<Chapter>()
        ..started = Completer<void>();
      final warming = warm();
      await engine.started!.future;
      expect(engine.requests, ['chapter-2']);
      active = false;
      // A jump starts its own download before the (now obsolete) window settles.
      final jumping = controller.chapter(bookId, 6);
      expect(engine.requests, ['chapter-2', 'chapter-6']);
      expect((await jumping).paragraphs, ['正文 chapter-6']);
      final shared = controller.chapter(bookId, 2);
      engine.heldFirst!.complete(
        _remoteBook().chapters[2].withParagraphs(['共享正文']),
      );
      expect((await shared).paragraphs, ['共享正文']);
      await warming;
      expect(engine.requests, ['chapter-2', 'chapter-6']);
      final stored = (await controller.repository.books()).singleWhere(
        (b) => b.id == bookId,
      );
      expect(stored.cachedChapters, 3);
    },
  );

  test(
    'switching source while warming never fills replacement TOC with old text',
    () async {
      const bookId = 'cache-batch';
      const newSource = 'https://other.example';
      final rules = controller.sources
          .singleWhere((s) => s.id == 'https://source.example')
          .toJson();
      await controller.importSources(
        jsonEncode({...rules, 'bookSourceUrl': newSource}),
      );
      engine
        ..heldFirst = Completer<Chapter>()
        ..started = Completer<void>();
      final warming = controller.prefetchReadingWindow(
        bookId,
        1,
        isActive: () => true,
      );
      await engine.started!.future;
      // TOC IDs intentionally match between the old and the new source.
      await controller.switchBookSource(
        bookId,
        _remoteBook(id: 'candidate', sourceId: newSource),
      );
      engine.heldFirst!.complete(
        _remoteBook().chapters[2].withParagraphs(['旧源正文']),
      );
      await warming;
      expect(engine.requests, [
        'chapter-2',
        'chapter-0',
      ]); // Only the switch target was fetched.
      final stored = (await controller.repository.books()).singleWhere(
        (b) => b.id == bookId,
      );
      expect(stored.sourceId, newSource);
      expect(stored.chapters[2].isCached, isFalse);
      expect(stored.cachedChapters, 2);
      expect(stored.position.chapterIndex, 0);
    },
  );

  test(
    'deleting and re-adding the same book cannot publish an old window into it',
    () async {
      const bookId = 'cache-batch';
      engine
        ..heldFirst = Completer<Chapter>()
        ..started = Completer<void>();
      final warming = controller.prefetchReadingWindow(
        bookId,
        1,
        isActive: () => true,
      );
      await engine.started!.future;
      await controller.removeBook(bookId);
      await controller.addBook(_remoteBook());
      final freshRead = controller.chapter(bookId, 2);
      engine.heldFirst!.complete(
        _remoteBook().chapters[2].withParagraphs(['已删除的旧正文']),
      );
      await warming;
      expect((await freshRead).paragraphs, ['正文 chapter-2']);
      expect(engine.requests, ['chapter-2', 'chapter-2']);
      final stored = (await controller.repository.books()).singleWhere(
        (b) => b.id == bookId,
      );
      expect(stored.cachedChapters, 2);
      expect(stored.chapters[2].paragraphs, ['正文 chapter-2']);
    },
  );

  for (final action in ['disable', 'delete', 'edit']) {
    test(
      'source $action while warming stops the window and rejects the stale write',
      () async {
        const bookId = 'cache-batch';
        final source = controller.sources.singleWhere(
          (s) => s.id == 'https://source.example',
        );
        engine
          ..heldFirst = Completer<Chapter>()
          ..started = Completer<void>();
        Future<void> warm() =>
            controller.prefetchReadingWindow(bookId, 1, isActive: () => true);
        final warming = warm();
        await engine.started!.future;
        switch (action) {
          case 'disable':
            await controller.setSourceEnabled(source, false);
          case 'delete':
            await controller.deleteSource(source.id);
          case 'edit':
            await controller.updateSource(
              source.withFields({
                'ruleContent': {'content': '@CSS:p@text'},
              }),
            );
        }
        engine.heldFirst!.complete(
          _remoteBook().chapters[2].withParagraphs(['旧书源正文']),
        );
        await warming;
        if (action != 'edit') {
          // Even a new window must not fetch a disabled or removed source.
          await warm();
        }
        expect(engine.requests, ['chapter-2']);
        final saved = (await controller.repository.books()).singleWhere(
          (b) => b.id == bookId,
        );
        expect(saved.cachedChapters, 1);
        expect(saved.chapters[2].isCached, isFalse);
      },
    );
  }

  test(
    'a failed neighbor does not stop the window or a later explicit retry',
    () async {
      const bookId = 'cache-batch';
      engine.failures.add('chapter-2');
      await controller.prefetchReadingWindow(bookId, 1, isActive: () => true);
      final saved = (await controller.repository.books()).singleWhere(
        (b) => b.id == bookId,
      );
      expect(saved.chapters[2].isCached, isFalse);
      expect(saved.cachedChapters, 6);
      expect(engine.requests, [
        'chapter-2',
        'chapter-0',
        'chapter-3',
        'chapter-4',
        'chapter-5',
        'chapter-6',
      ]);

      engine.failures.clear();
      expect((await controller.chapter(bookId, 2)).isCached, isTrue);
      expect(engine.requests.where((id) => id == 'chapter-2'), hasLength(2));
    },
  );

  test(
    'downloads only five selected chapters serially and preserves progress',
    () async {
      final progress = <int>[];
      final result = await controller.cacheChapterRange(
        'cache-batch',
        startIndex: 0,
        count: 5,
        onProgress: (completed, total) {
          expect(total, 5);
          progress.add(completed);
        },
      );

      expect(result.requested, 5);
      expect(result.completed, 5);
      expect(result.downloaded, 4);
      expect(result.skippedCached, 1);
      expect(result.failedIndices, isEmpty);
      expect(result.cancelled, isFalse);
      expect(progress, [1, 2, 3, 4, 5]);
      expect(engine.requests, [
        'chapter-0',
        'chapter-2',
        'chapter-3',
        'chapter-4',
      ]);
      final saved = (await controller.repository.books()).firstWhere(
        (item) => item.id == 'cache-batch',
      );
      expect(
        saved.chapters.take(5).every((chapter) => chapter.isCached),
        isTrue,
      );
      expect(saved.chapters[5].isCached, isFalse);
      expect(saved.position.chapterIndex, 0);
      expect(saved.position.paragraphIndex, 0);
    },
  );

  test(
    'failed chapters remain uncached while later chapters continue',
    () async {
      engine.failures.add('chapter-2');
      final result = await controller.cacheChapterRange(
        'cache-batch',
        startIndex: 1,
        count: 3,
      );
      expect(result.completed, 3);
      expect(result.downloaded, 1);
      expect(result.skippedCached, 1);
      expect(result.failedIndices, [2]);
      expect(result.cancelled, isFalse);
      expect(engine.requests, ['chapter-2', 'chapter-3']);
      final stored = controller.book('cache-batch')!;
      expect(stored.chapters[2].isCached, isFalse);
      expect(stored.chapters[3].isCached, isTrue);
    },
  );

  test('a batch can cover more than five chapters', () async {
    final result = await controller.cacheChapterRange(
      'cache-batch',
      startIndex: 0,
      count: 6,
    );
    expect(result.requested, 6);
    expect(result.completed, 6);
    expect(result.downloaded, 5);
    expect(result.skippedCached, 1);
    expect(engine.requests, [
      'chapter-0',
      'chapter-2',
      'chapter-3',
      'chapter-4',
      'chapter-5',
    ]);
  });

  for (final change in ['book re-add', 'source edit']) {
    test(
      'batch waiting for Wi-Fi rejects $change before downloading',
      () async {
        const channel = MethodChannel(
          'dev.readpilot.read_pilot/download_network',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final probing = Completer<void>();
        final wifi = Completer<bool>();
        messenger.setMockMethodCallHandler(channel, (call) {
          expect(call.method, 'activeWifi');
          if (!probing.isCompleted) probing.complete();
          return wifi.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await controller.updateSettings(
          controller.settings.copyWith(wifiOnlyDownloads: true),
        );
        const bookId = 'cache-batch';
        final progress = <int>[];
        final batch = controller.cacheChapterRange(
          bookId,
          startIndex: 2,
          count: 2,
          onProgress: (done, _) => progress.add(done),
        );
        await probing.future;
        if (change == 'book re-add') {
          await controller.removeBook(bookId);
          await controller.addBook(_remoteBook()); // Same source, URL and TOC.
        } else {
          final source = controller.sources.singleWhere(
            (s) => s.id == 'https://source.example',
          );
          await controller.updateSource(
            source.withFields({
              'ruleContent': {'content': '@CSS:p@text'},
            }),
          );
        }
        wifi.complete(true);
        await expectLater(batch, throwsA(isA<SourceException>()));
        expect(engine.requests, isEmpty);
        expect(progress, isEmpty);
        expect(controller.book(bookId)!.cachedChapters, 1);
        final stored = (await controller.repository.books()).singleWhere(
          (b) => b.id == bookId,
        );
        expect(stored.cachedChapters, 1);
      },
    );
  }

  test('invalid ranges reject before starting any chapter request', () async {
    for (final (start, count) in [(0, 0), (0, 8), (6, 2), (-1, 1)]) {
      await expectLater(
        controller.cacheChapterRange(
          'cache-batch',
          startIndex: start,
          count: count,
        ),
        throwsArgumentError,
      );
    }
    expect(engine.requests, isEmpty);
  });

  test('stop never starts another chapter after the current request', () async {
    final abort = Completer<void>();
    engine.heldFirst = Completer<Chapter>();
    engine.started = Completer<void>();
    final work = controller.cacheChapterRange(
      'cache-batch',
      startIndex: 0,
      count: 5,
      abortTrigger: abort.future,
    );
    await engine.started!.future;
    abort.complete();
    engine.heldFirst!.complete(
      _remoteBook().chapters.first.withParagraphs(['首章已缓存']),
    );
    final result = await work;
    expect(result.completed, 1);
    expect(result.downloaded, 1);
    expect(result.cancelled, isTrue);
    expect(engine.requests, ['chapter-0']);
  });

  test('already stopped batch starts no chapter request', () async {
    final abort = Completer<void>()..complete();
    final result = await controller.cacheChapterRange(
      'cache-batch',
      startIndex: 0,
      count: 1,
      abortTrigger: abort.future,
    );

    expect(result.cancelled, isTrue);
    expect(result.completed, 0);
    expect(engine.requests, isEmpty);
    expect(controller.book('cache-batch')!.chapters.first.isCached, isFalse);
  });

  test('stop from progress callback prevents the next request', () async {
    final abort = Completer<void>();
    final result = await controller.cacheChapterRange(
      'cache-batch',
      startIndex: 0,
      count: 3,
      abortTrigger: abort.future,
      onProgress: (completed, _) {
        if (completed == 1) abort.complete();
      },
    );

    expect(result.cancelled, isTrue);
    expect(result.completed, 1);
    expect(engine.requests, ['chapter-0']);
  });

  test(
    'deleting the book mid-download cannot revive it or continue the queue',
    () async {
      engine.heldFirst = Completer<Chapter>();
      engine.started = Completer<void>();
      final work = controller.cacheChapterRange(
        'cache-batch',
        startIndex: 0,
        count: 5,
      );
      await engine.started!.future;
      await controller.removeBook('cache-batch');
      engine.heldFirst!.complete(
        _remoteBook().chapters.first.withParagraphs(['过期正文']),
      );
      await expectLater(work, throwsA(isA<SourceException>()));
      expect(engine.requests, ['chapter-0']);
      expect(
        (await controller.repository.books()).any(
          (book) => book.id == 'cache-batch',
        ),
        isFalse,
      );
    },
  );
}
