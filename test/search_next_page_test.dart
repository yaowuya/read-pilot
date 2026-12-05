import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/search_screen.dart';
import 'package:sembast/sembast_memory.dart' hide Finder;

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('timed out waiting for $finder');
}

void main() {
  testWidgets('search next page appends another page of hits', (tester) async {
    final database = await databaseFactoryMemory.openDatabase('search-page');
    final engine = SourceEngine(
      client: MockClient((request) async {
        final page = request.url.queryParameters['page'];
        final title = page == '2' ? '第二页' : '第一页';
        final href = page == '2' ? '/book/2' : '/book/1';
        return http.Response(
          '<div class="book"><a href="$href">$title</a></div>',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }),
    );
    final controller = AppController(AppRepository(database), engine);
    addTearDown(() async {
      controller.dispose();
      engine.close();
      await database.close();
    });
    await tester.runAsync(() async {
      await controller.initialize();
      await controller.importSources(
        jsonEncode([
          {
            'bookSourceUrl': 'https://books.example',
            'bookSourceName': '示例书源',
            'enabled': true,
            'searchUrl': '/search?q={{key}}&page={{page}}',
            'ruleSearch': {
              'bookList': '@CSS:.book',
              'name': '@CSS:a@text',
              'bookUrl': '@CSS:a@href',
            },
          },
        ]),
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: SearchScreen(
          controller: controller,
          initialQuery: '词',
          onDetails: (_) {},
        ),
      ),
    );
    await _pumpUntil(tester, find.text('第一页'));

    expect(find.text('第一页'), findsWidgets);
    expect(find.text('第二页'), findsNothing);
    expect(controller.sources.single.respondTime, greaterThan(0));

    await tester.ensureVisible(find.byKey(const Key('search-next-page')));
    await tester.tap(find.byKey(const Key('search-next-page')));
    await _pumpUntil(tester, find.text('第二页'));

    expect(find.text('第一页'), findsWidgets);
    expect(find.text('第二页'), findsWidgets);
  });
}
