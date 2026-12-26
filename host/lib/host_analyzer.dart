import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/analyzer_multichannel.dart';
import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:adi2_remote/host/host_analyzer_protocol.dart';
import 'package:flutter/services.dart';

import 'host_log.dart';

final _linuxSystemRates = Expando<bool>();
final _linuxStandby = Expando<bool>();

extension LinuxHostCaptureStandby on LinuxHostAnalyzerCapture {
  bool get standbyAllowed => _linuxStandby[this] ?? false;
  set standbyAllowed(bool enabled) => _linuxStandby[this] = enabled;
}

/// One short line without device serials, for troubleshooting only.
String hostLogDetail(String detail) {
  final line = detail
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'\d{5,}'), '…')
      .trim();
  return line.length > 160 ? '${line.substring(0, 160)}…' : line;
}

abstract class HostAnalyzerCapture {
  Stream<dynamic> get events;
  Future<void> start();
  Future<void> stop();
}

class LinuxHostAnalyzerCapture implements HostAnalyzerCapture {
  LinuxHostAnalyzerCapture({
    String? deviceName,
    LinuxAnalyzerCapture? capture,
  }) {
    _capture =
        capture ??
        LinuxAnalyzerCapture(
          deviceName: deviceName,
          deviceRate: () => fallbackRate,
          useSystemRate: () => _linuxSystemRates[this] ?? false,
          allowStandby: () => standbyAllowed,
          onStandbyChanged: (standby) => HostLog.write(
            'Analyzer capture: ${standby ? 'standby' : 'resumed'}',
          ),
        );
  }
  int? fallbackRate;
  late final LinuxAnalyzerCapture _capture;
  @override
  Stream<dynamic> get events => _capture.events;
  @override
  Future<void> start() => _capture.start();
  @override
  Future<void> stop() => _capture.stop();
  Future<void> dispose() => _capture.dispose();
}

class NativeHostAnalyzerCapture implements HostAnalyzerCapture {
  NativeHostAnalyzerCapture({this.deviceId, this.deviceName});
  final String? deviceId, deviceName;
  static const _control = MethodChannel('adi2/analyzer');
  String get _suffix => deviceId == null ? '' : '/$deviceId';
  MethodChannel get _method => MethodChannel('adi2/analyzer$_suffix');
  Future<void>? _created;
  late final StreamController<dynamic> _events =
      StreamController<dynamic>.broadcast(
        onListen: () => unawaited(_ensureEvents().catchError(_events.addError)),
      );
  StreamSubscription<dynamic>? _nativeEvents;
  Future<void>? _listening;
  Future<void> _ensureCreated() => _created ??= () async {
    if (deviceId != null) await _control.invokeMethod<void>('create', deviceId);
  }();
  Future<void> _ensureEvents() => _listening ??= () async {
    await _ensureCreated();
    _nativeEvents = EventChannel('adi2/analyzer$_suffix/events')
        .receiveBroadcastStream()
        .listen(_events.add, onError: _events.addError);
  }();
  @override
  Stream<dynamic> get events => _events.stream;

  Future<void> dispose() async {
    try {
      await stop();
    } on PlatformException {
      // Creation/start may already have failed because the device disappeared.
    } on MissingPluginException {
      // An embedding without capture has no native resources to release.
    }
    try {
      await _listening;
    } catch (_) {
      // A failed platform channel never acquired an event subscription.
    }
    await _nativeEvents?.cancel();
    await _events.close();
  }

  @override
  Future<void> start() async {
    if (deviceName != null &&
        (deviceName!.trim().isEmpty ||
            deviceName!.contains('…') ||
            deviceName!.contains('...'))) {
      throw PlatformException(code: 'analyzer_invalid_target');
    }
    await _ensureCreated();
    if (_events.hasListener) await _ensureEvents();
    if (await _method.invokeMethod<bool>('requestPermission') != true) {
      throw PlatformException(code: 'analyzer_permission');
    }
    await _method.invokeMethod<void>('start', {'deviceName': deviceName});
  }

  @override
  Future<void> stop() async {
    await _created;
    if (_created != null) await _method.invokeMethod<void>('stop');
  }
}

