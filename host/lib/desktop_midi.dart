import 'package:adi2_remote/device/adi2_name.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/supported_models.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';

import 'host_server.dart';
import 'windows_pnp.dart';
import 'windows_midi.dart';
import 'host_log.dart';
import 'midi_helper_protocol.dart';

class HostMidiDevice {
  const HostMidiDevice({
    required this.id,
    required this.portName,
    required this.name,
    required this.key,
    required this.label,
    this.inputId,
    this.outputId,
  });
  final String id, portName, name, key, label;
  final int? inputId, outputId;

  String? get serial =>
      RegExp(r'^serial:(\d+)$').firstMatch(key)?.group(1) ??
      RegExp(r'\((\d+)\)').firstMatch(name)?.group(1);

  /// Recording always uses transport identity, never the shortened UI label.
  String get captureName {
    final number = serial;
    if (number == null) return name;
    final model = name
        .replaceFirst(RegExp(r'\s*\(\d+\).*$'), '')
        .replaceFirst(RegExp(r'\s*(?:…|\.\.\.)\d+.*$'), '');
    return '$model ($number)';
  }
}

class DesktopMidi implements HostMidiPort {
  // Discovery must run even before any port is open (no setup subscription
  // exists yet). USB enumeration may precede the CoreMIDI/WinMM port.
  static const discoveryInterval = Duration(seconds: 1);
  static const setupSettle = Duration(milliseconds: 250);
  DesktopMidi({
    MidiCommand? command,
    TargetPlatform? platform,
    Future<List<String>> Function()? windowsNameQuery,
    Future<List<String>> Function()? macNameQuery,
    Future<Map<String, String>> Function()? macPortNameQuery,
    this.preferredDevice,
    this.pinned = false,
    this.enumerateAll = false,
    this.savePreferredDevice,
    MidiProcessStarter? processStarter,
    String? helperExecutable,
  }) : _starter = processStarter,
       _helperExecutable = helperExecutable,
       command = command ?? MidiCommand(),
       _windowsMidi = WindowsMidi(
         starter: processStarter,
         executable: helperExecutable,
       ),
       _platform =
           platform ??
           (Platform.isMacOS
               ? TargetPlatform.macOS
               : Platform.isLinux
               ? TargetPlatform.linux
               : TargetPlatform.windows),
       _windowsNameQuery = windowsNameQuery ?? windowsPresentDeviceNames,
       _macNameQuery = macNameQuery ?? macUsbProductNames,
       _macPortNameQuery = macPortNameQuery ?? macPortNames;

  final WindowsMidi _windowsMidi;
  MidiHelperSession? _windowsSession;
  Future<void>? _closing;
  Future<String>? _pendingOpen;
  int? _pendingGeneration;
  int _generation = 0;
  bool windowsPnpUnreliable = false;
  bool _pnpSeen = false;

  final MidiCommand command;
  final TargetPlatform _platform;
  final Future<List<String>> Function() _windowsNameQuery, _macNameQuery;
  final Future<Map<String, String>> Function() _macPortNameQuery;
  String? preferredDevice;
  bool pinned;
  final bool enumerateAll;

  DesktopMidi forDevice(HostMidiDevice device) => DesktopMidi(
    command: command,
    platform: _platform,
    windowsNameQuery: _windowsNameQuery,
    macNameQuery: _macNameQuery,
    macPortNameQuery: _macPortNameQuery,
    preferredDevice: device.key,
    pinned: true,
    enumerateAll: true,
    processStarter: _processStarter,
    helperExecutable: _helperExecutable,
  );
  MidiProcessStarter? get _processStarter => _starter;
  final MidiProcessStarter? _starter;
  final String? _helperExecutable;
  final Future<void> Function(String)? savePreferredDevice;
  List<HostMidiDevice> devices = const [];
  String? selectedDevice;
  HostMidiDevice? _selected;
  VoidCallback? onDevicesChanged;
  Future<List<String>>? _windowsNames;
  // HostServer subscribes once; this stream lives across USB sessions.
  final _packets = StreamController<Uint8List>.broadcast();
  MidiDevice? _device;
  String? _deviceName;
  StreamSubscription<dynamic>? _rx, _setup;
  VoidCallback? onLost;
  bool get portInUse =>
      _pendingOpen != null || _device != null || _windowsSession != null;
  bool? windowsPnpPresent;
  @override
  Stream<Uint8List> get packets => _packets.stream;
  String? get _detectedName {
    if (devices.isEmpty) return null;
    if (pinned) {
      final target = devices.where((d) => d.key == preferredDevice).firstOrNull;
      return target == null ? null : displayName(_deviceName ?? target.name);
    }
    return displayName(_deviceName ?? _preferred(devices).name);
  }

