import 'dart:convert';

import 'package:flutter/services.dart';

import '../domain/book.dart';

/// Shares one parsed catalog across sample users. AssetBundle evicts failed
/// structured loads, so a failed offline read can be retried without restarting.
Future<List<Book>> loadSampleCatalog() =>
    rootBundle.loadStructuredData('assets/books/catalog.json', _parseCatalog);

Future<List<Book>> _parseCatalog(String data) async {
  final raw = jsonDecode(data) as List;
  final books = <Book>[];
  for (final item in raw) {
    final json = Map<String, dynamic>.from(item as Map);
    final asset = json.remove('contentAsset') as String?;
    if (asset != null) {
      final chapters =
          jsonDecode(await rootBundle.loadString(asset, cache: false)) as List;
      json['chapters'] = [
        for (var index = 0; index < chapters.length; index++)
          {
            ...Map<String, dynamic>.from(chapters[index] as Map),
            'id': '${json['id']}-$index',
          },
      ];
    }
    books.add(Book.fromJson(json));
  }
  return List.unmodifiable(books);
}
