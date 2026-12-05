import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/source_definition.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  for (final scenario in const {
    'omitted': null,
    'blank': '',
    'whitespace': ' \t\n',
    'serialized empty list': '[]',
  }.entries) {
    test(
      'an old source with search address ${scenario.key} does not block the library',
      () async {
        final database = await databaseFactoryMemory.openDatabase(
          'legacy-source-startup-${scenario.key}',
        );
        addTearDown(database.close);
        final repository = AppRepository(database);
        const sourceId = 'https://legacy.invalid';
        final oldRecord = <String, Object?>{
          'bookSourceUrl': sourceId,
          'bookSourceName': '旧版发现书源',
          'searchUrl': ?scenario.value,
          'exploreUrl': '推荐::/discover',
        };
        final local = Book.fromJson({
          'id': 'local-legacy',
          'title': '原有本地书',
          'addedAt': '2022-01-01',
          'chapters': [
            {
              'id': 'chapter',
              'title': '第一章',
              'paragraphs': ['原有正文'],
            },
          ],
        });
        await repository.chooseInitialLibrary([local]);
        // Seed the raw pre-upgrade record rather than running today's importer.
        final store = stringMapStoreFactory.store('sources');
        await store.record(sourceId).put(database, oldRecord);
        final app = AppController(
          repository,
          SourceEngine(
            client: MockClient(
              (_) async => fail('Startup must not fetch a source'),
            ),
          ),
        );
        addTearDown(app.dispose);

        await app.initializeShelf(deferLibraryChoice: true);
        expect(app.books.single.id, local.id);
        await app.ensureLibraryRest();

        expect(app.sources.single.id, sourceId);
        expect(app.sources.single.searchUrl, isEmpty);
        expect(app.exploreCategories.single.source.id, sourceId);
        expect((await app.chapter(local.id, 0)).paragraphs, ['原有正文']);
        expect(await store.record(sourceId).get(database), oldRecord);
      },
    );
  }

  test('legacy string compatibility does not accept malformed new arrays', () {
    for (final invalid in [
      12,
      <String>[],
      [' '],
      List<String>.filled(9, '/search'),
    ]) {
      expect(
        () => SourceDefinition.fromJson({
          'bookSourceUrl': 'https://fixture.invalid',
          'bookSourceName': '示例书源',
          'searchUrl': invalid,
        }),
        throwsFormatException,
        reason: '$invalid should be rejected',
      );
    }
  });
}