  /// Erkennt einen angeschlossenen ADI-2, ohne den MIDI-Port zu öffnen, und
  /// liefert Modell und Seriennummer für die Anzeige im Menü.
  Future<String?> detect() async {
    if (_pendingOpen != null) {
      try {
        await _pendingOpen;
      } catch (_) {
        // Detection must still work after an unsuccessful open.
      }
    }
    var generation = _generation;
    if (_platform == TargetPlatform.windows) {
      windowsPnpPresent = null;
      final names = windowsPnpUnreliable
          ? const <String>[]
          : await _queryWindowsNames();
      if (generation != _generation) return _detectedName;
      if (!windowsPnpUnreliable) windowsPnpPresent = names.isNotEmpty;
      if (names.isNotEmpty) {
        windowsPnpUnreliable = false;
        // PnP is authoritative for presence; WinMM identifies selectable ports.
        // Keep single-device detection working even with a stale WinMM list.
        if (!pinned &&
            !enumerateAll &&
            names.length == 1 &&
            (_selected == null || devices.length <= 1)) {
          final oldSerial = _selected == null ? null : _serial(_selected!.name);
          final presentSerial = _serial(names.single);
          if (oldSerial != null &&
              presentSerial != null &&
              oldSerial != presentSerial) {
            await _lostDevice(generation);
          }
          _setDevices(_describe([('pnp', names.single, null, null)], names));
          return _detectedName;
        }
        final ports = await _windowsMidi.list();
        if (generation != _generation) return _detectedName;
        _setDevices(_describeWindows(ports, names));
        if (_selected != null && !devices.any(_matchesSelected)) {
          await _lostDevice(generation);
        }
        return _detectedName;
      }
      // On systems whose PnP names never expose ADI-2, a fresh helper can
      // establish the fallback at any time, including after a later hotplug.
      if (windowsPnpUnreliable || !_pnpSeen) {
        final ports = await _windowsMidi.list();
        if (generation != _generation) return _detectedName;
        final candidates = _describeWindows(ports, names);
        _setDevices(candidates);
        if (candidates.isNotEmpty) {
          windowsPnpUnreliable = true;
          if (_selected != null && !candidates.any(_matchesSelected)) {
            await _lostDevice(generation);
          }
          return _detectedName;
        }
      }
      if (generation == _generation && _windowsSession != null) {
        final closing = close();
        onLost?.call();
        await closing;
      }
      _setDevices(const []);
      return null;
    }
    var candidates = await _candidates();
    if (generation != _generation) return _detectedName;
    // CoreMIDI may publish a transient empty list during a property change.
    // Require a settled second observation before invalidating an open port.
    if (_platform == TargetPlatform.macOS &&
        _device != null &&
        !candidates.any((d) => d.id == _device!.id)) {
      await Future<void>.delayed(setupSettle);
      if (generation != _generation) return _detectedName;
      candidates = await _candidates();
      if (generation != _generation) return _detectedName;
    }
    if (generation == _generation &&
        _device != null &&
        !candidates.any((d) => d.id == _device!.id)) {
      await _lostDevice(generation);
      generation = _generation;
    }
    final described = await _describeDevices(candidates);
    if (generation != _generation) return _detectedName;
    _setDevices(described);
    if (described.isEmpty) return null;
    return _detectedName;
  }

  Future<List<MidiDevice>> _candidates() async {
    _configure();
    final all = await command.devices ?? [];
    final named = Adi2Controller.autoConnectCandidates(all, _platform);
    if (_platform != TargetPlatform.macOS) return named;
    // CoreMIDI entity names can all be "Port 1". Resolve their parent devices
    // before filtering; unrelated generic MIDI ports are never candidates.
    final names = await _macPortNameQuery();
    return all
        .where(
          (d) =>
              d.id == _device?.id ||
              named.contains(d) ||
              isAdi2Name(names[d.id] ?? ''),
        )
        .toList();
  }

