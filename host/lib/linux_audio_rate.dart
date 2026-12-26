import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:adi2_remote/device/adi2_name.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:flutter/foundation.dart';

part 'linux_audio_device_rate.dart';

// Settings metadata (including clock.force-rate) arrived in 0.3.31.
// Upstream NEWS, 0.3.31: runtime graph quantum/samplerate settings:
// https://gitlab.freedesktop.org/pipewire/pipewire/-/blob/0.3.31/NEWS
// Upstream NEWS mirror: https://fossies.org/linux/pipewire/NEWS (0.3.31)
// Semantics and reset to 0: https://docs.pipewire.org/page_man_pipewire_1.html
const pipeWireForceRateMinimum = (0, 3, 31);
const linuxUsbRates = [0, 44100, 48000, 88200, 96000, 176400, 192000];
const _begin = '# BEGIN Remote for ADI-2 USB rate';
const _end = '# END Remote for ADI-2 USB rate';

/// All Linux commands and filesystem access cross this injectable boundary.
abstract class LinuxAudioSystem {
  Future<ProcessResult> run(String command, List<String> args);
  Future<bool> hasTool(String command);
  Future<String> read(String path);
  Future<void> write(String path, String content);
  Future<void> remove(String path);
  Future<List<int>> cards();
}

class NativeLinuxAudioSystem implements LinuxAudioSystem {
  @override
  Future<ProcessResult> run(String command, List<String> args) async {
    final process = await Process.start(
      command,
      args,
      environment: {'LC_ALL': 'C'},
    );
    final out = process.stdout.transform(const SystemEncoding().decoder).join();
    final err = process.stderr.transform(const SystemEncoding().decoder).join();
    try {
      final code = await process.exitCode.timeout(
        command == 'pw-cli' && const ['s', 'c'].contains(args.firstOrNull)
            ? const Duration(milliseconds: 650)
            : const Duration(seconds: 3),
      );
      return ProcessResult(process.pid, code, await out, await err);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      throw StateError('Audio command timed out');
    }
  }

  @override
  Future<bool> hasTool(String command) async {
    for (final path in (Platform.environment['PATH'] ?? '/usr/bin:/bin').split(
      ':',
    )) {
      if (await File('$path/$command').exists()) return true;
    }
    return false;
  }

  @override
  Future<String> read(String path) async {
    try {
      return await File(path).readAsString();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2) return '';
      rethrow;
    }
  }

  @override
  Future<void> write(String path, String content) async {
    // Never follow a user config symlink into an unrelated file.
    if (await FileSystemEntity.isLink(path)) throw StateError('Config symlink');
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString(content, flush: true);
  }

  @override
  Future<void> remove(String path) async {
    if (await FileSystemEntity.isLink(path)) throw StateError('Config symlink');
    if (await File(path).exists()) await File(path).delete();
  }

  @override
  Future<List<int>> cards() async {
    try {
      return (await Directory('/proc/asound').list().toList())
          .map((e) => RegExp(r'/card(\d+)$').firstMatch(e.path)?[1])
          .whereType<String>()
          .map(int.parse)
          .toList();
    } on FileSystemException {
      return [];
    }
  }
}

enum LinuxAudioMethod { runtime, pipeWireConfig, pulseConfig, unavailable }

class LinuxAudioRate extends ChangeNotifier {
  LinuxAudioRate({
    required this.system,
    required this.configHome,
    this.restartCapture,
    this.withCapturesPaused,
    this.stopCaptures,
    this.save,
    this.saveForced,
    this.isOwnCapture = isLinuxAnalyzerCapture,
  });
  final LinuxAudioSystem system;
  final bool Function(int) isOwnCapture;
  final String configHome;
  final Future<void> Function()? restartCapture;
  final Future<void> Function()? stopCaptures;
  final Future<void> Function(Future<void> Function())? withCapturesPaused;
  bool _dac = false, _deviceOnly = false;
  int? _source, deviceRate;
  _DeviceForce? _deviceForce;
  final Future<void> Function(int, bool)? save;

  /// Persists which forced rate is ours (PipeWire instance and rate), so a
  /// later session can release it when this one had to leave it in place.
  final Future<void> Function(String?)? saveForced;
  String audioSystem = 'ALSA', version = '', hint = '';
  LinuxAudioMethod method = LinuxAudioMethod.unavailable;
  int selectedRate = 0;
  bool followSpdif = false, busy = false;
  int? actualRate;
  String? result;
  String? _device, _ownerId;
  int? _spdif;
  bool _forced = false, _stopped = false;
  int? _applied = 0;
  int? pendingRate;
  bool abandoned = false;
  String? _ownedConfig;
  Timer? _monitor, _cleanup;
  String? _forcedMark;
  int _differentRateChecks = 0, _revision = 0;
  Object? _observed;
  int _repeated = 0;
  Future<void> _work = Future.value();
  bool usesDeviceRate(String? name) => _deviceForce != null && _device == name;

