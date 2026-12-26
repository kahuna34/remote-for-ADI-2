import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/desktop/host_interface.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:crypto/crypto.dart';

import 'desktop_midi.dart';
import 'host_analyzer.dart';
import 'host_server.dart';
import 'host_device_startup.dart';
import 'isolated_host_analyzer.dart';

String hostDeviceId(String key) => sha256.convert(utf8.encode(key)).toString();

// Keep the worker factory's captured context limited to a sendable name. The
// device-rate callback stays on the UI isolate and reads its live controller.
HostAnalyzerCapture Function() _linuxDeviceCapture(String name) =>
    () => LinuxHostAnalyzerCapture(deviceName: name);

HostAnalyzer deviceAnalyzer(
  HostMidiDevice device, {
  int? Function()? deviceRate,
}) => Platform.isLinux
    ? IsolatedHostAnalyzer(
        deviceRate: deviceRate,
        captureFactory: _linuxDeviceCapture(device.captureName),
      )
    : HostAnalyzer(
        capture: NativeHostAnalyzerCapture(
          deviceId: hostDeviceId(device.key),
          deviceName: device.captureName,
        ),
      );

/// The process retains every known device, including detached ones. A pinned
/// transport never opens another unit when its own USB connection disappears.
class HostDevices {
  HostDevices({
    required this.server,
    required this.primary,
    required this.local,
    this.startup,
    HostClient Function()? clientFactory,
    this.analyzerFactory,
  }) : _clientFactory = clientFactory ?? HostClient.new;
  final HostClient Function() _clientFactory;
  final HostAnalyzer Function(HostMidiDevice)? analyzerFactory;
  HostAnalyzer _makeAnalyzer(HostMidiDevice device) =>
      analyzerFactory?.call(device) ??
      deviceAnalyzer(
        device,
        deviceRate: () {
          final rate =
              controllers[hostDeviceId(device.key)]?.status?.internalRate;
          final khz = double.tryParse((rate ?? '').replaceAll('k', ''));
          return khz == null ? null : (khz * 1000).round();
        },
      );
  final HostServer server;
  final DesktopMidi primary;
  final HostCredentials? local;
  final HostDeviceStartup? startup;
  final devices = <String, HostMidiDevice>{};
  final ports = <String, DesktopMidi>{};
  final controllers = <String, Adi2Controller>{};
  bool _closed = false;
  String? primaryId;
  Set<String> _present = {};

  Future<void> refresh() async {
    if (_closed) return;
    await primary.detect();
    if (_closed) return;
    final found = primary.devices;
    if (primaryId == null && found.isNotEmpty) {
      final first =
          found.where((d) => d.key == primary.preferredDevice).firstOrNull ??
          found.first;
      primaryId = hostDeviceId(first.key);
      primary.preferredDevice = first.key;
      primary.pinned = true;
      AppSettings.instance.devicePreferenceNamespace =
          '${hostPreferencePrefixFor(Platform.operatingSystem)}device_${primaryId}_preferences';
    }
    for (final device in found) {
      final id = hostDeviceId(device.key);
      devices[id] = device;
      if (ports.containsKey(id)) continue;
      final isPrimary = id == primaryId;
      final port = isPrimary ? primary : primary.forDevice(device);
      ports[id] = port;
      final runtime = isPrimary
          ? server
          : HostServer(
              id: server.id,
              name: server.name,
              pairing: server.pairing,
              midi: port,
              persist: server.persist,
              player: server.player,
              analyzer: _makeAnalyzer(device),
            );
      if (isPrimary && runtime.targetId == null) {
        await runtime.analyzer.dispose();
        runtime.analyzer = _makeAnalyzer(device);
      }
      runtime.describeDevice(id, device.label);
      if (!isPrimary) server.addDevice(runtime);
      port.onLost = runtime.usbLost;
    }
    for (final entry in ports.entries) {
      final device = devices[entry.key]!;
      final present = found.any((d) => d.key == device.key);
      server.setDevicePresent(entry.key, present);
      if (!identical(entry.value, primary)) await entry.value.detect();
    }
    startup?.updateDevices(found.map((d) => hostDeviceId(d.key)));
    // Controllers can probe settings by writing. Do not start one merely
    // because discovery found a second device, even during hidden autostart.
    for (final id in devices.keys) {
      if (startup == null || startup!.selectedDevice == id) {
        await activateDevice(id);
        if (_closed) return;
      }
    }
    await server.reconnectDevices();
    final present = found.map((d) => d.key).toSet();
    if (present.length != _present.length || !present.containsAll(_present)) {
      _present = present;
      await server.restartAnalyzers();
    }
  }

  Future<void> activateDevice(String id) async {
    if (_closed || local == null || controllers.containsKey(id)) return;
    if (!devices.containsKey(id)) throw ArgumentError('Unknown device');
    final ctrl = Adi2Controller(
      host: _clientFactory(),
      windowHost: local!.forDevice(id),
      windowHostLocal: true,
    );
    controllers[id] = ctrl;
    await ctrl.start();
  }

  void dispose() {
    _closed = true;
    for (final ctrl in controllers.values) {
      ctrl.dispose();
    }
    controllers.clear();
  }
}
