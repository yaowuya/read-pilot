import 'dart:async';

import 'package:flutter/services.dart';

/// 只向系统查询当前默认网络的传输类型；不以测速、SSID 或探测 URL 推断 Wi-Fi。
abstract final class DownloadNetwork {
  static const _channel = MethodChannel(
    'dev.readpilot.read_pilot/download_network',
  );

  /// 不支持、超时或系统无法归类时返回 null，由下载策略保守处理。
  static Future<bool?> activeWifi() async {
    try {
      return await _channel
          .invokeMethod<bool>('activeWifi')
          .timeout(const Duration(seconds: 2));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    }
  }
}