typedef HostAnalyzerSend = void Function(
  String type,
  Map<String, dynamic> data,
);

class _Client {
  _Client(
    this.resolution,
    this.send,
    this.version,
    this.bars,
    this.levelsOnly,
    this.interval,
    this.minFrequency,
    this.dcBand,
    this.sourcePair,
  );
  final AnalyzerBandResolution resolution;
  final HostAnalyzerSend send;
  final int version, sourcePair;
  final bool bars, levelsOnly, dcBand;
  final double minFrequency;
  final Duration interval;

  /// Clients at ≤30 fps share a half-rate analysis (less CPU).
  bool get lowRate => interval >= const Duration(milliseconds: 33);
  (AnalyzerBandResolution, bool, bool, int) get key =>
      (resolution, levelsOnly, lowRate, sourcePair);
  String? metadata;
  Duration? sentAt;
  AnalyzerFrame? pending;
  final pairMeters = <int, AnalyzerFrame>{};
  Timer? timer;
  // Flusskontrolle: gesendete und von der App bestätigte Bilder.
  int sent = 0;
  int? acked;
  bool get behind => acked != null && sent - acked! > hostAnalyzerMaxInFlight;
}

/// Höchstens so viele unbestätigte Bilder (≈ 0,5 s) dürfen unterwegs sein.
/// Sonst stauen sich Bilder im WLAN und verzögern MIDI und WebSocket-Pings.
const hostAnalyzerMaxInFlight = 25;

class _Analysis {
  _Analysis(AnalyzerBandResolution resolution, bool levelsOnly, bool lowRate)
    : dsp = AnalyzerDsp(
        spectrumAnalysis: !levelsOnly,
        frameRate: lowRate ? 30 : 60,
      )..bandResolution = resolution;
  AnalyzerDsp dsp;
  double seconds = 0;
  final peak = [-120.0, -120.0], squares = [0.0, 0.0];
  final clipped = [false, false];
  Duration? sentAt;
  int? rate;
  Timer? timer;
  AnalyzerFrame? latest;
  Map<String, dynamic> metadata = {};
  void reset() {
    seconds = 0;
    for (var i = 0; i < 2; i++) {
      peak[i] = -120;
      squares[i] = 0;
      clipped[i] = false;
    }
  }
}

/// One native stream and at most one continuous DSP per requested resolution.
/// No PCM storage beyond the DSP windows, no file output or Internet endpoint.
class HostAnalyzer {
  HostAnalyzer({required this.capture, Duration Function()? now})
    : _now = now ?? (Stopwatch()..start()).elapsedDuration;
  final HostAnalyzerCapture capture;
  final Duration Function() _now;
  final _clients = <Object, _Client>{};
  final _analyses = <(AnalyzerBandResolution, bool, bool, int), _Analysis>{};
  StreamSubscription<dynamic>? _subscription;
  Future<void> _work = Future.value();
  bool _running = false, _disposed = false, _restartRequired = false;
  bool _starting = false;
  int _generation = 0;
  int _channels = 2;
  final _pairMeters = CapturePairMeters();
  int get analysisCount => _analyses.length;

  Future<void> start(
    Object client,
    AnalyzerBandResolution resolution,
    HostAnalyzerSend send, {
    int version = 1,
    bool bars = false,
    bool levelsOnly = false,
    int? fps,
    double minFrequency = 16,
    bool dcBand = true,
    int sourcePair = 0,
  }) {
    if (_disposed) return Future.value();
    final previous = _clients[client];
    previous?.timer?.cancel();
    levelsOnly = levelsOnly && version >= 2;
    if (levelsOnly) resolution = AnalyzerBandResolution.third;
    _clients[client] = _Client(
      resolution,
      send,
      version,
      bars,
      levelsOnly,
      fps == 30 || fps == 60
          ? Duration(microseconds: (1000000 / fps!).ceil())
          : hostAnalyzerInterval,
      minFrequency,
      dcBand,
      sourcePair >= 0 && sourcePair < 4 ? sourcePair : 0,
    )..metadata = previous?.version == version ? previous?.metadata : null;
    _refreshAnalyses();
    return _queue();
  }

