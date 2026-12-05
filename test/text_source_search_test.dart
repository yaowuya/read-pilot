import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

class _RecordingEngine extends SourceEngine {
  final ids = <String>[];

  @override
  Future<List<Book>> search(
    BookSource source,
    String keyword, {
    int page = 1,
    Future<void>? abortTrigger,
  }) async {
    ids.add(source.id);
    return const [];
  }
}

Map<String, dynamic> _source({
  required String url,
  required String name,
  int type = 0,
}) => {
  'bookSourceUrl': url,
  'bookSourceName': name,
  'bookSourceType': type,
  'enabled': true,
  'enabledExplore': true,
  'exploreUrl': '热门::/hot',
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'bookUrl': '@CSS:a@href',
  },
  'ruleExplore': {
    'bookList': '@CSS:.book',
    'name': '@CSS:a@text',
    'bookUrl': '@CSS:a@href',
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'text search and discover skip audio, image and video sources',
    () async {
      final database = await databaseFactoryMemory.openDatabase('text-sources');
      final engine = _RecordingEngine();
      final controller = AppController(AppRepository(database), engine);
      addTearDown(controller.dispose);
      addTearDown(database.close);
      await controller.initialize();
      await controller.importSources(
        jsonEncode([
          _source(url: 'https://text.example', name: '文字'),
          _source(url: 'https://audio.example', name: '有声', type: 1),
          _source(url: 'https://image.example', name: '漫画', type: 2),
        ]),
      );

      await controller.searchSources('书');

      expect(engine.ids, ['https://text.example']);
      expect(controller.exploreSources.map((source) => source.id), [
        'https://text.example',
      ]);
    },
  );
}
