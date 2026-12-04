import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/domain/batch_source_change.dart';
import 'package:read_pilot/domain/book.dart';

Book _book({
  required String sourceId,
  required String title,
  String author = '作者甲',
  int chapters = 1,
}) => Book(
  id: sourceId,
  title: title,
  author: author,
  description: '',
  category: '文学',
  coverStyle: 0,
  sourceLabel: sourceId,
  sourceId: sourceId,
  url: '$sourceId/book',
  chapters: [
    for (var index = 0; index < chapters; index++)
      Chapter(id: '$sourceId-$index', title: '第$index章'),
  ],
  addedAt: DateTime.utc(2026),
);

void main() {
  test('batch candidate matches the title and prefers the longer catalog', () {
    final current = _book(sourceId: 'https://old.example', title: '遮天');
    final shortHit = _book(
      sourceId: 'https://short.example',
      title: '遮 天',
      chapters: 2,
    );
    final longHit = _book(
      sourceId: 'https://long.example',
      title: '遮天',
      chapters: 8,
    );
    final other = _book(sourceId: 'https://other.example', title: '其他');

    final pick = pickBatchSourceCandidate(
      book: current,
      hits: [other, shortHit, longHit, current],
      checkAuthor: false,
    );

    expect(pick?.sourceId, 'https://long.example');
  });

  test('author filter drops a same title from a different author', () {
    final current = _book(sourceId: 'https://old.example', title: '遮天');
    final otherAuthor = _book(
      sourceId: 'https://new.example',
      title: '遮天',
      author: '别人',
    );

    expect(
      pickBatchSourceCandidate(
        book: current,
        hits: [otherAuthor],
        checkAuthor: true,
      ),
      isNull,
    );
  });
}
