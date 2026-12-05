import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/source_list_sort.dart';

BookSource _source({
  required String name,
  required String url,
  int order = 0,
  int weight = 0,
  int updated = 0,
  int respond = 0,
  bool enabled = true,
  int type = 0,
}) => BookSource({
  'bookSourceType': type,
  'bookSourceUrl': url,
  'bookSourceName': name,
  'enabled': enabled,
  'customOrder': order,
  'weight': weight,
  'lastUpdateTime': updated,
  'respondTime': respond,
  'searchUrl': '/search',
  'ruleSearch': {'bookList': '.book', 'name': 'a', 'bookUrl': 'a'},
});

void main() {
  final yi = _source(
    name: '乙',
    url: 'https://b.example',
    order: 1,
    weight: 2,
    updated: 10,
    respond: 50,
  );
  final ding = _source(
    name: '丁',
    url: 'https://a.example',
    order: 2,
    weight: 9,
    updated: 20,
    respond: 10,
    enabled: false,
  );

  test('source list sorts match the management menu', () {
    int order(SourceListSort sort) => compareBookSources(sort, yi, ding);

    expect(order(SourceListSort.manual), lessThan(0));
    expect(order(SourceListSort.name), greaterThan(0));
    expect(order(SourceListSort.url), greaterThan(0));
    expect(order(SourceListSort.weight), lessThan(0));
    expect(order(SourceListSort.updated), greaterThan(0));
    expect(order(SourceListSort.respond), greaterThan(0));
    expect(order(SourceListSort.enabled), lessThan(0));
  });

  test('type sort puts text before audio, then by name', () {
    final audio = _source(name: '有声', url: 'https://audio.example', type: 1);
    final comicB = _source(name: '乙漫画', url: 'https://b.example', type: 2);
    final comicA = _source(name: '甲漫画', url: 'https://a.example', type: 2);
    final text = _source(name: '文字', url: 'https://text.example');

    expect(compareBookSources(SourceListSort.kind, text, audio), lessThan(0));
    expect(compareBookSources(SourceListSort.kind, audio, comicA), lessThan(0));
    expect(
      compareBookSources(SourceListSort.kind, comicB, comicA),
      lessThan(0),
    );
  });

  test('enabled sort falls back to name when both are enabled', () {
    final later = _source(name: '后', url: 'https://z.example');
    final earlier = _source(name: '前', url: 'https://y.example');

    expect(
      compareBookSources(SourceListSort.enabled, later, earlier),
      greaterThan(0),
    );
  });

  test('a missing weight sorts as zero', () {
    final plain = BookSource({
      'bookSourceUrl': 'https://plain.example',
      'bookSourceName': '无权重',
      'searchUrl': '/search',
      'ruleSearch': {'bookList': '.book', 'name': 'a', 'bookUrl': 'a'},
    });

    expect(plain.weight, 0);
  });
}
