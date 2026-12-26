import 'dart:io';

import 'package:adi2_host/desktop_midi.dart';
import 'package:adi2_host/host_analyzer.dart';
import 'package:adi2_host/host_devices.dart';
import 'package:adi2_host/host_log.dart';
import 'package:adi2_remote/analyzer/analyzer_dsp.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'analyzer_capture_fake.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('Round 70: restarting native capture retains its EventChannel subscription until disposal', () async {
    const id = 'round70';
    const methods = MethodChannel('adi2/analyzer/$id');
    const events = MethodChannel('adi2/analyzer/$id/events');
    const control = MethodChannel('adi2/analyzer');
    final calls = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      control,
      (_) async => null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(methods, (
      call,
    ) async {
      calls.add(call.method);
      return call.method == 'requestPermission' ? true : null;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(events, (
      call,
    ) async {
      calls.add('events:${call.method}');
      return null;
    });
    addTearDown(() {
      for (final channel in [control, methods, events]) {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      }
    });
    final capture = NativeHostAnalyzerCapture(
      deviceId: id,
      deviceName: 'ADI-2 Pro (99000001)',
    );
    final first = capture.events.listen((_) {});
    await capture.start();
    await capture.stop();
    await first.cancel();
    final second = capture.events.listen((_) {});
    await capture.start();
    expect(calls.where((m) => m == 'events:listen'), hasLength(1));
    expect(calls.where((m) => m == 'events:cancel'), isEmpty);
    expect(calls.where((m) => m == 'start'), hasLength(2));
    await capture.stop();
    await second.cancel();
    await capture.dispose();
    expect(calls.where((m) => m == 'events:cancel'), hasLength(1));
  });

  for (final shortened in [false, true]) {
    test(
      'native capture uses full window identity; shortened=$shortened',
      () async {
        final calls = <(String, MethodCall)>[];
        const control = MethodChannel('adi2/analyzer');
        binding.defaultBinaryMessenger.setMockMethodCallHandler(control, (
          call,
        ) async {
          calls.add(('control', call));
          return null;
        });
        addTearDown(
          () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
            control,
            null,
          ),
        );
        final captures = <NativeHostAnalyzerCapture>[];
        for (final (model, serial) in [
          ('ADI-2 Pro', '99000001'),
          ('ADI-2/4 Pro EX', '99000003'),
        ]) {
          final device = HostMidiDevice(
            id: serial,
            portName: model,
            name: shortened
                ? '$model …${serial.substring(6)}'
                : '$model ($serial)',
            key: 'serial:$serial',
            label: '$model …${serial.substring(6)}',
          );
          final id = hostDeviceId(device.key);
          final channel = MethodChannel('adi2/analyzer/$id');
          binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
            call,
          ) async {
            calls.add((id, call));
            return call.method == 'requestPermission' ? true : null;
          });
          addTearDown(
            () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
              channel,
              null,
            ),
          );
          expect(device.captureName, '$model ($serial)');
          if (!Platform.isLinux) {
            final analyzer = deviceAnalyzer(device);
            expect(
              (analyzer.capture as NativeHostAnalyzerCapture).deviceName,
              device.captureName,
            );
            await analyzer.dispose();
          }
          captures.add(
            NativeHostAnalyzerCapture(
              deviceId: id,
              deviceName: device.captureName,
            ),
          );
        }
        await Future.wait(captures.map((c) => c.start()));
        final starts = calls.where((c) => c.$2.method == 'start').toList();
        expect(starts.map((c) => c.$1).toSet(), hasLength(2));
        expect(
          starts.map((c) => c.$2.arguments),
          unorderedEquals([
            {'deviceName': 'ADI-2 Pro (99000001)'},
            {'deviceName': 'ADI-2/4 Pro EX (99000003)'},
          ]),
        );
        for (final capture in captures) {
          await capture.stop();
        }
      },
    );
  }

  test(
    'display-only native targets are rejected before channel creation',
    () async {
      for (final name in ['', 'ADI-2 Pro …01', 'ADI-2 Pro ...01']) {
        await expectLater(
          NativeHostAnalyzerCapture(
            deviceId: 'a' * 64,
            deviceName: name,
          ).start(),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'analyzer_invalid_target',
            ),
          ),
        );
      }
    },
  );

  test(
    'capture diagnostics use test log and reject unredacted names',
    () async {
      final capture = FakeAnalyzerCapture();
      final analyzer = HostAnalyzer(capture: capture);
      final errors = <Map<String, dynamic>>[];
      await analyzer.start('a', AnalyzerBandResolution.third, (type, data) {
        if (type == 'analyzer_error') errors.add(data);
      });
      capture.input.add({'captureDevice': 'ADI-2/4 Pro EX ...03'});
      capture.input.add({'captureDevice': 'ADI-2/4 Pro EX (99000003)'});
      expect(errors, isEmpty);
      capture.input.add({
        'status': 'usbUnavailable',
        'detail': 'no_candidates',
      });
      for (final status in ['analyzer_capture_ambiguous', 'permissionDenied']) {
        await analyzer.start('a', AnalyzerBandResolution.third, (_, _) {});
        capture.input.add({'status': status});
      }
      await analyzer.dispose();
      await capture.input.close();
      final log = HostLog.file!.readAsStringSync();
      expect(log, contains('opened ADI-2/4 Pro EX ...03'));
      expect(log, contains('no_candidates'));
      expect(log, contains('analyzer_capture_ambiguous'));
      expect(log, contains('permissionDenied'));
      expect(log, isNot(contains('99000003')));
    },
  );
}
