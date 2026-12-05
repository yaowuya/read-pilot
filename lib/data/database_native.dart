import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sembast/sembast_io.dart';

import '../domain/book.dart';

Future<Database> openAppDatabase() async {
  final directory = await getApplicationSupportDirectory();
  await directory.create(recursive: true);
  return databaseFactoryIo.openDatabase(
    path.join(directory.path, 'read-pilot.db'),
  );
}

const _shelfPreviewName = 'shelf-home.json';

/// 书架首屏摘要。不含章节正文，避免冷启动先读完整本书库。
Future<List<Book>?> readShelfPreview() async {
  try {
    final directory = await getApplicationSupportDirectory();
    final file = File(path.join(directory.path, _shelfPreviewName));
    if (!await file.exists()) return null;
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) return null;
    final items = decoded['books'];
    if (items is! List || items.isEmpty) return null;
    return [
      for (final item in items)
        if (item is Map<String, dynamic>)
          Book.fromJson(item)
        else if (item is Map)
          Book.fromJson(Map<String, dynamic>.from(item)),
    ];
  } catch (_) {
    return null;
  }
}

Future<void> rememberShelfPreview(List<Book> books) async {
  if (books.isEmpty) return;
  final directory = await getApplicationSupportDirectory();
  final file = File(path.join(directory.path, _shelfPreviewName));
  final payload = {
    'books': [for (final book in books) _shelfPreviewJson(book)],
  };
  await file.writeAsString(jsonEncode(payload));
}

Map<String, dynamic> _shelfPreviewJson(Book book) => {
  'id': book.id,
  'title': book.title,
  'author': book.author,
  'addedAt': book.addedAt.toIso8601String(),
  'coverStyle': book.coverStyle,
  'sourceLabel': book.sourceLabel,
  if (book.sourceId != null) 'sourceId': book.sourceId,
  if (book.url != null) 'url': book.url,
  if (book.coverUrl != null) 'coverUrl': book.coverUrl,
  'finished': book.finished,
  if (book.lastOpenedAt != null)
    'lastOpenedAt': book.lastOpenedAt!.toIso8601String(),
  'position': book.position.toJson(),
  'chapters': [
    for (final chapter in book.chapters)
      {
        'id': chapter.id,
        'title': chapter.title,
        if (chapter.url != null) 'url': chapter.url,
        'paragraphCount': chapter.paragraphCount,
      },
  ],
};
