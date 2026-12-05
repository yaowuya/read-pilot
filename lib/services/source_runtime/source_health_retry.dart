import 'dart:async';

import 'request_plan.dart';
import 'response_envelope.dart';
import 'source_transport.dart';

/// Request state shared by the stages of one source health check.
final class SourceHealthRequestScope {
  SourceHealthRequestScope({required this.retryTransientRequests});

  static final _zoneKey = Object();
  static const _retryDelay = Duration(milliseconds: 200);
  // CORS may hide Retry-After on a browser-visible 503 response.
  static const _runsInBrowser = bool.fromEnvironment('dart.library.js_interop');

  static SourceHealthRequestScope? forRequest(Future<void>? abortTrigger) {
    final scope = Zone.current[_zoneKey] as SourceHealthRequestScope?;
    return identical(scope?.abortTrigger, abortTrigger) ? scope : null;
  }

  final bool retryTransientRequests;
  final _abort = Completer<void>();
  bool _timedOut = false;
  bool _retryReserved = false;
  int _retries = 0;

  Future<void> get abortTrigger => _abort.future;
  bool get isStopped => _abort.isCompleted;
  bool get timedOut => _timedOut;
  int get retries => _retries;

  Future<T> run<T>(Future<T> Function() operation) =>
      runZoned(operation, zoneValues: {_zoneKey: this});

  void stop({bool timedOut = false}) {
    if (isStopped) return;
    _timedOut = timedOut;
    _abort.complete();
  }

  Future<ResponseEnvelope> execute(
    SourceTransport transport,
    RequestPlan plan, {
    required SourceNetworkPolicy policy,
    required Future<void> Function() acquire,
  }) async {
    Future<ResponseEnvelope> send() =>
        transport.execute(plan, policy: policy, abortTrigger: abortTrigger);

    _throwIfStopped();
    try {
      return await send();
    } on SourceTransportException catch (error) {
      if (!_canRetry(plan, error)) rethrow;
      _retryReserved = true;
    }

    final delay = Completer<void>();
    final timer = Timer(_retryDelay, delay.complete);
    try {
      await Future.any<void>([delay.future, abortTrigger]);
    } finally {
      timer.cancel();
    }
    _throwIfStopped();
    await acquire();
    _throwIfStopped();
    _retries = 1;
    return send();
  }

  bool _canRetry(RequestPlan plan, SourceTransportException error) {
    if (!retryTransientRequests ||
        _retryReserved ||
        isStopped ||
        error.hasRetryAfter ||
        (_runsInBrowser && error.statusCode == 503) ||
        (plan.method != 'GET' && plan.method != 'HEAD')) {
      return false;
    }
    return switch ((error.kind, error.statusCode)) {
      // Transport labels an independent client abort as a network error.
      (SourceTransportErrorKind.network, _) => error.message != '书源请求已中止。',
      (SourceTransportErrorKind.timeout, _) ||
      (
        SourceTransportErrorKind.httpStatus,
        408 || 500 || 502 || 503 || 504,
      ) => true,
      _ => false,
    };
  }

  void _throwIfStopped() {
    if (isStopped) {
      throw const SourceTransportException(
        SourceTransportErrorKind.cancelled,
        '书源请求已取消。',
      );
    }
  }
}