  /// Die App meldet mit dem Lebenszeichen, wie viele Bilder sie seit dem
  /// letzten analyzer_start empfangen hat.
  void acknowledge(Object client, Object? received) {
    final c = _clients[client];
    if (c != null && received is int && received >= 0) c.acked = received;
  }

  bool _capturePaused = false;
  void useSystemRate(bool enabled) {
    if (capture case final LinuxHostAnalyzerCapture linux) {
      _linuxSystemRates[linux] = enabled;
    }
  }

  void allowStandby(bool enabled) {
    if (capture case final LinuxHostAnalyzerCapture linux) {
      linux.standbyAllowed = enabled;
    }
  }

  /// Pause demand without dropping clients. The queue only holds capture
  /// barriers, never the rate action that needs those barriers to complete.
  Future<bool> pauseCapture() async {
    final changed = !_capturePaused;
    _capturePaused = true;
    _generation++;
    if (_starting && capture is LinuxHostAnalyzerCapture) await capture.stop();
    await _queue();
    return changed;
  }

  Future<void> resumeCapture() {
    _capturePaused = false;
    return _queue();
  }

  Future<void> restart() {
    _deviceChangeTimer?.cancel();
    if (_disposed) return Future.value();
    _generation++;
    _restartRequired = true;
    for (final client in _clients.values) {
      client.timer?.cancel();
      client.timer = null;
      client.metadata = null;
      client.pending = null;
      client.pairMeters.clear();
      client.sentAt = null;
    }
    for (final analysis in _analyses.values) {
      analysis.timer?.cancel();
    }
    _analyses.clear();
    _refreshAnalyses();
    return _queue();
  }

  Future<void> stop(Object client) {
    _clients.remove(client)?.timer?.cancel();
    _refreshAnalyses();
    // Invalidate queued events immediately, before the platform stop barrier.
    if (_clients.isEmpty) {
      _generation++;
      _restartRequired = true;
      if (_starting && capture is LinuxHostAnalyzerCapture) {
        unawaited(capture.stop());
      }
    }
    return _queue();
  }

  void _refreshAnalyses() {
    final wanted = _clients.values.map((v) => v.key).toSet();
    _analyses.removeWhere((r, a) {
      if (wanted.contains(r)) return false;
      a.timer?.cancel();
      return true;
    });
    for (final r in wanted) {
      _analyses.putIfAbsent(r, () => _Analysis(r.$1, r.$2, r.$3));
    }
  }

  Future<void> _queue() {
    _work = _work.catchError((Object _) {}).then((_) => _reconcile());
    return _work;
  }

