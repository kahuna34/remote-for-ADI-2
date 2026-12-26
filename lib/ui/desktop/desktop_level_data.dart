import '../../device/adi2_controller.dart';
import '../../device/loopback.dart';
import '../../device/loopback_routing.dart';
import '../../analyzer/analyzer_routing.dart';
import '../../analyzer/dac_spdif_input.dart';
import '../../protocol/adi2_codec.dart';
import '../../protocol/adi2_params.dart';
import '../../protocol/usb_record_channels.dart';

/// The reported *current* Basic Mode is authoritative (also when Auto is set).
/// The physical DAC's shared loopback does not identify an individual output.
bool desktopUsbCaptureAvailable(Adi2Controller c) => usbCaptureAvailable(c);

/// ADI-2 DAC: USB 1/2 carries the shared loopback or the selected SPDIF input.
bool _dacCaptureAvailable(Adi2Controller c) =>
    c.variant?.isDac == true &&
    c.state == ConnState.connected &&
    !c.offline &&
    !c.hostReconnecting &&
    c.status != null;

/// Each strip uses an input measurement when its confirmed source matches
/// the active DAC recording route. Its own output gain applies.
bool desktopOutputMeterInput(Adi2Controller c, int output) {
  final source = dacSpdifRecordSource(c);
  final address = c.outputSourceFollowsLine(output) ? Adi2Addr.line : output;
  return source != null &&
      c.confirmedValue(address, OutIdx.source) == source &&
      c.value(address, OutIdx.source) == source;
}

int? _desktopSourceValue(Adi2Controller c, int output) => c.value(
  c.outputSourceFollowsLine(output) ? Adi2Addr.line : output,
  OutIdx.source,
);

/// ADI-2 DAC: Der gemeinsame Loopback (post FX / post −6 dB) gilt für jeden
/// Ausgang mit derselben Quelle wie der aktive Ausgang; jeder Zug rechnet
/// seine eigene Lautstärke, Dim und Mute dazu. EQ/B/T/Loudness stammen dabei
/// vom aktiven Ausgang. Pre FX kann EQ und Lautstärke nicht abbilden.
int? _dacMeterTap(Adi2Controller c, int output) {
  final active = dacLoopbackAddress(c);
  if (!_dacCaptureAvailable(c) || active == null) return null;
  final source = _desktopSourceValue(c, output);
  if (output != active &&
      (source == null || source != _desktopSourceValue(c, active))) {
    return null;
  }
  final route = desktopOutputLoopback(c, output);
  if (route == null || route.tap < 2) return null;
  return route.tap;
}

/// Ask for every physical route even when its first value has not arrived.
/// Loopback enumeration elsewhere intentionally lists only known values.
List<int> desktopOutputMeterReadbackKeys(Adi2Controller c) {
  final v = c.variant;
  if (v == null) return const [];
  return [
    for (final a in _outputAddresses(v))
      if (hasOwnLoopback(v, a)) a << 8 | OutIdx.loopback,
    if (v.hasInput) Adi2Addr.device << 8 | 8,
    for (final a in _outputAddresses(v))
      for (final i in [
        OutIdx.volume,
        OutIdx.dim,
        OutIdx.mute,
        OutIdx.source,
        if (v.isDac && a != Adi2Addr.ph34) OutIdx.refLevel,
      ])
        a << 8 | i,
  ];
}

/// Display the device route even when capture/meter data is unavailable.
/// Pro Phones 1/2 has no route; the DAC shares one value globally.
({int tap, int pair})? desktopOutputLoopback(Adi2Controller c, int output) {
  final v = c.variant;
  if (v == null) return null;
  final address = _desktopOutputLoopbackAddress(c, output);
  final raw = address == null ? null : c.value(address, OutIdx.loopback);
  if (raw == null || raw < 0 || raw > (v.hasInput ? 9 : 3)) return null;
  return decodeLoopback(raw, hasInput: v.hasInput);
}

int? _desktopOutputLoopbackAddress(Adi2Controller c, int output) =>
    c.variant!.isDac
    ? dacLoopbackAddress(c)
    : hasOwnLoopback(c.variant!, output)
    ? output
    : null;

