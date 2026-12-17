import 'package:adi2_remote/analyzer/analyzer_routing.dart';
import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Device replies can disagree with optimistic UI writes, or never arrive.
class _Device extends Adi2Controller {
  final writes = <(int, int, int)>[];
  final actual = <int, int>{};
  bool echo = true;
  @override
  int? confirmedValue(int address, int index) => actual[address << 8 | index];
  @override
  void set(int address, int index, int value) {
    writes.add((address, index, value));
    if (echo) {
      actual[address << 8 | index] = value;
      if (variant!.isDac && index == OutIdx.loopback) {
        for (final a in analyzerOutputAddresses(this)) {
          actual[a << 8 | index] = value;
        }
      }
    }
    super.set(address, index, value);
  }

  void active(int output) {
    status = Adi2Status([output]);
    if (variant?.isDac == false) {
      selectedOutput = [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34][output];
    }
    notifyListeners();
  }
}

Future<void> settle() =>
    Future<void>.delayed(const Duration(milliseconds: 1100));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.load();
  });

  Future<_Device> device([Adi2Variant variant = Adi2Variant.pro]) async {
    final c = _Device();
    await c.startOffline(variant);
    for (final a in analyzerOutputAddresses(c)) {
      c.actual[a << 8 | OutIdx.loopback] = 0;
    }
    c.state = ConnState.connected;
    c.active(0);
    addTearDown(c.dispose);
    return c;
  }

  Future<AnalyzerRouting> routing(_Device c) async {
    await settings.confirmAnalyzerLoopback();
    await settings.setAnalyzerRouting(output: 0, tap: 2);
    final r = AnalyzerRouting(c)..setActive(true);
    addTearDown(r.dispose);
    return r;
  }

  for (final variant in Adi2Variant.values.where((v) => v.hasInput)) {
    test(
      'Round 44 ${variant.name}: old Phones selection falls back without writing',
      () async {
        SharedPreferences.setMockInitialValues({
          'analyzer_loopback_output': Adi2Addr.ph12,
          'analyzer_loopback_tap': 2,
          'analyzer_loopback_confirmed': true,
        });
        await settings.load();
        final c = await device(variant);
        c.active(2); // Fallback must be Line, even when Phones 3/4 is selected.
        final r = AnalyzerRouting(c);
        addTearDown(r.dispose);
        expect(r.address, Adi2Addr.line);
        expect(analyzerOutputAddresses(c), [Adi2Addr.line, Adi2Addr.ph34]);
        await r.configure(output: Adi2Addr.ph12, tap: 3);
        expect(c.writes, isEmpty);
        expect(settings.analyzerLoopbackTap, 2);
        c.notifyListeners();
        r.setActive(true);
        await settle();
        expect(c.writes, isEmpty);
      },
    );
  }

  test(
    'creation, showing and unrelated settings leave existing routing alone',
    () async {
      final c = await device();
      final r = await routing(c);
      await settings.setAnalyzerColor(2);
      await settings.setAnalyzerRange(80);
      r.setActive(false);
      r.setActive(true);
      c.notifyListeners();
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  test(
    'output transitions, status storms and stale readbacks never write',
    () async {
      final c = await device();
      await routing(c);
      c.echo = false;
      c.active(2);
      for (var i = 0; i < 15; i++) {
        c.actual[Adi2Addr.ph34 << 8 | OutIdx.volume] = -i;
        c.active(2);
      }
      await settle();
      expect(c.writes, isEmpty);
      // Late old device values must never start a reconciliation loop.
      for (var i = 0; i < 15; i++) {
        c.actual[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 0;
        c.active(2);
      }
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  test('Pro Phones 1/2 has no loopback and falls back to Line', () async {
    final c = await device();
    await routing(c);
    c.active(1);
    await settle();
    expect(analyzerOutputAddresses(c), [Adi2Addr.line, Adi2Addr.ph34]);
    expect(c.value(Adi2Addr.ph12, OutIdx.loopback), isNull);
    expect(activeAnalyzerOutput(c), Adi2Addr.line);
    routeAnalyzerLoopback(c, Adi2Addr.ph12, 2);
    expect(c.writes, isEmpty);
  });

  test(
    'rapid output changes remain read-only beyond the former debounce',
    () async {
      final c = await device();
      await routing(c);
      c.active(2);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(c.writes, isEmpty);
      c.active(0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      c.active(2);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(c.writes, isEmpty);
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  test(
    'output changes do not reconcile optimistic and confirmed routes',
    () async {
      final c = await device();
      await routing(c);
      c.echo = false;
      // UI says 2, device still says 0: selection must not reconcile either value.
      c.set(Adi2Addr.ph34, OutIdx.loopback, 2);
      c.writes.clear();
      c.active(2);
      await settle();
      expect(c.writes, isEmpty);
      // Device already has the desired route, UI says 0: no redundant command.
      c.actual[Adi2Addr.line << 8 | OutIdx.loopback] = 2;
      c.set(Adi2Addr.line, OutIdx.loopback, 0);
      c.writes.clear();
      c.active(0);
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  test('unknown device readbacks never authorize a write', () async {
    final c = await device();
    await routing(c);
    c.actual.clear();
    c.active(2);
    await settle();
    expect(c.writes, isEmpty);
  });

  test(
    'self-test blocks explicit writes and restoration never triggers routing',
    () async {
      final c = await device();
      final r = await routing(c);
      c.active(2);
      c.analyzerSelfTestActive = true;
      c.active(0);
      await r.configure(output: 0, tap: 3);
      await settle();
      expect(c.writes, isEmpty);
      expect(settings.analyzerLoopbackTap, 2);
      c.set(Adi2Addr.line, OutIdx.loopback, 1);
      c.writes.clear();
      c.analyzerSelfTestActive = false;
      c.notifyListeners();
      await settle();
      expect(c.writes, isEmpty);
      // Even a fresh output switch after restoration must preserve routing.
      c.active(2);
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  test('hidden and visible routers never write on output selection', () async {
    final c = await device();
    final r = await routing(c);
    c.active(2);
    r.setActive(false);
    c.active(0);
    await settle();
    expect(c.writes, isEmpty);
    r.setActive(true);
    c.notifyListeners();
    await settle();
    expect(c.writes, isEmpty);
    c.active(2);
    await settle();
    expect(c.writes, isEmpty);
  });

  test(
    'manual source changes once on user action and never follows status',
    () async {
      final c = await device();
      final r = await routing(c);
      await r.configure(output: Adi2Addr.ph34, tap: 3);
      expect(c.writes, [(Adi2Addr.ph34, OutIdx.loopback, 3)]);
      // Device page/hardware changes are respected, including another USB pair.
      c.actual[Adi2Addr.ph34 << 8 | OutIdx.loopback] = 1;
      c.writes.clear();
      c.active(0);
      c.selectedOutput = Adi2Addr.line;
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  for (final variant in Adi2Variant.values) {
    test(
      'explicit output/tap/off persists and preserves other pairs: $variant',
      () async {
        final c = await device(variant);
        final r = await routing(c);
        for (final a in analyzerOutputAddresses(c)) {
          await r.configure(output: a, tap: 1);
          expect(c.confirmedValue(a, OutIdx.loopback), 1);
          await settings.load();
          expect(settings.analyzerLoopbackOutput, variant.isDac ? 0 : a);
          expect(settings.analyzerLoopbackTap, 1);
        }
        await r.configure(output: 0, tap: 2);
        expect(r.address, Adi2Addr.line);
        await r.configure(output: 0, tap: 0);
        expect(c.confirmedValue(Adi2Addr.line, OutIdx.loopback), 0);
        c.writes.clear();
        c.active(1);
        await settle();
        expect(c.writes, isEmpty);
      },
    );
  }

  test('competing USB 1/2 disabled first, other USB pairs survive', () async {
    final c = await device(Adi2Variant.pro);
    final r = await routing(c);
    c.set(Adi2Addr.line, OutIdx.loopback, 5);
    c.set(Adi2Addr.ph34, OutIdx.loopback, 9);
    c.writes.clear();
    await r.configure(output: Adi2Addr.ph34, tap: 2);
    expect(c.writes, [(Adi2Addr.ph34, OutIdx.loopback, 2)]);
    expect(c.value(Adi2Addr.line, OutIdx.loopback), 5);
    c.set(Adi2Addr.line, OutIdx.loopback, 2);
    c.writes.clear();
    await r.configure(output: Adi2Addr.ph34, tap: 2);
    expect(c.writes, [
      (Adi2Addr.line, OutIdx.loopback, 0),
      (Adi2Addr.ph34, OutIdx.loopback, 2),
    ]);
    c.set(Adi2Addr.ph34, OutIdx.loopback, 5);
    c.writes.clear();
    await r.configure(output: Adi2Addr.ph34, tap: 0);
    expect(c.writes, isEmpty);
  });

  test('DAC status changes never rewrite the shared loopback source', () async {
    final c = await device(Adi2Variant.dac);
    await routing(c);
    settings.autoSwitchOutput = false;
    c.selectedOutput = Adi2Addr.ph34;
    await settle();
    expect(c.writes, isEmpty);
    c.active(1);
    await settle();
    expect(c.writes, isEmpty);
  });

  test('Pro selected output identifies an explicit target without automatic writes', () async {
    final c = await device(Adi2Variant.pro);
    c.selectedOutput = Adi2Addr.line;
    await routing(c);
    c.status = Adi2Status([2]);
    c.notifyListeners();
    await settle();
    expect(c.writes, isEmpty);
    c.selectedOutput = Adi2Addr.ph34;
    await settle();
    expect(c.writes, isEmpty);
  });

  test(
    'disconnect, reconnect and dispose never route on transitions',
    () async {
      final c = await device();
      final r = await routing(c);
      c.active(2);
      c.state = ConnState.waitingForDevice;
      c.notifyListeners();
      c.active(0);
      c.state = ConnState.connected;
      c.notifyListeners();
      await settle();
      expect(c.writes, isEmpty);
      c.active(2);
      r.dispose();
      await settle();
      expect(c.writes, isEmpty);
    },
  );

  test(
    'first-use confirmation gates writes and survives settings reload',
    () async {
      final c = await device();
      await settings.setAnalyzerRouting(output: 0, tap: 2);
      final r = AnalyzerRouting(c)..setActive(true);
      addTearDown(r.dispose);
      c.active(2);
      await settle();
      expect(c.writes, isEmpty);
      await settings.confirmAnalyzerLoopback();
      await settings.load();
      expect(settings.analyzerLoopbackConfirmed, isTrue);
      c.active(0);
      await settle();
      expect(c.writes, isEmpty);
      await r.configure(output: 0, tap: 2);
      expect(c.writes, [(Adi2Addr.line, OutIdx.loopback, 2)]);
    },
  );

  test(
    'upgrade adopts existing tap without moving it when analyzer opens',
    () async {
      final c = await device();
      c.set(Adi2Addr.line, OutIdx.loopback, 3);
      c.writes.clear();
      await settings.confirmAnalyzerLoopback();
      c.active(1);
      final r = AnalyzerRouting(c)..setActive(true);
      addTearDown(r.dispose);
      expect(r.tap, 3);
      await settle();
      expect(c.writes, isEmpty);
      c.active(2);
      await settle();
      expect(c.writes, isEmpty);
      expect(c.value(Adi2Addr.line, OutIdx.loopback), 3);
      expect(c.value(Adi2Addr.ph34, OutIdx.loopback), 0);
      // Moving the adopted route now requires an explicit analyzer choice.
      await r.configure(output: 0, tap: 3);
      expect(c.writes, [
        (Adi2Addr.line, OutIdx.loopback, 0),
        (Adi2Addr.ph34, OutIdx.loopback, 3),
      ]);
      await r.configure(output: 0, tap: 0);
      expect(c.value(Adi2Addr.ph34, OutIdx.loopback), 0);
    },
  );
}
