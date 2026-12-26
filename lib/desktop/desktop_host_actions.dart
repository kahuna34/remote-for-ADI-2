import 'package:flutter/widgets.dart';

/// Presentation bridge to the host's existing pairing/management menu.
/// No credentials or transport commands cross this scope.
class DesktopHostActions extends InheritedWidget {
  const DesktopHostActions({
    super.key,
    required this.clientCount,
    required this.onPair,
    this.onQuit,
    this.clients = const [],
    this.version,
    this.devices = const [],
    this.selectedDevice,
    this.onSelectDevice,
    this.onOpenDeviceWindow,
    this.deviceChanging = false,
    this.deviceNotice = false,
    required super.child,
  });
  final int clientCount;
  final List<DesktopHostClient> clients;
  final String? version;
  final VoidCallback? onPair, onQuit;
  final List<DesktopHostDevice> devices;
  final String? selectedDevice;
  final Future<void> Function(String)? onSelectDevice;
  final Future<void> Function(String)? onOpenDeviceWindow;
  final bool deviceChanging, deviceNotice;

  static DesktopHostActions? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopHostActions>();

  @override
  bool updateShouldNotify(DesktopHostActions oldWidget) =>
      clientCount != oldWidget.clientCount ||
      clients != oldWidget.clients ||
      version != oldWidget.version ||
      devices != oldWidget.devices ||
      selectedDevice != oldWidget.selectedDevice ||
      onSelectDevice != oldWidget.onSelectDevice ||
      onOpenDeviceWindow != oldWidget.onOpenDeviceWindow ||
      deviceChanging != oldWidget.deviceChanging ||
      deviceNotice != oldWidget.deviceNotice ||
      onPair != oldWidget.onPair ||
      onQuit != oldWidget.onQuit;
}

/// A session-local port ID and a privacy-preserving display label.
class DesktopHostDevice {
  const DesktopHostDevice({
    required this.id,
    required this.label,
    this.connected = true,
  });
  final String id, label;
  final bool connected;
}

/// Only presentation metadata; never pairing IDs, keys or serial numbers.
class DesktopHostClient {
  const DesktopHostClient({required this.name, this.type});
  final String name;
  final String? type;
}