String _desktopLoopbackOffHint(Adi2Controller c, int output) {
  final address = _desktopOutputLoopbackAddress(c, output);
  // An optimistic off write is not a device readback.
  return address != null && c.confirmedValue(address, OutIdx.loopback) == 0
      ? 'Pegel nur mit Loopback'
      : 'Loopback unbekannt';
}

/// Status reports only one SPDIF receiver. Never copy its values to the
/// unselected connector. USB/analog have no per-input lock/signal telemetry.
class DesktopInputState {
  const DesktopInputState(
    this.id,
    this.source,
    this.rate,
    this.lock,
    this.selected, {
    this.recordPair,
    this.bits,
  });
  final String id, source;
  final String? rate, lock;

  /// Wortbreite laut Status (SPDIF/AES: 16/24 Bit, DSD); null = unbekannt.
  final String? bits;
  final bool selected;
  final int? recordPair;
}

List<DesktopInputState> desktopInputStates(Adi2Controller c) {
  final v = c.variant;
  if (v == null) return const [];
  // Older/truncated status packets do not carry the receiver word.
  final status = c.status;
  final s = status != null && status.raw.length >= 5 ? status : null;
  final address = c.selectedOutput ?? Adi2Addr.line;
  final source = _desktopSourceValue(c, address);
  final resolved = c.resolvedOutputSource(address);
  final usb = v.isDac
      ? source != null && source >= 3
      : resolved == 'USB 1/2' || resolved == 'USB 3/4';
  final spdif = resolved == 'SPDIF';
  final sr = c.value(Adi2Addr.device, DevIdx.sampleRate);
  final srDef = deviceParams(v)
      .where((d) => d.index == DevIdx.sampleRate)
      .firstOrNull;
  final analogLoopback =
      desktopUsbCaptureAvailable(c) &&
      analyzerCapturePairs(c, 2).any((r) => r.index == 0 && r.output != null);
  return [
    DesktopInputState(
      'usb',
      'USB',
      sr == null ? null : srDef?.format(sr),
      null,
      usb,
    ),
    for (final optical in [false, true])
      DesktopInputState(
        optical ? 'optical' : 'coax',
        optical ? 'SPDIF optical' : 'SPDIF coax',
        s != null && s.spdifOptical == optical && s.spdifLock
            ? s.spdifRate
            : null,
        s != null && s.spdifOptical == optical
            ? (s.spdifSync
                  ? 'Sync'
                  : s.spdifLock
                  ? 'Lock'
                  : 'Kein Lock')
            : null,
        v.isDac
            ? source == (optical ? 2 : 1)
            : resolved == (optical ? 'Optical' : 'SPDIF coax') ||
                  spdif && s != null && s.spdifOptical == optical,
        recordPair: v.hasInput ? usbRecordPairFor(UsbRecordInput.spdif) : null,
        bits: s != null && s.spdifOptical == optical && s.spdifLock
            ? (s.dsdSpdif
                  ? 'DSD'
                  : s.bits24Spdif
                  ? '24 Bit'
                  : '16 Bit')
            : null,
      ),
    if (!v.isDac)
      DesktopInputState(
        'aes',
        'AES',
        s?.aesLock == true ? s!.aesRate : null,
        s == null
            ? null
            : s.aesSync
            ? 'Sync'
            : s.aesLock
            ? 'Lock'
            : 'Kein Lock',
        resolved == 'AES',
        recordPair: usbRecordPairFor(UsbRecordInput.aes),
        bits: s?.aesLock == true
            ? (s!.dsdAes
                  ? 'DSD'
                  : s.bits24Aes
                  ? '24 Bit'
                  : '16 Bit')
            : null,
      ),
    if (v.hasInput)
      DesktopInputState(
        'analog',
        UsbRecordInput.analog.label,
        s?.internalRate,
        analogLoopback ? 'Loopback aktiv' : null,
        resolved == 'Analog',
        recordPair: usbRecordPairFor(UsbRecordInput.analog),
      ),
  ];
}

