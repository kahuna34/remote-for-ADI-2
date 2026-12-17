import 'dart:math' as math;
import 'dart:typed_data';

import 'package:adi2_remote/device/volume_guard.dart';
import 'package:adi2_remote/device/volume_options.dart';
import 'package:adi2_remote/device/loopback.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';

/// Kein Zielpuffer, keine eigene Rampe. Jeder Eingang wird einmal begrenzt.
/// Bestätigte Antworten und bereits weitergeleitete Werte bilden die Basis.
/// Höchstens so viele Rampentakte darf eine einzelne Anhebung nachholen.
const hostRiseBurstTicks = 3;

class HostVolumeFilter {
  HostVolumeFilter({Duration Function()? clock})
    : clock = clock ?? (Stopwatch()..start()).elapsedDuration;
  final Duration Function() clock;
  final Map<int, int> _values = {};
  final Map<int, Duration> _lastRise = {};
  final Map<int, double> _carry = {};
  final Map<Object, Map<int, (int, Duration)>> _lowering = {};
  final Map<Object, Duration> _grants = {};
  static const _defaultClient = 'default';
  Adi2Variant? _variant;
  bool limited = false;
  static const outputs = [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34];

  void heartbeat([Object client = _defaultClient]) => _grants[client] = clock();
  bool grantedFor(Object client) =>
      _grants[client] != null && clock() - _grants[client]! < hostGrantLifetime;
  bool get granted => _grants.keys.any(grantedFor);

  void release([Object client = _defaultClient]) {
    _grants.remove(client);
    _lowering.remove(client);
    // Eine andere Sitzung darf weder Zeitbudget noch Bruchteile verlieren.
    if (!granted) {
      for (final address in outputs) {
        _lastRise[address] = clock();
      }
      _carry.clear();
    }
  }

  void reset() {
    _grants.clear();
    _lowering.clear();
    _carry.clear();
    _values.clear();
    _lastRise.clear();
    _variant = null;
  }

  void _forgetLowering(int address) {
    for (final lowering in _lowering.values) {
      lowering.remove(address);
    }
  }

  void observe(Uint8List bytes) {
    final message = parseSysex(bytes);
    if (message == null) return;
    _variant = switch (Adi2Model.fromId(message.deviceId)) {
      Adi2Model.dac => Adi2Variant.dac,
      Adi2Model.pro => Adi2Variant.pro,
      Adi2Model.pro4 => Adi2Variant.pro4se,
      _ => null,
    };
    if (message is Adi2ParamsMessage && bytes[5] == Adi2Cmd.paramsToRemote) {
      for (final p in message.params) {
        if (outputs.contains(p.address) &&
            {
              OutIdx.volume,
              OutIdx.refLevel,
              OutIdx.mute,
              OutIdx.dim,
            }.contains(p.index)) {
          if (p.index == OutIdx.volume && _values[p.key] != p.value) {
            _forgetLowering(p.address);
          }
          _values[p.key] = p.value;
          if (p.index == OutIdx.volume) {
            _lastRise.putIfAbsent(p.address, clock);
          }
        }
      }
    }
  }

  int _allowance(int address, int volume) {
    final now = clock();
    final previous =
        _lastRise[address] ?? now - const Duration(milliseconds: volTickMs);
    // Nach Funkpause höchstens drei Takte angesparte Anhebung: So gehen
    // Schritte nicht verloren, die das WLAN ungleichmäßig liefert. Häufigere
    // Pakete teilen sich dasselbe Zeitbudget.
    final micros = math.max(
      0,
      math.min(
        (now - previous).inMicroseconds,
        hostRiseBurstTicks * volTickMs * 1000,
      ),
    );
    _lastRise[address] = now;
    final step =
        riseRateDbPerSec(volume / 10) * 10 * micros / 1000000 +
        (_carry[address] ?? 0);
    _carry[address] = step - step.floor();
    return step.floor();
  }

