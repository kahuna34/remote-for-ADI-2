import 'dart:async';

import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/isolated_host_analyzer.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:adi2_remote/analyzer/linux_capture.dart';
import 'package:flutter_test/flutter_test.dart';

import 'analyzer_capture_fake.dart';

class _PidCapture implements HostAnalyzerCapture {
  // Stays open: a finished stream would count as an ended recording.
  final _events = StreamController<dynamic>.broadcast();
  @override
  Stream<dynamic> get events => _events.stream;
  @override
  Future<void> start() async =>
      updateLinuxAnalyzerWorkerCaptures(this, [654321]);
  @override
  Future<void> stop() async => updateLinuxAnalyzerWorkerCaptures(this, []);
}

HostAnalyzerCapture _pidCapture() => _PidCapture();

void main() {
  test(
    'pause waits for stop, preserves clients and resumes only demanded capture',
    () async {
      final capture = FakeAnalyzerCapture();
      final analyzer = HostAnalyzer(capture: capture);
      try {
        await analyzer.pauseCapture();
        await analyzer.resumeCapture();
        expect(capture.starts, 0);
        await analyzer.start('a', AnalyzerBandResolution.third, (_, _) {});
        capture.stopping = Completer<void>();
        var completed = false;
        final paused = analyzer.pauseCapture().then((_) => completed = true);
        await Future<void>.delayed(Duration.zero);
        expect(completed, false);
        expect(capture.starts, 1);
        capture.stopping!.complete();
        await paused;
        // A concurrent restart must respect the pause as well.
        await analyzer.restart();
        expect(capture.starts, 1);
        await analyzer.resumeCapture();
        expect(capture.starts, 2);
        await analyzer.pauseCapture();
        await analyzer.stop('a');
        await analyzer.resumeCapture();
        expect(capture.starts, 2);
      } finally {
        await analyzer.dispose();
        await capture.input.close();
      }
    },
  );
  test('worker pause acknowledges actual recorder exit before action, then resumes', () async {
    final analyzer = IsolatedHostAnalyzer(captureFactory: _pidCapture);
    try {
      await analyzer.pauseCapture();
      await analyzer.resumeCapture();
      expect(isLinuxAnalyzerCapture(654321), false);
      await analyzer.start('a', AnalyzerBandResolution.third, (_, _) {});
      expect(isLinuxAnalyzerCapture(654321), true);
      await analyzer.pauseCapture();
      expect(isLinuxAnalyzerCapture(654321), false);
      await analyzer.restart();
      expect(isLinuxAnalyzerCapture(654321), false);
      await analyzer.resumeCapture();
      expect(isLinuxAnalyzerCapture(654321), true);
      await analyzer.stop('a');
      expect(isLinuxAnalyzerCapture(654321), false);
    } finally {
      await analyzer.dispose();
    }
  });
}