/// Confirmed, collision-free USB routes identify independent output meters.
/// All six Basic Modes retain USB recording; incomplete status stays blank.
/// The DAC's shared post-FX output assignment is not verified (see manual).
/// Pre-FX cannot predict output EQ/loudness/width, even with the same source.
int? desktopOutputMeterTap(Adi2Controller c, int output, {int channels = 2}) {
  final v = c.variant;
  if (v != null && v.isDac) {
    return desktopOutputMeterInput(c, output) ? 0 : _dacMeterTap(c, output);
  }
  if (v == null ||
      !desktopUsbCaptureAvailable(c) ||
      !hasOwnLoopback(v, output)) {
    return null;
  }
  final routes = analyzerCapturePairs(c, channels);
  final route = routes.where((r) => r.output == output).firstOrNull;
  // Preserve the stereo policy: pre-FX cannot predict analog output effects.
  if (route == null || channels == 2 && route.tap == 1) return null;
  return route.tap;
}

int? desktopOutputMeterPair(Adi2Controller c, int output, {int channels = 2}) =>
    desktopOutputMeterTap(c, output, channels: channels) == null
    ? null
    : c.variant!.isDac
    ? 0
    : analyzerCapturePairs(
        c,
        channels,
      ).where((r) => r.output == output).first.index;

/// Derive only from the confirmed, un-replaced AD converter pair. This never
/// changes loopback. Missing readbacks cannot prove that Analog In is recorded.
({bool analog, List<int> loopbacks}) desktopAnalogCaptureRoute(
  Adi2Controller c,
) => analogCaptureRoute(c);

bool desktopOutputMeterDerived(Adi2Controller c, int output) {
  // Phones 1/2 always uses the Line meter route, never its stored source/tap.
  if (output == Adi2Addr.ph12 && c.variant?.hasInput == true) return false;
  if (!desktopAnalogCaptureRoute(c).analog) return false;
  final v = c.variant!;
  final sourceAddress = c.outputSourceFollowsLine(output)
      ? Adi2Addr.line
      : output;
  final source = c.confirmedValue(sourceAddress, OutIdx.source);
  if (source == null ||
      c.isParamValueDisabled(sourceAddress, OutIdx.source, source) ||
      c.resolvedOutputSource(sourceAddress, raw: source) != 'Analog') {
    return false;
  }
  final loopbackAddress = hasOwnLoopback(v, output) ? output : Adi2Addr.line;
  final raw = c.confirmedValue(loopbackAddress, OutIdx.loopback);
  return raw == 0;
}

bool desktopDualPhonesActive(Adi2Controller c) =>
    c.variant?.hasInput == true &&
    c.confirmedValue(Adi2Addr.device, 8) == 1 &&
    c.value(Adi2Addr.device, 8) == 1;

/// Use Line's pre-volume measurement with Phones' own Volume/Dim/Mute.
/// Line Volume/Dim/Mute are downstream and must not affect Phones' level.
/// This route is the same with Dual Phones on or off.
({int pair, int tap})? desktopPhones12MeterRoute(
  Adi2Controller c, {
  int channels = 2,
}) {
  if (c.variant?.hasInput != true) return null;
  final tap = desktopOutputMeterTap(c, Adi2Addr.line, channels: channels);
  final pair = desktopOutputMeterPair(c, Adi2Addr.line, channels: channels);
  if (tap != null && pair != null) return (pair: pair, tap: tap);
  return desktopOutputMeterDerived(c, Adi2Addr.line) ? (pair: 0, tap: 0) : null;
}

/// More precise tooltip behind the compact "unknown loopback" caption.
String desktopLoopbackUncertainty(Adi2Controller c) {
  final v = c.variant;
  if (v == null || v.isDac) return 'Loopback unbekannt';
  final occupied = <int>{};
  for (final a in _outputAddresses(v)) {
    if (!hasOwnLoopback(v, a)) continue;
    final raw = c.confirmedValue(a, OutIdx.loopback);
    if (raw == null) return 'Loopback-Bestaetigungen fehlen';
    if (raw < 0 || raw > 9) return 'Ungueltiger Loopback-Wert';
    if (raw != c.value(a, OutIdx.loopback)) {
      return 'Loopback-Aenderung noch nicht bestaetigt';
    }
    final route = decodeLoopback(raw, hasInput: true);
    if (route.tap != 0 && !occupied.add(route.pair)) {
      return 'Mehrere Loopbacks auf demselben USB-Paar';
    }
  }
  return 'Loopback unbekannt';
}

