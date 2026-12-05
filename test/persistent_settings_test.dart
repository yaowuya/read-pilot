import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/local_backup_options.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart'
    show Database, databaseFactoryMemory;
import 'package:read_pilot/domain/reader_settings.dart';

class _Source extends SourceEngine {
  final reads = <String>[];
  @override
  Future<Chapter> loadChapter(
    BookSource source,
    Chapter chapter, {
    Future<void>? abortTrigger,
    String? nextChapterUrl,
  }) async {
    reads.add(chapter.id);
    return chapter.withParagraphs(['未净化的段落']);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late AppRepository repo;
  late AppController controller;
  late _Source source;
  const channel = MethodChannel('dev.readpilot.read_pilot/download_network');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    db = await databaseFactoryMemory.openDatabase(
      'prefs-${DateTime.now().microsecondsSinceEpoch}',
    );
    repo = AppRepository(db);
    source = _Source();
    controller = AppController(repo, source);
    await controller.initialize();
  });
  tearDown(() async {
    controller.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    await db.close();
  });

  test(
    'WebDAV metadata is local-only, secret-free and unaffected by portable restore',
    () async {
      for (final invalid in [
        'http://dav.invalid/',
        'https://alice:secret@dav.invalid',
        'https://dav.invalid/dav?token=secret',
        'https://dav.invalid/#secret',
        'https://dav.invalid/a b',
        r'https://dav.invalid/ab\cd',
      ]) {
        expect(
          () => LocalBackupOptions.validateEndpoint(invalid),
          throwsFormatException,
        );
      }
      await repo.saveBackupEndpoint('https://dav.invalid/reader/');
      await repo.saveAutoBackupPreference(true);
      await repo.recordBackupExportRequest();
      await controller.updateSettings(
        controller.settings.copyWith(fontSize: 25),
      );
      final bytes = await controller.exportLocalBackup();
      final portable = utf8.decode(bytes);
      for (final forbidden in [
        'dav.invalid',
        'local_backup_options',
        'lastExportRequest',
        'wifiOnlyDownloads',
        'assistantEnabled',
        'cleanText',
      ]) {
        expect(portable, isNot(contains(forbidden)));
      }
      await controller.updateSettings(
        controller.settings.copyWith(
          fontSize: 22,
          cleanText: false,
          assistantEnabled: false,
          wifiOnlyDownloads: true,
        ),
      );
      await controller.restoreLocalBackup(
        await controller.prepareLocalBackup(bytes),
        restoreSettings: true,
      );
      final reopened = AppRepository(db);
      final local = await reopened.localBackupOptions();
      final saved = await reopened.settings();
      expect(local.endpoint, 'https://dav.invalid/reader/');
      expect(local.automatic, isTrue);
      expect(local.lastExportRequest, isNotNull);
      expect(saved.fontSize, 25);
      expect(saved.cleanText, isFalse);
      expect(saved.assistantEnabled, isFalse);
      expect(saved.wifiOnlyDownloads, isTrue);
      await repo.saveBackupEndpoint('');
      expect((await repo.localBackupOptions()).endpoint, isNull);
    },
  );

  test(
    'Wi-Fi policy rechecks misses, fails closed, never blocks an explicit read or edits raw text',
    () async {
      const sid = 'https://source.invalid';
      await controller.importSources(
        jsonEncode({
          'bookSourceUrl': sid,
          'bookSourceName': 'Test',
          'searchUrl': '/q',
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
          'ruleContent': {'content': '@CSS:article@html'},
        }),
      );
      const id = 'network-test';
      await controller.addBook(
        Book(
          id: id,
          title: '测试',
          author: '',
          description: '',
          category: '',
          coverStyle: 0,
          sourceLabel: 'Test',
          sourceId: sid,
          url: '$sid/book',
          addedAt: DateTime.utc(2026),
          chapters: [
            for (var i = 0; i < 5; i++)
              Chapter(
                id: 'c$i',
                title: 'C$i',
                url: '$sid/$i',
                paragraphs: const [],
              ),
          ],
        ),
      );
      await controller.updateSettings(
        controller.settings.copyWith(wifiOnlyDownloads: true),
      );
      String? reason;
      await controller.prefetchReadingWindow(
        id,
        0,
        isActive: () => true,
        onNetworkBlocked: (v) => reason = v,
      );
      expect(reason, contains('无法确认'));
      expect(source.reads, isEmpty);
      var checks = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'activeWifi');
        return ++checks == 1;
      });
      await expectLater(
        controller.cacheChapterRange(id, startIndex: 0, count: 3),
        throwsA(
          isA<SourceException>().having(
            (e) => e.toString(),
            'reason',
            contains('Wi-Fi'),
          ),
        ),
      );
      expect(source.reads, ['c0']);
      expect(checks, 2);
      await controller.chapter(id, 1);
      expect(source.reads, ['c0', 'c1']);
      final batch = await controller.cacheChapterRange(
        id,
        startIndex: 0,
        count: 2,
      );
      expect(batch.skippedCached, 2);
      expect(checks, 2);
      await controller.addTextRule(id, '未净化', '净化后');
      final raw = controller.book(id)!.chapters[1].paragraphs.single;
      expect(controller.displayParagraph(id, raw), '净化后的段落');
      await controller.updateSettings(
        controller.settings.copyWith(cleanText: false),
      );
      expect(controller.displayParagraph(id, raw), '未净化的段落');
      expect(controller.effectiveTextRules(id), isEmpty);
      expect(controller.textRules(id), hasLength(1));
      expect(controller.book(id)!.chapters[1].paragraphs.single, raw);
    },
  );
  test(
    'general preferences round trip without changing old ten-slot policy',
    () {
      final old = ReaderSettings.fromJson({'theme': 'mist'});
      expect(old.cleanText, isTrue);
      expect(old.assistantEnabled, isTrue);
      expect(old.wifiOnlyDownloads, isFalse);
      final changed = ReaderSettings.fromJson(
        old
            .copyWith(
              cleanText: false,
              assistantEnabled: false,
              wifiOnlyDownloads: true,
            )
            .toJson(),
      );
      expect(changed.cleanText, isFalse);
      expect(changed.assistantEnabled, isFalse);
      expect(changed.wifiOnlyDownloads, isTrue);
      expect(changed.theme, ReaderTheme.mist);
    },
  );
}
