import '../device/adi2_name.dart';
import 'linux_process.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

// Only exact child PIDs are exempt from the host's global rate safety check.
final _linuxAnalyzerCapturePids = <int>{};
final _linuxAnalyzerWorkers = <Object, Set<int>>{};
final _linuxAnalyzerPidChanges = StreamController<Set<int>>.broadcast(
  sync: true,
);
Set<int> get linuxAnalyzerCapturePids => {
  ..._linuxAnalyzerCapturePids,
  for (final pids in _linuxAnalyzerWorkers.values) ...pids,
};
Stream<Set<int>> get linuxAnalyzerCapturePidChanges =>
    _linuxAnalyzerPidChanges.stream;
bool isLinuxAnalyzerCapture(int pid) =>
    _linuxAnalyzerCapturePids.contains(pid) ||
    _linuxAnalyzerWorkers.values.any((pids) => pids.contains(pid));

/// Internal worker bridge: only the host's own isolate messages register PIDs.
void updateLinuxAnalyzerWorkerCaptures(Object worker, Iterable<int> pids) {
  final next = pids.toSet();
  if (next.isEmpty) {
    _linuxAnalyzerWorkers.remove(worker);
  } else {
    _linuxAnalyzerWorkers[worker] = next;
  }
  _linuxAnalyzerPidChanges.add(linuxAnalyzerCapturePids);
}

class LinuxAudioSource {
  const LinuxAudioSource(
    this.name,
    this.description,
    this.rate,
    this.properties, [
    this.channels = 2,
    this.index,
  ]);
  final String name, description;
  final int rate;
  final int channels;
  final String? index;
  final Map<String, dynamic> properties;
}

bool _adi(String value) => isAdi2Name(value);

/// Channels actually captured: 2, 6 and 8 keep the USB layout; any other
/// surround profile (2.1, 4.1, 5.0) is reduced to USB 1/2.
int linuxCaptureChannels(int sourceChannels) =>
    const {2, 6, 8}.contains(sourceChannels) ? sourceChannels : 2;

/// PulseAudio and pipewire-pulse use the same JSON schema. Never use monitors.
List<LinuxAudioSource> parsePactlJson(String output) {
  final rows = jsonDecode(output) as List;
  return [
    for (final row in rows.whereType<Map>())
      if (row['name'] is String &&
          !(row['name'] as String).endsWith('.monitor') &&
          (row['monitor_of_sink'] == null ||
              row['monitor_of_sink'] == 4294967295) &&
          _adi('${row['name']} ${row['description'] ?? ''}'))
        LinuxAudioSource(
          row['name'] as String,
          row['description'] as String? ?? row['name'] as String,
          _sampleRate('${row['sample_specification'] ?? ''}'),
          Map<String, dynamic>.from(row['properties'] as Map? ?? {}),
          _sampleChannels('${row['sample_specification'] ?? ''}'),
          row['index']?.toString(),
        ),
  ];
}

int _sampleChannels(String value) =>
    int.tryParse(
      RegExp(r'(\d+)\s*ch', caseSensitive: false).firstMatch(value)?[1] ?? '',
    ) ??
    2;

int _sampleRate(String value) =>
    int.tryParse(
      RegExp(r'(\d+)\s*Hz', caseSensitive: false).firstMatch(value)?[1] ?? '',
    ) ??
    48000;

List<LinuxAudioSource> parsePactlShort(String output) => [
  for (final line in const LineSplitter().convert(output))
    if (line.trim().isNotEmpty)
      ...(() {
        final fields = line.trim().split(RegExp(r'\s+'));
        if (fields.length < 2 ||
            fields[1].endsWith('.monitor') ||
            !_adi(fields[1])) {
          return <LinuxAudioSource>[];
        }
        return [
          LinuxAudioSource(
            fields[1],
            fields[1],
            _sampleRate(line),
            const {},
            _sampleChannels(line),
            fields[0],
          ),
        ];
      })(),
];

/// Keeps incomplete interleaved capture frames between arbitrary stdout chunks.
class LinuxFloat32StereoDecoder {
  LinuxFloat32StereoDecoder([this.channels = 2]);
  final int channels;
  Uint8List _tail = Uint8List(0);
  List<double> add(List<int> bytes, {Endian endian = Endian.little}) {
    final data = _tail.isEmpty && bytes is Uint8List
        ? bytes
        : (Uint8List(_tail.length + bytes.length)
            ..setRange(0, _tail.length, _tail)
            ..setRange(_tail.length, _tail.length + bytes.length, bytes));
    final count = data.length ~/ (4 * channels) * (4 * channels);
    final view = ByteData.sublistView(data);
    final samples = Float32List(count ~/ 4);
    for (var i = 0; i < count; i += 4) {
      final value = view.getFloat32(i, endian);
      if (!value.isFinite) {
        throw const FormatException('Invalid audio samples');
      }
      samples[i ~/ 4] = value;
    }
    _tail = Uint8List.fromList(Uint8List.sublistView(data, count));
    return samples;
  }
}

