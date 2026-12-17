import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// LSUIElement keeps hidden processes in the menu bar. Every visible host
/// window, including a separate device/EQ/analyzer process, gets a Dock entry.
class DesktopActivation {
  static const _channel = MethodChannel('adi2/host_window');
  static void onReopen(Future<void> Function() open) {
    if (Platform.isMacOS) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'reopen') await open();
      });
      unawaited(_channel.invokeMethod<void>('ready').catchError((Object _) {}));
    }
  }

  static Future<void> present() async {
    if (Platform.isMacOS) {
      await _channel.invokeMethod<void>('present');
    }
  }

  static Future<void> hide() async {
    if (Platform.isMacOS) await _channel.invokeMethod<void>('hide');
  }
}
