// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:tray_manager/legacy.dart';

/// macOS actions cross a method channel by stable key. The legacy FFI bridge
/// drops queued clicks when discovery replaces a menu and removes its listeners.
/// Other platforms (and injected test trays) keep their existing implementation.
class HostTray {
  HostTray({TrayManager? legacy, bool? macOS})
    : _legacy = legacy ?? ((macOS ?? Platform.isMacOS) ? null : trayManager);

  static const channel = MethodChannel('adi2/host_tray');
  final TrayManager? _legacy;
  final _listeners = <TrayListener>[];

  void addListener(TrayListener listener) {
    if (_legacy case final legacy?) {
      legacy.addListener(listener);
      return;
    }
    _listeners.add(listener);
    channel.setMethodCallHandler((call) async {
      for (final listener in _listeners.toList()) {
        switch (call.method) {
          case 'menu':
            // The clicked snapshot may have closed just as discovery supplied
            // a newer one. Dispatch its stable key without a menu lookup.
            listener.onTrayMenuItemClick(
              MenuItem(key: call.arguments as String),
            );
          case 'leftClick':
            listener.onTrayIconMouseDown();
          case 'rightClick':
            listener.onTrayIconRightMouseDown();
        }
      }
    });
  }

  void removeListener(TrayListener listener) {
    if (_legacy case final legacy?) {
      legacy.removeListener(listener);
    } else {
      _listeners.remove(listener);
      if (_listeners.isEmpty) channel.setMethodCallHandler(null);
    }
  }

  Future<void> setIcon(String path, {bool isTemplate = false}) async {
    if (_legacy case final legacy?) {
      await legacy.setIcon(path, isTemplate: isTemplate);
    } else {
      final bytes = await rootBundle.load(path);
      await channel.invokeMethod<void>('icon', {
        'bytes': bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        ),
        'template': isTemplate,
      });
    }
  }

  Future<void> setToolTip(String text) async {
    if (_legacy case final legacy?) {
      await legacy.setToolTip(text);
    } else {
      await channel.invokeMethod<void>('tooltip', text);
    }
  }

  Future<void> setContextMenu(Menu menu) async {
    if (_legacy case final legacy?) {
      await legacy.setContextMenu(menu);
    } else {
      await channel.invokeMethod<void>('menu', menu.toJson());
    }
  }

  Future<void> popUpContextMenu() async {
    if (_legacy case final legacy?) {
      await legacy.popUpContextMenu();
    } else {
      await channel.invokeMethod<void>('popup');
    }
  }

  Future<void> destroy() async {
    if (_legacy case final legacy?) {
      await legacy.destroy();
    } else {
      await channel.invokeMethod<void>('destroy');
    }
  }
}
