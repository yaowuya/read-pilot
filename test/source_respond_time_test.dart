import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a timed out search records a slow respond time', (tester) async {
    await tester.runAsync(() async {
      final database = await databaseFactoryMemory.openDatabase('respond-time');
      final engine = SourceEngine(
        timeout: const Duration(milliseconds: 80),
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(seconds: 2));
          return http.Response('<html></html>', 200);
        }),
      );
      final controller = AppController(AppRepository(database), engine);
      addTearDown(() async {
        controller.dispose();
        engine.close();
        await database.close();
      });
      await controller.initialize();
      await controller.importSources(
        jsonEncode([
          {
            'bookSourceUrl': 'https://books.example',
            'bookSourceName': '慢书源',
            'enabled': true,
            'searchUrl': '/search?q={{key}}',
            'ruleSearch': {
              'bookList': '@CSS:.book',
              'name': '@CSS:a@text',
              'bookUrl': '@CSS:a@href',
            },
          },
        ]),
      );

      final groups = await controller.searchSources('词');

      expect(groups.single.error, isNotNull);
      expect(
        controller.sources.single.respondTime,
        greaterThanOrEqualTo(15000),
      );
    });
  });
}
