import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

enum ReadAloudState { idle, speaking, unavailable, error }

abstract interface class ReadAloudEngine {
  /// Completes when this utterance ends or is stopped, not when it is queued.
  Future<void> speak(String text, {double rate = 1});
  Future<void> stop();
}

/// Android TTS does not expose a seekable audio file. Estimate time from text,
/// but start and finish actual bounded utterances at valid UTF-16 boundaries.
class ReadAloudText {
  ReadAloudText(List<String> paragraphs) : text = paragraphs.join('\n');

  final String text;
  static const _chunkLimit = 800;
  static const _charactersPerSecond = 4;
  static final _punctuation = RegExp(r'[。！？.!?\n]');

  static int paragraphOffset(List<String> paragraphs, int paragraph) =>
      paragraphs
          .take(paragraph.clamp(0, paragraphs.length))
          .fold<int>(0, (n, p) => n + p.length + 1);

  int safeOffset(int offset) {
    final i = offset.clamp(0, text.length);
    if (i > 0 && i < text.length && (text.codeUnitAt(i) & 0xfc00) == 0xdc00) {
      return i - 1;
    }
    return i;
  }

  int chunkEnd(int start) {
    final end = safeOffset(math.min(start + _chunkLimit, text.length));
    if (end == text.length) return end;
    final tailStart = start + _chunkLimit ~/ 2;
    final breakAt = text.substring(tailStart, end).lastIndexOf(_punctuation);
    return breakAt < 0 ? end : tailStart + breakAt + 1;
  }

  int offsetAfterSeconds(double seconds, double rate) =>
      (seconds * _charactersPerSecond * rate).round();
  int secondsAt(int offset, double rate) =>
      (offset / (_charactersPerSecond * rate)).ceil();
}

final class ReadAloudController extends ChangeNotifier {
  ReadAloudController({ReadAloudEngine? engine, bool? supported})
    : _engine = engine,
      _supported = supported ?? engine != null;

  final ReadAloudEngine? _engine;
  final bool _supported;
  var _state = ReadAloudState.idle;
  var _generation = 0;
  var _disposed = false;

  ReadAloudState get state => _state;
  bool get isSupported => _supported;
  bool get isSpeaking => _state == ReadAloudState.speaking;

  /// Returns true only for a natural completion. A late native result after
  /// stop/seek/background must not advance the next chunk or rewind the UI.
  Future<bool> start(String text, {double rate = 1}) async {
    final generation = ++_generation;
    if (!_supported || _engine == null) {
      _setState(ReadAloudState.unavailable);
      return false;
    }
    final value = text.trim();
    if (value.isEmpty) {
      _setState(ReadAloudState.error);
      return false;
    }
    _setState(ReadAloudState.speaking);
    try {
      await _engine.speak(value, rate: rate);
      if (generation != _generation) return false;
      _setState(ReadAloudState.idle);
      return true;
    } on Object {
      if (generation == _generation) _setState(ReadAloudState.error);
      return false;
    }
  }

  Future<void> stop() async {
    _generation++;
    _setState(ReadAloudState.idle);
    try {
      await _engine?.stop();
    } on Object {
      // Some system engines reject a redundant stop.
    }
  }

  void _setState(ReadAloudState value) {
    if (_disposed || _state == value) return;
    _state = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
