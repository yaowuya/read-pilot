import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'read_aloud.dart';

final class AndroidReadAloudEngine implements ReadAloudEngine {
  AndroidReadAloudEngine({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'dev.readpilot.read_pilot/read_aloud';
  final MethodChannel _channel;

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<void> speak(String text, {double rate = 1}) async {
    if (!isSupported) throw UnsupportedError('仅 Android 设备支持本机朗读。');
    // The native result belongs to this request until its utterance ends. A
    // delayed callback for an old utterance can never complete a newer one.
    await _channel.invokeMethod<void>('speak', {'text': text, 'rate': rate});
  }

  @override
  Future<void> stop() async {
    if (isSupported) await _channel.invokeMethod<void>('stop');
  }
}