  bool get requiresRestart =>
      method == LinuxAudioMethod.pipeWireConfig ||
      method == LinuxAudioMethod.pulseConfig;
  bool get enabled => method != LinuxAudioMethod.unavailable;
  String get label => '$audioSystem${version.isEmpty ? '' : ' $version'}';
  Map<String, dynamic> get state => {
    'system': label,
    'enabled': enabled,
    'restart': requiresRestart,
    'hint': hint,
    'selectedRate': selectedRate,
    'followSpdif': followSpdif,
    'actualRate': actualRate,
    'deviceOnly': _deviceOnly,
    'deviceRate': deviceRate,
    'deviceName': _device,
    'result': result,
    'busy': busy,
    'pendingRate': pendingRate,
    'spdifRate': _spdif,
    'abandoned': abandoned,
    'revision': _revision,
  };

  Future<String> _probe(String command, List<String> args) async {
    try {
      final r = await system.run(command, args);
      return r.exitCode == 0 ? '${r.stdout}' : '';
    } catch (_) {
      return '';
    }
  }

  Future<void> detect() async {
    method = LinuxAudioMethod.unavailable;
    audioSystem = 'ALSA';
    version = '';
    hint = '';
    final tools = <String, bool>{};
    for (final tool in [
      'pactl',
      'pw-cli',
      'pw-metadata',
      'pipewire',
      'pulseaudio',
      'systemctl',
      'pgrep',
      'jackd',
      'aplay',
    ]) {
      tools[tool] = await system.hasTool(tool);
    }
    final info = tools['pactl']! ? await _probe('pactl', ['info']) : '';
    final core = tools['pw-cli']! ? await _probe('pw-cli', ['info', '0']) : '';
    final metadata = info.isEmpty && core.isEmpty && tools['pw-metadata']!
        ? await _probe('pw-metadata', ['-n', 'settings', '0'])
        : '';
    String number(String text) =>
        RegExp(r'\b(\d+\.\d+(?:\.\d+)?)\b').firstMatch(text)?[1] ?? '';
    final pulseServer =
        (info.toLowerCase().contains('pulseaudio') &&
            !info.contains('PipeWire')) ||
        (info.isEmpty &&
            core.isEmpty &&
            tools['pgrep']! &&
            (await _probe('pgrep', ['-x', 'pulseaudio'])).trim().isNotEmpty);
    if (info.contains('PipeWire') ||
        (!pulseServer &&
            (core.contains('PipeWire') ||
                core.contains('core.version') ||
                metadata.contains('clock.rate')))) {
      audioSystem = 'PipeWire';
      version =
          RegExp(r'PipeWire\s+(\d+\.\d+(?:\.\d+)?)').firstMatch(info)?[1] ?? '';
      if (version.isEmpty) {
        version = number(
          RegExp(r'core.version[^\n]*').firstMatch(core)?[0] ?? core,
        );
      }
      if (version.isEmpty && tools['pipewire']!) {
        version = number(await _probe('pipewire', ['--version']));
      }
      final v = version.split('.').map(int.tryParse).toList();
      final runtime =
          v.length >= 2 &&
          v[0] != null &&
          v[1] != null &&
          (v[0]! > 0 ||
              v[1]! > pipeWireForceRateMinimum.$2 ||
              (v[1] == pipeWireForceRateMinimum.$2 &&
                  v.length > 2 &&
                  (v[2] ?? -1) >= pipeWireForceRateMinimum.$3));
      method = runtime
          ? LinuxAudioMethod.runtime
          : LinuxAudioMethod.pipeWireConfig;
      if (version.isEmpty) {
        method = LinuxAudioMethod.unavailable;
        hint = tr('Audiosystem-Version unbekannt.');
      } else if (runtime && !tools['pw-metadata']!) {
        method = LinuxAudioMethod.unavailable;
        hint = trf('Werkzeug fehlt: {tool}. Paket: {package}.', {
          'tool': 'pw-metadata',
          'package': 'pipewire-bin',
        });
      } else if (!runtime && !tools['systemctl']!) {
        method = LinuxAudioMethod.unavailable;
        hint = trf('Werkzeug fehlt: {tool}. Paket: {package}.', {
          'tool': 'systemctl',
          'package': 'systemd',
        });
      }
    } else if (pulseServer) {
      audioSystem = 'PulseAudio';
      version = number(
        RegExp(r'Server Version:[^\n]*').firstMatch(info)?[0] ?? '',
      );
      if (version.isEmpty && tools['pulseaudio']!) {
        version = number(await _probe('pulseaudio', ['--version']));
      }
      method = LinuxAudioMethod.pulseConfig;
      if (!tools['pulseaudio']! && !tools['systemctl']!) {
        method = LinuxAudioMethod.unavailable;
        hint = trf('Werkzeug fehlt: {tool}. Paket: {package}.', {
          'tool': 'pulseaudio / systemctl',
          'package': 'pulseaudio / systemd',
        });
      }
      _pulseKill = tools['pulseaudio']!;
    } else if (tools['pgrep']! &&
        (await _probe('pgrep', ['-x', 'jackd'])).trim().isNotEmpty) {
      audioSystem = 'JACK';
      if (tools['jackd']!) {
        version = number(await _probe('jackd', ['--version']));
      }
      hint = tr('Rate im jeweiligen Audioprogramm einstellen.');
    } else {
      version = tools['aplay']!
          ? number(await _probe('aplay', ['--version']))
          : number(await system.read('/proc/asound/version'));
      hint = !tools['pactl']!
          ? trf('Werkzeug fehlt: {tool}. Paket: {package}.', {
              'tool': 'pactl',
              'package': 'pulseaudio-utils',
            })
          : tr('Rate im jeweiligen Audioprogramm einstellen.');
    }
    if (!tools['pactl']! &&
        (audioSystem == 'PipeWire' || audioSystem == 'PulseAudio')) {
      method = LinuxAudioMethod.unavailable;
      hint = trf('Werkzeug fehlt: {tool}. Paket: {package}.', {
        'tool': 'pactl',
        'package': 'pulseaudio-utils',
      });
    }
    notifyListeners();
  }

