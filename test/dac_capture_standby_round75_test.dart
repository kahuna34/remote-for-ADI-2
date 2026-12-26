import 'dart:async';

import 'package:adi2_remote/analyzer/analyzer_controller.dart';
import 'package:adi2_remote/analyzer/dac_spdif_input.dart';
import 'package:adi2_remote/analyzer/linux_capture_standby.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:fake_async/fake_async.dart';

import 'linux_capture_standby_round75_test.dart' show StandbyRig;

class _Device extends Adi2Controller {
  @override
  Adi2Variant get variant => modelVariant;
  Adi2Variant modelVariant = Adi2Variant.dac;
  final sources = <int, int>{3: dacSourceUsb, 6: 1, 9: dacSourceAuto};
  int? target;
  bool pending = false;
  @override
  int? value(int a, int i) => target ?? confirmedValue(a, i);
  @override
  int? confirmedValue(int a, int i) => i == OutIdx.source ? sources[a] : null;
  @override
  bool sourceWritePending(int address) => pending;
}

Adi2Status _status(int active, {bool lock = false}) =>
    Adi2Status([active, lock ? 2 : 0, 0, 0, 0]);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'local DAC uses confirmed source of active output and explicit Auto lock',
    () {
      final d = _Device()
        ..state = ConnState.connected
        ..status = _status(0);
      addTearDown(d.dispose);
      expect(dacAllowsLinuxCaptureStandby(d), true);
      d.status = _status(1);
      expect(dacAllowsLinuxCaptureStandby(d), false);
      d.status = _status(2);
      expect(dacAllowsLinuxCaptureStandby(d), true);
      d.status = _status(2, lock: true);
      expect(dacAllowsLinuxCaptureStandby(d), false);
      d.status = Adi2Status([2]);
      expect(dacAllowsLinuxCaptureStandby(d), false);
      d.status = _status(3);
      expect(dacAllowsLinuxCaptureStandby(d), false);
    },
  );

  test('pending writes, unknown source/status, Pro, self-test and disconnect deny standby', () {
    final d = _Device()
      ..state = ConnState.connected
      ..status = _status(0);
    addTearDown(d.dispose);
    d.target = 1;
    expect(dacAllowsLinuxCaptureStandby(d), false);
    d.target = null;
    d.pending = true; // Includes a same-value write awaiting device readback.
    expect(dacAllowsLinuxCaptureStandby(d), false);
    d.pending = false;
    d.analyzerSelfTestActive = true;
    expect(dacAllowsLinuxCaptureStandby(d), false);
    d.analyzerSelfTestActive = false;
    for (final variant in Adi2Variant.values.where((v) => !v.isDac)) {
      d.modelVariant = variant;
      expect(dacAllowsLinuxCaptureStandby(d), false);
    }
    d.modelVariant = Adi2Variant.dac;
    d.sources.clear();
    expect(dacAllowsLinuxCaptureStandby(d), false);
    d.sources[3] = dacSourceUsb;
    d.status = null;
    expect(dacAllowsLinuxCaptureStandby(d), false);
    d.status = _status(0);
    for (final state in [
      ConnState.idle,
      ConnState.offline,
      ConnState.reconnecting,
    ]) {
      d.state = state;
      expect(dacAllowsLinuxCaptureStandby(d), false);
    }
    expect(dacAllowsLinuxCaptureStandby(null), false);
  });

  test(
    'standby silence keeps normal silent status, freshness and USB hints',
    () {
      const method = MethodChannel('adi2/analyzer');
      const events = MethodChannel('adi2/analyzer/events');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        method,
        (call) async => call.method == 'permission' ? true : null,
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        events,
        (_) async => null,
      );
      fakeAsync((time) {
        final d = _Device()
          ..state = ConnState.connected
          ..status = _status(0);
        final a = AnalyzerController();
        final r = StandbyRig(time);
        final subscription = r.capture.events.listen((event) {
          binding.channelBuffers.push(
            'adi2/analyzer/events',
            const StandardMethodCodec().encodeSuccessEnvelope(event),
            (_) {},
          );
        });
        unawaited(a.setDeviceSource(d));
        unawaited(a.setActive(true));
        time.flushMicrotasks();
        r.start();
        r.tick(2000);
        expect(a.status, AnalyzerStatus.silent);
        expect(a.hasFreshLevels, true);
        expect(a.rawFrame, isNotNull);
        expect(a.inputErrorCode, isNull);
        expect(a.spdifInputWarning(d), isNull);
        expect(r.launches, isEmpty);
        unawaited(a.setActive(false));
        time.flushMicrotasks();
        unawaited(subscription.cancel());
        r.dispose();
        a.dispose();
        d.dispose();
        time.flushMicrotasks();
      });
      binding.defaultBinaryMessenger.setMockMethodCallHandler(method, null);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(events, null);
    },
  );
}
