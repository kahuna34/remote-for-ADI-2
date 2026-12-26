import 'linux_capture_standby.dart';
import '../device/adi2_controller.dart';
import '../device/loopback_routing.dart';
import '../l10n/l10n.dart';
import '../protocol/adi2_params.dart';
import '../protocol/adi2_codec.dart';

/// The active DAC output selects USB Record 1/2. Pending writes cannot prove
/// a route. Never infer a connector from Auto, saved settings or a Pro model.
int? _activeDacAddress(Adi2Controller c) => switch (c.status?.activeOutput) {
  0 => Adi2Addr.line,
  1 => Adi2Addr.ph12,
  2 => Adi2Addr.ph34,
  _ => null,
};

/// Standby follows the device readback of the active output, never a UI target.
bool dacAllowsLinuxCaptureStandby(Adi2Controller? c) {
  if (c == null) return false;
  final address = _activeDacAddress(c);
  final source = address == null
      ? null
      : c.confirmedValue(address, OutIdx.source);
  return linuxCaptureStandbyAllowed(
    isDac: c.variant?.isDac == true,
    connected:
        !c.offline &&
        !c.hostReconnecting &&
        c.state == ConnState.connected &&
        !c.analyzerSelfTestActive,
    status: c.status,
    confirmedSource: source,
    sourceWritePending:
        address == null ||
        c.sourceWritePending(address) ||
        source != c.value(address, OutIdx.source),
  );
}

/// Confirmed SPDIF connector, including loopback captures.
int? dacSpdifSource(Adi2Controller? c) {
  if (c == null ||
      c.variant?.isDac != true ||
      c.offline ||
      c.hostReconnecting ||
      c.state != ConnState.connected ||
      c.status == null ||
      c.status!.raw.isEmpty) {
    return null;
  }
  final address = _activeDacAddress(c);
  if (address == null ||
      c.confirmedValue(address, OutIdx.loopback) == null ||
      c.confirmedValue(address, OutIdx.loopback) !=
          c.value(address, OutIdx.loopback) ||
      c.value(address, OutIdx.loopback)! < 0 ||
      c.value(address, OutIdx.loopback)! > 3) {
    return null;
  }
  final source = c.confirmedValue(address, OutIdx.source);
  return source == c.value(address, OutIdx.source) &&
          (source == 1 || source == 2 || source == 4 || source == 5)
      ? source
      : null;
}

/// Loopback off records the selected SPDIF input before output processing.
int? dacSpdifRecordSource(Adi2Controller? c) {
  final source = dacSpdifSource(c);
  return source != null &&
          c!.confirmedValue(_activeDacAddress(c)!, OutIdx.loopback) == 0
      ? source
      : null;
}

/// Direct SPDIF playback remains audible when disabling loopback.
bool dacSpdifInputKeepsSource(Adi2Controller c) {
  if (c.variant?.isDac != true) return false;
  final address = _activeDacAddress(c);
  if (address == null) return false;
  final source = c.confirmedValue(address, OutIdx.source);
  return source == c.value(address, OutIdx.source) &&
      (source == 1 || source == 2);
}

String? dacSpdifInputLabel(Adi2Controller? c) =>
    switch (dacSpdifRecordSource(c)) {
      1 || 4 => tr('Eingang SPDIF coax'),
      2 || 5 => tr('Eingang Optical'),
      _ => null,
    };

/// Route identity includes the tap so stale silence cannot cross route changes.
Object dacSpdifRoute(Adi2Controller? c) {
  final address = c?.variant?.isDac == true ? _activeDacAddress(c!) : null;
  return (
    c,
    address,
    dacSpdifSource(c),
    address == null ? null : c!.value(address, OutIdx.loopback),
  );
}

/// Explicit UI action, confirmed when changing playback. Unknown sources stay untouched.
bool selectDacSpdifInput(Adi2Controller c) {
  if (c.variant?.isDac != true ||
      c.analyzerSelfTestActive ||
      c.offline ||
      c.hostReconnecting ||
      c.state != ConnState.connected ||
      c.status == null ||
      c.status!.raw.isEmpty) {
    return false;
  }
  final address = _activeDacAddress(c);
  if (address == null) return false;
  final source = c.confirmedValue(address, OutIdx.source);
  if (source == null ||
      source < 0 ||
      source > 5 ||
      c.confirmedValue(address, OutIdx.loopback) == null ||
      source != c.value(address, OutIdx.source)) {
    return false;
  }
  if (source != 1 && source != 2) {
    c.set(address, OutIdx.source, source == 5 ? 5 : 4);
  }
  // DAC loopback is shared; use the existing shared-value write path.
  setLoopbackRoute(c, address, tap: 0, pair: 0);
  return true;
}

int? dacSpdifLockedRate(Adi2Controller? c) {
  final source = dacSpdifSource(c);
  final status = c?.status;
  if (source == null || status == null || status.raw.length < 5) return null;
  int? hz(String rate) {
    final khz = double.tryParse(rate.replaceAll('k', ''));
    return khz == null ? null : (khz * 1000).round();
  }

  // Gemeldeter SPDIF-Empfänger passt zur gewählten Quelle.
  if (status.spdifLock && status.spdifOptical == (source == 2 || source == 5)) {
    return hz(status.spdifRate);
  }
  // ADI-2 DAC (20.12.2026 unter Linux): Das Bit „SPDIF source“ passte nicht
  // immer zur Quelle, obwohl der DAC auf SPDIF synchronisiert war. Läuft die
  // Clock auf SPDIF, ist die interne Rate die Rate des Eingangs.
  if (status.clockSource == 2) return hz(status.internalRate);
  return null;
}

/// A device override changes the USB clock, while capture stays at graph rate.
/// The identity prevents another connected DAC from inheriting that clock.
int? linuxDacDeviceRate(Adi2Controller? device) {
  final audio = device?.host.linuxAudio;
  final rate = audio?['deviceRate'];
  if (rate is! int || rate <= 0) return null;
  final name = audio?['deviceName'];
  return name == null || name == device?.device?.name ? rate : null;
}

String? dacSpdifInputWarning(
  Adi2Controller? c, {
  required int? usbRate,
  required double zeroSeconds,
  bool short = false,
}) {
  final source = dacSpdifSource(c);
  if (source == null) return null;
  final spdif = dacSpdifLockedRate(c);
  if (spdif != null && usbRate != null && usbRate > 0) {
    String rate(int hz) =>
        (hz / 1000).toString().replaceFirst(RegExp(r'\.0$'), '');
    if (spdif != usbRate) {
      if (short) {
        return trf('Samplingrate: SPDIF {spdif} ≠ USB {usb} kHz', {
          'spdif': rate(spdif),
          'usb': rate(usbRate),
        });
      }
      final warning = trf(
        'SPDIF-Eingang {spdif} kHz, USB {usb} kHz – Samplingraten müssen gleich sein.',
        {'spdif': rate(spdif), 'usb': rate(usbRate)},
      );
      return c!.host.analyzerPlatform == 'macos'
          ? '$warning ${tr('Rate in Audio-MIDI-Setup ändern.')}'
          : warning;
    }
  }
  if (zeroSeconds <= 2) return null;
  if (short) return tr('Kein SPDIF-Signal');
  final warning = tr(
    'Kein Signal vom SPDIF-Eingang. USB- und SPDIF-Samplingrate prüfen.',
  );
  return c!.host.analyzerPlatform == 'macos'
      ? '$warning ${tr('Rate in Audio-MIDI-Setup ändern.')}'
      : warning;
}