  Future<void> _stopCapture() async {
    _running = false;
    _pairMeters.reset();
    _channels = 2;
    _generation++;
    try {
      await capture.stop();
    } catch (_) {
      if (_capturePaused) {
        _restartRequired = true;
        rethrow;
      }
      /* Already unavailable. */
    }
    // capture.stop() above is the resource barrier. Detaching the event
    // listener is synchronous; its cancellation future can belong to another
    // zone (e.g. a broadcast stream under fake_async) and must not block a
    // subsequent start or disposal.
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  Future<void> _reconcile() async {
    if (_restartRequired) {
      _restartRequired = false;
      if (_running || _subscription != null) await _stopCapture();
    }
    if (_disposed || _clients.isEmpty || _capturePaused) {
      if (_running || _subscription != null) await _stopCapture();
      return;
    }
    if (_running) return;
    final generation = ++_generation;
    _running = true;
    try {
      _subscription = capture.events.listen(
        (data) {
          if (_running && generation == _generation) _event(data);
        },
        onError: (Object error) {
          if (_running && generation == _generation) {
            _fail(
              error is PlatformException ? error.code : 'analyzer_no_input',
            );
          }
        },
        onDone: () {
          if (_running && generation == _generation) _fail('analyzer_no_input');
        },
      );
      _starting = true;
      try {
        await capture.start();
      } finally {
        _starting = false;
      }
      if (_clients.isEmpty ||
          _disposed ||
          _capturePaused ||
          generation != _generation) {
        await _stopCapture();
      }
    } catch (error) {
      _fail(error is PlatformException ? error.code : 'analyzer_no_input');
    }
  }

  /// Windows meldet eine kurze Lücke im sonst laufenden Audiostrom. Die
  /// Clients bleiben bestehen; nur bei gehäuften Lücken gilt es als Fehler.
  static const interruptionWindow = Duration(seconds: 10);
  static const maxInterruptions = 5;
  final _interruptions = <Duration>[];

  /// Nach einem Gerätewechsel (z. B. andere USB-Rate) fehlt der Eingang kurz.
  /// So lange wird erneut geöffnet, bevor die Clients einen Fehler sehen.
  static const deviceChangeTimeout = Duration(seconds: 8);
  static const deviceChangeRetry = Duration(milliseconds: 500);
  Duration? _deviceChangeUntil;
  Timer? _deviceChangeTimer;
  bool _recover(String status) {
    final now = _now();
    if (status == 'analyzer_device_changed' && _deviceChangeUntil == null) {
      _deviceChangeUntil = now + deviceChangeTimeout;
      HostLog.write('Analyzer capture: Gerät geändert, öffne neu');
    }
    if (_deviceChangeUntil case final until?
        when status == 'analyzer_device_changed' ||
            status == 'analyzer_no_input') {
      _deviceChangeTimer?.cancel();
      if (now >= until) {
        _deviceChangeUntil = null;
        return false;
      }
      _deviceChangeTimer = Timer(deviceChangeRetry, () => unawaited(restart()));
      return true;
    }
    if (status != 'analyzer_interrupted') return false;
    _interruptions
      ..removeWhere((at) => now - at >= interruptionWindow)
      ..add(now);
    if (_interruptions.length > maxInterruptions) {
      _interruptions.clear();
      return false;
    }
    HostLog.write('Analyzer capture: kurz unterbrochen, Neustart');
    unawaited(restart());
    return true;
  }

  void _fail(String status, {String? detail}) {
    if (_recover(status)) return;
    HostLog.write(
      'Analyzer capture: $status${const ['no_candidates', 'ambiguous_candidates'].contains(detail)
          ? ' ($detail)'
          : capture is LinuxHostAnalyzerCapture && detail != null
          ? ' (${hostLogDetail(detail)})'
          : ''}',
    );
    if (capture is LinuxHostAnalyzerCapture &&
        const [
          'usbUnavailable',
          'captureFailed',
          'deviceBusy',
        ].contains(status)) {
      // Linux capture owns its retry timer. Keep every lease/subscription alive
      // so restored PCM can reach the same clients after a view or USB change.
      for (final client in _clients.values.toList()) {
        client.timer?.cancel();
        client.timer = null;
        client.pending = null;
        client.metadata = null;
        client.pairMeters.clear();
        client.send('analyzer_error', {'code': status, 'detail': ?detail});
      }
      for (final analysis in _analyses.values) {
        analysis.timer?.cancel();
      }
      _analyses.clear();
      _pairMeters.reset();
      _refreshAnalyses();
      return;
    }
    final code = status == 'permissionDenied' || status == 'analyzer_permission'
        ? 'analyzer_permission'
        : status == 'analyzer_capture_ambiguous'
        ? status
        : 'analyzer_no_input';
    final clients = _clients.values.toList();
    for (final c in _clients.values) {
      c.timer?.cancel();
    }
    _clients.clear();
    for (final a in _analyses.values) {
      a.timer?.cancel();
    }
    _analyses.clear();
    _restartRequired = true;
    _generation++;
    for (final client in clients) {
      client.send('analyzer_error', {'code': code, 'detail': ?detail});
    }
    unawaited(_queue());
  }

