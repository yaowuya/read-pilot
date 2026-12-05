import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

class _SlowFirstNeighbor extends SourceEngine {
  final requested = <String>[];
  late final release = Completer<void>();

  @override
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) async {
    requested.add(chapter.id);
    if (requested.length == 1) await release.future;
    return chapter.withParagraphs(['本章正文 ${chapter.id}']);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppController controller;
  late _SlowFirstNeighbor engine;
  const bookId = 'window-test';
  setUp(() async {
    final db = await databaseFactoryMemory.openDatabase(
      'reader-window-lifecycle',
    );
    engine = _SlowFirstNeighbor();
    controller = AppController(AppRepository(db), engine);
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await controller.initialize();
    const source = 'https://reader.example';
    await controller.importSources(
      jsonEncode({
        'bookSourceUrl': source,
        'bookSourceName': '阅读测试源',
        'searchUrl': '/?q={{key}}',
        'ruleSearch': {
          'bookList': '@CSS:a',
          'name': '@text',
          'bookUrl': '@href',
        },
        'ruleToc': {
          'chapterList': '@CSS:a',
          'chapterName': '@text',
          'chapterUrl': '@href',
        },
        'ruleContent': {'content': '@CSS:article@text'},
      }),
    );
    await controller.addBook(
      Book(
        id: bookId,
        title: '缓存窗口测试',
        author: '',
        category: '',
        description: '',
        coverStyle: 0,
        sourceLabel: '阅读测试源',
        sourceId: source,
        url: '$source/book',
        addedAt: DateTime.utc(2026),
        chapters: [
          for (int i = 0; i < 16; i++)
            Chapter(
              id: '$i',
              title: '章节 $i',
              url: '$source/$i',
              paragraphs: i == 0 ? ['当前章节'] : [],
            ),
        ],
      ),
    );
    await controller.updateSettings(
      controller.settings.copyWith(brightness: 75),
    );
  });
  testWidgets(
    'reader pauses its window, then resumes to ten neighbors without moving or blocking input',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        ReadPilotApp(controller: controller, initialRoute: '/read/$bookId'),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      expect(engine.requested, ['1']);
      final dimmer = tester.widget<ColoredBox>(
        find.byKey(const Key('reader-page-dimmer')),
      );
      expect(dimmer.color.a, closeTo(.25, .001));
      // The brightness layer must not intercept taps over the actual reader.
      await tester.tapAt(
        tester.getRect(find.byKey(const Key('reader-paged-view'))).center,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-tool-toc')), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      engine.release.complete();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(engine.requested, ['1']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(engine.requested, [for (int i = 1; i <= 10; i++) '$i']);
      final book = controller.book(bookId)!;
      expect(book.cachedChapters, 11);
      expect(book.position.chapterIndex, 0);
      expect(book.chapters[11].isCached, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
