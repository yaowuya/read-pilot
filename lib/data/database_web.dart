import 'package:sembast_web/sembast_web.dart';

import '../domain/book.dart';

Future<Database> openAppDatabase() =>
    databaseFactoryWeb.openDatabase('read-pilot-v1');

Future<List<Book>?> readShelfPreview() async => null;

Future<void> rememberShelfPreview(List<Book> books) async {}