  static Future<Map<String, String>> macPortNames() async {
    if (!Platform.isMacOS) return const {};
    try {
      return Map<String, String>.from(
        await const MethodChannel('adi2.host.midi_devices')
                .invokeMapMethod<String, String>('names') ??
            {},
      );
    } catch (_) {
      return const {};
    }
  }

  HostMidiDevice _preferred(List<HostMidiDevice> candidates) {
    final exact = candidates.where((d) => d.key == preferredDevice).firstOrNull;
    if (exact != null) return exact;
    if (pinned) throw const HostUsbException('usb_missing');
    // Keep an earlier port-name choice valid when serial metadata becomes
    // available later, or when ALSA assigns a different numeric client ID.
    final counts = <String, int>{};
    for (final device in candidates) {
      final port = _stablePortName(device.portName);
      final occurrence = counts.update(port, (n) => n + 1, ifAbsent: () => 1);
      final duplicate =
          candidates.where((d) => _stablePortName(d.portName) == port).length >
          1;
      if (preferredDevice == 'port:$port${duplicate ? '#$occurrence' : ''}') {
        return device;
      }
    }
    return candidates.first;
  }

  bool _matchesSelected(HostMidiDevice candidate) =>
      _selected != null &&
      (candidate.key == _selected!.key ||
          (candidate.id == _selected!.id &&
              (_serial(candidate.name) == null ||
                  _serial(_selected!.name) == null)));

  void _setDevices(List<HostMidiDevice> found) {
    final selected = found.isEmpty
        ? null
        : _selected == null
        ? (pinned
              ? found.where((d) => d.key == preferredDevice).firstOrNull?.id
              : _preferred(found).id)
        : found.where(_matchesSelected).firstOrNull?.id;
    final changed =
        selected != selectedDevice ||
        found.length != devices.length ||
        found.indexed.any((entry) {
          final old = devices[entry.$1], next = entry.$2;
          return old.id != next.id ||
              old.name != next.name ||
              old.label != next.label ||
              old.key != next.key;
        });
    devices = List.unmodifiable(found);
    selectedDevice = selected;
    if (changed) onDevicesChanged?.call();
  }

  /// Called only inside HostServer's serialized USB transition, after close.
  Future<void> selectDevice(String id) async {
    final target = devices.where((d) => d.id == id).firstOrNull;
    if (target == null) throw const HostUsbException('usb_missing');
    await savePreferredDevice?.call(target.key);
    preferredDevice = target.key;
    _setDevices(devices);
  }

  Future<List<HostMidiDevice>> _describeDevices(
    List<MidiDevice> candidates,
  ) async {
    if (candidates.isEmpty) return const [];
    final native = _platform == TargetPlatform.macOS
        ? Map<String, String>.of(await _macPortNameQuery())
        : <String, String>{};
    // A live port ID still denotes the opened unit when CoreMIDI parent
    // properties momentarily disappear. Keep its serial transport identity.
    if (_selected != null &&
        candidates.any((d) => d.id == _selected!.id) &&
        _platform == TargetPlatform.macOS &&
        !isAdi2Name(native[_selected!.id] ?? '')) {
      native[_selected!.id] = _selected!.name;
    }
    final needsUsbName =
        _platform == TargetPlatform.macOS &&
        candidates.any((d) => _serial(native[d.id] ?? d.name) == null);
    final usb = needsUsbName ? await _macNameQuery() : <String>[];
    final physical = <String>{};
    final ports = [
      for (final d in candidates)
        if (_platform != TargetPlatform.macOS ||
            native[d.id] == null ||
            physical.add(d.id.split(':').first))
          d,
    ];
    return _describe(
      [for (final d in ports) (d.id, d.name, null, null)],
      usb,
      native: _platform == TargetPlatform.linux
          ? {for (final d in ports) d.id: d.name.split(':').first.trim()}
          : native,
    );
  }

