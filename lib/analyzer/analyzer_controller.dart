import '../device/adi2_controller.dart';
import '../desktop/window_resize.dart';
import '../desktop/host_interface.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';

import 'analyzer_dsp.dart';
import 'dac_spdif_input.dart';
import 'linux_capture_activity.dart';
import 'clip_hold.dart';
import 'analyzer_multichannel.dart';
import 'analyzer_calibration.dart';
import 'linux_capture.dart'
    if (dart.library.js_interop) 'linux_capture_web.dart';
import '../dev/analyzer_selftest_diagnostics.dart';
import '../app_settings.dart';
import '../host/host_client.dart';
import '../host/host_analyzer_protocol.dart';

enum AnalyzerStatus {
  idle,
  starting,
  permissionRequired,
  usbUnavailable,
  deviceBusy,
  captureFailed,
  running,
  silent,
}

class AnalyzerController extends ChangeNotifier {
  bool get _isLinux => !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
  LinuxAnalyzerCapture? _linux;
  Future<T?> _invoke<T>(String method, [dynamic arguments]) async {
    if (kIsWeb) return null;
    if (!_isLinux) return _method.invokeMethod<T>(method, arguments);
    final capture = _linux ??= LinuxAnalyzerCapture(
      deviceName: _deviceController?.device?.name,
      deviceRate: _deviceRate,
      useSystemRate: _useSystemRate,
      allowStandby: () => dacAllowsLinuxCaptureStandby(_deviceController),
    );
    switch (method) {
      case 'permission':
      case 'requestPermission':
        return true as T;
      case 'start':
        await capture.start();
      case 'stop':
        await capture.stop();
      case 'startCalibrationTone':
        try {
          await capture.startCalibrationTone();
        } catch (error) {
          throw PlatformException(code: 'toneFailed', message: '$error');
        }
      case 'stopCalibrationTone':
        await capture.stopCalibrationTone();
    }
    return null;
  }

  AnalyzerController({HostClient? host}) : _host = host, _requestedHost = host {
    _hostReady =
        host?.connected == true &&
        host?.analyzerAvailable == true &&
        host?.deviceConnected == true &&
        host?.deviceChanging != true;
    _hostDeviceRevision = host?.deviceRevision ?? 0;
    _hostAnalyzerRevision = host?.analyzerRevision ?? 0;
    _host?.addListener(_hostChanged);
    AppSettings.instance.addListener(_settingsChanged);
    if (_isLinux) {
      LinuxCaptureActivity.active.addListener(_windowActivityChanged);
    }
    analyzerDeveloperMode.addListener(_diagnosticsChanged);
    _applyBallistics(AppSettings.instance.analyzerBallistics);
    _applyPeakHoldDuration();
  }
  void _windowActivityChanged() {
    if (_disposed) return;
    // Interrupt a slow local discovery/start immediately; the queued reconcile
    // below still serializes the final stop and any subsequent restoration.
    if (!LinuxCaptureActivity.active.value && _linux != null) {
      unawaited(_linux!.stop());
    }
    _operations = _operations.then((_) => _reconcile());
  }

  bool _useSystemRate() => linuxDacDeviceRate(_deviceController) != null;

  int? _deviceRate() {
    final label = _deviceController?.status?.internalRate;
    final khz = double.tryParse((label ?? '').replaceAll('k', ''));
    return khz == null ? null : (khz * 1000).round();
  }

  Adi2Controller? _deviceController;

