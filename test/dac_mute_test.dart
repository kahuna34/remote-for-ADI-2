import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/device/offline_defaults.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host extends HostClient {
  @override
  bool get connected => true;
  @override
  void send(String type, [Map<String, dynamic> payload = const {}]) {}
}

class _Dac extends Adi2Controller {
  _Dac({int activeOutput = 0})
    : values = offlineDefaults(Adi2Variant.dac),
      super(host: _Host()) {
    state = ConnState.connected;
    status = Adi2Status(List<int>.filled(13, 0)..[0] = activeOutput);
  }
  final Map<int, int> values;
  final writes = <(int, int, int)>[];
  @override
  Adi2Variant get variant => Adi2Variant.dac;
  @override
  int? value(int address, int index) => values[address << 8 | index];
  @override
  int valueOr(int address, int index, int fallback) =>
      value(address, index) ?? fallback;
  @override
  void set(int address, int index, int raw) {
    writes.add((address, index, raw));
    values[address << 8 | index] = raw;
  }

  void muteLineWhen(int raw) => values[Adi2Addr.device << 8 | 1] = raw;
}

void main() {
  test('DAC: Mute Line when off – Line-Mute zeigt alle Ausgänge stumm', () {
    final c = _Dac()..muteLineWhen(0);
    expect(c.muteSideEffect(Adi2Addr.line), MuteNote.mutesAll);
    expect(c.toggleMute(Adi2Addr.line), MuteNote.mutesAll);
    expect(c.writes.single, (Adi2Addr.line, OutIdx.mute, 1));
    expect(c.autoMuted(Adi2Addr.ph12), isTrue);
    expect(c.autoMuted(Adi2Addr.ph34), isTrue);
    expect(c.autoMuted(Adi2Addr.line), isFalse);
    // Unmute ohne Hinweis.
    expect(c.toggleMute(Adi2Addr.line), isNull);
    expect(c.autoMuted(Adi2Addr.ph12), isFalse);
  });

  test('DAC: Line und Phones gekoppelt nur bei Mute Line when Off', () {
    final c = _Dac()..muteLineWhen(0);
    expect(c.linePhonesCoupled(Adi2Addr.line), isTrue);
    expect(c.linePhonesCoupled(Adi2Addr.ph12), isTrue);
    expect(c.linePhonesCoupled(Adi2Addr.ph34), isFalse);
    c.muteLineWhen(2);
    expect(c.linePhonesCoupled(Adi2Addr.ph12), isFalse);
  });

  test('DAC: Mute Line when aktiv – Unmute zeigt Grund, sendet nichts', () {
    final c = _Dac(activeOutput: 1)..muteLineWhen(1);
    expect(c.autoMuted(Adi2Addr.line), isTrue);
    expect(c.toggleMute(Adi2Addr.line), MuteNote.phonesPlugged);
    expect(c.writes, isEmpty);
    expect(c.muteSideEffect(Adi2Addr.line), isNull);
    // Phones bleibt von Line-Mute unberührt.
    c.set(Adi2Addr.line, OutIdx.mute, 1);
    expect(c.autoMuted(Adi2Addr.ph12), isFalse);
  });
}