  Uint8List? filter(
    Uint8List bytes, {
    Object client = _defaultClient,
    bool localSetupAccess = false,
  }) {
    limited = false;
    if (bytes.length < 7 ||
        bytes.length > 256 ||
        bytes[1] != 0 ||
        bytes[2] != 0x20 ||
        bytes[3] != 0x0d ||
        Adi2Model.fromId(bytes[4]) == null) {
      return null;
    }
    // Laden von Setups/Werkseinstellungen kann Volume/Ref/Mute versteckt
    // anheben und lässt sich ohne vollständige Vorschau nicht begrenzen.
    if (bytes[5] == Adi2Cmd.presetRequest &&
        (bytes.length != 8 || bytes[6] < 0x0a || bytes[6] > 0x12)) {
      final command = bytes.length == 8 ? bytes[6] : -1;
      // Only the authenticated embedded desktop UI can use this exception;
      // the server derives it from the local identity and loopback transport.
      if (!localSetupAccess ||
          bytes.first != 0xf0 ||
          bytes.last != 0xf7 ||
          !(command >= 1 && command <= 9 || command == 0x13)) {
        limited = true;
        return null;
      }
    }
    if (bytes[5] != Adi2Cmd.paramsToDevice) {
      return {
            Adi2Cmd.request,
            Adi2Cmd.nameToDevice,
            Adi2Cmd.presetRequest,
          }.contains(bytes[5])
          ? bytes
          : null;
    }
    if ((bytes.length - 7) % 3 != 0) return null;
    final message = parseSysex(bytes);
    if (message is! Adi2ParamsMessage) return null;
    final packetVariant = variantFor(Adi2Model.fromId(message.deviceId)!);
    final forwarded = <Adi2Param>[];
    for (final p in message.params) {
      // Old clients may still send the unsupported Phones 1/2 parameter.
      if (p.index == OutIdx.loopback &&
          !hasOwnLoopback(packetVariant, p.address)) {
        limited = true;
        continue;
      }
      if (!outputs.contains(p.address)) {
        forwarded.add(p);
        continue;
      }
      final old = _values[p.key];
      var next = p.value;
      if (p.index == OutIdx.volume) {
        next = next.clamp(volMinRaw, volMaxRaw);
        if (old == null) {
          limited = true;
          continue;
        }
        if (next > old) {
          if (!grantedFor(client)) {
            release(client);
            limited = true;
            continue;
          }
          next = math.min(next, old + _allowance(p.address, old));
          if (next != p.value) limited = true;
          if (next == old) continue;
          _forgetLowering(p.address);
        } else if (next < old) {
          _forgetLowering(p.address);
          (_lowering[client] ??= {})[p.address] = (old - next, clock());
          _carry.remove(p.address);
          _lastRise[p.address] = clock();
        }
      } else if (p.index == OutIdx.refLevel) {
        final variant = _variant;
        if (old == null || variant == null) {
          limited = true;
          continue;
        }
        final table = refTable(variant, p.address);
        if (old < 0 ||
            old >= table.length ||
            next < 0 ||
            next >= table.length) {
          limited = true;
          continue;
        }
        final delta = ((table[next] - table[old]) * 10).round();
        if (delta > 0) {
          final volume = _values[p.address << 8 | OutIdx.volume];
          final lowering = _lowering[client]?.remove(p.address);
          final compensation =
              lowering != null &&
                  clock() - lowering.$2 <= const Duration(milliseconds: 100)
              ? lowering.$1
              : 0;
          // Vollständig ausgeglichen (Lautstärke zuvor um denselben Betrag
          // gesenkt): nichts wird lauter, also auch ohne Freigabe erlaubt.
          final residual = delta - compensation;
          if (residual > 0 &&
              (!grantedFor(client) ||
                  volume == null ||
                  residual > _allowance(p.address, volume))) {
            limited = true;
            continue;
          }
        }
      } else if ((p.index == OutIdx.mute || p.index == OutIdx.dim) &&
          next == 0 &&
          old != 0) {
        // Entstummen/Dim aus kann einen sprunghaften Pegelanstieg auslösen.
        if (!grantedFor(client)) {
          limited = true;
          continue;
        }
      }
      if (p.index == OutIdx.refLevel && next != old) {
        _forgetLowering(p.address);
      }
      if ({
        OutIdx.volume,
        OutIdx.refLevel,
        OutIdx.mute,
        OutIdx.dim,
      }.contains(p.index)) {
        _values[p.key] = next;
      }
      forwarded.add(Adi2Param(p.address, p.index, next));
    }
    if (forwarded.isEmpty) return null;
    return buildSetParams(bytes[4], forwarded).single;
  }
}

extension on Stopwatch {
  Duration elapsedDuration() => elapsed;
}
