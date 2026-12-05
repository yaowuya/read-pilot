import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/domain/book_source.dart';
import 'package:read_pilot/domain/source_check_settings.dart';
import 'package:read_pilot/domain/source_health.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/services/source_health_check.dart';
import 'package:read_pilot/services/source_importer.dart';

const _searchPage = '<div class="book"><a href="/book">Fixture book</a></div>';
const _bookPage =
    '<h1>Fixture book</h1><div id="chapters">'
    '<a href="/chapter">First chapter</a><a href="/second">Second chapter</a>'
    '</div>';
const _chapterPage =
    '<article>A paragraph in the first chapter.</article>'
    '<a rel="next" href="/more">More</a>';
const _searchOnly = SourceCheckSettings(
  checkExplore: false,
  checkInfo: false,
  checkCatalog: false,
  checkContent: false,
);

BookSource _source({String searchUrl = '/search', String? concurrentRate}) =>
    SourceImporter()
        .parse(
          jsonEncode({
            'bookSourceUrl': 'https://health.example',
            'bookSourceName': 'Fixture source',
            'searchUrl': searchUrl,
            'concurrentRate': ?concurrentRate,
            'ruleSearch': {
              'bookList': '@CSS:.book',
              'name': '@CSS:a@text',
              'bookUrl': '@CSS:a@href',
            },
            'ruleBookInfo': {'name': '@CSS:h1@text'},
            'ruleToc': {
              'chapterList': '@CSS:#chapters a',
              'chapterName': '@text',
              'chapterUrl': '@href',
            },
            'ruleContent': {
              'content': '@CSS:article@html',
              'nextContentUrl': '@CSS:a[rel=next]@href',
            },
          }),
        )
        .single;

http.StreamedResponse _streamedPage(String body) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), 200);

void main() {
  testWidgets('one delayed retry is shared by search and catalog', (
    tester,
  ) async {
    final paths = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        paths.add(request.url.path);
        if (paths.length == 2 && request.url.path == '/search') {
          return http.Response(_searchPage, 200);
        }
        return http.Response('', 503);
      }),
    );
    addTearDown(engine.close);

    final pending = SourceHealthCheck(
      engine,
      retryTransientRequests: true,
    ).check(_source());
    await tester.pump(const Duration(milliseconds: 10));
    expect(paths, ['/search']);

    await tester.pump(const Duration(seconds: 1));
    final report = await pending;
    expect(paths, ['/search', '/search', '/book']);
    expect(report.retries, 1);
    expect(report.results.first.status, SourceHealthStatus.passed);
    expect(report.results[2].status, SourceHealthStatus.failed);
    expect(report.results[2].summary, contains('503'));
  });

  for (final response in [
    (status: 429, retryAfter: null),
    (status: 503, retryAfter: '120'),
  ]) {
    test(
      'HTTP ${response.status} defers retry when the server asks to slow down',
      () async {
        var requests = 0;
        final engine = SourceEngine(
          client: MockClient((_) async {
            requests++;
            return http.Response(
              '',
              response.status,
              headers: {
                if (response.retryAfter case final String retryAfter)
                  'retry-after': retryAfter,
              },
            );
          }),
        );
        addTearDown(engine.close);

        final report = await SourceHealthCheck(
          engine,
          settings: _searchOnly,
          retryTransientRequests: true,
        ).check(_source());
        expect(report.results.first.status, SourceHealthStatus.failed);
        expect(report.retries, 0);
        expect(requests, 1);
      },
    );
  }

  test('health checks do not retry source-defined POST searches', () async {
    final methods = <String>[];
    final engine = SourceEngine(
      client: MockClient((request) async {
        methods.add(request.method);
        return http.Response('', 503);
      }),
    );
    addTearDown(engine.close);

    final report = await SourceHealthCheck(
      engine,
      settings: _searchOnly,
      retryTransientRequests: true,
    ).check(_source(searchUrl: '/search,{"method":"POST","body":"q=fixture"}'));
    expect(methods, ['POST']);
    expect(report.retries, 0);
  });

  test('a client-aborted request is never retried', () async {
    var requests = 0;
    final engine = SourceEngine(
      client: MockClient((request) async {
        requests++;
        throw http.RequestAbortedException(request.url);
      }),
    );
    addTearDown(engine.close);

    final report = await SourceHealthCheck(
      engine,
      settings: _searchOnly,
      retryTransientRequests: true,
    ).check(_source());

    expect(report.results.first.status, SourceHealthStatus.failed);
    expect(report.retries, 0);
    expect(requests, 1);
  });

  testWidgets('the content deadline aborts I/O and blocks late pagination', (
    tester,
  ) async {
    const timeout = Duration(milliseconds: 100);
    final chapterResponse = Completer<http.StreamedResponse>();
    final paths = <String>[];
    var chapterAborted = false;
    final engine = SourceEngine(
      client: MockClient.streaming((request, _) async {
        paths.add(request.url.path);
        switch (request.url.path) {
          case '/search':
            return _streamedPage(_searchPage);
          case '/book':
            return _streamedPage(_bookPage);
          case '/chapter':
            final abort = (request as http.Abortable).abortTrigger!;
            unawaited(abort.then<void>((_) => chapterAborted = true));
            return chapterResponse.future;
          default:
            return _streamedPage('<article>Unexpected pagination.</article>');
        }
      }),
    );
    addTearDown(engine.close);

    final pending = SourceHealthCheck(
      engine,
      settings: const SourceCheckSettings(timeout: timeout),
    ).check(_source());
    await tester.pump(const Duration(milliseconds: 1));
    expect(paths, ['/search', '/book', '/chapter']);

    await tester.pump(timeout);
    final report = await pending;
    final abortedAtDeadline = chapterAborted;
    chapterResponse.complete(_streamedPage(_chapterPage));
    await tester.pump(const Duration(milliseconds: 1));

    expect(report.results.last.stage, SourceHealthStage.content);
    expect(report.results.last.status, SourceHealthStatus.timedOut);
    expect(report.timedOutAt, timeout + report.duration);
    expect(abortedAtDeadline, isTrue);
    expect(paths, ['/search', '/book', '/chapter']);
  });
}
