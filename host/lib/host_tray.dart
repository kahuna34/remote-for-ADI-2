// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi;
import 'package:tray_manager/legacy.dart';
// ignore: implementation_imports
import 'package:tray_manager/src/menu.dart' show NativeMenuBinding;

/// Shows [menu] in the Linux panel and returns the call that frees it.
typedef LinuxTrayMenu = void Function() Function(
  Menu menu,
  void Function(MenuItem) onClick,
);

/// macOS actions cross a method channel by stable key. The legacy FFI bridge
/// drops queued clicks when discovery replaces a menu and removes its listeners.
/// Other platforms (and injected test trays) keep their existing implementation.
class HostTray {
  HostTray({
    TrayManager? legacy,
    bool? macOS,
    LinuxTrayMenu? linuxMenu,
    this.linuxMenuGrace = const Duration(seconds: 60),
  }) : _legacy = legacy ?? ((macOS ?? Platform.isMacOS) ? null : trayManager) {
    _linuxMenu =
        linuxMenu ??
        (Platform.isLinux && legacy == null && _legacy != null
            ? _showLinuxMenu
            : null);
  }

  /// cnativeapi (0.5.10, unchanged in 0.6.3) keeps raw GtkWidget pointers of
  /// the exported menu until the panel fetches the next layout. tray_manager
  /// frees the previous menu at once, so a late GNOME query for an old item
  /// crashed the host (general protection fault in AppendMenuItemProperties,
  /// 21.12.2026). Replaced menus therefore stay alive for this long.
  final Duration linuxMenuGrace;
  late final LinuxTrayMenu? _linuxMenu;
  String? _linuxSignature;
  void Function()? _freeLinuxMenu;

  void Function() _showLinuxMenu(Menu menu, void Function(MenuItem) onClick) {
    // Created by setIcon, which the host always calls first.
    final icon = _legacy!.trayIcon;
    if (icon == null) throw StateError('Tray icon missing');
    final binding = NativeMenuBinding(menu, onItemClicked: onClick);
    icon.setContextMenu(binding.menu);
    icon.setContextMenuTrigger(nativeapi.ContextMenuTrigger.rightClicked);
    return binding.dispose;
  }

  void _clicked(MenuItem item) {
    item.onClick?.call(item);
    for (final listener in _listeners.toList()) {
      listener.onTrayMenuItemClick(item);
    }
  }

  /// Menu content without the ids, which differ for every new [MenuItem].
  static String _signature(Menu menu) => jsonEncode(
    menu.toJson(),
    toEncodable: (value) => value.toString(),
  ).replaceAll(RegExp(r'"id":\d+,?'), '');

  static const channel = MethodChannel('adi2/host_tray');
  final TrayManager? _legacy;
  final _listeners = <TrayListener>[];

  void addListener(TrayListener listener) {
    if (_legacy case final legacy?) {
      legacy.addListener(listener);
      if (_linuxMenu != null) _listeners.add(listener);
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
      _listeners.remove(listener);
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
    if (_linuxMenu case final show?) {
      // Device updates arrive many times per second; only real changes count.
      final signature = _signature(menu);
      if (signature == _linuxSignature) return;
      final previous = _freeLinuxMenu;
      _freeLinuxMenu = show(menu, _clicked);
      _linuxSignature = signature;
      if (previous != null) Timer(linuxMenuGrace, previous);
      return;
    }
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
      final previous = _freeLinuxMenu;
      _freeLinuxMenu = null;
      _linuxSignature = null;
      if (previous != null) Timer.run(previous);
    } else {
      await channel.invokeMethod<void>('destroy');
    }
  }
}
