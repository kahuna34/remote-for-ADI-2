import 'package:adi2_remote/desktop/desktop_windows.dart';
import 'package:adi2_remote/host/host_client.dart';

/// Only the window kind belongs on the command line, never host credentials.
class AuxiliaryWindowArguments {
  const AuxiliaryWindowArguments(this.kind, {this.deviceId, this.windowId});
  final String? deviceId, windowId;
  final AuxiliaryWindow kind;

  static AuxiliaryWindowArguments? parse(List<String> arguments) {
    final flags = arguments
        .where((a) => a.startsWith('--window') && !a.startsWith('--window-id='))
        .toList();
    if (flags.isEmpty) return null;
    final deviceFlags = arguments
        .where((a) => a.startsWith('--device='))
        .toList();
    final deviceId = deviceFlags.length == 1
        ? deviceFlags.single.substring(9)
        : null;
    if (deviceId != null && !RegExp(r'^[a-f0-9]{64}$').hasMatch(deviceId)) {
      throw const FormatException('Invalid window device');
    }
    final windowFlags = arguments
        .where((a) => a.startsWith('--window-id='))
        .toList();
    final windowId = windowFlags.length == 1
        ? windowFlags.single.substring(12)
        : null;
    if (windowId != null && !RegExp(r'^[a-f0-9]{64}$').hasMatch(windowId)) {
      throw const FormatException('Invalid window ID');
    }
    if (flags.length == 1 &&
        arguments.length ==
            1 + (deviceId == null ? 0 : 1) + (windowId == null ? 0 : 1)) {
      for (final kind in AuxiliaryWindow.values) {
        if (flags.single == '--window=${kind.name}') {
          return AuxiliaryWindowArguments(
            kind,
            deviceId: deviceId,
            windowId: windowId,
          );
        }
      }
    }
    throw const FormatException('Invalid auxiliary window arguments');
  }
}

HostCredentials decodeWindowCredentials(Object? value) {
  try {
    final credentials = HostCredentials.fromJson(
      Map<String, dynamic>.from(value as Map),
    );
    if (credentials.host.address.trim().isEmpty ||
        credentials.host.address != credentials.host.address.trim() ||
        credentials.host.port < 1 ||
        credentials.host.port > 65535 ||
        credentials.host.id.isEmpty ||
        credentials.deviceId.isEmpty ||
        credentials.key.isEmpty) {
      throw const FormatException();
    }
    return credentials;
  } catch (_) {
    throw const FormatException('Invalid window credentials');
  }
}
