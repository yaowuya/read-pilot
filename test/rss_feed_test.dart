import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/services/rss_feed.dart';

void main() {
  test('parses an RSS item and strips markup from the summary', () {
    final feed = RssFeed.parse('''
      <rss><channel>
        <title>示例</title>
        <item>
          <title>第一篇</title>
          <link>https://example.com/1</link>
          <description>&lt;p&gt;正文&lt;script&gt;alert(1)&lt;/script&gt;&lt;/p&gt;</description>
        </item>
        <item><title> </title><link>https://example.com/skip</link></item>
      </channel></rss>
    ''');

    expect(feed.title, '示例');
    expect(feed.items, hasLength(1));
    expect(feed.items.single.title, '第一篇');
    expect(feed.items.single.link, 'https://example.com/1');
    expect(feed.items.single.summary, contains('正文'));
    expect(feed.items.single.summary, isNot(contains('<script>')));
    expect(feed.items.single.summary, isNot(contains('alert')));
  });

  test('parses an Atom alternate link', () {
    final feed = RssFeed.parse('''
      <feed>
        <title>Atom</title>
        <entry>
          <title>条目</title>
          <link rel="alternate" href="https://example.com/a"/>
          <summary>摘要</summary>
        </entry>
      </feed>
    ''');

    expect(feed.title, 'Atom');
    expect(feed.items.single.link, 'https://example.com/a');
    expect(feed.items.single.summary, '摘要');
  });

  test('rejects a document that is neither RSS nor Atom', () {
    expect(() => RssFeed.parse('<html></html>'), throwsFormatException);
  });
}