/// Localizable explanation shared by empty USB input/output meters.
String desktopEmptyUsbMeterHint(Adi2Controller c) =>
    c.usbClockWarning ? 'USB stumm: Clock nicht intern' : 'Kein USB-Pegel';

/// Short, localizable reason for a blank output meter. Never substitute an
/// input pair unless Analog In is a confirmed, un-replaced source.
String? desktopOutputMeterHint(
  Adi2Controller c,
  int output, {
  int channels = 2,
}) {
  if (c.variant?.isDac == true) {
    if (!_dacCaptureAvailable(c)) return 'Kein USB-Pegel';
    if (desktopOutputMeterInput(c, output)) return null;
    final route = desktopOutputLoopback(c, output);
    if (route == null) return 'Loopback unbekannt';
    if (route.tap == 0) return _desktopLoopbackOffHint(c, output);
    if (route.tap == 1) return 'Pegel nur vor FX';
    final active = dacLoopbackAddress(c);
    if (active != null &&
        output != active &&
        _desktopSourceValue(c, output) != _desktopSourceValue(c, active)) {
      return 'andere Quelle';
    }
    return null;
  }
  if (output == Adi2Addr.ph12 && c.variant?.hasInput == true) {
    if (c.confirmedValue(Adi2Addr.device, 8) == null ||
        c.confirmedValue(Adi2Addr.device, 8) != c.value(Adi2Addr.device, 8)) {
      return 'Dual Phones noch nicht bestaetigt';
    }
    if (!desktopDualPhonesActive(c)) return 'Dual Phones aus';
    if (desktopPhones12MeterRoute(c, channels: channels) != null) return null;
    return desktopOutputMeterHint(c, Adi2Addr.line, channels: channels);
  }
  if (desktopOutputMeterDerived(c, output)) return null;
  if (c.usbClockWarning &&
      desktopOutputMeterTap(c, output, channels: channels) == null) {
    return desktopEmptyUsbMeterHint(c);
  }
  if (!desktopUsbCaptureAvailable(c)) return 'Kein USB-Pegel';
  final route = desktopOutputLoopback(c, output);
  if (route == null) return 'Loopback unbekannt';
  if (route.tap == 0) return _desktopLoopbackOffHint(c, output);
  if (route.pair >= channels ~/ 2) return 'USB-Paar fehlt';
  if (channels == 2 && route.tap == 1) return 'Pegel nur vor FX';
  if (desktopOutputMeterTap(c, output, channels: channels) == null) {
    return 'Loopback unbekannt';
  }
  return null;
}

Object desktopMeterRouteSignature(Adi2Controller c) => (
  c.variant,
  c.offline,
  c.hostReconnecting,
  c.state,
  c.status?.deviceMode,
  c.status?.raw.length,
  c.status?.activeOutput,
  c.confirmedValue(Adi2Addr.device, 8),
  c.value(Adi2Addr.device, 8),
  c.variant == null
      ? ''
      : _outputAddresses(c.variant!)
            .map(
              (a) =>
                  '${c.confirmedValue(a, OutIdx.loopback)}:'
                  '${c.value(a, OutIdx.loopback)}:'
                  '${c.confirmedValue(a, OutIdx.source)}',
            )
            .join(','),
);

List<int> _outputAddresses(Adi2Variant v) => [
  Adi2Addr.line,
  Adi2Addr.ph12,
  if (v.hasPhones34) Adi2Addr.ph34,
];

/// Below −100 dBFS omit decimals so both channel values fit the meter column.
String desktopMeterNumber(double db) {
  if (db == double.negativeInfinity) return '-inf';
  if (!db.isFinite) return '—';
  return db <= -99.95
      ? db.round().toString()
      : db.toStringAsFixed(1).replaceAll('.', ',');
}
