import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/data/sample_catalog.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

class _CountingRepository extends AppRepository {
  _CountingRepository(super.database);

  int shelfReads = 0;

  @override
  Future<List<Book>> books() {
    shelfReads++;
    return super.books();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const catalog = 'assets/books/catalog.json';
  const content = 'assets/books/fusheng.json';
  late Map<String, ByteData> assets;
  late List<String> requests;
  late bool failContent;
  late Database database;
  late _CountingRepository repo;
  late AppController app;

  setUpAll(() async {
    assets = {
      for (final key in [catalog, content]) key: await rootBundle.load(key),
    };
  });
  setUp(() async {
    requests = [];
    failContent = false;
    for (final key in assets.keys) {
      rootBundle.evict(key);
    }
    binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets', (
      data,
    ) async {
      final key = utf8.decode(Uint8List.sublistView(data!));
      requests.add(key);
      return key == content && failContent ? null : assets[key];
    });
    database = await databaseFactoryMemory.openDatabase(
      'startup-${DateTime.now().microsecondsSinceEpoch}',
    );
    repo = _CountingRepository(database);
    app = AppController(repo, SourceEngine());
  });
  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      null,
    );
    app.dispose();
    await database.close();
  });

  test(
    'opening a new library and choosing empty never reads sample text',
    () async {
      await app.initialize(deferLibraryChoice: true);
      expect(app.needsLibraryChoice, isTrue);
      expect(await app.repository.hasLibraryChoice(), isFalse);
      expect(await app.repository.books(), isEmpty);
      expect(requests, isEmpty);

      await app.chooseInitialLibrary(withExamples: false);
      expect(await app.repository.hasLibraryChoice(), isTrue);
      expect(await app.repository.books(), isEmpty);
      expect(requests, isEmpty);
    },
  );

  test(
    'an empty database does not scan shelf records to show a choice',
    () async {
      await app.initialize(deferLibraryChoice: true);
      expect(app.needsLibraryChoice, isTrue);
      expect(repo.shelfReads, 0);
    },
  );

  test(
    'existing shelf is ready for a reading link without the sample bundle',
    () async {
      final book = Book.fromJson({
        'id': 'mine',
        'title': '本地书',
        'addedAt': '2022-01-01',
        'chapters': [
          {
            'id': 'ch',
            'title': '第一章',
            'paragraphs': ['甲', '乙'],
          },
        ],
        'position': {'chapterIndex': 0, 'paragraphIndex': 1},
      });
      await app.repository.chooseInitialLibrary([]);
      await app.repository.saveBook(book);
      failContent = true;
      await app.initialize(deferLibraryChoice: true);
      expect(app.needsLibraryChoice, isFalse);
      expect(app.book('mine')!.toJson(), book.toJson());
      expect(requests, isEmpty);
    },
  );

  test(
    'unseeded records are restored and a sample choice never replaces them',
    () async {
      final original = Book.fromJson({
        'id': 'public-fusheng',
        'title': '保留我的版本',
        'addedAt': '2020-01-01',
        'chapters': [
          {
            'id': 'local',
            'title': '原章',
            'paragraphs': ['原文', '续文'],
          },
        ],
        'position': {'chapterIndex': 0, 'paragraphIndex': 1},
      });
      await repo.saveBook(original);
      await app.initialize(deferLibraryChoice: true);
      expect(app.needsLibraryChoice, isTrue);
      expect(app.book(original.id)!.toJson(), original.toJson());
      expect(await repo.hasLibraryChoice(), isFalse);
      expect(requests, isEmpty);

      await app.chooseInitialLibrary(withExamples: true);
      final stored = await repo.books();
      expect(stored, hasLength(3));
      expect(
        stored.singleWhere((book) => book.id == original.id).toJson(),
        original.toJson(),
      );
    },
  );

  test(
    'sample asset failure leaves no choice or books and can be retried',
    () async {
      await app.initialize(deferLibraryChoice: true);
      failContent = true;
      await expectLater(
        app.chooseInitialLibrary(withExamples: true),
        throwsFlutterError,
      );
      expect(app.needsLibraryChoice, isTrue);
      expect(await app.repository.hasLibraryChoice(), isFalse);
      expect(await app.repository.books(), isEmpty);

      failContent = false;
      requests.clear();
      await Future.wait([
        app.chooseInitialLibrary(withExamples: true),
        loadSampleCatalog(),
      ]);
      expect(app.needsLibraryChoice, isFalse);
      expect((await app.repository.books()).length, 3);
      expect(app.book('public-fusheng')!.chapters.first.paragraphs, isNotEmpty);
      expect(await loadSampleCatalog(), hasLength(6));
      expect(requests, [catalog, content]);
    },
  );
}
