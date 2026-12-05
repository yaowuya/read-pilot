import 'dart:async';

/// In-memory HTTP inspection for one explicit source debugger action.
class SourceDebugTrace {
  static const maxRequests = 16;
  static const maxPreviewLength = 2048;
  static const maxTargetLength = 320;
  static final _zoneKey = Object();

  static SourceDebugTrace? get current =>
      (Zone.current[_zoneKey] as _DebugTraceScope?)?.trace;

  late final _scope = _DebugTraceScope(this);
  final _requests = <SourceDebugRequest>[];
  int _omittedRequests = 0;
  bool _closed = false;

  List<SourceDebugRequest> get requests => List.unmodifiable(_requests);
  int get omittedRequests => _omittedRequests;

  Future<T> run<T>(Future<T> Function() action) async {
    try {
      return await runZoned(action, zoneValues: {_zoneKey: _scope});
    } finally {
      close();
    }
  }

  SourceDebugRequest? startRequest({
    required String method,
    required Uri uri,
    required int bodyBytes,
    required String? contentType,
  }) {
    if (_closed) return null;
    if (_requests.length == maxRequests) {
      _omittedRequests++;
      return null;
    }
    // The transport has already authorized this URI. Retain only origin/path.
    final path = uri.path.isEmpty ? '/' : uri.path;
    final request = SourceDebugRequest._(
      method: _limitLabel(method, 32),
      target: _limitLabel('${uri.origin}$path', maxTargetLength),
      requestBodyBytes: bodyBytes,
      requestContentType: _mediaType(contentType),
    );
    _requests.add(request);
    return request;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _scope.trace = null;
    for (final request in _requests) {
      request.finish();
    }
  }
}

// A pending rate-limit future can retain its zone after the sheet closes.
final class _DebugTraceScope {
  _DebugTraceScope(this.trace);

  SourceDebugTrace? trace;
}

/// Metadata for one HTTP attempt, including any response observed before stop.
class SourceDebugRequest {
  SourceDebugRequest._({
    required this.method,
    required this.target,
    required this.requestBodyBytes,
    required this.requestContentType,
  });

  final String method;
  final String target;
  final int requestBodyBytes;
  final String? requestContentType;
  final _watch = Stopwatch()..start();
  int? _statusCode;
  String? _responseContentType;
  int? _declaredResponseBytes;
  int? _responseBodyBytes;
  String? _preview;
  bool _previewTruncated = false;

  Duration get elapsed => _watch.elapsed;
  int? get statusCode => _statusCode;
  String? get responseContentType => _responseContentType;
  int? get declaredResponseBytes => _declaredResponseBytes;
  int? get responseBodyBytes => _responseBodyBytes;
  String? get preview => _preview;
  bool get previewTruncated => _previewTruncated;

  void receive({
    required int statusCode,
    required String? contentType,
    required int? contentLength,
  }) {
    if (!_watch.isRunning) return;
    _statusCode = statusCode;
    _responseContentType = _mediaType(contentType);
    _declaredResponseBytes = contentLength;
  }

  void bodyRead(int bytes) {
    if (_watch.isRunning) _responseBodyBytes = bytes;
  }

  void previewText(String text) {
    if (!_watch.isRunning || text.isEmpty) return;
    var end = SourceDebugTrace.maxPreviewLength;
    if (text.length <= end) {
      _preview = text;
      return;
    }
    _previewTruncated = true;
    final lastUnit = text.codeUnitAt(end - 1);
    if (lastUnit >= 0xd800 && lastUnit <= 0xdbff) end--;
    _preview = _copyPrefix(text, end);
  }

  void finish() => _watch.stop();
}

final _mediaTypePattern = RegExp(
  r'^[a-z0-9][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$',
  caseSensitive: false,
);

String? _mediaType(String? header) {
  if (header == null) return null;
  final separator = header.indexOf(';');
  final type = (separator < 0 ? header : header.substring(0, separator)).trim();
  if (type.length > 96 || !_mediaTypePattern.hasMatch(type)) return null;
  return _copyPrefix(type.toLowerCase(), type.length);
}

String _limitLabel(String value, int limit) =>
    value.length <= limit ? value : '${_copyPrefix(value, limit - 1)}…';

// Copy the prefix so the trace cannot keep a large backing string alive.
String _copyPrefix(String value, int length) =>
    String.fromCharCodes(value.codeUnits.take(length));
