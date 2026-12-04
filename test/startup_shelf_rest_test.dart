import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/app.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

/// 书源读取停在闸门上，用来观察书架是否还在等整库。
class _GatedSources extends AppRepository {
  _GatedSources(super.database);

  final gate = Completer<void>();
  int sourceReads = 0;

  @override
  Future<List<BookSource>> sources() async {
    sourceReads++;
    await gate.future;
    return super.sources();
  }
}

BookSource _source() => BookSource({
  'bookSourceUrl': 'https://source.example',
  'bookSourceName': '示例源',
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'author': '@CSS:.author@text',
    'bookUrl': '@CSS:a@href',
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late _GatedSources repo;
  late AppController app;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'shelf-rest-${DateTime.now().microsecondsSinceEpoch}',
    );
    repo = _GatedSources(database);
    await repo.chooseInitialLibrary(const []);
    await repo.saveSources([_source()]);
    app = AppController(repo, SourceEngine());
  });

  tearDown(() async {
    app.dispose();
    await database.close();
  });

  test('shelf data is ready before book sources are read', () async {
    await app.initializeShelf(deferLibraryChoice: true);

    expect(app.needsLibraryChoice, isFalse);
    expect(repo.sourceReads, 0);
    expect(app.sources, isEmpty);

    final rest = app.ensureLibraryRest();
    await Future<void>.delayed(Duration.zero);
    expect(repo.sourceReads, 1);
    expect(app.sources, isEmpty);

    repo.gate.complete();
    await rest;
    expect(app.sources, hasLength(1));
    expect(app.sources.single.name, '示例源');
  });

  test('a cached chapter waits until the rest of the library loads', () async {
    final book = Book.fromJson({
      'id': 'mine',
      'title': '本地书',
      'addedAt': '2022-01-01',
      'chapters': [
        {
          'id': 'ch',
          'title': '第一章',
          'paragraphs': ['甲'],
        },
      ],
      'position': {'chapterIndex': 0, 'paragraphIndex': 0},
    });
    await repo.saveBook(book);
    await app.initializeShelf(deferLibraryChoice: true);

    final pending = app.chapter('mine', 0);
    var done = false;
    unawaited(pending.then((_) => done = true));
    await Future<void>.delayed(Duration.zero);
    expect(done, isFalse);

    repo.gate.complete();
    expect((await pending).paragraphs, ['甲']);
    expect(done, isTrue);
  });

  testWidgets('search stays closed until sources finish loading', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await app.initializeShelf(deferLibraryChoice: true);
    await tester.pumpWidget(ReadPilotApp(controller: app));

    expect(find.byKey(const Key('shelf-title')), findsOneWidget);
    expect(app.sources, isEmpty);

    await tester.tap(find.byKey(const Key('shelf-search-action')));
    await tester.pump();
    expect(find.byKey(const Key('search-field')), findsNothing);

    repo.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('search-field')), findsOneWidget);
    expect(app.sources, hasLength(1));
  });
}