  List<HostMidiDevice> _describeWindows(
    MidiHelperPorts ports,
    List<String> names,
  ) {
    final found = _describe(
      [
        for (final p in ports.selectablePorts)
          (
            'win:${p.input.id}:${p.output.id}',
            p.input.name,
            p.input.id,
            p.output.id,
          ),
      ],
      names,
      native: {
        for (final p in ports.selectablePorts)
          if (p.input.usbName != null)
            'win:${p.input.id}:${p.output.id}': p.input.usbName!,
      },
    );
    if (!enumerateAll && !pinned || names.isEmpty) return found;
    String? family(String value) => RegExp(
      r'ADI-2(?:/4)?\s+(?:DAC|Pro)',
      caseSensitive: false,
    ).firstMatch(value)?.group(0)?.toLowerCase();
    return found.where((device) {
      final sameModel = names.where((n) => family(n) == family(device.name));
      final serial = _serial(device.name);
      if (serial != null && sameModel.any((n) => _serial(n) != null)) {
        return sameModel.any((n) => _serial(n) == serial);
      }
      return sameModel.isNotEmpty;
    }).toList();
  }

  static String? _serial(String name) =>
      RegExp(r'\((\d+)\)').firstMatch(name)?.group(1);

  String _stablePortName(String port) => _platform == TargetPlatform.linux
      ? port.replaceFirst(RegExp(r'\s+\d+:\d+$'), '')
      : port;