  bool _pulseKill = false;

  Future<void> _serial(Future<void> Function() action, {bool visible = true}) {
    final next = _work.then((_) async {
      if (visible) {
        busy = true;
        notifyListeners();
      }
      try {
        await action();
      } catch (_) {
        result = tr('Umstellen hat nicht gewirkt');
      } finally {
        if (visible) busy = false;
        _startMonitor();
        notifyListeners();
      }
    });
    _work = next;
    return next;
  }

  Future<void> configure({
    String? deviceName,
    String? deviceId,
    int? rate,
    bool? follow,
    bool confirmed = false,
    bool reset = false,
    int? revision,
  }) => _serial(() async {
    // The next device message re-evaluates the new settings once.
    _observed = null;
    if (_stopped || !enabled) return;
    if (rate != null && !linuxUsbRates.contains(rate)) return;
    // Confirmation authorizes exactly one target, never a future SPDIF change.
    if (!confirmed || (revision != null && revision != _revision)) return;
    if (!await _checkOwnership()) return;
    if (follow == false && rate == null && !reset) {
      followSpdif = false;
      _revision++;
      pendingRate = null;
      await save?.call(selectedRate, false);
      return;
    }
    final focusChanged = deviceId != null && deviceId != _ownerId;
    if (focusChanged || (deviceName != null && deviceName != _device)) {
      await _releaseDevice();
      if (_deviceForce != null || abandoned) return;
      _dac = false;
      _source = null;
      _device = deviceName;
      _spdif = null;
    }
    if (deviceId != null) _ownerId = deviceId;
    await _detectDeviceRate();
    if (revision != null && revision != _revision) return;
    final nextFollow = reset ? false : follow ?? followSpdif;
    final nextRate = reset ? 0 : rate ?? selectedRate;
    final target = reset
        ? 0
        : nextFollow
        ? _spdif
        : nextRate;
    // Enabling without a known SPDIF rate cannot authorize a later switch.
    // The UI can confirm the pending rate once it becomes known.
    if (nextFollow && (target == null || rate != target)) return;
    if (target != null && !await _allowStreams()) return;
    abandoned = false;
    final leftover = target == 0 && await _releaseLeftover();
    if (leftover) _applied = null;
    _revision++;
    selectedRate = nextRate;
    followSpdif = nextFollow;
    pendingRate = null;
    await save?.call(selectedRate, followSpdif);
    if (reset && (_deviceOnly || _deviceForce != null)) {
      await _apply(0);
      return;
    }
    if (reset) {
      final changed =
          leftover || _forced || _deviceForce != null || _ownedConfig != null;
      await _releaseDevice();
      await _releaseForce();
      if (abandoned) return;
      final removed = await _removeConfig();
      if (abandoned) return;
      if (removed && requiresRestart) {
        if (!await _allowStreams()) return;
        await _restart();
      }
      _applied = 0;
      if (changed) {
        await _restartRecording();
        await _verify(null);
      }
      return;
    }
    if (target != null && await _checkOwnership()) await _apply(target);
    _startMonitor();
  });