  void _event(dynamic data) {
    if (data is! Map || _clients.isEmpty) return;
    if (data['captureDevice'] case final String label) {
      // Native diagnostics contain only the model and the last two digits.
      if (RegExp(
        r'^ADI-2(?:/4)?(?: (?:Pro|DAC)(?: (?:EX|SE))?)?(?: \.\.\.\d{1,2})?$',
      ).hasMatch(label)) {
        HostLog.write('Analyzer capture: opened $label');
      }
      return;
    }
    if (data['status'] case final String status) {
      _fail(status, detail: data['detail'] as String?);
      return;
    }
    try {
      final rate = data['sampleRate'] as int;
      final input = data['pcm'] as List;
      final pcm = input is List<double>
          ? input
          : input.map((v) => (v as num).toDouble()).toList();
      final channels = captureChannelCount(data['channels']);
      if (rate < 40000 ||
          rate > 1536000 ||
          pcm.length % channels != 0 ||
          pcm.length > rate * channels ~/ 2 ||
          // Linux validates each Float32 while decoding; native events are untrusted.
          (capture is! LinuxHostAnalyzerCapture &&
              pcm.any((v) => !v.isFinite))) {
        throw const FormatException('Analyzer PCM');
      }
      if (_channels != channels) {
        _pairMeters.reset();
        for (final client in _clients.values) {
          client.pending = null;
          client.pairMeters.clear();
          client.metadata = null;
          client.timer?.cancel();
          client.timer = null;
        }
        for (final entry in _analyses.entries) {
          final analysis = entry.value;
          analysis.dsp = AnalyzerDsp(
            spectrumAnalysis: !entry.key.$2,
            frameRate: entry.key.$3 ? 30 : 60,
          )..bandResolution = entry.key.$1;
          analysis.reset();
          analysis.timer?.cancel();
          analysis.timer = null;
          analysis.latest = null;
          analysis.rate = null;
        }
      }
      _channels = channels;
      _deviceChangeUntil = null;
      if (channels > 2) {
        _pairMeters.add(pcm, rate, channels);
        for (final client in _clients.values) {
          for (final entry in _pairMeters.updates.entries) {
            client.pairMeters[entry.key] = coalesceAnalyzerFrames(
              client.pairMeters[entry.key],
              entry.value,
            );
          }
        }
      }
      final pairs = <int, List<double>>{};
      for (final entry in _analyses.entries.toList()) {
        final a = entry.value;
        if (a.rate != rate) {
          a.reset();
          a.timer?.cancel();
          a.timer = null;
          a.latest = null;
          a.sentAt = null;
          a.rate = rate;
        }
        final pair = entry.key.$4 < channels ~/ 2 ? entry.key.$4 : 0;
        final stereo = pairs.putIfAbsent(
          pair,
          () => captureStereoPair(pcm, channels, pair),
        );
        for (final f in a.dsp.add(stereo, rate)) {
          a.seconds += f.seconds;
          for (var ch = 0; ch < 2; ch++) {
            a.peak[ch] = math.max(a.peak[ch], f.peak[ch]);
            a.squares[ch] += math.pow(10, f.rms[ch] / 10) * f.seconds;
            a.clipped[ch] |= f.clipped[ch];
          }
          a.latest = f;
          a.metadata = {
            'sampleRate': rate,
            'channels': channels,
            'sourcePair': pair,
            'device': data['device'],
            'calibrationIdentity': data['calibrationIdentity'],
          };
          final remaining = a.sentAt == null
              ? Duration.zero
              : _interval(entry.key) - (_now() - a.sentAt!);
          if (remaining <= Duration.zero) {
            _emit(entry.key, a);
          } else {
            a.timer ??= Timer(remaining, () {
              a.timer = null;
              if (_running && _analyses[entry.key] == a) _emit(entry.key, a);
            });
          }
        }
      }
    } catch (_) {
      _fail('analyzer_no_input');
    }
  }

  Duration _interval((AnalyzerBandResolution, bool, bool, int) key) => _clients
      .values
      .where((c) => c.key == key)
      .map((c) => c.interval)
      .reduce((a, b) => a < b ? a : b);

