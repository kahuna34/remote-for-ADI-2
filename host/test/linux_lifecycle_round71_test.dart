import 'dart:async';
import 'dart:io';

import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/linux_child_shutdown.dart';
import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/linux_capture_activity.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LinuxCapture implements LinuxHostAnalyzerCapture {
  @override
  int? fallbackRate;
  final input = StreamController<dynamic>.broadcast(sync: true);
  int starts = 0, stops = 0;
  @override
  Stream<dynamic> get events => input.stream;
  @override
  Future<void> dispose() => input.close();
  @override
  Future<void> start() async {
    starts++;
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

class LocalClient extends HostClient {
  LocalClient(this.analyzer) {
    analyzerAvailable = true;
    analyzerPlatform = 'linux';
  }
  final HostAnalyzer analyzer;
  @override
  bool get connected => true;
  @override
  bool get deviceConnected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {
    if (type == 'analyzer_start') {
      unawaited(
        analyzer.start(
          this,
          AnalyzerBandResolution.third,
          (type, data) => analyzerEvents.add({'type': type, ...data}),
        ),
      );
    } else if (type == 'analyzer_stop') {
      unawaited(analyzer.stop(this));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
  });

  // These are controller lifecycle tests: no widgets, real timers, native
  // recorder disposal or pumps waiting on work in a different async zone.
  void lifecycle(
    String name,
    void Function(
      FakeAsync,
      LinuxCapture,
      HostAnalyzer,
      LocalClient,
      AnalyzerController,
    )
    body,
  ) {
    test(name, () {
      fakeAsync((time) {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        LinuxCaptureActivity.setSurfaceVisible(true);
        LinuxCaptureActivity.setVisible(true);
        final capture = LinuxCapture();
        final host = HostAnalyzer(capture: capture);
        final client = LocalClient(host);
        final controller = AnalyzerController(host: client);
        try {
          body(time, capture, host, client, controller);
        } finally {
          controller.dispose();
          time.flushMicrotasks();
          var disposed = false;
          unawaited(host.dispose().then((_) => disposed = true));
          time.flushMicrotasks();
          client.dispose();
          time.flushMicrotasks();
          LinuxCaptureActivity.setSurfaceVisible(true);
          LinuxCaptureActivity.setVisible(true);
          debugDefaultTargetPlatformOverride = previousPlatform;
          expect(disposed, isTrue, reason: 'All fake capture resources close');
          expect(time.periodicTimerCount, 0);
          expect(time.nonPeriodicTimerCount, 0);
        }
      });
    }, timeout: const Timeout(Duration(seconds: 5)));
  }

  lifecycle(
    'management/chooser hides the surface even if an overlay retains a local owner',
    (time, capture, host, client, controller) {
      unawaited(controller.setActiveFor('overlay', true));
      time.flushMicrotasks();
      expect(capture.starts, 1);
      LinuxCaptureActivity.setSurfaceVisible(false);
      time.elapse(const Duration(seconds: 2));
      expect(capture.stops, 1);
      LinuxCaptureActivity.setSurfaceVisible(true);
      time.flushMicrotasks();
      expect(capture.starts, 2);
    },
  );

  for (final minimize in [false, true]) {
    lifecycle(
      '${minimize ? 'Minimize' : 'Tray hide'} stops capture within 2s and restores the active owner',
      (time, capture, host, client, controller) {
        final owner = Object();
        unawaited(controller.setActiveFor(owner, true));
        time.flushMicrotasks();
        expect(capture.starts, 1);
        if (minimize) {
          LinuxCaptureActivity.setMinimized(true);
        } else {
          LinuxCaptureActivity.setVisible(false);
        }
        time.elapse(const Duration(seconds: 2));
        expect(capture.stops, 1);
        if (minimize) {
          LinuxCaptureActivity.setMinimized(false);
        } else {
          LinuxCaptureActivity.setVisible(true);
        }
        time.flushMicrotasks();
        expect(capture.starts, 2);
        unawaited(controller.setActiveFor(owner, false));
        time.elapse(const Duration(milliseconds: 501));
        expect(capture.stops, 2);
      },
    );
  }

  lifecycle(
    'a remote client retains its recording when the local host window hides',
    (time, capture, host, client, controller) {
      unawaited(host.start('phone', AnalyzerBandResolution.third, (_, _) {}));
      unawaited(controller.setActiveFor('meter', true));
      time.flushMicrotasks();
      expect(capture.starts, 1);
      LinuxCaptureActivity.setVisible(false);
      time.elapse(const Duration(seconds: 2));
      expect(capture.stops, 0);
      unawaited(host.stop('phone'));
      time.flushMicrotasks();
      expect(capture.stops, 1);
    },
  );

  lifecycle(
    'Linux error preserves clients and forwards PCM after recovery without another start',
    (time, capture, host, client, controller) {
      final messages = <Map<String, dynamic>>[];
      unawaited(
        host.start(
          'phone',
          AnalyzerBandResolution.third,
          (type, data) => messages.add({'type': type, ...data}),
        ),
      );
      time.flushMicrotasks();
      for (final code in ['deviceBusy', 'usbUnavailable', 'captureFailed']) {
        capture.input.add({'status': code});
        expect(messages.last['code'], code);
      }
      capture.input.add({
        'sampleRate': 44100,
        'pcm': List<double>.filled(1470, 0),
        'channels': 2,
      });
      expect(messages.last['type'], 'analyzer_frame');
      expect(capture.starts, 1);
      expect(capture.stops, 0);
    },
  );

  test('quit terminates audio, calibration and windows: SIGTERM then SIGKILL after 500ms', () {
    fakeAsync((time) {
      final signals = <(int, ProcessSignal)>[];
      final exited = <int>{};
      final shutdown = LinuxChildShutdown(
        children: [41, 42, 43, 44], // parec, pw-record, pacat, --window
        signal: (child, signal) {
          signals.add((child, signal));
          return true;
        },
        alive: (child) async => !exited.contains(child),
      );
      var complete = false;
      unawaited(shutdown.terminate().then((_) => complete = true));
      time.flushMicrotasks();
      expect(signals, [
        for (final child in [41, 42, 43, 44]) (child, ProcessSignal.sigterm),
      ]);
      exited.add(43);
      time.elapse(const Duration(milliseconds: 499));
      expect(signals, hasLength(4));
      expect(complete, false);
      time.elapse(const Duration(milliseconds: 1));
      expect(signals.skip(4), [
        for (final child in [41, 42, 44]) (child, ProcessSignal.sigkill),
      ]);
      expect(complete, true);
      expect(time.periodicTimerCount, 0);
      expect(time.nonPeriodicTimerCount, 0);
    });
  }, timeout: const Timeout(Duration(seconds: 5)));
}