  /// Only confirmed DAC source + matching, locked SPDIF connector qualifies.
  Future<void> deviceState({
    String? deviceId,
    required String name,
    required bool dac,
    required int? source,
    required int? spdifRate,
  }) {
    // The global graph cannot follow two DAC clocks simultaneously. The
    // device whose local controls were used owns matching until detached.
    bool otherDevice() => _ownerId != null && deviceId != null
        ? _ownerId != deviceId
        : _device != null && _device != name;
    if (otherDevice()) return Future.value();
    if (_stopped) return Future.value();
    _source = source;
    // Called for every MIDI state message. Queueing equal observations kept
    // the controls busy for good and let the queue grow without bound.
    final observed = (deviceId, name, dac, source, spdifRate);
    if (observed == _observed) {
      // The rate is unknown while no program has the device open; look again
      // now and then instead of on every message.
      if (actualRate != null || ++_repeated < 100) return Future.value();
    }
    _observed = observed;
    _repeated = 0;
    return _serial(() async {
      if (_stopped || otherDevice()) return;
      _ownerId ??= deviceId;
      _device = name;
      _dac = dac;
      final previousSpdif = _spdif;
      _spdif =
          dac &&
              const [1, 2, 4, 5].contains(source) &&
              linuxUsbRates.skip(1).contains(spdifRate)
          ? spdifRate
          : null;
      if (_spdif != previousSpdif) _revision++;
      if (abandoned || !await _checkOwnership()) return;
      await _detectDeviceRate();
      if (_deviceOnly) {
        await _autoReleaseDevice();
      } else if (followSpdif && !await _allowStreams()) {
        return;
      }
      // Observations only offer an action. They never write the graph/config.
      if (followSpdif && _spdif != null && _spdif != _applied) {
        pendingRate = _spdif;
      } else {
        pendingRate = null;
      }
      if (actualRate == null) {
        actualRate = await hardwareRate();
        if (actualRate != null) {
          result = trf('USB läuft mit {rate} kHz', {
            'rate': formatLinuxRate(actualRate!),
          });
        }
      }
    });
  }

  Future<void> detached(String? name, {String? deviceId}) => _serial(() async {
    _observed = null;
    if (_ownerId != null && deviceId != null) {
      if (_ownerId != deviceId) return;
    } else if (deviceId == null && name != null && _device != name) {
      return;
    }
    await _releaseDevice();
    _ownerId = null;
    _device = null;
    _dac = false;
    _source = null;
    _deviceOnly = false;
    deviceRate = null;
    _spdif = null;
    await _checkOwnership();
    await _releaseForce();
    _applied = null;
    pendingRate = null;
    followSpdif = false;
    await save?.call(selectedRate, false);
    actualRate = null;
  });

  Future<void> _command(String command, List<String> args) async {
    final r = await system.run(command, args);
    if (r.exitCode != 0) throw StateError('Audio command failed');
  }

  Future<void> _apply(int target) async {
    if (_deviceOnly || _deviceForce != null) {
      if (_forced) {
        await _releaseForce();
        if (_forced || abandoned) return;
        _applied = null;
      }
      if (_forcedMark != null && _deviceForce == null) {
        await _releaseLeftover();
        if (_forcedMark != null) return;
      }
      if (target == 0 && _deviceForce == null) {
        final nodes = await _dacNodes();
        if (nodes != null && nodes.every((n) => n.rate == 0)) {
          result = tr('Der DAC folgt wieder der Samplingrate des PCs.');
        } else if (nodes != null) {
          await _abandon();
        }
        return;
      }
      if (deviceRate == target && _deviceForce != null) return;
      await _changeDevice(target);
      return;
    }
    if (_applied == target) return;
    // Saving preferences and inspection commands can yield to other clients.
    // Inspect again immediately before writing, using the current ownership.
    if (!await _allowStreams() || !await _checkOwnership() || _stopped) return;
    if (method == LinuxAudioMethod.runtime) {
      if (target == 0) {
        await _releaseForce();
        if (abandoned) return;
      } else {
        await _command('pw-metadata', [
          '-n',
          'settings',
          '0',
          'clock.force-rate',
          '$target',
        ]);
        _forced = true;
        await _mark('${await _instance()} $target');
      }
    } else if (requiresRestart) {
      // Automatic keeps an empty owned block; only Reset removes it.
      if (!await _writeConfig(target)) return;
      _applied = target;
      if (!await _allowStreams() || !await _checkOwnership()) return;
      await _restart();
    } else {
      return;
    }
    _applied = target;
    _differentRateChecks = 0;
    if (_stopped) return;
    await _restartRecording();
    if (_stopped) return;
    await _verify(target == 0 ? null : target);
  }

