import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:read_pilot/services/source_runtime/request_plan.dart';
import 'package:read_pilot/services/source_runtime/source_debug_trace.dart';
import 'package:read_pilot/services/source_runtime/source_transport.dart';

void main() {
  test(
    'a retained debugger zone releases the trace when the action ends',
    () async {
      final trace = SourceDebugTrace();
      final zone = await trace.run(() async {
        expect(SourceDebugTrace.current, same(trace));
        return Zone.current;
      });
      expect(zone.run(() => SourceDebugTrace.current), isNull);
    },
  );

  test('captures only requests within the active debug action', () async {
    final transport = SourceTransport(
      client: MockClient((_) async => http.Response('ok', 200)),
    );
    addTearDown(transport.close);
    final policy = SourceNetworkPolicy(
      allowedOrigins: {'https://books.example'},
    );
    Future<void> fetch(String path) async {
      await transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/$path'),
          method: 'GET',
          headers: const {},
        ),
        policy: policy,
      );
    }

    final first = SourceDebugTrace();
    final second = SourceDebugTrace();
    final resumeFirst = Completer<void>();
    final resumeLate = Completer<void>();
    late final Future<void> lateRequest;
    final active = first.run(() async {
      await resumeFirst.future;
      lateRequest = resumeLate.future.then((_) => fetch('after-action'));
      await fetch('first');
    });
    await second.run(() => fetch('second'));
    await fetch('background');
    resumeFirst.complete();
    await active;
    resumeLate.complete();
    await lateRequest;

    expect(first.requests.map((request) => request.target), [
      'https://books.example/first',
    ]);
    expect(second.requests.map((request) => request.target), [
      'https://books.example/second',
    ]);
  });

  test(
    'caps recorded requests and previews while returning complete text',
    () async {
      final body = '${'文' * (SourceDebugTrace.maxPreviewLength - 1)}😀tail';
      final bytes = utf8.encode(body);
      var sent = 0;
      final transport = SourceTransport(
        client: MockClient((_) async {
          sent++;
          return http.Response.bytes(
            bytes,
            200,
            headers: {'content-type': 'text/plain'},
          );
        }),
      );
      addTearDown(transport.close);
      final policy = SourceNetworkPolicy(
        allowedOrigins: {'https://books.example'},
      );
      final trace = SourceDebugTrace();
      final plan = RequestPlan(
        uri: Uri.parse(
          'https://books.example/${'x' * 512}?key=private#private',
        ),
        method: 'GET',
        headers: const {},
      );
      await trace.run(() async {
        for (var i = 0; i < SourceDebugTrace.maxRequests + 2; i++) {
          final response = await transport.execute(plan, policy: policy);
          expect(response.text, body);
        }
      });

      expect(sent, SourceDebugTrace.maxRequests + 2);
      expect(trace.requests, hasLength(SourceDebugTrace.maxRequests));
      expect(trace.omittedRequests, 2);
      final request = trace.requests.first;
      expect(request.target, hasLength(SourceDebugTrace.maxTargetLength));
      expect(request.target, endsWith('…'));
      expect(request.responseBodyBytes, bytes.length);
      expect(request.preview, '文' * (SourceDebugTrace.maxPreviewLength - 1));
      expect(request.previewTruncated, isTrue);
    },
  );

  test(
    'keeps redirect and error status without consuming their bodies',
    () async {
      final cancelledPaths = <String>[];
      final transport = SourceTransport(
        client: MockClient.streaming((request, _) async {
          final path = request.url.path;
          final redirect = path == '/search';
          return http.StreamedResponse(
            Stream<List<int>>.multi((controller) {
              controller.onCancel = () => cancelledPaths.add(path);
            }),
            redirect ? 302 : 401,
            contentLength: redirect ? 147 : null,
            headers: {
              'content-type': 'text/html; charset=utf-8',
              if (redirect) 'location': '/login?token=private#fragment',
            },
          );
        }),
      );
      addTearDown(transport.close);
      final trace = SourceDebugTrace();
      await expectLater(
        trace.run(
          () => transport.execute(
            RequestPlan(
              uri: Uri.parse(
                'https://books.example/search?key=private#fragment',
              ),
              method: 'POST',
              headers: const {'content-type': 'application/json'},
              body: utf8.encode('{}'),
            ),
            policy: SourceNetworkPolicy(
              allowedOrigins: {'https://books.example'},
            ),
          ),
        ),
        throwsA(
          isA<SourceTransportException>().having(
            (error) => error.statusCode,
            'status',
            401,
          ),
        ),
      );

      expect(cancelledPaths, ['/search', '/login']);
      expect(trace.requests.map((request) => request.method), ['POST', 'GET']);
      expect(trace.requests.map((request) => request.target), [
        'https://books.example/search',
        'https://books.example/login',
      ]);
      expect(trace.requests.map((request) => request.requestBodyBytes), [2, 0]);
      expect(trace.requests.map((request) => request.statusCode), [302, 401]);
      expect(trace.requests.map((request) => request.responseContentType), [
        'text/html',
        'text/html',
      ]);
      expect(trace.requests.map((request) => request.declaredResponseBytes), [
        147,
        null,
      ]);
      expect(
        trace.requests.map((request) => request.responseBodyBytes),
        everyElement(isNull),
      );
      expect(
        trace.requests.map((request) => request.preview),
        everyElement(isNull),
      );
    },
  );

  test(
    'executes a request plan and returns a typed response envelope',
    () async {
      final requests = <http.Request>[];
      final transport = SourceTransport(
        client: MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(
            utf8.encode('正文'),
            200,
            headers: {'content-type': 'text/plain; charset=utf-8'},
          );
        }),
      );
      addTearDown(transport.close);

      final envelope = await transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/search'),
          method: 'POST',
          headers: {'content-type': 'application/json', 'x-reader': 'enabled'},
          body: utf8.encode('{"q":"test"}'),
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
      );

      expect(requests.single.method, 'POST');
      expect(requests.single.headers['x-reader'], 'enabled');
      expect(requests.single.body, '{"q":"test"}');
      expect(envelope.requestUri.toString(), 'https://books.example/search');
      expect(envelope.finalUri, envelope.requestUri);
      expect(envelope.statusCode, 200);
      expect(envelope.text, '正文');
      expect(envelope.redirects, isEmpty);
    },
  );

  test('returns binary bytes without applying charset decoding', () async {
    final transport = SourceTransport(
      client: MockClient(
        (_) async => http.Response.bytes(
          const [0x89, 0x50, 0x4e, 0x47, 0xff],
          200,
          headers: {'content-type': 'image/png'},
        ),
      ),
    );
    addTearDown(transport.close);

    final trace = SourceDebugTrace();
    final response = await trace.run(
      () => transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/cover.png'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
        decodeText: false,
      ),
    );

    expect(response.bytes, const [0x89, 0x50, 0x4e, 0x47, 0xff]);
    expect(response.text, isEmpty);
    expect(trace.requests.single.responseBodyBytes, 5);
    expect(trace.requests.single.preview, isNull);
  });

  test(
    'converts POST to GET and strips secrets on a granted 302 redirect',
    () async {
      final requests = <http.Request>[];
      final transport = SourceTransport(
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.host == 'books.example') {
            return http.Response(
              '',
              302,
              headers: {'location': 'https://cdn.example/result'},
            );
          }
          return http.Response('ok', 200);
        }),
      );
      addTearDown(transport.close);

      final envelope = await transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/search'),
          method: 'POST',
          headers: {
            'authorization': 'Bearer secret',
            'cookie': 'session=secret',
            'content-type': 'application/json',
            'user-agent': 'Test UA',
            'x-reader': 'safe',
          },
          body: utf8.encode('{}'),
        ),
        policy: SourceNetworkPolicy(
          allowedOrigins: {'https://books.example', 'https://cdn.example'},
        ),
      );

      expect(requests, hasLength(2));
      expect(requests.first.method, 'POST');
      expect(requests.last.method, 'GET');
      expect(requests.last.bodyBytes, isEmpty);
      expect(requests.last.headers, isNot(contains('authorization')));
      expect(requests.last.headers, isNot(contains('cookie')));
      expect(requests.last.headers, isNot(contains('content-type')));
      expect(requests.last.headers, isNot(contains('x-reader')));
      expect(requests.last.headers['user-agent'], 'Test UA');
      expect(envelope.redirects.map((uri) => uri.host), ['cdn.example']);
    },
  );

  test('rejects HTTPS downgrade even when both origins are granted', () async {
    final requests = <http.Request>[];
    final transport = SourceTransport(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(
          '',
          302,
          headers: {'location': 'http://cdn.example/result'},
        );
      }),
    );
    addTearDown(transport.close);

    await expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/search'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(
          allowedOrigins: {'https://books.example', 'http://cdn.example'},
        ),
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.redirect,
        ),
      ),
    );
    expect(requests, hasLength(1));
  });

  test('rejects a cross-origin 307 body replay', () async {
    final requests = <http.Request>[];
    final transport = SourceTransport(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(
          '',
          307,
          headers: {'location': 'https://cdn.example/result'},
        );
      }),
    );
    addTearDown(transport.close);

    await expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/search'),
          method: 'POST',
          headers: {'content-type': 'application/json'},
          body: utf8.encode('{}'),
        ),
        policy: SourceNetworkPolicy(
          allowedOrigins: {'https://books.example', 'https://cdn.example'},
        ),
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.redirect,
        ),
      ),
    );
    expect(requests, hasLength(1));
  });

  test('blocks an origin that was not granted before sending HTTP', () async {
    var requested = false;
    final transport = SourceTransport(
      client: MockClient((_) async {
        requested = true;
        return http.Response('unexpected', 200);
      }),
    );
    addTearDown(transport.close);

    await expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://other.example/private'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.originDenied,
        ),
      ),
    );
    expect(requested, isFalse);
  });

  test('stops reading a response above the configured byte limit', () async {
    final transport = SourceTransport(
      client: MockClient((_) async => http.Response('x' * 1025, 200)),
      maxResponseBytes: 1024,
    );
    addTearDown(transport.close);

    await expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/large'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.tooLarge,
        ),
      ),
    );
  });

  test('decodes a Shift-JIS response from its charset', () async {
    final transport = SourceTransport(
      client: MockClient(
        (_) async => http.Response.bytes(
          const [0x82, 0xA0],
          200,
          headers: {'content-type': 'text/plain; charset=shift_jis'},
        ),
      ),
    );
    addTearDown(transport.close);

    final response = await transport.execute(
      RequestPlan(
        uri: Uri.parse('https://books.example/sjis'),
        method: 'GET',
        headers: const {},
      ),
      policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
    );

    expect(response.text, 'あ');
  });

  test('decodes a whole-buffer GBK response from its charset', () async {
    final transport = SourceTransport(
      client: MockClient(
        (_) async => http.Response.bytes(
          const [0xD6, 0xD0, 0xCE, 0xC4],
          200,
          headers: {'content-type': 'text/plain; charset=gbk'},
        ),
      ),
    );
    addTearDown(transport.close);

    final response = await transport.execute(
      RequestPlan(
        uri: Uri.parse('https://books.example/gbk'),
        method: 'GET',
        headers: const {},
      ),
      policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
    );

    expect(response.text, '中文');
  });

  test(
    'falls back to GBK when the response header omits the charset',
    () async {
      // 中文站常见：正文是 GBK，但 Content-Type 里不带 charset，
      // 以前会整章失败并提示「书源返回的正文不是 UTF-8」。
      final transport = SourceTransport(
        client: MockClient(
          (_) async => http.Response.bytes(
            const [0xD6, 0xD0, 0xCE, 0xC4],
            200,
            headers: {'content-type': 'text/html'},
          ),
        ),
      );
      addTearDown(transport.close);

      final response = await transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/gbk-plain'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
      );

      expect(response.text, '中文');
    },
  );

  test('honours a GBK charset declared only in the page meta', () async {
    final body = <int>[
      ...latin1.encode('<html><head><meta charset="gb2312"></head><body>'),
      0xD6,
      0xD0,
      0xCE,
      0xC4,
      ...latin1.encode('</body></html>'),
    ];
    final transport = SourceTransport(
      client: MockClient(
        (_) async => http.Response.bytes(
          body,
          200,
          headers: {'content-type': 'text/html'},
        ),
      ),
    );
    addTearDown(transport.close);

    final response = await transport.execute(
      RequestPlan(
        uri: Uri.parse('https://books.example/gbk-meta'),
        method: 'GET',
        headers: const {},
      ),
      policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
    );

    expect(response.text, contains('中文'));
  });

  test('rejects an unknown response charset explicitly', () async {
    final transport = SourceTransport(
      client: MockClient(
        (_) async => http.Response.bytes(
          const [0x74, 0x65, 0x78, 0x74],
          200,
          headers: {'content-type': 'text/plain; charset=x-unknown'},
        ),
      ),
    );
    addTearDown(transport.close);

    await expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/unknown'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.invalidEncoding,
        ),
      ),
    );
  });

  for (final expires in [false, true]) {
    test(
      expires
          ? 'the transport deadline covers a stalled response body'
          : 'the transport cancels a stalled response body',
      () async {
        final abort = Completer<void>();
        final reading = Completer<void>();
        final stopped = Completer<void>();
        final body = StreamController<List<int>>(
          onListen: reading.complete,
          onCancel: stopped.complete,
        );
        addTearDown(body.close);
        final transport = SourceTransport(
          client: MockClient.streaming((_, _) async {
            return http.StreamedResponse(body.stream, 200);
          }),
          timeout: expires
              ? const Duration(milliseconds: 100)
              : const Duration(seconds: 15),
        );
        addTearDown(transport.close);

        final result = expectLater(
          transport
              .execute(
                RequestPlan(
                  uri: Uri.parse('https://books.example/stream'),
                  method: 'GET',
                  headers: const {},
                ),
                policy: SourceNetworkPolicy(
                  allowedOrigins: {'https://books.example'},
                ),
                abortTrigger: abort.future,
              )
              .timeout(const Duration(seconds: 1)),
          throwsA(
            isA<SourceTransportException>().having(
              (error) => error.kind,
              'kind',
              expires
                  ? SourceTransportErrorKind.timeout
                  : SourceTransportErrorKind.cancelled,
            ),
          ),
        );
        await reading.future.timeout(const Duration(seconds: 1));
        if (!expires) abort.complete();
        await result;
        await stopped.future.timeout(const Duration(seconds: 1));
      },
    );
  }

  test('does not accept a body completed in the same turn as cancel', () async {
    final abort = Completer<void>();
    final reading = Completer<void>();
    final body = StreamController<List<int>>(onListen: reading.complete);
    final transport = SourceTransport(
      client: MockClient.streaming((_, _) async {
        return http.StreamedResponse(body.stream, 200);
      }),
    );
    addTearDown(transport.close);
    final result = expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/completed-with-cancel'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
        abortTrigger: abort.future,
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.cancelled,
        ),
      ),
    );
    await reading.future;
    abort.complete();
    final closed = body.close();
    await result;
    await closed;
  });

  test('discards a response that arrives after cancellation', () async {
    final abort = Completer<void>();
    final sending = Completer<void>();
    final headers = Completer<http.StreamedResponse>();
    final discarded = Completer<void>();
    final body = StreamController<List<int>>(onCancel: discarded.complete);
    addTearDown(() {
      if (!headers.isCompleted) headers.completeError(StateError('test ended'));
      // On failure, an unread single-subscription stream may never finish close.
      body.close().ignore();
    });
    final transport = SourceTransport(
      client: MockClient.streaming((_, _) {
        sending.complete();
        return headers.future;
      }),
    );
    addTearDown(transport.close);
    final result = expectLater(
      transport.execute(
        RequestPlan(
          uri: Uri.parse('https://books.example/late'),
          method: 'GET',
          headers: const {},
        ),
        policy: SourceNetworkPolicy(allowedOrigins: {'https://books.example'}),
        abortTrigger: abort.future,
      ),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.cancelled,
        ),
      ),
    );
    await sending.future;
    abort.complete();
    await result;
    headers.complete(http.StreamedResponse(body.stream, 200));
    await discarded.future.timeout(const Duration(seconds: 1));
  });

  test('enforces its timeout when the HTTP client ignores abort', () async {
    final transport = SourceTransport(
      client: MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 20),
    );
    addTearDown(transport.close);

    await expectLater(
      transport
          .execute(
            RequestPlan(
              uri: Uri.parse('https://books.example/slow'),
              method: 'GET',
              headers: const {},
            ),
            policy: SourceNetworkPolicy(
              allowedOrigins: {'https://books.example'},
            ),
          )
          .timeout(const Duration(milliseconds: 200)),
      throwsA(
        isA<SourceTransportException>().having(
          (error) => error.kind,
          'kind',
          SourceTransportErrorKind.timeout,
        ),
      ),
    );
  });
}