  void _emit(
    (AnalyzerBandResolution, bool, bool, int) resolution,
    _Analysis a,
  ) {
    final f = a.latest;
    if (f == null || a.seconds <= 0) return;
    a.timer?.cancel();
    a.timer = null;
    a.latest = null;
    final now = _now();
    // Coalesced samples keep elapsed time, peak/RMS and clipping; there
    // is no burst after a stall and no per-client audio/DSP duplication.
    final frame = AnalyzerFrame(
      sampleRate: f.sampleRate,
      spectrum: f.spectrum,
      spectrumBinHz: f.binHz,
      bassSpectrum: f.bassSpectrum,
      bassBinHz: f.bassBinHz,
      bandLevels: f.bandLevels,
      bandResolution: f.bandResolution,
      meterPeak: f.meterPeak,
      meterRms: f.meterRms,
      peak: List.of(a.peak),
      rms: a.squares.map((v) => amplitudeDb(math.sqrt(v / a.seconds))).toList(),
      clipped: List.of(a.clipped),
      seconds: a.seconds,
    );
    final metadata = a.metadata;
    final signature = jsonEncode(metadata);
    for (final client in _clients.values.toList()) {
      if (client.key != resolution) continue;
      if (client.version >= 2) {
        if (client.metadata != signature) {
          client.send('analyzer_metadata', {'v': 2, ...metadata});
          client.metadata = signature;
        }
        // App hängt hinterher: zusammenfassen statt weiter stauen.
        client.pending = coalesceAnalyzerFrames(client.pending, frame);
        _flushV2(client);
      } else {
        client.pending = coalesceAnalyzerFrames(client.pending, frame);
        if (client.sentAt != null &&
            now - client.sentAt! < hostAnalyzerLegacyInterval) {
          continue;
        }
        final legacy = client.pending!;
        client.pending = null;
        client.sentAt = now;
        client.send('analyzer_frame', {
          ...encodeHostAnalyzerFrame(
            legacy,
            minFrequency: client.minFrequency,
            dcBand: client.dcBand,
          ),
          'channels': _channels,
          'sourcePair': metadata['sourcePair'],
          'pairMeters': encodeCapturePairMeters({
            ..._pairMeters.frames,
            ...client.pairMeters,
          }),
          if (metadata['device'] != null) 'device': metadata['device'],
          if (metadata['calibrationIdentity'] != null)
            'calibrationIdentity': metadata['calibrationIdentity'],
        });
        client.pairMeters.clear();
      }
    }
    a.sentAt = now;
    a.reset();
    // Anchor the next send to this deadline, rather than rounding the interval
    // from the next PCM arrival (60 Hz and 50 Hz do not divide evenly).
    a.timer = Timer(_interval(resolution), () {
      a.timer = null;
      if (_running && _analyses[resolution] == a) _emit(resolution, a);
    });
  }

  void _flushV2(_Client client) {
    if (client.pending == null || client.behind) return;
    final now = _now();
    final remaining = client.sentAt == null
        ? Duration.zero
        : client.interval - (now - client.sentAt!);
    if (remaining > Duration.zero) {
      client.timer ??= Timer(remaining, () {
        client.timer = null;
        if (!_disposed && _clients.containsValue(client)) _flushV2(client);
      });
      return;
    }
    client.timer?.cancel();
    client.timer = null;
    final out = client.pending!;
    client.pending = null;
    client.sentAt = now;
    client.send('analyzer_frame', {
      ...encodeHostAnalyzerFrameV2(
        out,
        bars: client.bars,
        levelsOnly: client.levelsOnly,
        minFrequency: client.minFrequency,
        dcBand: client.dcBand,
      ),
      'channels': _channels,
      'sourcePair': client.sourcePair < _channels ~/ 2 ? client.sourcePair : 0,
      'pairMeters': encodeCapturePairMeters({
        ..._pairMeters.frames,
        ...client.pairMeters,
      }),
    });
    client.pairMeters.clear();
    client.sent++;
  }

  Future<void> dispose() async {
    _disposed = true;
    _deviceChangeTimer?.cancel();
    if (_starting && capture is LinuxHostAnalyzerCapture) {
      unawaited(capture.stop());
    }
    for (final c in _clients.values) {
      c.timer?.cancel();
    }
    _clients.clear();
    for (final a in _analyses.values) {
      a.timer?.cancel();
    }
    _analyses.clear();
    _generation++;
    await _queue();
    if (capture case final NativeHostAnalyzerCapture native) {
      await native.dispose();
    }
    if (capture case final LinuxHostAnalyzerCapture linux) {
      await linux.dispose();
    }
  }
}

extension on Stopwatch {
  Duration elapsedDuration() => elapsed;
}