  Future<void> _restartRecording() async {
    if (!_stopped && restartCapture != null) {
      await restartCapture!().timeout(const Duration(milliseconds: 1500));
    }
  }

  Future<void> _verify(int? target) async {
    actualRate = null;
    // Devices settle asynchronously after a graph/service restart. The DAC
    // needed about 1.5 s with PipeWire 1.6, so allow up to 5 s.
    for (var attempt = 0; attempt < 34; attempt++) {
      actualRate = await hardwareRate();
      if (actualRate != null && (target == null || actualRate == target)) break;
      if (_stopped) return;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    result = actualRate != null && (target == null || actualRate == target)
        ? trf('USB läuft mit {rate} kHz', {
            'rate': formatLinuxRate(actualRate!),
          })
        : actualRate == null
        // Closed device: no program plays or records, so nothing to read back.
        ? tr('Eingestellt. Gilt, sobald Audio läuft.')
        : tr('Umstellen hat nicht gewirkt');
  }

  Future<List<(int, String)>> _deviceCards() async {
    final found = <(int, String)>[];
    for (final card in await system.cards()) {
      final stream = await system.read('/proc/asound/card$card/stream0');
      if (!isAdi2Name(stream)) continue;
      // A unit number in the card name wins over the unrelated USB hex serial.
      final named = RegExp(r'\(\d+\)').hasMatch(stream);
      var serial = (await system.read(
        '/sys/class/sound/card$card/device/serial',
      )).trim();
      if (serial.isEmpty) {
        serial = (await system.read(
          '/sys/class/sound/card$card/device/../serial',
        )).trim();
      }
      if (_device == null ||
          matchesLinuxAudioDevice(
            LinuxAudioSource(stream, stream, 0, {
              if (!named) 'device.serial': serial,
            }),
            _device,
          )) {
        found.add((card, stream));
      }
    }
    return found;
  }

  Future<int?> hardwareRate() async {
    final found = <int?>[];
    for (final (card, stream) in await _deviceCards()) {
      final base = '/proc/asound/card$card';
      found.add(
        parseLinuxAlsaState(
          stream,
          await system.read('$base/pcm0c/sub0/hw_params'),
          await system.read('$base/pcm0p/sub0/hw_params'),
        ).rate,
      );
    }
    return found.length == 1 ? found.single : null;
  }

  String get _pwPath =>
      '$configHome/pipewire/pipewire.conf.d/remote-for-adi2-rate.conf';
  String get _pulsePath => '$configHome/pulse/daemon.conf';
  String _withoutBlock(String text) {
    var start = text.indexOf('$_begin\n');
    if (start < 0) return text;
    final end = text.indexOf('$_end\n', start);
    if (end < 0 || text.indexOf(_begin, start + _begin.length) >= 0) {
      throw StateError('Invalid owned block');
    }
    if (start > 0 && text[start - 1] == '\n') start--;
    return text.replaceRange(start, end + _end.length + 1, '');
  }

  Future<bool> _writeConfig(int rate) async {
    if (method == LinuxAudioMethod.pipeWireConfig) {
      final old = await system.read(_pwPath);
      if (_ownedConfig != null && old != _ownedConfig) {
        await _abandon();
        return false;
      }
      if (old.isNotEmpty && !old.contains('$_begin\n')) {
        throw StateError('Foreign config');
      }
      final preserved = _withoutBlock(old);
      final prefix = preserved.isEmpty ? '' : '$preserved\n';
      final properties = rate == 0
          ? '# Automatic\n'
          : 'context.properties = {\n default.clock.rate = $rate\n default.clock.allowed-rates = [ $rate ]\n}\n';
      final content = '$prefix$_begin\n$properties$_end\n';
      await system.write(_pwPath, content);
      _ownedConfig = content;
    } else {
      final current = await system.read(_pulsePath);
      if (_ownedConfig != null && current != _ownedConfig) {
        await _abandon();
        return false;
      }
      final old = _withoutBlock(current);
      // Leading newline belongs to our block so reset preserves foreign bytes.
      final properties = rate == 0
          ? '# Automatic\n'
          : 'default-sample-rate = $rate\navoid-resampling = yes\n';
      final content = '$old\n$_begin\n$properties$_end\n';
      await system.write(_pulsePath, content);
      _ownedConfig = content;
    }
    return true;
  }

  Future<bool> _removeConfig() async {
    if (_ownedConfig == null || !await _checkOwnership()) return false;
    final path = method == LinuxAudioMethod.pipeWireConfig
        ? _pwPath
        : _pulsePath;
    final old = await system.read(path);
    if (old != _ownedConfig) {
      await _abandon();
      return false;
    }
    final clean = _withoutBlock(old);
    if (clean.isEmpty && method == LinuxAudioMethod.pipeWireConfig) {
      await system.remove(path);
    } else {
      await system.write(path, clean);
    }
    _ownedConfig = null;
    return true;
  }

  Future<void> _restart() async {
    if (method == LinuxAudioMethod.pipeWireConfig) {
      await _command('systemctl', [
        '--user',
        'restart',
        'pipewire.service',
        'pipewire-pulse.service',
      ]);
    } else if (_pulseKill) {
      await _command('pulseaudio', ['-k']);
    } else {
      await _command('systemctl', ['--user', 'restart', 'pulseaudio.service']);
    }
  }

  Future<String> _readCommand(String command, List<String> args) async {
    final r = await system.run(command, args);
    if (r.exitCode != 0) throw StateError('Cannot inspect audio');
    return '${r.stdout}';
  }

  Future<int?> _forceRate() async {
    final text = await _readCommand('pw-metadata', ['-n', 'settings', '0']);
    final match = RegExp(r"key:\s*'clock\.force-rate'\s+value:\s*'(\d+)'")
        .firstMatch(text);
    // A missing property is equivalent to Automatic.
    if (match == null && text.contains('clock.force-rate')) {
      throw StateError('Unknown force-rate response');
    }
    return match == null ? 0 : int.parse(match[1]!);
  }

  Future<void> _abandon({String? message}) async {
    abandoned = true;
    _revision++;
    _forced = false;
    _deviceForce = null;
    deviceRate = null;
    _ownedConfig = null;
    _applied = null;
    pendingRate = null;
    selectedRate = 0;
    followSpdif = false;
    _monitor?.cancel();
    _monitor = null;
    await save?.call(0, false);
    // Without a message the rate itself is foreign now. Otherwise ours is still
    // in force and only waits until no other program uses audio.
    if (message == null) await _mark(null);
    result = message ?? tr('Rate von einem anderen Programm geändert');
  }

  Future<bool> _checkOwnership() async {
    if (!await _deviceOwnership()) return false;
    if (_forced && await _forceRate() != _applied) {
      await _abandon();
      return false;
    }
    if (_ownedConfig != null) {
      final path = method == LinuxAudioMethod.pipeWireConfig
          ? _pwPath
          : _pulsePath;
      if (await system.read(path) != _ownedConfig) {
        await _abandon();
        return false;
      }
    }
    return true;
  }

  Future<List<Map>> _pulseStreams(String kind) async {
    try {
      return (jsonDecode(
        await _readCommand('pactl', ['-f', 'json', 'list', kind]),
      ) as List).cast<Map>();
    } catch (_) {
      // Older PulseAudio/pactl versions lack JSON output. Short lists still
      // provide every stream ID; the detailed list supplies names and PIDs.
      final short = await _readCommand('pactl', ['list', 'short', kind]);
      final ids = <String>[];
      for (final line in const LineSplitter().convert(short)) {
        if (line.trim().isEmpty) continue;
        final id = line.trim().split(RegExp(r'\s+')).first;
        if (int.tryParse(id) == null) throw StateError('Unknown stream list');
        ids.add(id);
      }
      if (ids.isEmpty) return [];
      final details = await _readCommand('pactl', ['list', kind]);
      final rows = <String, Map>{};
      for (final block in details.split(
        RegExp(r'(?=^(?:Sink Input|Source Output) #\d+)', multiLine: true),
      )) {
        final id = RegExp(
          r'^(?:Sink Input|Source Output) #(\d+)',
          multiLine: true,
        ).firstMatch(block)?[1];
        if (id == null) continue;
        final props = <String, String>{};
        for (final match in RegExp(
          r'([\w.]+)\s*=\s*"([^"\n]*)"',
        ).allMatches(block)) {
          props[match[1]!] = match[2]!;
        }
        rows[id] = {
          'properties': props,
          'corked': RegExp(r'Corked:\s*yes').hasMatch(block),
        };
      }
      // Missing details cannot establish that a recording is our own.
      return [
        for (final id in ids)
          rows[id] ??
              {
                'properties': {'application.name': 'Audio #$id'},
              },
      ];
    }
  }

  /// [playingOnly] ignores paused streams, e.g. an open but silent browser
  /// tab: nothing audible can be interrupted there.
  Future<bool> _allowStreams({bool playingOnly = false}) async {
    if (!_forced && (_deviceOnly || _deviceForce != null)) {
      try {
        final nodes = await _dacNodes(names: _deviceForce?.names);
        if (nodes != null) {
          return await _allowDac(nodes.map((n) => n.name).toList());
        }
      } catch (_) {
        /* Unavailable inspection cannot authorize a change. */
      }
      result = tr(
        'Aktive Audioprogramme konnten nicht geprüft werden. Die App ändert die Rate nicht.',
      );
      return false;
    }
    final names = <String>{};
    void inspect(Map props, {bool capture = false}) {
      final processId = int.tryParse('${props['application.process.id']}');
      if (capture && processId != null && isOwnCapture(processId)) {
        return;
      }
      names.add(
        '${props['application.name'] ?? props['node.description'] ?? props['application.process.binary'] ?? props['node.name'] ?? tr('Unbekannt')}',
      );
    }

    try {
      // Pulse sees both PulseAudio playback and recording clients.
      for (final kind in ['sink-inputs', 'source-outputs']) {
        final rows = await _pulseStreams(kind);
        for (final row in rows.cast<Map>()) {
          if (row['corked'] == true) continue;
          inspect(
            row['properties'] as Map? ?? {},
            capture: kind == 'source-outputs',
          );
        }
      }
      if (audioSystem == 'PipeWire') {
        if (await system.hasTool('pw-dump')) {
          final rows = jsonDecode(await _readCommand('pw-dump', [])) as List;
          for (final row in rows.cast<Map>()) {
            if (row['type'] != 'PipeWire:Interface:Node') continue;
            final info = row['info'] as Map? ?? {};
            if (playingOnly &&
                const ['idle', 'suspended'].contains(info['state'])) {
              continue;
            }
            final props = info['props'] as Map? ?? {};
            final media = '${props['media.class']}';
            if (media.startsWith('Stream/') && media.contains('Audio')) {
              inspect(props, capture: media.startsWith('Stream/Input/'));
            }
          }
        } else {
          // Older PipeWire installations may only ship pw-cli.
          final text = await _readCommand('pw-cli', ['ls', 'Node']);
          for (final node in text.split(RegExp(r'(?=\bid \d+, type)'))) {
            final props = <String, String>{};
            for (final m in RegExp(
              r'([\w.]+)\s*=\s*"([^"\n]*)"',
            ).allMatches(node)) {
              props[m[1]!] = m[2]!;
            }
            final media = props['media.class'] ?? '';
            if (media.startsWith('Stream/') && media.contains('Audio')) {
              inspect(props, capture: media.startsWith('Stream/Input/'));
            }
          }
        }
      }
    } catch (_) {
      result = tr(
        'Aktive Audioprogramme konnten nicht geprüft werden. Die App ändert die Rate nicht.',
      );
      if (followSpdif) await _abandon(message: result);
      return false;
    }
    if (names.isEmpty) return true;
    final message = trf(
      'Andere Programme nutzen gerade Audio ({namen}). Die App ändert die Rate nicht.',
      {'namen': names.join(', ')},
    );
    if (followSpdif || _forced || _ownedConfig != null) {
      await _abandon(message: message);
    } else {
      result = message;
    }
    return false;
  }

  void _startMonitor() {
    if (_stopped ||
        abandoned ||
        (!_forced &&
            _deviceForce == null &&
            _ownedConfig == null &&
            !followSpdif)) {
      _monitor?.cancel();
      _monitor = null;
      return;
    }
    _monitor ??= Timer.periodic(const Duration(seconds: 2), (_) {
      if (!busy && !_stopped) unawaited(poll());
    });
  }

  /// Read-only monitoring: never retries a write, even after audio goes idle.
  Future<void> poll() => _serial(() async {
    if (_stopped || abandoned || !await _checkOwnership()) return;
    if (_deviceOnly || _deviceForce != null) {
      await _autoReleaseDevice();
      actualRate = await hardwareRate();
      return;
    }
    if (followSpdif && !await _allowStreams()) return;
    actualRate = await hardwareRate();
    if ((_forced || _ownedConfig != null) &&
        _applied != null &&
        _applied != 0 &&
        actualRate != null &&
        actualRate != _applied) {
      if (++_differentRateChecks >= 3) await _abandon();
    } else {
      _differentRateChecks = 0;
    }
  }, visible: !_deviceOnly && _deviceForce == null);

  Future<void> _releaseForce() async {
    if (!_forced || !await _checkOwnership()) return;
    if (!await _allowStreams()) return;
    final hardware = await hardwareRate();
    if (hardware != null && hardware != _applied) {
      await _abandon();
      return;
    }
    if (!await _checkOwnership()) return;
    await _command('pw-metadata', [
      '-n',
      'settings',
      '0',
      'clock.force-rate',
      '0',
    ]);
    _forced = false;
    await _mark(null);
  }

  Future<void> _mark(String? value) async {
    if (_forcedMark == value) return;
    _forcedMark = value;
    await saveForced?.call(value);
  }

  /// force-rate is lost when PipeWire restarts. An equal value in another
  /// instance therefore belongs to someone else.
  Future<String?> _pipeWireCookie() async {
    if (!await system.hasTool('pw-cli')) return null;
    return RegExp(r'cookie:\s*(\d+)')
        .firstMatch(await _probe('pw-cli', ['info', '0']))?[1];
  }

  Future<String> _instance() async =>
      await _pipeWireCookie() ??
      (await system.read('/proc/sys/kernel/random/boot_id')).trim();

  /// Releases a rate that had to stay because other programs used audio.
  /// Returns true only if it was released now; never interrupts a stream.
  Future<bool> _releaseLeftover() async {
    final mark = _forcedMark;
    if (mark == null ||
        _forced ||
        _deviceForce != null ||
        method != LinuxAudioMethod.runtime) {
      return false;
    }
    try {
      final device = _DeviceForce.parse(mark);
      if (device != null) return await _releaseDeviceLeftover(device);
      final instance = await _instance();
      if (instance.isEmpty) return false;
      Future<bool> ours() async => mark == '$instance ${await _forceRate()}';
      if (!await ours()) {
        await _mark(null);
        return false;
      }
      final shown = result;
      final deviceOnly = _deviceOnly;
      _deviceOnly = false;
      bool free;
      try {
        free = await _allowStreams(playingOnly: true);
      } finally {
        _deviceOnly = deviceOnly;
      }
      result = shown;
      if (!free || !await ours()) return false;
      await _command('pw-metadata', [
        '-n',
        'settings',
        '0',
        'clock.force-rate',
        '0',
      ]);
      await _mark(null);
      return true;
    } catch (_) {
      return false; // Still marked: try again later.
    }
  }

  /// Takes over the mark of an earlier session and waits for silence.
  Future<void> resumeLeftover(String? mark) async {
    if (mark == null || _forcedMark != null || _stopped) return;
    _forcedMark = mark;
    _cleanup = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(_cleanLeftover()),
    );
    await _cleanLeftover();
  }