  List<HostMidiDevice> _describe(
    List<(String, String, int?, int?)> ports,
    List<String> usb, {
    Map<String, String> native = const {},
  }) {
    final counts = <String, int>{};
    final result = <HostMidiDevice>[];
    final model = RegExp(r'ADI-2(?:/4)?\s+(?:DAC|Pro)', caseSensitive: false);
    String? family(String name) =>
        model.firstMatch(name)?.group(0)?.toLowerCase();
    for (var index = 0; index < ports.length; index++) {
      final (id, port, input, output) = ports[index];
      final reported = native[id] ?? port;
      // Match exact serials or a unique model, never USB enumeration order.
      final portModel = family(reported);
      final matches = usb
          .where((n) => portModel != null && family(n) == portModel)
          .toList();
      final sameModelPorts = ports
          .where((p) => family(native[p.$1] ?? p.$2) == portModel)
          .length;
      final resolved = _serial(reported) != null
          ? reported
          : matches.length == 1 && sameModelPorts == 1
          ? matches.single
          : ports.length == 1 && usb.length == 1 && portModel == null
          ? usb.single
          : reported;
      // Keep the transport name for model probing. In particular Pro EX
      // shares the Pro protocol ID; its display-only EX suffix must not make
      // the controller probe it as a 2/4 Pro EX.
      final name = resolved;
      final shown = displayName(name);
      final serial = _serial(name);
      final stablePort = _stablePortName(port);
      final occurrence = counts.update(
        stablePort,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
      final duplicate =
          ports.where((p) => _stablePortName(p.$2) == stablePort).length > 1;
      final key = serial == null
          ? 'port:$stablePort${duplicate ? '#$occurrence' : ''}'
          : 'serial:$serial';
      final label = serial == null
          ? '$port #${index + 1}'
          : '${shown.replaceFirst(RegExp(r'\s*\(\d+\)'), '')} …${serial.length > 2 ? serial.substring(serial.length - 2) : serial}';
      result.add(
        HostMidiDevice(
          id: id,
          portName: port,
          name: name,
          key: key,
          label: label,
          inputId: input,
          outputId: output,
        ),
      );
    }
    return result;
  }

  Future<List<String>> _queryWindowsNames() {
    // Only concurrent callers share work; the next poll always reads PnP.
    return _windowsNames ??= Future.sync(_windowsNameQuery)
        .then((names) {
          if (names.isNotEmpty) _pnpSeen = true;
          return names;
        })
        .whenComplete(() {
          _windowsNames = null;
        });
  }

  /// Anzeigename: Portzusatz entfernen, ADI-2 Pro EX an der Seriennummer
  /// erkennen (das Gerät meldet sich wie ein ADI-2 Pro).
  static String displayName(String name) {
    var n = name.replaceAll(RegExp(r'\s+(?:Midi\s+)?Port\s*\d+$'), '').trim();
    if (!isAdi2Name(n)) n = 'ADI-2';
    final serial = RegExp(r'\((\d+)\)').firstMatch(n)?.group(1);
    if (n.startsWith('ADI-2 Pro (') && isProExSerial(serial)) {
      n = n.replaceFirst('ADI-2 Pro (', 'ADI-2 Pro EX (');
    }
    return n;
  }

  void _configure() => command.configureTransportPolicy(
    const MidiTransportPolicy(
      excludedTransports: {
        MidiTransport.ble,
        MidiTransport.network,
        MidiTransport.virtual,
      },
    ),
  );

  @override
  Future<String> open() {
    if (_pendingOpen != null && _pendingGeneration == _generation) {
      return _pendingOpen!;
    }
    if (_windowsSession != null || _device != null) {
      return Future.value(_deviceName ?? _device!.name);
    }
    final previous = _pendingOpen;
    final generation = _generation;
    _pendingGeneration = generation;
    return _pendingOpen = (() async {
      try {
        if (previous != null) {
          try {
            await previous;
          } catch (_) {
            // A cancelled older opening must finish cleanup before retrying.
          }
        }
        _checkGeneration(generation);
        return _platform == TargetPlatform.windows
            ? await _openWindows(generation)
            : await _openDevice(generation);
      } finally {
        if (_pendingGeneration == generation) {
          _pendingOpen = null;
          _pendingGeneration = null;
        }
      }
    })();
  }

  Future<String> _openWindows(int generation) async {
    MidiHelperSession? session;
    try {
      await _closing;
      _checkGeneration(generation);
      // PnP supplies display metadata; only the fresh helper decides which
      // ports can actually open, including on systems with unusable PnP.
      var names = const <String>[];
      try {
        names = await _queryWindowsNames();
      } catch (error) {
        HostLog.write('MIDI USB-Name nicht verfügbar: $error');
      }
      if (pinned && names.isEmpty && _pnpSeen && !windowsPnpUnreliable) {
        throw const HostUsbException('usb_missing');
      }
      final ports = await _windowsMidi.list();
      final candidates = _describeWindows(ports, names);
      _checkGeneration(generation);
      _setDevices(candidates);
      if (candidates.isEmpty) {
        throw const HostUsbException('usb_missing');
      }
      final target = _preferred(candidates);
      final duplicate =
          candidates.where((d) => d.portName == target.portName).length > 1;
      final process = await _windowsMidi.start([
        'open',
        target.portName,
        if (duplicate) ...['${target.inputId}', '${target.outputId}'],
      ]);
      session = MidiHelperSession(
        process,
        onPacket: (bytes) {
          if (generation == _generation && !_packets.isClosed) {
            _packets.add(bytes);
          }
        },
        onLost: () {
          if (generation != _generation) return;
          _generation++;
          _windowsSession = null;
          _deviceName = null;
          _selected = null;
          selectedDevice = null;
          _closing = session!.close();
          onLost?.call();
        },
      );
      if (generation != _generation) {
        // Attach the error handler before closing an unfinished handshake.
        unawaited(session.opened.catchError((Object _) => ''));
        throw const HostUsbException('usb_missing');
      }
      _windowsSession = session;
      final portName = await session.opened;
      if (generation != _generation || _windowsSession != session) {
        throw const HostUsbException('usb_missing');
      }
      _deviceName = _serial(target.name) != null
          ? target.name
          : withWindowsUsbName(portName, names);
      _selected = target;
      selectedDevice = target.id;
      onDevicesChanged?.call();
      return _deviceName!;
    } catch (error) {
      HostLog.write('MIDI-Hilfsprozess Öffnen fehlgeschlagen: $error');
      if (_windowsSession == session) {
        _windowsSession = null;
        _deviceName = null;
      }
      await session?.close();
      if (error is HostUsbException) rethrow;
      throw HostUsbException(
        error is MidiHelperException && error.code == 'busy'
            ? 'usb_busy'
            : 'usb_missing',
      );
    }
  }

  void _checkGeneration(int generation) {
    if (generation != _generation) {
      throw const HostUsbException('usb_missing');
    }
  }

  // Device-list refreshes in flutter_midi_command dispose removed MidiDevice
  // instances (including their connection-state controller). Never pass such
  // an instance back to disconnectDevice: it writes "disconnecting" to it.
  // The native disconnect API needs only the ID; use a fresh command object.
  Future<void> _disconnect(MidiDevice device) async {
    final closing = MidiDevice(device.id, device.name, device.type, false);
    command.disconnectDevice(closing);
    // The plugin exposes a void disconnect API but updates this fresh object's
    // state when the native call finishes. Wait before opening the same ID:
    // the old completion also removes its ID from the plugin's device cache.
    if (closing.connectionState == MidiConnectionState.disconnecting) {
      await closing.onConnectionStateChanged
          .timeout(const Duration(seconds: 2))
          .firstWhere((state) => state == MidiConnectionState.disconnected);
    }
  }

  Future<String> _openDevice(int generation) async {
    await _closing;
    _checkGeneration(generation);
    final candidates = await _candidates();
    _checkGeneration(generation);
    if (candidates.isEmpty) throw const HostUsbException('usb_missing');
    final described = await _describeDevices(candidates);
    _checkGeneration(generation);
    _setDevices(described);
    final choice = _preferred(described);
    final target = candidates.firstWhere((d) => d.id == choice.id);
    try {
      await command.connectToDevice(target);
    } catch (_) {
      await _disconnect(target);
      _checkGeneration(generation);
      throw const HostUsbException('usb_busy');
    }
    if (generation != _generation) {
      await _disconnect(target);
      throw const HostUsbException('usb_missing');
    }
    _device = target;
    final assembler = SysexAssembler();
    _rx = command.onMidiPacketReceived?.listen(
      (packet) {
        if (generation != _generation || packet.device.id != _device?.id) {
          return;
        }
        for (final bytes in assembler.add(packet.data)) {
          if (!_packets.isClosed) _packets.add(Uint8List.fromList(bytes));
        }
      },
      onError: (Object error) => unawaited(_lostDevice(generation)),
      onDone: () => unawaited(_lostDevice(generation)),
    );
    _setup = command.onMidiSetupChanged?.listen((_) async {
      try {
        final devices = await command.devices ?? [];
        if (generation != _generation) return;
        if (!devices.any((d) => d.id == target.id)) {
          if (_platform == TargetPlatform.macOS) {
            await Future<void>.delayed(setupSettle);
            if (generation != _generation) return;
            final settled = await command.devices ?? [];
            if (generation != _generation ||
                settled.any((d) => d.id == target.id)) {
              return;
            }
          }
          await _lostDevice(generation);
        }
      } catch (error) {
        HostLog.write('MIDI setup query failed: $error');
      }
    });
    try {
      final name = choice.name;
      _checkGeneration(generation);
      _deviceName = name;
      _selected = choice;
      selectedDevice = choice.id;
      onDevicesChanged?.call();
      return name;
    } catch (_) {
      if (generation == _generation) await close();
      rethrow;
    }
  }

  Future<void> _lostDevice(int generation) async {
    if (generation != _generation) return;
    final lostId = _device?.id;
    final closing = close(); // Invalidate callbacks before notifying clients.
    // A concurrent detect() may still be in its settle delay. Its generation
    // check must see the confirmed removal, not the previous device snapshot.
    if (lostId != null) {
      _setDevices(devices.where((d) => d.id != lostId).toList());
    }
    onLost?.call();
    await closing;
  }

  // Der vom Bus gemeldete Gerätename kann Modell und Seriennummer enthalten.
  // Die physische USB-Instanzkennung dient zur Zuordnung; eine Hex-Kennung
  // von Windows ist keine Seriennummer.
  static const windowsPnpScript = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$devices = @(Get-PnpDevice -PresentOnly -Class MEDIA | Where-Object {
  $_.FriendlyName -match '^(RME\s+)?ADI-2'
} | ForEach-Object {
  $name = $_.FriendlyName
  $media = $_.InstanceId
  $current = $media
  $usb = $null
  $busNames = @((Get-PnpDeviceProperty -InstanceId $media -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc' -ErrorAction SilentlyContinue).Data)
  $serial = (Get-PnpDeviceProperty -InstanceId $current -KeyName 'DEVPKEY_Device_SerialNumber' -ErrorAction SilentlyContinue).Data
  $usbSerial = $null
  for ($depth = 0; $depth -lt 8 -and $current; $depth++) {
    if ($current -match '^USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}\\[^\\]+$') {
      $usb = $current
      $usbSerial = (Get-PnpDeviceProperty -InstanceId $current -KeyName 'DEVPKEY_Device_SerialNumber' -ErrorAction SilentlyContinue).Data
      if ($current -ne $media) {
        $busNames += (Get-PnpDeviceProperty -InstanceId $current -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc' -ErrorAction SilentlyContinue).Data
      }
      break
    }
    $current = (Get-PnpDeviceProperty -InstanceId $current -KeyName 'DEVPKEY_Device_Parent' -ErrorAction SilentlyContinue).Data
  }
  [pscustomobject]@{name=$name; instanceId=$usb; serialNumber=$serial; usbSerialNumber=$usbSerial; busName=$busNames}
})
ConvertTo-Json -InputObject $devices -Compress
''';

  static const _pnpTimeout = Duration(seconds: 10);

  static Future<ProcessResult> _queryWindowsPnp() async {
    final process = await Process.start('powershell.exe', [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      windowsPnpScript,
    ]);
    try {
      final result = await Future.wait<Object>([
        process.exitCode,
        process.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .join(),
        process.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .join(),
      ]).timeout(_pnpTimeout);
      return ProcessResult(process.pid, result[0] as int, result[1], result[2]);
    } on TimeoutException {
      process.kill();
      rethrow;
    }
  }

  /// Empty native results are authoritative. PowerShell runs only when the
  /// native API fails, never to confirm absence or to refresh a name cache.
  static Future<List<String>> windowsPresentDeviceNames({
    FutureOr<List<String>> Function()? nativeQuery,
    Future<List<String>> Function()? fallbackQuery,
  }) async {
    try {
      return await (nativeQuery ?? WindowsPnp.productNames)();
    } catch (_) {
      return await (fallbackQuery ??
          () => windowsUsbProductNames(presence: true))();
    }
  }

  static List<String> parseWindowsPnpPresence(String output) {
    final decoded = jsonDecode(output.trim().replaceFirst('\uFEFF', ''));
    final rows = decoded is List ? decoded : [decoded];
    final names = <String>[];
    for (final row in rows) {
      if (row is! Map || row['name'] is! String) {
        throw const FormatException('Invalid PnP device');
      }
      final friendly = row['name'] as String;
      if (!WindowsPnp.isAdi2(friendly)) continue;
      final value = row['busName'];
      final buses = value is List ? value : [value];
      final bus = buses
          .whereType<String>()
          .where(WindowsPnp.isAdi2)
          .firstOrNull;
      names.add(WindowsPnp.deviceName(friendly, bus));
    }
    return names;
  }

  static Future<List<String>> windowsUsbProductNames({
    Future<ProcessResult> Function()? query,
    Duration timeout = _pnpTimeout,
    bool presence = false,
  }) async {
    try {
      final result = await (query ?? _queryWindowsPnp)().timeout(timeout);
      if (result.exitCode != 0 || result.stdout is! String) {
        if (presence) throw StateError('PnP query failed');
        return const [];
      }
      return presence
          ? parseWindowsPnpPresence(result.stdout as String)
          : parseWindowsUsbProductNames(result.stdout as String);
    } catch (_) {
      if (presence) rethrow;
      return const [];
    }
  }

  /// Nur vollständige, widerspruchsfreie USB-Datensätze verwenden.
  /// Ein ADI-2 ohne lesbare Nummer macht auch andere Treffer mehrdeutig.
  static List<String> parseWindowsUsbProductNames(String output) {
    try {
      final decoded = jsonDecode(output.trim().replaceFirst('\uFEFF', ''));
      final rows = decoded is List ? decoded : [decoded];
      final names = <String, String>{};
      final modelPattern = RegExp(
        r'^(?:RME\s+)?(ADI-2(?:/4)?\s+(?:DAC|Pro)(?:\s+(?:FS|R|BE|SE|EX))*)$',
        caseSensitive: false,
      );
      final usbPattern = RegExp(
        r'^USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}\\([^\\]+)$',
        caseSensitive: false,
      );
      final digits = RegExp(r'^\d+$');
      final busNamePattern = RegExp(r'^(.*?)\s+\((\d+)\)$');
      for (final row in rows) {
        if (row is! Map || row['name'] is! String) return const [];
        final model = modelPattern.firstMatch((row['name'] as String).trim());
        if (model == null) {
          if (isAdi2Name(row['name'])) {
            return const [];
          }
          continue;
        }
        final instance = row['instanceId'];
        final usb = instance is String ? usbPattern.firstMatch(instance) : null;
        if (usb == null) return const [];
        final serials = <String>{};
        if (digits.hasMatch(usb.group(1)!)) serials.add(usb.group(1)!);
        for (final property in [row['serialNumber'], row['usbSerialNumber']]) {
          if (property is String && digits.hasMatch(property.trim())) {
            serials.add(property.trim());
          }
        }
        final busNames = <String>{};
        final busName = row['busName'];
        final busValues = busName is List ? busName : [busName];
        for (final value in busValues) {
          if (value is! String) continue;
          final bus = busNamePattern.firstMatch(value.trim());
          if (bus == null) continue;
          final busModel = modelPattern.firstMatch(bus.group(1)!);
          if (busModel == null) continue;
          serials.add(bus.group(2)!);
          busNames.add('${busModel.group(1)} (${bus.group(2)})');
        }
        if (serials.length != 1) return const [];
        if (busNames.length > 1) return const [];
        final name = busNames.isNotEmpty
            ? busNames.single
            : '${model.group(1)} (${serials.single})';
        final key = (instance as String).toUpperCase();
        if (names.containsKey(key) && names[key] != name) return const [];
        names[key] = name;
      }
      return names.values.toList();
    } catch (_) {
      return const [];
    }
  }

  static String withWindowsUsbName(String portName, List<String> usbNames) {
    final model = RegExp(
      r'^(?:RME\s+)?(ADI-2(?:/4)?\s+(?:DAC|Pro))\b',
      caseSensitive: false,
    );
    final portModel = model
        .firstMatch(portName.trim())
        ?.group(1)
        ?.toLowerCase();
    if (portModel == null ||
        usbNames.length != 1 ||
        model.firstMatch(usbNames.single)?.group(1)?.toLowerCase() !=
            portModel) {
      return portName;
    }
    return withUsbName(portName, usbNames);
  }

  /// macOS meldet für den MIDI-Port nur „Port 1“. Der vollständige USB-Name
  /// enthält Modell und Seriennummer, die die App für Pro-EX-Erkennung,
  /// SD-LD-Prüfung und Wandleranzeige braucht.
  static Future<List<String>> macUsbProductNames() async {
    if (!Platform.isMacOS) return const [];
    try {
      final result = await Process.run('/usr/sbin/ioreg', [
        '-p',
        'IOUSB',
        '-w0',
        '-l',
      ]).timeout(const Duration(seconds: 3));
      return parseUsbProductNames(result.stdout as String);
    } catch (_) {
      return const [];
    }
  }

  static List<String> parseUsbProductNames(String ioreg) =>
      RegExp(r'"USB Product Name" = "([^"]*\(\d+\))"')
          .allMatches(ioreg)
          .map((m) => m.group(1)!)
          .where(isAdi2Name)
          .toSet()
          .toList();

  /// Nur eindeutig ersetzen: genau ein ADI-2 am USB, Portname ohne Nummer.
  static String withUsbName(String portName, List<String> usbNames) {
    if (RegExp(r'\(\d+\)').hasMatch(portName)) return portName;
    return usbNames.length == 1 ? usbNames.single : portName;
  }

  @override
  void send(Uint8List data) {
    if (_platform == TargetPlatform.windows) {
      _windowsSession?.send(data);
      return;
    }
    final device = _device;
    if (device != null) command.sendData(data, deviceId: device.id);
  }

  @override
  Future<void> close() {
    _generation++;
    // Detach synchronously: overlapping close/lost callbacks must not cancel
    // subscriptions or disconnect a device belonging to the next session.
    final session = _windowsSession;
    final device = _device;
    final rx = _rx, setup = _setup;
    final previous = _closing;
    _windowsSession = null;
    _device = null;
    _deviceName = null;
    _selected = null;
    selectedDevice = null;
    _rx = null;
    _setup = null;
    return _closing =
        (() async {
          await previous;
          await session?.close();
          await rx?.cancel();
          await setup?.cancel();
          if (device != null) await _disconnect(device);
        })().catchError((Object error) {
          // A failed native disconnect must not poison every subsequent open.
          HostLog.write('MIDI close failed: $error');
        });
  }
}