/// pw-record versions emit either WAV or AU on stdout. Headers can be split
/// across reads; WAV may contain additional, padded chunks before its data.
class LinuxRecordingDecoder {
  LinuxRecordingDecoder([this.channels = 2])
    : _pcm = LinuxFloat32StereoDecoder(channels);
  final int channels;
  int? sampleRate;
  final LinuxFloat32StereoDecoder _pcm;
  final _header = <int>[];
  bool _ready = false, _wave = false, _format = false;
  int _skip = 0;
  Endian _endian = Endian.little;
  List<double> add(List<int> bytes) {
    if (_ready) return _pcm.add(bytes, endian: _endian);
    _header.addAll(bytes);
    if (!_wave) {
      if (_header.length < 24) return [];
      final view = ByteData.sublistView(Uint8List.fromList(_header));
      final magic = ascii.decode(_header.take(4).toList(), allowInvalid: true);
      if (magic == '.snd') {
        final offset = view.getUint32(4);
        if (offset < 24 ||
            offset > 1048576 ||
            view.getUint32(12) != 6 ||
            view.getUint32(20) != channels) {
          throw const FormatException('Expected Float32 capture (AU)');
        }
        if (_header.length < offset) return [];
        sampleRate = view.getUint32(16);
        _endian = Endian.big;
        _skip = offset;
        _ready = true;
      } else {
        if ((magic != 'RIFF' && magic != 'RF64') ||
            ascii.decode(_header.sublist(8, 12)) != 'WAVE') {
          throw const FormatException('Expected WAV/AU from pw-record');
        }
        _wave = true;
        _skip = 12;
      }
    }
    while (!_ready && _header.length >= _skip + 8) {
      final view = ByteData.sublistView(Uint8List.fromList(_header));
      final id = ascii.decode(
        _header.sublist(_skip, _skip + 4),
        allowInvalid: true,
      );
      final size = view.getUint32(_skip + 4, Endian.little);
      if (id == 'data') {
        if (!_format) throw const FormatException('WAV without Float32 format');
        _skip += 8;
        _ready = true;
        break;
      }
      if (size > 1048576) throw const FormatException('WAV header too large');
      if (_header.length < _skip + 8 + size + size % 2) return [];
      if (id == 'fmt ') {
        if (size < 16) throw const FormatException('Invalid WAV format');
        final format = view.getUint16(_skip + 8, Endian.little);
        final float =
            format == 3 ||
            (format == 0xfffe &&
                size >= 40 &&
                view.getUint16(_skip + 32, Endian.little) == 3);
        if (!float ||
            view.getUint16(_skip + 10, Endian.little) != channels ||
            view.getUint16(_skip + 22, Endian.little) != 32) {
          throw const FormatException('Expected Float32 capture (WAV)');
        }
        sampleRate = view.getUint32(_skip + 12, Endian.little);
        _format = true;
      }
      _skip += 8 + size + size % 2;
    }
    if (!_ready) return [];
    final payload = _header.sublist(_skip);
    _header.clear();
    return _pcm.add(payload, endian: _endian);
  }
}

typedef LinuxProcessRunner = Future<ProcessResult> Function(
  String command,
  List<String> args,
);
typedef LinuxProcessStarter = Future<Process> Function(
  String command,
  List<String> args,
);

/// Interleaved ring buffer, bounded to 250 ms. Its clock follows the sample rate,
/// with fractional frames carried forward; a late timer never emits a burst.
class LinuxPcmPacer {
  LinuxPcmPacer(this.sampleRate, [this.channels = 2])
    : _buffer = Float32List((sampleRate / 4).ceil() * channels);
  final int channels;
  final int sampleRate;
  final Float32List _buffer;
  int _head = 0, _length = 0;
  double _fraction = 0;
  int droppedSamples = 0;
  int get bufferedSamples => _length;
  void add(List<double> samples) {
    assert(samples.length % channels == 0);
    for (var i = 0; i < samples.length; i += channels) {
      if (_length == _buffer.length) {
        _head = (_head + channels) % _buffer.length;
        _length -= channels;
        droppedSamples += channels;
      }
      final tail = (_head + _length) % _buffer.length;
      for (var ch = 0; ch < channels; ch++) {
        _buffer[tail + ch] = samples[i + ch];
      }
      _length += channels;
    }
  }

  List<double> take(Duration elapsed) {
    // Bound a delayed callback too, so DSP work cannot monopolize the UI.
    final due =
        sampleRate * math.min(elapsed.inMicroseconds / 1e6, .05) + _fraction;
    final frames = due.floor();
    _fraction = due - frames;
    final count = math.min(frames * channels, _length);
    final result = List<double>.generate(
      count,
      (i) => _buffer[(_head + i) % _buffer.length],
    );
    _head = (_head + count) % _buffer.length;
    _length -= count;
    return result;
  }
}

/// Noise at about -300 dBFS, far below every meter floor. Exact zeros let the
/// analysis filters decay into subnormal numbers, which cost PCs much more CPU
/// time than ordinary quiet audio.
class LinuxStandbySilence {
  static const peak = 1e-15;
  int _state = 1;
  List<double> take(int count) => List<double>.generate(count, (_) {
    _state = (_state * 48271) % 0x7fffffff;
    return (_state / 0x3fffffff - 1) * peak;
  });
}

/// Shared by the local app and host. No system default route is changed.
class LinuxAnalyzerCapture {
  LinuxAnalyzerCapture({
    LinuxProcessRunner? run,
    this.deviceName,
    this.elapsed,
    this.readDmi,
    this.readFile,
    this.listCards,
    this.deviceRate,
    this.useSystemRate,
    this.allowStandby,
    this.onStandbyChanged,
    LinuxProcessStarter? startProcess,
  }) : _run = run ?? Process.run,
       _startProcess = startProcess ?? startLinuxAudioProcess;
  final String? deviceName;
  final Duration Function()? elapsed;
  final Future<String> Function(String)? readDmi;
  final Future<String> Function(String)? readFile;
  final Future<List<int>> Function()? listCards;
  final int? Function()? deviceRate;
  final bool Function()? useSystemRate;
  final bool Function()? allowStandby;
  final void Function(bool)? onStandbyChanged;
  final LinuxProcessRunner _run;
  final LinuxProcessStarter _startProcess;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _events.stream;
  Process? _capture, _tone;
  LinuxAudioSource? _source;
  StreamSubscription<List<int>>? _stdout, _stderr;
  Timer? _watch, _toneExpiry, _pcmTimer;
  bool _checking = false, _wanted = false;
  int _routeErrors = 0;
  Timer? _retry;
  int _attempt = 0;
  int? _rate;
  Duration _lastData = Duration.zero;
  final Stopwatch _uptime = Stopwatch()..start();
  Duration get _now => elapsed?.call() ?? _uptime.elapsed;
  Future<void> _cleanup = Future.value();
  final _starts = <Future<void>>{};
  bool _disposed = false;
  int _generation = 0, _toneGeneration = 0;