  /// Runs in the queue, but without marking the controls as busy.
  Future<void> _cleanLeftover() => _work = _work.then((_) async {
    if (_stopped) return;
    final deviceMark = _DeviceForce.parse(_forcedMark) != null;
    if (await _releaseLeftover()) {
      try {
        if (!deviceMark) await _restartRecording();
        actualRate = await hardwareRate();
      } catch (_) {
        /* The next device message reads the rate again. */
      }
      if (!_stopped) notifyListeners();
    }
    if (_forcedMark == null || _forced || _deviceForce != null) {
      _cleanup?.cancel();
      _cleanup = null;
    }
  });

  Future<void>? _shutdownWork;
  Future<void> shutdown() {
    _stopped = true;
    _monitor?.cancel();
    _cleanup?.cancel();
    return _shutdownWork ??= _serial(() async {
      await stopCaptures?.call().timeout(const Duration(milliseconds: 1500));
      await _checkOwnership();
      await _releaseDevice();
      await _releaseForce();
      await _releaseLeftover();
    });
  }

  @override
  void dispose() {
    _stopped = true;
    _monitor?.cancel();
    _cleanup?.cancel();
    super.dispose();
  }
}

String formatLinuxRate(int hz) {
  final value = (hz / 1000).toString().replaceFirst(RegExp(r'\.0$'), '');
  return AppLang.instance.language == AppLanguage.de
      ? value.replaceAll('.', ',')
      : value;
}