  /// Share verified local/host capture metadata with every source picker.
  void bindDeviceController(Adi2Controller? controller) {
    if (identical(_deviceController, controller)) return;
    _deviceController = controller;
    void syncLayout() {
      if (!_disposed && identical(_deviceController, controller)) {
        controller?.updateAnalyzerCaptureChannels(
          hasCaptureLayout ? captureChannels : null,
        );
      }
    }

    // Panels bind during mounting. Notify sibling device views after the build.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => syncLayout());
    } else {
      syncLayout();
    }
  }

  HostClient? _host, _requestedHost;
  int _sourceGeneration = 0;
  bool _hostReady = false, _hostSuspended = false;
  int _hostDeviceRevision = 0, _hostAnalyzerRevision = 0;
  bool get viaHost => _host != null;
  bool get _localDesktop =>
      hostHasInterface &&
      const [
        '127.0.0.1',
        '::1',
        'localhost',
      ].contains(_host?.credentials?.host.address);
  bool _spectrumRequired = true;
  final _meterOnlyOwners = <Object>{};
  int _linuxFps = AppSettings.instance.linuxAnalyzerFps;

  void setMeterOnlyFor(Object owner, bool value) {
    if (value) {
      _meterOnlyOwners.add(owner);
    } else {
      _meterOnlyOwners.remove(owner);
    }
    _refreshDemand();
  }

  void _refreshDemand() {
    if (_activeOwners.isEmpty) return;
    final needed = _activeOwners.any(
      (owner) => !_meterOnlyOwners.contains(owner),
    );
    if (needed == _spectrumRequired) return;
    _spectrumRequired = needed;
    _requestChanged();
  }

  void _requestChanged() {
    if (_desired &&
        _running &&
        _host?.connected == true &&
        _host?.reconnecting == false &&
        _host?.deviceConnected == true &&
        _host?.deviceChanging != true &&
        (_host?.analyzerVersion ?? 0) >= 2) {
      _host!.send('analyzer_start', _hostRequest);
    }
  }

  /// Clip state survives view changes and has its own repaint/reset signal.
  final clips = ClipHold(seconds: AppSettings.instance.analyzerClipHoldSeconds);
  Object get captureClipMeter => ('capture', sourcePair);

  void sampleCaptureClips() {
    // Sample actual arrivals, never the interpolated repaint frames. This
    // also makes reset reliable when capture pauses on a clipped frame.
    if (frame != null && !inputRejected && !phoneMicrophone) {
      for (var pair = 0; pair < captureChannels ~/ 2; pair++) {
        final f = clipFrame(pair);
        final revision = clipRevision(pair);
        if (f != null && revision != null) {
          clips.sample(('capture', pair), f.clipped, revision: revision);
        }
      }
    }
  }

  /// Changes to layout/status only. Audio frames use this controller as the
  /// painter's repaint signal and never rebuild the display or its ancestors.
  final presentation = ChangeNotifier();
  Object? _presentationState;
  @override
  void notifyListeners() {
    sampleCaptureClips();
    final next = (
      status,
      frame == null,
      pairFrame(0) == null,
      // Pair availability can switch a derived meter to its own loopback.
      pairFrame(1) == null,
      pairFrame(2) == null,
      pairFrame(3) == null,
      hasFreshLevels,
      _zeroSeconds > 2,
      frame?.sampleRate,
      inputRejected,
      inputErrorCode,
      view,
      bars,
      peakHold,
      bandResolution,
      calibrationOffset,
      phoneMicrophone,
      device,
      // Hidden diagnostics can change with capture frames, not presentation.
      analyzerDeveloperMode.value ? diagnosticText : null,
      hostPlatform,
      captureChannels,
      hasCaptureLayout,
      sourcePair,
      viaHost,
      inputErrorDetail,
    );
    if (next != _presentationState) {
      _presentationState = next;
      presentation.notifyListeners();
    }
    super.notifyListeners();
  }

  String? get hostPlatform => _host?.analyzerPlatform;

  Future<void> setDeviceSource(Adi2Controller? device) {
    final route = dacSpdifRoute(device);
    if (_spdifRoute != route) {
      _spdifRoute = route;
      _zeroSeconds = 0;
    }
    bindDeviceController(device);
    final hosted = device != null && (device.viaHost || device.embeddedHost);
    return setHostSource(
      hosted ? device.host : null,
      // The host owns readiness and its disconnected/unsupported diagnostics.
      // Mobile capture keeps its existing permission and route checks.
      available:
          hosted ||
          !hostHasInterface ||
          device == null ||
          device.state == ConnState.connected,
      deviceIdentity: device == null || device.device == null || hosted
          ? null
          : (
              device.device?.id,
              device.device?.name,
              (device.devices.map((d) => d.id).toList()..sort()).join('|'),
            ),
    );
  }

  Object? _deviceIdentity;
  bool _sourceAvailable = true;
  Future<void> setHostSource(
    HostClient? host, {
    Object? deviceIdentity,
    bool available = true,
  }) {
    if (_disposed) return _operations;
    if (identical(_requestedHost, host) &&
        _deviceIdentity == deviceIdentity &&
        _sourceAvailable == available) {
      return _operations;
    }
    _deviceIdentity = deviceIdentity;
    _sourceAvailable = available;
    _requestedHost = host;
    final generation = ++_sourceGeneration;
    // Source changes are capture barriers: stop the old source before assigning
    // the new one. Never leave a direct USB recording alive behind a host view.
    _operations = _operations.then((_) async {
      // A newer request can supersede a host before this queue entry runs.
      if (_disposed || generation != _sourceGeneration) return;
      await _stop();
      if (_disposed || generation != _sourceGeneration) return;
      _host?.removeListener(_hostChanged);
      _host = host;
      if (_isLinux && _linux != null) {
        await _linux!.dispose();
        _linux = null;
      }
      captureChannels = 2;
      hasCaptureLayout = false;
      _deviceController?.updateAnalyzerCaptureChannels(null);
      sourcePair = 0;
      _hostReady =
          host?.connected == true &&
          host?.analyzerAvailable == true &&
          host?.deviceConnected == true &&
          host?.deviceChanging != true;
      _hostDeviceRevision = host?.deviceRevision ?? 0;
      _hostAnalyzerRevision = host?.analyzerRevision ?? 0;
      _hostSuspended = false;
      host?.addListener(_hostChanged);
      await _reconcile();
    });
    return _operations;
  }

  Object? _warningUsbRate;
  void _hostChanged() {
    if (_disposed) return;
    final host = _host;
    if (host == null) return;
    final warningRate = (
      host.linuxAudio?['deviceRate'],
      host.linuxAudio?['deviceName'],
    );
    if (_warningUsbRate != warningRate) {
      _warningUsbRate = warningRate;
      notifyListeners();
    }
    if (host.reconnecting) {
      hasCaptureLayout = false;
      _deviceController?.updateAnalyzerCaptureChannels(null);
      _hostSuspended = true;
      _cancelHostDisplay();
      _frameAge.reset();
      _calibrationGeneration++;
      return;
    }
    final deviceChanged = _hostDeviceRevision != host.deviceRevision;
    _hostDeviceRevision = host.deviceRevision;
    final ready =
        host.connected &&
        host.analyzerAvailable &&
        host.deviceConnected &&
        !host.deviceChanging;
    final captureChanged = _hostAnalyzerRevision != host.analyzerRevision;
    _hostAnalyzerRevision = host.analyzerRevision;
    final changed = ready != _hostReady || deviceChanged || captureChanged;
    if (deviceChanged) {
      _calibrationGeneration++;
      captureChannels = 2;
      hasCaptureLayout = false;
      _deviceController?.updateAnalyzerCaptureChannels(null);
      sourcePair = 0;
      clips.reset();
      _hostSuspended = false;
    }
    _hostReady = ready;
    if (_hostSuspended) {
      _hostSuspended = false;
      if (_running && _desired && ready) {
        _hostMetadata = {};
        _frameAge.reset();
        host.send('analyzer_start', _hostRequest);
        return;
      }
      unawaited(retry());
    } else if (changed) {
      unawaited(retry());
    }
  }

  void _hostEvent(Map<String, dynamic> data) {
    if (_disposed ||
        !_desired ||
        !_running ||
        _host?.reconnecting == true ||
        _host?.deviceChanging == true ||
        _host?.deviceConnected != true) {
      return;
    }
    if (data['type'] == 'analyzer_error') {
      _event({
        'status': data['code'],
        if (data['detail'] != null) 'detail': data['detail'],
      });
      return;
    }
    if (data['type'] == 'analyzer_metadata') {
      _hostMetadata = Map.of(data);
      return;
    }
    try {
      final merged = {..._hostMetadata, ...data};
      var next = decodeHostAnalyzerFrame(merged);
      final channels = captureChannelCount(merged['channels']);
      final pair = merged['sourcePair'] ?? 0;
      if (pair is! int || pair < 0 || pair >= channels ~/ 2) {
        throw const FormatException('Analyzer source pair');
      }
      // Frames from the previous selection may still be in flight.
      if (pair != (sourcePair < channels ~/ 2 ? sourcePair : 0)) return;
      final meters = decodeCapturePairMeters(
        merged['pairMeters'],
        channels,
        next.sampleRate,
        next.seconds,
      );
      final pending = _pendingHostEvent;
      if (data['v'] == 2 &&
          pending != null &&
          pending['device'] == _hostMetadata['device'] &&
          pending['channels'] == channels &&
          pending['sourcePair'] == pair &&
          mapEquals(
            pending['calibrationIdentity'] as Map?,
            _hostMetadata['calibrationIdentity'] as Map?,
          )) {
        next = coalesceAnalyzerFrames(
          pending['hostFrame'] as AnalyzerFrame,
          next,
        );
        if (pending['decodedPairMeters']
            case final Map<int, AnalyzerFrame> oldMeters) {
          for (final entry in meters.entries.toList()) {
            meters[entry.key] = coalesceAnalyzerFrames(
              oldMeters[entry.key],
              entry.value,
            );
          }
        }
      }
      // Reuse route/identity handling, then the same _accept path as native.
      final event = <String, dynamic>{
        'hostFrame': next,
        'channels': channels,
        'captureLayoutKnown': merged['channels'] != null,
        'sourcePair': pair,
        'decodedPairMeters': meters,
        'routeVerified': true,
        'device': data['v'] == 2 ? _hostMetadata['device'] : data['device'],
        'calibrationIdentity': data['v'] == 2
            ? _hostMetadata['calibrationIdentity']
            : data['calibrationIdentity'],
      };
      if (data['v'] == 2 && !_localDesktop) {
        // One latest frame, 20 ms playout delay. Never accumulate a WLAN backlog.
        _pendingHostEvent = event;
        _hostPlayout ??= Timer(const Duration(milliseconds: 20), () {
          _hostPlayout = null;
          final pending = _pendingHostEvent;
          _pendingHostEvent = null;
          if (pending != null) _event(pending);
        });
      } else {
        _event(event);
      }
    } on FormatException {
      _event({'status': 'analyzer_no_input'});
    }
  }

  Map<String, dynamic> _hostMetadata = {};
  Map<String, dynamic>? _pendingHostEvent;
  Timer? _hostPlayout;
  int? _displayCallback;
  Duration? _displayTime;
  Duration _displayUntil = Duration.zero;
  bool _displayFresh = false;

  void _cancelHostDisplay() {
    _hostPlayout?.cancel();
    _hostPlayout = null;
    _pendingHostEvent = null;
    if (_displayCallback != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_displayCallback!);
    }
    _displayCallback = null;
    _displayTime = null;
  }

  bool _resumeAfterResize = false;

  void _animateHost() {
    if (_displayCallback != null) return;
    // Während das Desktop-Fenster gezogen wird, keine eigenen Bilder: danach
    // sofort weiter (die Daten laufen in der Zwischenzeit normal ein).
    if (WindowResize.instance.value) {
      if (!_resumeAfterResize) {
        _resumeAfterResize = true;
        void resume() {
          if (WindowResize.instance.value) return;
          WindowResize.instance.removeListener(resume);
          _resumeAfterResize = false;
          if (!_disposed) _animateHost();
        }

        WindowResize.instance.addListener(resume);
      }
      return;
    }
    _displayCallback = SchedulerBinding.instance.scheduleFrameCallback((time) {
      _displayCallback = null;
      if (_disposed || !_running || rawFrame == null || inputRejected) return;
      if (_displayFresh) {
        _displayUntil = time + const Duration(milliseconds: 80);
        _displayFresh = false;
      }
      final dt = _displayTime == null
          ? 1 / 60
          : ((time - _displayTime!).inMicroseconds / 1e6).clamp(0.0, .04);
      _displayTime = time;
      _updateAnalysis(rawFrame!, seconds: dt, smoothMeters: true);
      _notify();
      // Keep rendering between arrivals; a stalled stream stops scheduling.
      // Linux at 30 fps: draw only on arrival (halves the full-window redraws).
      if (time < _displayUntil && !_drawOnArrivalOnly) _animateHost();
    });
  }

  bool get _drawOnArrivalOnly =>
      _localDesktop && AppSettings.instance.linuxAnalyzerFps < 60;

  Map<String, dynamic> get _hostRequest => {
    'sourcePair': sourcePair,
    'bandResolution': bandResolution.bandsPerOctave,
    'dcBand': true, // Separate DC band capability; older hosts ignore it.
    'minHz': 16, // Band/axis capability; older hosts ignore unknown fields.
    if ((_host?.analyzerVersion ?? 0) >= 2) ...{
      'analyzerVersion': 2,
      'bars': bars,
      if (_localDesktop) 'fps': AppSettings.instance.linuxAnalyzerFps,
      if (_localDesktop && !_spectrumRequired) 'levelsOnly': true,
    },
  };

  AnalyzerBandResolution _bandResolution =
      AppSettings.instance.analyzerBandResolution;
  AnalyzerBandResolution get bandResolution => _bandResolution;

  void _applyPeakHoldDuration() {
    final seconds = AppSettings.instance.analyzerPeakHoldSeconds;
    for (final envelope in [spectrum, bassSpectrum, bands]) {
      envelope.holdSeconds = seconds == 0
          ? double.infinity
          : seconds.toDouble();
    }
  }

  int _preferencesRevision = AppSettings.instance.analyzerPreferencesRevision;

  void _settingsChanged() {
    final settings = AppSettings.instance;
    if (_linuxFps != settings.linuxAnalyzerFps) {
      _linuxFps = settings.linuxAnalyzerFps;
      if (_localDesktop) _requestChanged();
    }
    final reloaded =
        _preferencesRevision != settings.analyzerPreferencesRevision;
    if (reloaded) {
      _preferencesRevision = settings.analyzerPreferencesRevision;
      final barsChanged = bars != settings.analyzerBars;
      bars = settings.analyzerBars;
      peakHold = settings.analyzerPeakHold;
      _applyBallistics(settings.analyzerBallistics);
      if (barsChanged &&
          _running &&
          _host?.connected == true &&
          _host?.reconnecting == false &&
          _host?.deviceConnected == true &&
          _host?.deviceChanging != true &&
          (_host?.analyzerVersion ?? 0) >= 2) {
        _host!.send('analyzer_start', _hostRequest);
      }
    }
    _applyPeakHoldDuration();
    clips.setSeconds(settings.analyzerClipHoldSeconds);
    final next = AppSettings.instance.analyzerBandResolution;
    final offset = _linuxSource
        ? 0.0
        : AppSettings.instance.analyzerCalibration(calibrationIdentity?.key);
    final offsetChanged = offset != calibrationOffset;
    if (next == _bandResolution && !offsetChanged) {
      if (reloaded) _notify();
      return;
    }
    final bandsChanged = next != _bandResolution;
    _bandResolution = next;
    calibrationOffset = offset;
    if (offsetChanged) {
      spectrum.reset();
      bassSpectrum.reset();
    }
    bands.reset();
    if (_pcmDsp != null) _pcmDsp!.bandResolution = next;
    if (_running && bandsChanged) unawaited(_configureBands(next));
    if (rawFrame case final f?) {
      if (offsetChanged) {
        _updateAnalysis(f);
      } else {
        bands.update(
          (f.logSpectrum
                  ? (f.bandResolution == next ? f.bandLevels : <double>[])
                  : octaveBandDb(f, next))
              .map((v) => v + calibrationOffset)
              .toList(),
          f.seconds,
        );
      }
    }
    _notify();
  }

  Future<void> setBandResolution(AnalyzerBandResolution value) =>
      AppSettings.instance.setAnalyzerBandResolution(value);

  Future<void> _configureBands(AnalyzerBandResolution next) async {
    if (_host case final host?) {
      if (host.reconnecting || !host.connected) return;
      host.send('analyzer_start', _hostRequest);
      return;
    }
    try {
      await _invoke<void>('setBandResolution', {
        'bandsPerOctave': next.bandsPerOctave,
      });
    } on PlatformException {
      /* Older embedding keeps reference FFT fallback. */
    } on MissingPluginException {
      /* Reference PCM path configures locally. */
    }
  }

  Future<void> _diagnosticsChanged() async {
    if (_running && !viaHost) {
      try {
        await _invoke<void>('setDiagnostics', {
          'enabled': analyzerDeveloperMode.value,
        });
      } on PlatformException {
        // Older platform implementation has no developer diagnostics.
      } on MissingPluginException {
        // iOS has no Android routing diagnostics.
      }
    }
    _notify();
  }

  static const _method = MethodChannel('adi2/analyzer');
  static const _events = EventChannel('adi2/analyzer/events');
  StreamSubscription<dynamic>? _nativeSubscription;
  late final StreamController<dynamic> _localEvents =
      StreamController<dynamic>.broadcast(
        onListen: () {
          _nativeSubscription ??= _events.receiveBroadcastStream().listen(
            _localEvents.add,
            onError: _localEvents.addError,
            onDone: () {
              _nativeSubscription = null;
              _localEvents.addError(
                PlatformException(code: 'analyzer_no_input'),
              );
            },
          );
        },
      );

  StreamSubscription<dynamic>? _subscription;
  Future<void> _operations = Future.value();
  bool _desired = false, _running = false, _disposed = false;
  Timer? _watchdog;
  final _frameAge = Stopwatch();
  double _silence = 0;
  double _zeroSeconds = 0;
  Object? _spdifRoute;
  double get spdifZeroSeconds => _zeroSeconds;
  String? spdifInputWarning(Adi2Controller? device, {bool short = false}) =>
      dacSpdifInputWarning(
        device,
        short: short,
        usbRate:
            linuxDacDeviceRate(device) ??
            rawFrame?.sampleRate ??
            frame?.sampleRate,
        zeroSeconds: _zeroSeconds,
      );
  int? _rate;
  AnalyzerDsp? _pcmDsp;
  int captureChannels = 2;
  bool hasCaptureLayout = false;
  int sourcePair = 0;
  final _captureMeters = CapturePairMeters();
  final _pairFrames = <int, AnalyzerFrame>{};

  /// Legacy hosts expose only USB 1/2. Calibrate every meter exactly once.
  AnalyzerFrame? pairFrame(int pair) => pair == sourcePair && frame != null
      ? frame
      : _pairFrames[pair]?.calibrated(calibrationOffset);

  /// Use actual capture arrivals for overloads, never interpolated meter data.
  AnalyzerFrame? clipFrame(int pair) => pair == sourcePair && rawFrame != null
      ? rawFrame!.calibrated(calibrationOffset)
      : pairFrame(pair);

  Object? clipRevision(int pair) {
    final source = pair == sourcePair ? rawFrame ?? frame : _pairFrames[pair];
    return source == null ? null : (source, calibrationOffset);
  }

  void setSourcePair(int pair) {
    if (pair < 0 || pair >= captureChannels ~/ 2 || pair == sourcePair) return;
    sourcePair = pair;
    _pcmDsp = null;
    _rate = null;
    frame = rawFrame = null;
    _cancelHostDisplay();
    spectrum.reset();
    bassSpectrum.reset();
    bands.reset();
    _calibrationGeneration++;
    _requestChanged();
    _notify();
  }

  AnalyzerStatus status = AnalyzerStatus.idle;
  AnalyzerFrame? frame;

  /// Presentation freshness only; no extra recording or routing owner.
  int _levelRevision = 0;
  int get levelRevision => _levelRevision;
  bool get hasFreshLevels =>
      !_disposed &&
      _running &&
      _frameAge.isRunning &&
      _frameAge.elapsedMilliseconds < 1000 &&
      (status == AnalyzerStatus.running || status == AnalyzerStatus.silent);

  AnalyzerFrame? rawFrame;
  AnalyzerCalibrationIdentity? calibrationIdentity;
  double calibrationOffset = 0;
  int? mediaVolume, mediaVolumeMax;
  List<String> availableEffects = const [];
  bool get mediaVolumeBelowMaximum =>
      mediaVolume != null &&
      mediaVolumeMax != null &&
      mediaVolumeMax! > 0 &&
      mediaVolume! < mediaVolumeMax!;
  int _calibrationGeneration = 0;
  AnalyzerCalibrationMeasurement? _measurement;
  bool get _linuxSource => viaHost ? hostPlatform == 'linux' : _isLinux;
  bool get canCalibrate =>
      sourcePair == 0 &&
      !_linuxSource &&
      !_disposed &&
      _desired &&
      _running &&
      calibrationIdentity != null &&
      rawFrame != null &&
      _frameAge.isRunning &&
      _frameAge.elapsed.inSeconds < 1 &&
      (status == AnalyzerStatus.running || status == AnalyzerStatus.silent);

  bool _toneRunning = false;

  /// With [useTestTone] the app plays the tone itself. [toneAllowed] is polled
  /// while it runs; the tone is stopped as soon as it returns false.
  Future<AnalyzerCalibrationProposal> measureCalibration({
    bool useTestTone = false,
    bool Function()? toneAllowed,
  }) async {
    if ((useTestTone && viaHost) ||
        !canCalibrate ||
        _measurement != null ||
        _toneRunning) {
      throw AnalyzerCalibrationError.unavailable;
    }
    final key = calibrationIdentity!.key;
    final generation = _calibrationGeneration;
    void guard() {
      if (!canCalibrate || generation != _calibrationGeneration) {
        throw AnalyzerCalibrationError.unavailable;
      }
      if (useTestTone && toneAllowed?.call() != true) {
        throw AnalyzerCalibrationError.toneInterrupted;
      }
    }

    Future<void> hold(int milliseconds) async {
      if (!useTestTone) {
        await Future<void>.delayed(Duration(milliseconds: milliseconds));
        return;
      }
      for (var waited = 0; waited < milliseconds; waited += 50) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        guard();
      }
    }

    _toneRunning = useTestTone;
    try {
      if (useTestTone) {
        guard();
        try {
          await _invoke<void>('startCalibrationTone');
        } on PlatformException {
          throw AnalyzerCalibrationError.toneUnavailable;
        } on MissingPluginException {
          throw AnalyzerCalibrationError.toneUnavailable;
        }
        await hold(500);
      }
      final measurement = AnalyzerCalibrationMeasurement();
      _measurement = measurement;
      await hold(viaHost ? 3000 : 2000);
      if (!canCalibrate || generation != _calibrationGeneration) {
        throw AnalyzerCalibrationError.unavailable;
      }
      return AnalyzerCalibrationProposal(key, generation, measurement.finish());
    } finally {
      _measurement = null;
      if (useTestTone) {
        _toneRunning = false;
        try {
          await _invoke<void>('stopCalibrationTone');
        } on PlatformException {
          /* Native stop is idempotent; the buffer also ends by itself. */
        } on MissingPluginException {
          /* Unsupported embedding. */
        }
      }
    }
  }

  Future<void> saveCalibration(AnalyzerCalibrationProposal proposal) {
    if (!canCalibrate ||
        proposal.key != calibrationIdentity?.key ||
        proposal.generation != _calibrationGeneration) {
      throw AnalyzerCalibrationError.unavailable;
    }
    return AppSettings.instance.setAnalyzerCalibration(
      proposal.key,
      proposal.offset,
    );
  }

  AnalyzerCalibrationProposal calibrationProposal(double offset) {
    if (!canCalibrate) throw AnalyzerCalibrationError.unavailable;
    return AnalyzerCalibrationProposal(
      calibrationIdentity!.key,
      _calibrationGeneration,
      (offset.clamp(-40, 40) * 10).round() / 10,
    );
  }

  void _clearCalibrationRoute() {
    _calibrationGeneration++;
    rawFrame = null;
    calibrationIdentity = null;
    mediaVolume = mediaVolumeMax = null;
    availableEffects = const [];
    calibrationOffset = 0;
  }

  String? device;
  Map<String, dynamic> diagnostics = {};
  bool inputRejected = false;
  String? inputErrorCode;

  /// iPhone: native Diagnose, warum die USB-Aufnahme nicht startet.
  String? inputErrorDetail;
  bool get phoneMicrophone =>
      (diagnostics['routedDevice'] as Map?)?['phoneMicrophone'] == true;
  String get diagnosticText =>
      diagnostics.isEmpty ? '' : analyzerDiagnosticText(diagnostics);
  AnalyzerView view = AnalyzerView.spectrum;
  bool bars = AppSettings.instance.analyzerBars,
      peakHold = AppSettings.instance.analyzerPeakHold;
  final spectrum = AnalyzerEnvelope(),
      bassSpectrum = AnalyzerEnvelope(),
      bands = AnalyzerEnvelope();
  AnalyzerBallistics get ballistics => spectrum.ballistics;

  void _applyBallistics(AnalyzerBallistics value) {
    spectrum.ballistics = value;
    bands.ballistics = value;
    bassSpectrum.ballistics = value;
  }

  void setBallistics(AnalyzerBallistics value) {
    _applyBallistics(value);
    unawaited(AppSettings.instance.setAnalyzerBallistics(value));
    _notify();
  }

  void setView(AnalyzerView value) {
    view = value;
    _notify();
  }

  void setBars(bool value) {
    bars = value;
    if (_running &&
        _host?.connected == true &&
        _host?.reconnecting == false &&
        _host?.deviceConnected == true &&
        _host?.deviceChanging != true &&
        (_host?.analyzerVersion ?? 0) >= 2) {
      _host!.send('analyzer_start', _hostRequest);
    }
    unawaited(AppSettings.instance.setAnalyzerBars(value));
    _notify();
  }

  /// Setzt die Peak-Marken aller Darstellungen sofort zurück.
  void resetPeaks() {
    for (final envelope in [spectrum, bassSpectrum, bands]) {
      envelope.resetHeld();
    }
    _notify();
  }

  void setPeakHold(bool value) {
    peakHold = value;
    unawaited(AppSettings.instance.setAnalyzerPeakHold(value));
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  final _activeOwners = <Object>{};

  /// Nachlauf, nachdem die letzte Anzeige verschwunden ist.
  static Duration visibilityGrace({required bool viaHost}) =>
      viaHost ? const Duration(milliseconds: 500) : localVisibilityGrace;

  /// Für lokale Aufnahme; Tests setzen sie global auf den kurzen Wert.
  static Duration localVisibilityGrace = const Duration(seconds: 60);
  Timer? _visibilityStop;

  /// Für Anzeigen, die sich einen Controller teilen: Aufgenommen wird, solange
  /// mindestens eine von ihnen aktiv ist. Ein Layout-Umbau darf die letzte
  /// Anzeige kurz entfernen, ohne Aufnahme, Playout und Hüllkurven zu löschen.
  Future<void> setActiveFor(Object owner, bool active) {
    if (_disposed) return _operations;
    if (active) {
      _activeOwners.add(owner);
    } else {
      _activeOwners.remove(owner);
    }
    _refreshDemand();
    if (_activeOwners.isNotEmpty) return setActive(true);
    // Verlässt die App den Vordergrund, sofort stoppen: Das System hält die
    // Aufnahme dort ohnehin an; ein Nachlauf ließe sie beim Zurückkehren als
    // „läuft“ hängen (Kalibrierung dann nicht verfügbar).
    final life = SchedulerBinding.instance.lifecycleState;
    final leaving =
        life != null &&
        life != AppLifecycleState.resumed &&
        !(life == AppLifecycleState.inactive && hostHasInterface);
    if (leaving) return setActive(false);
    if (_desired) {
      // Lokale Aufnahme stellt die Audio-Sitzung um; jedes Starten und
      // Stoppen unterbricht kurz eine laufende Wiedergabe. Beim Wischen
      // zwischen Kopfbereichen läuft sie deshalb noch eine Minute weiter.
      _visibilityStop ??= Timer(
        _isLinux
            ? const Duration(milliseconds: 500)
            : visibilityGrace(viaHost: _host != null),
        () {
          _visibilityStop = null;
          if (!_disposed && _activeOwners.isEmpty) unawaited(setActive(false));
        },
      );
    }
    return _operations;
  }

  /// A detached Linux slot must release its subscription without the layout grace.
  Future<void> detachForWindow(Object owner) {
    _activeOwners.remove(owner);
    _meterOnlyOwners.remove(owner);
    return _activeOwners.isEmpty
        ? setActive(false)
        : setActiveFor(owner, false);
  }

  /// Explicit capture barriers (including shutdown) remain immediate.
  Future<void> setActive(bool active) {
    _visibilityStop?.cancel();
    _visibilityStop = null;
    if (_disposed) return _operations;
    _desired = active;
    _operations = _operations.then((_) => _reconcile());
    return _operations;
  }

  Future<void> _reconcile() async {
    if (_disposed ||
        !_desired ||
        !_sourceAvailable ||
        (_isLinux && !LinuxCaptureActivity.active.value)) {
      await _stop();
      return;
    }
    if (!identical(_host, _requestedHost) ||
        _host?.reconnecting == true ||
        _running) {
      return;
    }
    inputRejected = false;
    inputErrorCode = null;
    inputErrorDetail = null;
    diagnostics = {};
    status = AnalyzerStatus.starting;
    _notify();
    try {
      final host = _host;
      if (host != null &&
          (!host.connected ||
              !host.analyzerAvailable ||
              !host.deviceConnected ||
              host.deviceChanging)) {
        inputErrorCode =
            host.connected && host.deviceConnected && !host.deviceChanging
            ? 'analyzer_unsupported'
            : 'analyzer_disconnected';
        status = AnalyzerStatus.usbUnavailable;
        _notify();
        return;
      }
      final allowed =
          host != null || (await _invoke<bool>('permission') ?? false);
      if (!_desired ||
          !_sourceAvailable ||
          (_isLinux && !LinuxCaptureActivity.active.value) ||
          _disposed ||
          !identical(host, _requestedHost)) {
        return;
      }
      if (!allowed) {
        status = AnalyzerStatus.permissionRequired;
        _notify();
        return;
      }
      _subscription = host != null
          ? host.analyzerEvents.stream.listen(_hostEvent)
          : (_isLinux
                    ? (_linux ??= LinuxAnalyzerCapture(
                        deviceName: _deviceController?.device?.name,
                        deviceRate: _deviceRate,
                        useSystemRate: _useSystemRate,
                        allowStandby: () =>
                            dacAllowsLinuxCaptureStandby(_deviceController),
                      )).events
                    : _localEvents.stream)
                .listen(
                  _event,
                  onError: (_) {
                    _calibrationGeneration++;
                    status = AnalyzerStatus.captureFailed;
                    _notify();
                  },
                  onDone: () {
                    _calibrationGeneration++;
                    status = AnalyzerStatus.captureFailed;
                    _notify();
                  },
                );
      _running = true;
      _frameAge
        ..reset()
        ..start();
      _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_host?.reconnecting == true ||
            _host?.awaitingSilenceTimeout == true) {
          _frameAge.reset();
          return;
        }
        if ((status == AnalyzerStatus.starting ||
                status == AnalyzerStatus.running ||
                status == AnalyzerStatus.silent) &&
            _frameAge.elapsed.inSeconds >= 4) {
          _calibrationGeneration++;
          status = AnalyzerStatus.captureFailed;
          _notify();
        }
      });
      if (host != null) {
        host.send('analyzer_start', _hostRequest);
      } else {
        await _invoke<void>('start', {
          'bandsPerOctave': bandResolution.bandsPerOctave,
          if (_deviceController?.device?.name case final String name)
            'deviceName': name,
          if (analyzerDeveloperMode.value) 'diagnostics': true,
        });
      }
      if (!_desired ||
          !_sourceAvailable ||
          _disposed ||
          (_isLinux && !LinuxCaptureActivity.active.value)) {
        await _stop();
      }
    } on PlatformException {
      await _failed();
    } on MissingPluginException {
      await _failed();
    }
  }

  Future<void> _failed() async {
    await _stop();
    status = AnalyzerStatus.usbUnavailable;
    _notify();
  }

  /// iPhone: setzt die Medienlautstärke für die Kalibrierung auf 100 %.
  Future<void> setMediaVolumeMax() async {
    try {
      await _invoke<void>('setMediaVolumeMax');
    } on PlatformException {
      // Ohne Regler bleibt der Hinweis stehen; der Nutzer stellt selbst ein.
    } on MissingPluginException {
      // Andere Plattformen.
    }
  }

  Future<void> requestPermission() async {
    if (viaHost) {
      await retry();
      return;
    }
    try {
      await _invoke<bool>('requestPermission');
    } on PlatformException {
      /* State is refreshed below. */
    } on MissingPluginException {
      status = AnalyzerStatus.usbUnavailable;
      _notify();
      return;
    }
    await retry();
  }

  Future<void> retry() async {
    if (_host?.reconnecting == true) return _operations;
    _operations = _operations.then((_) async {
      await _stop();
      await _reconcile();
    });
    await _operations;
  }

  void _event(dynamic data) {
    if (_disposed || !_desired || !_running || data is! Map) return;
    if (data['diagnostics'] case final Map info) {
      diagnostics = Map<String, dynamic>.from(info);
    }
    if (data['status'] case final String code) {
      _zeroSeconds = 0;
      _cancelHostDisplay();
      inputRejected = true;
      inputErrorCode = code;
      inputErrorDetail = data['detail'] as String?;
      device = null;
      status = switch (code) {
        'permissionDenied' ||
        'analyzer_permission' => AnalyzerStatus.permissionRequired,
        'deviceBusy' => AnalyzerStatus.deviceBusy,
        'analyzer_capture_ambiguous' ||
        'usbUnavailable' ||
        'routeMismatch' ||
        'analyzer_no_input' => AnalyzerStatus.usbUnavailable,
        _ => AnalyzerStatus.captureFailed,
      };
      frame = null;
      captureChannels = 2;
      hasCaptureLayout = false;
      _deviceController?.updateAnalyzerCaptureChannels(null);
      sourcePair = 0;
      _pairFrames.clear();
      _captureMeters.reset();
      _clearCalibrationRoute();
      spectrum.reset();
      bassSpectrum.reset();
      bands.reset();
      _notify();
      return;
    }
    // Native reconnect starts a fresh verified stream. Reject stale frames after
    // a failure unless they carry an explicitly verified ADI-2 route.
    if (inputRejected && data['routeVerified'] != true) return;
    inputRejected = false;
    inputErrorCode = null;
    inputErrorDetail = null;
    device = data['device'] as String?;
    mediaVolume = data['mediaStreamVolume'] as int?;
    mediaVolumeMax = data['mediaStreamMax'] as int?;
    availableEffects =
        (data['availableEffects'] as List?)?.whereType<String>().toList() ??
        const [];
    final identity = AnalyzerCalibrationIdentity.fromMap(
      data['calibrationIdentity'],
    );
    if (identity?.key != calibrationIdentity?.key) {
      _calibrationGeneration++;
      calibrationIdentity = identity;
      calibrationOffset = _linuxSource
          ? 0
          : AppSettings.instance.analyzerCalibration(identity?.key);
      spectrum.reset();
      bassSpectrum.reset();
      bands.reset();
    }
    final channels = captureChannelCount(data['channels']);
    hasCaptureLayout =
        data['captureLayoutKnown'] != false && data['channels'] != null;
    _deviceController?.updateAnalyzerCaptureChannels(
      hasCaptureLayout ? channels : null,
    );
    if (channels != captureChannels) {
      captureChannels = channels;
      if (sourcePair >= channels ~/ 2) sourcePair = 0;
      _pcmDsp = null;
      _rate = null;
      _pairFrames.clear();
      _captureMeters.reset();
    }
    if (data['decodedPairMeters'] case final Map<int, AnalyzerFrame> meters) {
      _pairFrames
        ..clear()
        ..addAll(meters);
    }
    // iOS and macOS send continuous PCM to the same DSP. Android
    // keeps its native analysis event path.
    if (data['hostFrame'] case final AnalyzerFrame f) {
      _accept(f);
    } else if (data['pcm'] case final List pcm) {
      final rate = data['sampleRate'] as int;
      if (_rate != rate || _pcmDsp == null) {
        _pcmDsp = AnalyzerDsp()..bandResolution = bandResolution;
      }
      _rate = rate;
      final samples = pcm.cast<num>().map((v) => v.toDouble()).toList();
      if (channels > 2) {
        _captureMeters.add(samples, rate, channels);
        _pairFrames
          ..clear()
          ..addAll(_captureMeters.frames);
      }
      for (final f in _pcmDsp!.add(
        captureStereoPair(samples, channels, sourcePair),
        rate,
      )) {
        _accept(f);
      }
    } else {
      _accept(AnalyzerFrame.fromMap(data));
    }
  }

  void _accept(AnalyzerFrame next) {
    if (frame?.sampleRate != next.sampleRate) {
      _calibrationGeneration++;
      spectrum.reset();
      bassSpectrum.reset();
      bands.reset();
    }
    if (rawFrame?.sampleRate != next.sampleRate) _zeroSeconds = 0;
    _zeroSeconds =
        next.peak.isNotEmpty && next.peak.every((v) => v <= analyzerFloor)
        ? _zeroSeconds + next.seconds
        : 0;
    rawFrame = next;
    _measurement?.add(next);
    _frameAge
      ..reset()
      ..start();
    _silence = next.peak.every((v) => v < -95) ? _silence + next.seconds : 0;
    status = _silence > 1.5 ? AnalyzerStatus.silent : AnalyzerStatus.running;
    if (viaHost && !_localDesktop && (_host?.analyzerVersion ?? 0) >= 2) {
      if (frame == null ||
          frame!.logSpectrum != next.logSpectrum ||
          spectrum.values.length != next.spectrum.length ||
          bands.values.length != next.bandLevels.length ||
          frame!.sampleRate != next.sampleRate) {
        _updateAnalysis(next, seconds: 1 / 60);
      }
      _displayFresh = true;
      _animateHost();
    } else {
      _updateAnalysis(next);
    }
    _notifyUnlessResizing();
  }

  bool _notifyAfterResize = false;

  /// Während das Desktop-Fenster gezogen wird, kein Neuzeichnen pro
  /// Datenpaket; danach einmal mit dem neuesten Stand.
  void _notifyUnlessResizing() {
    if (!WindowResize.instance.value) {
      _notify();
      return;
    }
    if (_notifyAfterResize) return;
    _notifyAfterResize = true;
    void resume() {
      if (WindowResize.instance.value) return;
      WindowResize.instance.removeListener(resume);
      _notifyAfterResize = false;
      _notify();
    }

    WindowResize.instance.addListener(resume);
  }

  void _updateAnalysis(
    AnalyzerFrame raw, {
    double? seconds,
    bool smoothMeters = false,
  }) {
    // Apply the same dB correction once, before every envelope and peak hold.
    // Convert spectra before adding gain to preserve FFT floor/scalloping rules.
    List<double> calibrated(List<double> db) =>
        db.map((v) => v + calibrationOffset).toList();
    final target = raw.calibrated(calibrationOffset);
    _levelRevision++;
    final dt = seconds ?? raw.seconds;
    final previous = frame;
    if (smoothMeters && previous != null) {
      final blend = 1 - math.exp(-dt / .02);
      List<double> mix(List<double> a, List<double> b) =>
          List.generate(2, (i) => a[i] + (b[i] - a[i]) * blend);
      frame = AnalyzerFrame(
        sampleRate: target.sampleRate,
        spectrum: target.spectrum,
        logSpectrum: target.logSpectrum,
        spectrumBinHz: target.spectrumBinHz,
        bassSpectrum: target.bassSpectrum,
        bassBinHz: target.bassBinHz,
        bandLevels: target.bandLevels,
        bandResolution: target.bandResolution,
        peak: target.peak,
        rms: target.rms,
        meterPeak: mix(previous.displayPeak, target.displayPeak),
        meterRms: mix(previous.displayRms, target.displayRms),
        clipped: target.clipped,
        seconds: target.seconds,
      );
    } else {
      frame = target;
    }
    spectrum.update(
      calibrated(
        raw.logSpectrum
            ? raw.spectrum.map(amplitudeDb).toList()
            : analyzerLineDb(raw.spectrum),
      ),
      dt,
    );
    bassSpectrum.update(calibrated(analyzerLineDb(raw.bassSpectrum)), dt);
    bands.update(
      calibrated(
        raw.logSpectrum ? raw.bandLevels : octaveBandDb(raw, bandResolution),
      ),
      dt,
    );
  }

  Future<void> _stop() async {
    _cancelHostDisplay();
    _hostMetadata = {};
    _watchdog?.cancel();
    _watchdog = null;
    _frameAge
      ..stop()
      ..reset();
    if (_running) {
      _running = false;
      try {
        if (_host case final host?) {
          host.send('analyzer_stop');
        } else {
          await _invoke<void>('stop');
        }
      } on PlatformException {
        /* Platform already stopped. */
      } on MissingPluginException {
        /* Unsupported embedding. */
      }
    }
    // Keep the native EventChannel attached until disposal. Its asynchronous
    // onCancel must never stop a freshly restarted device capture.
    // Detaching these in-process listeners is synchronous. Their cancellation
    // future is not a native capture acknowledgement (and may belong to another
    // zone). The explicit native stop above remains the capture barrier.
    unawaited(_subscription?.cancel());
    _subscription = null;
    _pcmDsp = null;
    _rate = null;
    _pairFrames.clear();
    _captureMeters.reset();
    _silence = 0;
    _zeroSeconds = 0;
    frame = null;
    _clearCalibrationRoute();
    device = null;
    diagnostics = {};
    inputRejected = false;
    inputErrorCode = null;
    inputErrorDetail = null;
    spectrum.reset();
    bassSpectrum.reset();
    bands.reset();
    status = AnalyzerStatus.idle;
    _notify();
  }

  @override
  void dispose() {
    _visibilityStop?.cancel();
    _visibilityStop = null;
    _activeOwners.clear();
    _host?.removeListener(_hostChanged);
    AppSettings.instance.removeListener(_settingsChanged);
    if (_isLinux) {
      LinuxCaptureActivity.active.removeListener(_windowActivityChanged);
    }
    analyzerDeveloperMode.removeListener(_diagnosticsChanged);
    _cancelHostDisplay();
    _disposed = true;
    _desired = false;
    _operations = _operations.then((_) async {
      await _stop();
      // EventChannel's void onCancel does not acknowledge the platform stop.
      unawaited(_nativeSubscription?.cancel());
      _nativeSubscription = null;
      await _localEvents.close();
      await _linux?.dispose();
    });
    clips.dispose();
    presentation.dispose();
    super.dispose();
  }
}
