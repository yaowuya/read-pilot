import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/services/android_read_aloud.dart';
import 'package:read_pilot/services/read_aloud.dart';

class _FakeReadAloudEngine implements ReadAloudEngine {
  final spoken = <String>[];
  final started = Completer<void>();
  final completed = Completer<void>();
  var stops = 0;

  @override
  Future<void> speak(String text, {double rate = 1}) {
    spoken.add(text);
    if (!started.isCompleted) started.complete();
    return completed.future;
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

class _RejectingStopEngine implements ReadAloudEngine {
  var stops = 0;

  @override
  Future<void> speak(String text, {double rate = 1}) async {}

  @override
  Future<void> stop() async {
    stops++;
    throw StateError('本机朗读服务已关闭。');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Android sends the selected speed and waits for an utterance result',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel(AndroidReadAloudEngine.channelName);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final started = Completer<void>();
      final done = Completer<void>();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'speak') {
          started.complete();
          await done.future;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final engine = AndroidReadAloudEngine(channel: channel);
      var finished = false;
      final speaking = engine
          .speak('本机中文', rate: 1.25)
          .then((_) => finished = true);
      await started.future;
      expect(finished, isFalse);
      expect(calls.single.arguments, {'text': '本机中文', 'rate': 1.25});
      await engine.stop();
      expect(calls.map((c) => c.method), ['speak', 'stop']);
      done.complete();
      await speaking;
      expect(finished, isTrue);
    },
  );

  test(
    'device read aloud stops stale playback without reviving state',
    () async {
      final engine = _FakeReadAloudEngine();
      final controller = ReadAloudController(engine: engine, supported: true);

      final pending = controller.start('本机朗读文本。');
      await engine.started.future;
      expect(controller.state, ReadAloudState.speaking);
      expect(engine.spoken, ['本机朗读文本。']);

      await controller.stop();
      expect(controller.state, ReadAloudState.idle);
      expect(engine.stops, 1);

      engine.completed.complete();
      await pending;
      expect(controller.state, ReadAloudState.idle);
    },
  );

  test('unsupported read aloud never invokes an engine', () async {
    final engine = _FakeReadAloudEngine();
    final controller = ReadAloudController(engine: engine, supported: false);

    await controller.start('不会发送给朗读引擎。');

    expect(controller.state, ReadAloudState.unavailable);
    expect(engine.spoken, isEmpty);
  });

  test(
    'disposing safely ignores a redundant local engine stop failure',
    () async {
      final engine = _RejectingStopEngine();
      final controller = ReadAloudController(engine: engine, supported: true);

      controller.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(engine.stops, 1);
    },
  );

  test(
    'long paragraphs use bounded utterances without dropping text or splitting surrogates',
    () {
      final paragraphs = ['${'x' * 799}📖${'y' * 9000}', '第二段。'];
      final script = ReadAloudText(paragraphs);
      var cursor = 0;
      final chunks = <String>[];
      while (cursor < script.text.length) {
        final end = script.chunkEnd(cursor);
        final chunk = script.text.substring(cursor, end);
        expect(chunk.length, inInclusiveRange(1, 800));
        expect(chunk.codeUnitAt(0) & 0xfc00, isNot(0xdc00));
        chunks.add(chunk);
        cursor = end;
      }
      expect(chunks.join(), paragraphs.join('\n'));
      expect(script.safeOffset(800), 799);
      expect(
        script.text.substring(ReadAloudText.paragraphOffset(paragraphs, 1)),
        '第二段。',
      );
    },
  );
}