  Timer? _standbyWatch, _silenceTimer;
  bool _standby = false, _silenceActive = false;
  int? _standbyOwner;
  bool get _standbyBusy => _standbyOwner == _generation;
  bool _toneLocked = false;
  Future<void>? _standbyWork, _rateReady;
  Duration? _idleSince;
  Map<String, dynamic> _identity = const {};
  int? _lastRate;
  final _silence = LinuxStandbySilence();
  bool get _standbyAllowed => !_toneLocked && allowStandby?.call() == true;

  Future<String?> _playbackState() async {
    final properties = _source?.properties;
    final card = int.tryParse(
      '${properties?['alsa.card'] ?? properties?['api.alsa.card'] ?? ''}',
    );
    if (card == null || card < 0) return null;
    final status = (await _read('/proc/asound/card$card/pcm0p/sub0/status'))
        .trim();
    if (status == 'closed') return 'closed';
    return RegExp(
      r'^state:\s*(RUNNING|DRAINING|OPEN|SETUP|PREPARED|XRUN|PAUSED|SUSPENDED)\s*$',
      multiLine: true,
    ).firstMatch(status)?[1];
  }

  bool _playing(String? state) => state == 'RUNNING' || state == 'DRAINING';

  void _startSessionTimers(int token) {
    _watch = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_checkRoute(token)),
    );
    if (allowStandby == null) return;
    _standbyWatch = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_valid(token) || _standbyBusy) return;
      _standbyWork = _track(_pollStandby(token));
    });
    var previous = _now;
    double fraction = 0;
    _silenceTimer = Timer.periodic(const Duration(microseconds: 16667), (_) {
      final now = _now;
      final seconds = math.min((now - previous).inMicroseconds / 1e6, .05);
      previous = now;
      if (!_valid(token) || !_silenceActive) {
        fraction = 0;
        return;
      }
      final rate = _lastRate ?? deviceRate?.call() ?? 48000;
      final due = rate * seconds + fraction;
      final frames = due.floor();
      fraction = due - frames;
      if (frames == 0) return;
      final channels = linuxCaptureChannels(_source!.channels);
      final count = frames * channels;
      _emit(_silence.take(count), rate, channels);
    });
  }

  void _emit(List<double> samples, int rate, int channels) {
    _events.add({
      'pcm': samples,
      'channels': channels,
      'sampleRate': rate,
      'device': _source!.description,
      'calibrationIdentity': _identity,
      'routeVerified': true,
      'mediaStreamVolume': 100,
      'mediaStreamMax': 100,
    });
  }

  Future<void> _pollStandby(int token) async {
    _standbyOwner = token;
    try {
      if (!_valid(token)) return;
      if (_standby && !_standbyAllowed) {
        await _resumeStandby(token);
        return;
      }
      final state = await _playbackState();
      if (!_valid(token)) return;
      if (_standby) {
        if (!_standbyAllowed || _playing(state)) await _resumeStandby(token);
        return;
      }
      if (!_standbyAllowed || state == null || _playing(state)) {
        _idleSince = null;
        return;
      }
      _idleSince ??= _now;
      if (state == 'closed' ||
          state == 'OPEN' ||
          state == 'SETUP' ||
          _now - _idleSince! >= const Duration(milliseconds: 500)) {
        await _enterStandby(token);
      }
    } catch (error) {
      await _fail('captureFailed', '$error', token);
    } finally {
      if (_standbyOwner == token) _standbyOwner = null;
    }
  }

  bool _otherSource(Object? reference, LinuxAudioSource source) {
    if (reference is! int && reference is! String) return false;
    final ref = reference.toString();
    if (ref.isEmpty || RegExp(r'\s').hasMatch(ref)) return false;
    if (ref == source.name || ref == source.index) return false;
    final index = int.tryParse(ref);
    if (index != null) return index >= 0 && source.index != null;
    return true; // A source name can be matched without its numeric index.
  }

  Future<bool> _sourceUnused(LinuxAudioSource source) async {
    try {
      final result = await _run('pactl', [
        '-f',
        'json',
        'list',
        'source-outputs',
      ]).timeout(const Duration(milliseconds: 300));
      if (result.exitCode == 0) {
        try {
          final rows = jsonDecode(result.stdout as String);
          if (rows is! List) return false;
          for (final row in rows) {
            if (row is! Map || !_otherSource(row['source'], source)) {
              return false;
            }
          }
          return true;
        } on FormatException {
          // Older pactl supports only the short format.
        }
      }
      final short = await _run('pactl', [
        'list',
        'source-outputs',
        'short',
      ]).timeout(const Duration(milliseconds: 300));
      if (short.exitCode != 0) return false;
      for (final line in const LineSplitter().convert(short.stdout as String)) {
        if (line.trim().isEmpty) continue;
        final fields = line.trim().split(RegExp(r'\s+'));
        if (fields.length < 2 ||
            int.tryParse(fields[0]) == null ||
            !_otherSource(fields[1], source)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _enterStandby(int token) async {
    if (!_valid(token) || !_standbyAllowed) return;
    _standby = true;
    _silenceActive = true;
    _idleSince = null;
    onStandbyChanged?.call(true);
    await _releaseRecording();
    final source = _source;
    if (!_valid(token) || source == null) return;
    final card = int.tryParse(
      '${source.properties['alsa.card'] ?? source.properties['api.alsa.card'] ?? ''}',
    );
    final status = (await _read('/proc/asound/card$card/pcm0c/sub0/status'))
        .trim();
    if (!_valid(token) || !_standbyAllowed) return;
    if (!RegExp(
          r'^state:\s*(RUNNING|DRAINING|OPEN|SETUP|PREPARED|XRUN|PAUSED|SUSPENDED)\s*$',
          multiLine: true,
        ).hasMatch(status) ||
        !await _sourceUnused(source)) {
      return;
    }
    final playback = await _playbackState();
    if (!_valid(token) ||
        !_standbyAllowed ||
        playback == null ||
        _playing(playback)) {
      return;
    }
    try {
      await _run('pactl', [
        'suspend-source',
        source.name,
        '1',
      ]).timeout(const Duration(milliseconds: 300));
    } catch (_) {
      // Releasing idle hardware is best effort, never a capture error.
    } finally {
      try {
        await _run('pactl', [
          'suspend-source',
          source.name,
          '0',
        ]).timeout(const Duration(milliseconds: 300));
      } catch (_) {}
    }
  }

  Future<void> _resumeStandby(int token) async {
    if (!_valid(token) || !_standby) return;
    _standby = false;
    _idleSince = null;
    onStandbyChanged?.call(false);
    await _openRecording(token);
  }

  Future<List<LinuxAudioSource>> _devices(String kind) async {
    try {
      final result = await _run('pactl', [
        '-f',
        'json',
        'list',
        kind,
      ]).timeout(const Duration(seconds: 3));
      if (result.exitCode == 0) return parsePactlJson(result.stdout as String);
    } on FormatException {
      // Older pactl does not implement JSON.
    } on ProcessException catch (error) {
      if (error.errorCode != 2) rethrow;
      throw const LinuxCaptureException(
        'captureFailed',
        'pactl is missing. Please install pulseaudio-utils.',
      );
    }
    final result = await _run('pactl', [
      'list',
      kind,
      'short',
    ]).timeout(const Duration(seconds: 3));
    if (result.exitCode != 0) {
      throw const LinuxCaptureException(
        'captureFailed',
        'PipeWire/PulseAudio is not reachable.',
      );
    }
    return parsePactlShort(result.stdout as String);
  }

  /// Aufnahme bitgenau: Lautstärke der ADI-2-Quelle auf 100 % und nicht stumm.
  /// Nur diese Quelle, keine Standardgeräte. Damit braucht Linux keine Kalibrierung.
  Future<void> _unityGain(String name) async {
    for (final args in [
      ['set-source-volume', name, '100%'],
      ['set-source-mute', name, '0'],
    ]) {
      try {
        await _run('pactl', args).timeout(const Duration(seconds: 3));
      } on Object {
        // Ohne pactl-Steuerung bleibt die Quelle, wie sie ist.
      }
    }
  }

  Future<void> start() {
    if (_disposed) return Future.value();
    _wanted = true;
    _retry?.cancel();
    _retry = null;
    final token = ++_generation; // Reserve before the first await.
    final work = _track(_start(token));
    _standbyWork = work;
    return work;
  }

  Future<void> _track(Future<void> work) {
    _starts.add(work);
    unawaited(
      work.then<void>(
        (_) {
          _starts.remove(work);
        },
        onError: (Object _, StackTrace _) {
          _starts.remove(work);
        },
      ),
    );
    return work;
  }

  bool _valid(int token) => !_disposed && _wanted && token == _generation;

  Future<void> _start(int token) async {
    await _release();
    if (!_valid(token)) return;
    try {
      final sources = selectLinuxAudioSources(
        await _devices('sources'),
        deviceName,
      );
      if (!_valid(token)) return;
      if (sources.length != 1) {
        final alsa = sources.isEmpty ? await _alsa(null) : null;
        if (!_valid(token)) return;
        throw LinuxCaptureException(
          sources.isEmpty
              ? (alsa?.active == true ? 'deviceBusy' : 'usbUnavailable')
              : 'analyzer_capture_ambiguous',
          'No unique ADI-2 capture source found.',
        );
      }
      final source = sources.single;
      if (source.channels < 2) {
        throw const LinuxCaptureException(
          'captureFailed',
          'Expected an ADI-2 source with at least 2 channels.',
        );
      }
      // PipeWire may pick a surround profile with 3 or 5 channels (2.1, 4.1,
      // 5.0). Then only USB 1/2 is taken, by position and without remixing.
      _source = source;
      await _unityGain(source.name);
      if (!_valid(token)) return;
      final identity = <String, dynamic>{
        'hostManufacturer': await _dmi('sys_vendor'),
        'hostModel': await _dmi('product_name'),
        'usbName': source.description,
        'usbSerial': source.properties['device.serial'],
        'usbVendorId': source.properties['device.vendor.id'],
        'usbProductId': source.properties['device.product.id'],
      };
      if (!_valid(token)) return;
      _identity = identity;
      _standbyOwner = token;
      _startSessionTimers(token);
      try {
        final state = _standbyAllowed ? await _playbackState() : null;
        if (!_valid(token)) return;
        if (_standbyAllowed && state != null && !_playing(state)) {
          await _enterStandby(token);
        } else {
          await _openRecording(token);
        }
      } finally {
        if (_standbyOwner == token) _standbyOwner = null;
      }
    } on LinuxCaptureException catch (error) {
      await _fail(error.code, error.detail, token);
    } catch (error) {
      await _fail('captureFailed', '$error', token);
    }
  }

  Future<void> _openRecording(int token) async {
    try {
      final source = _source!;
      final channels = linuxCaptureChannels(source.channels);
      final frontOnly = channels != source.channels;
      final rate = await _captureRate(source);
      if (!_valid(token)) return;
      _rate = rate;
      Process process;
      var wave = false;
      try {
        process = await _startProcess('parec', [
          '--device=${source.name}',
          '--format=float32le',
          '--channels=$channels',
          if (frontOnly) ...[
            '--channel-map=front-left,front-right',
            '--no-remix',
          ] else if (channels > 2) ...[
            '--no-remix',
            '--no-remap',
          ],
          if (rate != null) '--rate=$rate',
          if (rate == null) '--fix-rate',
          '--raw',
          '--latency-msec=10',
          '--process-time-msec=5',
        ]);
      } on ProcessException catch (error) {
        if (error.errorCode != 2) rethrow;
        if (!_valid(token)) return;
        wave = true;
        try {
          process = await _startProcess('pw-record', [
            '--target',
            source.name,
            '--format',
            'f32',
            if (rate != null) ...['--rate', '$rate'],
            '--channels',
            '$channels',
            if (frontOnly) ...['--channel-map', 'FL,FR'],
            '--properties',
            channels > 2 || frontOnly
                ? '{"node.dont-reconnect":true,"node.dont-fallback":true,"stream.dont-remix":true}'
                : '{"node.dont-reconnect":true,"node.dont-fallback":true}',
            '-',
          ]);
        } on ProcessException catch (error) {
          if (error.errorCode != 2) rethrow;
          throw const LinuxCaptureException(
            'captureFailed',
            'parec and pw-record are missing. Please install pulseaudio-utils.',
          );
        }
      }
      if (!_valid(token)) {
        await _terminate(process);
        return;
      }
      _capture = process;
      _lastRate ??= rate;
      _linuxAnalyzerCapturePids.add(process.pid);
      _linuxAnalyzerPidChanges.add(linuxAnalyzerCapturePids);
      unawaited(
        process.exitCode.then((_) {
          _linuxAnalyzerCapturePids.remove(process.pid);
          _linuxAnalyzerPidChanges.add(linuxAnalyzerCapturePids);
        }),
      );
      final raw = LinuxFloat32StereoDecoder(channels);
      final container = LinuxRecordingDecoder(channels);
      // Unknown graph rate is read back from the active recording stream before
      // accepting raw PCM. Never label graph-following audio with a guessed rate.
      var actualRate = rate;
      LinuxPcmPacer? pacer = rate == null
          ? null
          : LinuxPcmPacer(rate, channels);
      _lastData = _now;
      final clock = Stopwatch();
      var previous = Duration.zero;
      Duration? started;
      _pcmTimer = Timer.periodic(const Duration(microseconds: 16667), (_) {
        if (!_valid(token) ||
            !identical(_capture, process) ||
            !clock.isRunning) {
          return;
        }
        final now = elapsed == null ? clock.elapsed : elapsed!() - started!;
        // A small startup reserve absorbs typical stdout pipe jitter.
        if (now < const Duration(milliseconds: 50)) {
          previous = now;
          return;
        }
        final samples = pacer?.take(now - previous) ?? <double>[];
        previous = now;
        if (samples.isEmpty) return;
        _lastRate = actualRate;
        _silenceActive = false;
        _emit(samples, actualRate!, channels);
      });
      var detail = '';
      _stderr = process.stderr.listen((bytes) {
        detail = (detail + utf8.decode(bytes, allowMalformed: true));
        if (detail.length > 2048) {
          detail = detail.substring(detail.length - 2048);
        }
      });
      _stdout = process.stdout.listen(
        (bytes) {
          if (!_valid(token) || !identical(_capture, process)) return;
          try {
            final samples = wave ? container.add(bytes) : raw.add(bytes);
            if (samples.isNotEmpty) {
              _lastData = _now;
              _attempt = 0;
            }
            if (wave &&
                container.sampleRate != null &&
                actualRate != container.sampleRate) {
              actualRate = container.sampleRate;
              _rate = _lastRate = actualRate;
              pacer = LinuxPcmPacer(actualRate!, channels);
            }
            pacer?.add(samples);
            if (samples.isNotEmpty && !clock.isRunning) {
              started = elapsed?.call();
              clock.start();
            }
          } catch (error) {
            unawaited(_fail('captureFailed', '$error', token));
          }
        },
        onError: (Object error) {
          if (identical(_capture, process)) {
            unawaited(_fail('captureFailed', '$error', token));
          }
        },
      );
      unawaited(
        process.exitCode.then(
          (code) => identical(_capture, process)
              ? _fail(
                  RegExp(
                        r'busy|in use|Device or resource',
                        caseSensitive: false,
                      ).hasMatch(detail)
                      ? 'deviceBusy'
                      : (code == 127 ? 'captureFailed' : 'usbUnavailable'),
                  'Capture ended ($code). ${detail.trim()}',
                  token,
                )
              : Future<void>.value(),
        ),
      );
      // A separate short watchdog guarantees detection after >2 s, even when
      // the route check is waiting for pactl (which itself has a timeout).
      _stallWatch = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (_valid(token) && _now - _lastData > const Duration(seconds: 2)) {
          unawaited(_recoverStall(token));
        }
      });
      if (actualRate == null && !wave) {
        // Rate readback may take several probes. Keep the standby poll free
        // to release this recorder immediately if playback ends meanwhile.
        _rateReady = _track(() async {
          bool current() => _valid(token) && identical(_capture, process);
          for (var attempt = 0; attempt < 20 && current(); attempt++) {
            final reported = await _recordingRate(
              process.pid,
            ).timeout(const Duration(milliseconds: 250), onTimeout: () => null);
            if (!current()) return;
            if (reported != null) {
              actualRate = reported;
              _rate = _lastRate = reported;
              pacer = LinuxPcmPacer(reported, channels);
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          if (current()) {
            await _fail('captureFailed', 'capture_rate_unknown', token);
          }
        }());
      } else {
        _rateReady = Future<void>.value();
      }
    } on LinuxCaptureException catch (error) {
      await _fail(error.code, error.detail, token);
    } catch (error) {
      await _fail('captureFailed', '$error', token);
    }
  }

  Future<String> _dmi(String name) async {
    if (readDmi != null) return readDmi!(name);
    try {
      final value = (await File(
        '/sys/class/dmi/id/$name',
      ).readAsString()).trim();
      if (value.isNotEmpty) return value;
    } catch (_) {
      /* Virtual machines may omit DMI. */
    }
    return 'Linux (DMI unknown)';
  }

  Timer? _stallWatch;
  Future<void> _recoverStall(int token) async {
    if (!_valid(token) || _standby || _standbyBusy) return;
    final name = _source?.name;
    final next = ++_generation; // Only one recovery per stalled recording.
    await _release();
    if (!_valid(next) || name == null) return;
    try {
      await _run('pactl', [
        'suspend-source',
        name,
        '1',
      ]).timeout(const Duration(seconds: 3));
    } catch (_) {
      // Always resume a source that we may have suspended, even after stop().
    } finally {
      try {
        await _run('pactl', [
          'suspend-source',
          name,
          '0',
        ]).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    if (_valid(next)) await start();
  }

  Future<void> _checkRoute(int token) async {
    if (_checking || !_valid(token)) return;
    _checking = true;
    try {
      final sources = await _devices('sources');
      if (!_valid(token)) return;
      _routeErrors = 0;
      final matches = sources.where((s) => s.name == _source?.name).toList();
      if (matches.isEmpty) {
        final alsa = await _alsa(null);
        await _fail(
          alsa?.active == true ? 'deviceBusy' : 'usbUnavailable',
          'ADI-2 capture device was disconnected or reconfigured.',
          token,
        );
        return;
      }
      final source = matches.single;
      final rate = _standby || _standbyBusy ? null : await _captureRate(source);
      if (!_valid(token)) return;
      if ((rate != null && rate != _rate) ||
          source.channels != _source?.channels) {
        await start(); // A clock/profile change is not a capture error.
      }
    } catch (error) {
      // One unanswered query says nothing about the device. Losing the device
      // ends the recorder itself; only repeated failures end the session.
      if (_valid(token) && ++_routeErrors >= 3) {
        await _fail('usbUnavailable', 'Route check: $error', token);
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> _fail(String code, String detail, int token) async {
    if (!_valid(token)) return;
    final next = ++_generation;
    await _release();
    if (!_valid(next)) return;
    _events.add({'status': code, 'detail': detail});
    if (!const [
      'usbUnavailable',
      'captureFailed',
      'deviceBusy',
    ].contains(code)) {
      return;
    }
    final seconds = code == 'deviceBusy'
        ? 10
        : switch (_attempt++) {
            0 => 1,
            1 => 2,
            2 => 4,
            _ => 5,
          };
    _retry = Timer(Duration(seconds: seconds), () {
      _retry = null;
      if (_valid(next)) unawaited(start());
    });
  }

  Future<String> _read(String path) async {
    try {
      return await (readFile?.call(path) ?? File(path).readAsString());
    } catch (_) {
      return '';
    }
  }

  Future<LinuxAlsaState?> _alsa(LinuxAudioSource? source) async {
    List<int> cards;
    final mapped = int.tryParse(
      '${source?.properties['alsa.card'] ?? source?.properties['api.alsa.card'] ?? ''}',
    );
    if (mapped != null) {
      cards = [mapped];
    } else if (listCards != null) {
      cards = await listCards!();
    } else {
      try {
        cards = (await Directory('/proc/asound').list().toList())
            .map((e) => RegExp(r'/card(\d+)$').firstMatch(e.path)?[1])
            .whereType<String>()
            .map(int.parse)
            .toList();
      } catch (_) {
        return null;
      }
    }
    final found = <LinuxAlsaState>[];
    for (final card in cards) {
      final base = '/proc/asound/card$card';
      final stream = await _read('$base/stream0');
      if (mapped == null) {
        final serial = await _read('/sys/class/sound/card$card/device/serial');
        final usbSerial = serial.trim().isEmpty
            ? await _read('/sys/class/sound/card$card/device/../serial')
            : serial;
        final candidate = LinuxAudioSource(stream, stream, 0, {
          'device.serial': usbSerial.trim(),
        });
        if (!_adi(stream) ||
            (deviceName != null &&
                !matchesLinuxAudioDevice(candidate, deviceName))) {
          continue;
        }
        if (deviceName == null &&
            source != null &&
            !matchesLinuxAudioDevice(candidate, source.description)) {
          continue;
        }
      }
      final capture = await _read('$base/pcm0c/sub0/hw_params');
      final playback = await _read('$base/pcm0p/sub0/hw_params');
      found.add(parseLinuxAlsaState(stream, capture, playback));
    }
    return found.length == 1 ? found.single : null;
  }

  Future<int?> _captureRate(LinuxAudioSource source) async {
    if (useSystemRate?.call() == true) {
      final result = await _run('pw-metadata', [
        '-n',
        'settings',
        '0',
      ]).timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) throw StateError('Cannot read system rate');
      int? setting(String name) => int.tryParse(
        RegExp("key:\\s*'${RegExp.escape(name)}'\\s+value:\\s*'(\\d+)'")
                .firstMatch('${result.stdout}')?[1] ??
            '',
      );
      final force = setting('clock.force-rate');
      final rate = force != null && force > 0 ? force : setting('clock.rate');
      if (rate == null || rate <= 0) throw StateError('Unknown system rate');
      return rate;
    }
    return (await _alsa(source))?.rate ?? deviceRate?.call();
  }

  Future<int?> _recordingRate(int processId) async {
    // pipewire-pulse reports the negotiated rate for --fix-rate. pw-record's
    // WAV/AU header supplies its own rate (see decoder below).
    try {
      final result = await _run('pactl', [
        '-f',
        'json',
        'list',
        'source-outputs',
      ]).timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) return null;
      for (final row
          in (jsonDecode(result.stdout as String) as List).whereType<Map>()) {
        if ('${(row['properties'] as Map?)?['application.process.id']}' ==
            '$processId') {
          final spec = '${row['sample_specification'] ?? ''}';
          if (RegExp(r'\d+\s*Hz').hasMatch(spec)) return _sampleRate(spec);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> startCalibrationTone() => _track(_startCalibrationTone());

  Future<void> _startCalibrationTone() async {
    await stopCalibrationTone();
    final toneToken = _toneGeneration;
    final token = _generation;
    _toneLocked = true;
    try {
      await _standbyWork;
      if (!_valid(token) || toneToken != _toneGeneration) {
        throw StateError('Capture ended');
      }
      if (_standby) await _resumeStandby(token);
      await _rateReady;
      if (!_valid(token) || toneToken != _toneGeneration) {
        throw StateError('Capture ended');
      }
      await _playCalibrationTone(token, toneToken);
    } catch (_) {
      if (toneToken == _toneGeneration) _toneLocked = false;
      rethrow;
    }
  }

  Future<void> _playCalibrationTone(int token, int toneToken) async {
    final source = _source;
    if (_capture == null || source == null) {
      throw StateError('No ADI-2 capture');
    }
    final toneRate = _rate;
    if (toneRate == null) throw StateError('ADI-2 clock rate is unknown');
    final sinks = (await _devices('sinks'))
        .where((s) => isAdi2Name(s.name) || isAdi2Name(s.description))
        .toList();
    // Bind playback to the same ALSA card as capture when JSON exposes it.
    final card =
        source.properties['alsa.card'] ?? source.properties['device.serial'];
    final matches = sinks
        .where(
          (s) =>
              card == null ||
              (s.properties['alsa.card'] ?? s.properties['device.serial']) ==
                  card,
        )
        .toList();
    if (!_valid(token) || toneToken != _toneGeneration || matches.length != 1) {
      throw StateError('No unique ADI-2 output');
    }
    final process = await _startProcess('pacat', [
      '--playback',
      '--device=${matches.single.name}',
      '--format=float32le',
      '--channels=2',
      '--rate=$toneRate',
      '--raw',
    ]);
    if (!_valid(token) || toneToken != _toneGeneration) {
      await _terminate(process);
      throw StateError('Capture ended');
    }
    _tone = process;
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    _toneExpiry = Timer(
      const Duration(milliseconds: 3700),
      () => unawaited(stopCalibrationTone()),
    );
    unawaited(
      process.exitCode.then((code) {
        if (identical(_tone, process)) {
          _tone = null;
          _toneLocked = false;
          _toneExpiry?.cancel();
          _toneExpiry = null;
          if (code == 0) return Future<void>.value();
          return _fail(
            'usbUnavailable',
            'ADI-2 test tone ended ($code).',
            token,
          );
        }
      }),
    );
    // Same finite 1 kHz full-scale signal, lead-in and fades as macOS.
    unawaited(() async {
      try {
        final total = (toneRate * 3.6).floor();
        final lead = (toneRate * .25).floor(), fade = (toneRate * .02).floor();
        for (
          var start = 0;
          start < total && identical(_tone, process);
          start += 1024
        ) {
          final frames = math.min(1024, total - start);
          final data = ByteData(frames * 8);
          for (var i = 0; i < frames; i++) {
            final frame = start + i;
            final gain = frame < lead
                ? 0.0
                : math.min(
                    1.0,
                    math.min((frame - lead) / fade, (total - 1 - frame) / fade),
                  );
            final value =
                gain * math.sin(2 * math.pi * 1000 * (frame - lead) / toneRate);
            data.setFloat32(i * 8, value, Endian.little);
            data.setFloat32(i * 8 + 4, value, Endian.little);
          }
          process.stdin.add(data.buffer.asUint8List());
          await process.stdin.flush();
        }
        await process.stdin.close();
      } catch (_) {
        if (identical(_tone, process)) {
          await _fail('captureFailed', 'Could not play the test tone.', token);
        }
      }
    }());
  }

  Future<void> stopCalibrationTone() async {
    final toneToken = ++_toneGeneration;
    _toneExpiry?.cancel();
    _toneExpiry = null;
    final process = _tone;
    _tone = null;
    _toneLocked = process != null;
    if (process != null) await _terminate(process);
    if (toneToken == _toneGeneration) _toneLocked = false;
  }

  Future<void> stop() async {
    _wanted = false;
    _generation++;
    _retry?.cancel();
    _retry = null;
    await _release();
    // A recorder returned by a delayed Process.start is killed before stop
    // acknowledges completion. Tokens prevent any pending discovery spawning.
    await Future.wait(
      _starts.toList().map(
        (work) => work.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      ),
    );
    await _cleanup;
  }

  Future<void> _release() {
    _toneGeneration++;
    _toneLocked = false;
    _watch?.cancel();
    _watch = null;
    _standbyWatch?.cancel();
    _standbyWatch = null;
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _routeErrors = 0;
    _standby = _silenceActive = false;
    _idleSince = null;
    _source = null;
    _rate = _lastRate = null;
    _identity = const {};
    _toneExpiry?.cancel();
    _toneExpiry = null;
    final tone = _tone;
    _tone = null;
    final recording = _releaseRecording();
    if (tone == null) return recording;
    final stoppedTone = _terminate(tone);
    _cleanup = Future.wait([recording, stoppedTone]).then<void>((_) {});
    return _cleanup;
  }

  Future<void> _releaseRecording() {
    _stallWatch?.cancel();
    _stallWatch = null;
    _pcmTimer?.cancel();
    _pcmTimer = null;
    final process = _capture;
    _capture = null;
    _rateReady = null;
    final subscriptions = [
      _stdout,
      _stderr,
    ].whereType<StreamSubscription<List<int>>>().toList();
    _stdout = _stderr = null;
    _cleanup = _cleanup.then((_) async {
      if (process != null) await _terminate(process);
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
    });
    return _cleanup;
  }

  Future<void> _terminate(Process process) => terminateLinuxProcess(process);

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _events.close();
  }
}

class LinuxCaptureException implements Exception {
  const LinuxCaptureException(this.code, this.detail);
  final String code, detail;
}

/// Serial matches take precedence over a name-only fallback. Unknown serials
/// must not turn a verified match into an ambiguous list of equal models.
List<LinuxAudioSource> selectLinuxAudioSources(
  List<LinuxAudioSource> sources,
  String? target,
) {
  final scores = {
    for (final s in sources) s: _linuxAudioDeviceScore(s, target),
  };
  final best = scores.values.fold(0, math.max);
  return best == 0
      ? []
      : [
          for (final s in sources)
            if (scores[s] == best) s,
        ];
}

bool matchesLinuxAudioDevice(LinuxAudioSource source, String? target) =>
    _linuxAudioDeviceScore(source, target) > 0;

int _linuxAudioDeviceScore(LinuxAudioSource source, String? target) {
  if (target == null) return 1;
  final serial = RegExp(r'\((\d+)\)').firstMatch(target)?.group(1);
  final text = '${source.description} ${source.name}';
  if (serial != null) {
    final token = RegExp('(?<![0-9])${RegExp.escape(serial)}(?![0-9])');
    final reported = source.properties['device.serial']?.toString();
    if (reported != null && reported.isNotEmpty) {
      return token.hasMatch(reported) ? 2 : 0;
    }
    final namedSerial = RegExp(r'\((\d+)\)').firstMatch(text)?.group(1);
    if (namedSerial != null) return namedSerial == serial ? 2 : 0;
    // ALSA/udev card and node properties often retain the physical USB serial
    // when the user-facing PulseAudio/pipewire-pulse description omits it.
    if ([
      text,
      for (final key in [
        'alsa.card_name',
        'alsa.long_card_name',
        'api.alsa.card.name',
        'api.alsa.card.longname',
        'device.name',
        'node.name',
      ])
        source.properties[key]?.toString() ?? '',
    ].any(token.hasMatch)) {
      return 2;
    }
    return 0;
  }
  String? model(String value) =>
      RegExp(
            r'ADI[-_ ]?2(?:/4|_4)?[-_ ]+(?:DAC|Pro)(?:[-_ ]+(?:EX|SE))?',
            caseSensitive: false,
          )
          .firstMatch(value)
          ?.group(0)
          ?.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
          .toLowerCase();
  final wanted = model(target);
  return wanted != null && wanted == model(text) ? 1 : 0;
}

class LinuxAlsaState {
  const LinuxAlsaState(this.rate, this.active);
  final int? rate;
  final bool active;
}

/// Ignore advertised Rates lists: only an active status/Momentary freq is a
/// hardware clock readback. Playback matters when capture is currently closed.
LinuxAlsaState parseLinuxAlsaState(
  String stream,
  String capture,
  String playback,
) {
  int? rate(String text, String pattern) => int.tryParse(
    RegExp(
          pattern,
          caseSensitive: false,
          multiLine: true,
        ).firstMatch(text)?[1] ??
        '',
  );
  final hardware =
      rate(capture, r'^rate:\s*(\d+)') ?? rate(playback, r'^rate:\s*(\d+)');
  final sections = stream.split(
    RegExp(r'(?=^(?:Capture|Playback):)', multiLine: true),
  );
  int? momentary;
  for (final section in sections) {
    if (!RegExp(r'^(Capture|Playback):').hasMatch(section)) continue;
    momentary ??= rate(section, r'Momentary freq\s*=\s*(\d+)');
  }
  return LinuxAlsaState(
    hardware ?? momentary,
    hardware != null || momentary != null,
  );
}
