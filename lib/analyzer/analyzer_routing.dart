import 'analyzer_multichannel.dart';

import '../app_settings.dart';
import '../device/adi2_controller.dart';
import '../device/loopback.dart';
import '../device/loopback_routing.dart';
import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';

List<int> analyzerOutputAddresses(Adi2Controller ctrl) => loopbackOutputs(ctrl);

/// A live device status is required before identifying USB recording inputs.
bool usbCaptureAvailable(Adi2Controller c) =>
    c.variant?.hasInput == true &&
    c.state == ConnState.connected &&
    !c.offline &&
    !c.hostReconnecting &&
    c.status != null &&
    c.status!.raw.length >= 10 &&
    usbRecordingInBasicMode(c.status!.deviceMode);

/// Shared by the input meters and the app analyzer. Optimistic writes cannot
/// prove that recording 1/2 still carries the AD converter rather than loopback.
({bool analog, List<int> loopbacks}) analogCaptureRoute(Adi2Controller c) {
  final v = c.variant;
  if (v == null || !v.hasInput) return (analog: false, loopbacks: []);
  var known = usbCaptureAvailable(c);
  final occupants = <int>[];
  for (final output in [
    Adi2Addr.line,
    Adi2Addr.ph12,
    if (v.hasPhones34) Adi2Addr.ph34,
  ]) {
    if (!hasOwnLoopback(v, output)) continue;
    final raw = c.confirmedValue(output, OutIdx.loopback);
    if (raw != c.value(output, OutIdx.loopback)) known = false;
    if (raw == null || raw < 0 || raw > 9) {
      known = false;
      continue;
    }
    final route = decodeLoopback(raw, hasInput: true);
    if (route.tap != 0 && route.pair == 0) occupants.add(output);
  }
  return (analog: known && occupants.isEmpty, loopbacks: occupants);
}

/// DAC status bits are verified for Line/Phones/IEM. Pro status bits have a
/// different meaning; use the selected output there rather than guessing.
int? activeAnalyzerOutput(Adi2Controller ctrl) {
  final outputs = analyzerOutputAddresses(ctrl);
  if (ctrl.variant?.isDac == true && ctrl.status != null) {
    final address = switch (ctrl.status!.activeOutput) {
      0 => Adi2Addr.line,
      1 => Adi2Addr.ph12,
      2 => Adi2Addr.ph34,
      _ => null,
    };
    if (outputs.contains(address)) return address;
  }
  if (outputs.contains(ctrl.selectedOutput)) return ctrl.selectedOutput;
  return outputs.firstOrNull;
}

/// Preserve other USB pairs; the DAC value is shared across all outputs.
void routeAnalyzerLoopback(
  Adi2Controller ctrl,
  int address,
  int tap, {
  void Function(int address, int pair)? onDisplaced,
}) {
  if (ctrl.analyzerSelfTestActive ||
      (ctrl.state != ConnState.connected && !ctrl.offline) ||
      ctrl.variant == null) {
    return;
  }
  final outputs = analyzerOutputAddresses(ctrl);
  if (!outputs.contains(address) ||
      (!ctrl.offline &&
          outputs.any(
            (a) => ctrl.confirmedValue(a, OutIdx.loopback) == null,
          ))) {
    return;
  }
  final current = ctrl.offline
      ? ctrl.value(address, OutIdx.loopback)
      : ctrl.confirmedValue(address, OutIdx.loopback);
  if (current == tap && loopbackOccupants(ctrl, address, 0).isEmpty) return;
  setLoopbackRoute(ctrl, address, tap: tap, pair: 0, onDisplaced: onDisplaced);
}

/// Routing writes are exclusively explicit user actions via configure().
/// Output selection, settings notifications and MIDI readbacks never write.
class AnalyzerRouting {
  AnalyzerRouting(this.ctrl, {this.onDisplaced});
  final Adi2Controller? ctrl;
  final void Function(int address, int pair)? onDisplaced;
  bool _disposed = false;

  // Visibility still belongs to the callers' lifecycle API, but cannot route.
  void setActive(bool active) {}

  int? get address {
    final c = ctrl;
    if (c == null || c.variant == null) return null;
    if (c.variant!.isDac) return dacLoopbackAddress(c);
    final selected = AppSettings.instance.analyzerLoopbackOutput;
    // A saved Phones 1/2 selection predates the physical routing restriction.
    if (selected == Adi2Addr.ph12) return Adi2Addr.line;
    return selected == 0
        ? activeAnalyzerOutput(c)
        : analyzerOutputAddresses(c).where((a) => a == selected).firstOrNull ??
              activeAnalyzerOutput(c);
  }

  /// Adopt a pre-existing USB 1/2 tap on upgrade, until the user chooses one.
  int get tap {
    final settings = AppSettings.instance;
    if (settings.analyzerRoutingConfigured || ctrl?.variant == null) {
      return settings.analyzerLoopbackTap;
    }
    if (ctrl!.variant!.isDac) {
      final address = dacLoopbackAddress(ctrl!);
      return address == null ? 0 : ctrl!.value(address, OutIdx.loopback)!;
    }
    for (final address in analyzerOutputAddresses(ctrl!)) {
      final value = decodeLoopback(
        ctrl!.value(address, OutIdx.loopback)!,
        hasInput: ctrl!.variant!.hasInput,
      );
      if (value.tap != 0 && value.pair == 0) return value.tap;
    }
    return 0;
  }

  Future<void> configure({required int output, required int tap}) async {
    if (_disposed || ctrl?.analyzerSelfTestActive == true) return;
    if (ctrl?.variant?.hasInput == true && output == Adi2Addr.ph12) return;
    final previous = address;
    // Persist the explicit user action. Settings notifications alone never write.
    final saved = AppSettings.instance.setAnalyzerRouting(
      output: ctrl?.variant?.isDac == true ? 0 : output,
      tap: tap,
    );
    if (AppSettings.instance.analyzerLoopbackConfirmed && ctrl != null) {
      final target = tap == 0 ? previous : address;
      final raw = target == null
          ? null
          : (ctrl!.offline
                ? ctrl!.value(target, OutIdx.loopback)
                : ctrl!.confirmedValue(target, OutIdx.loopback));
      // Off must preserve recordings on other USB pairs.
      if (raw != null &&
          (tap != 0 ||
              decodeLoopback(raw, hasInput: ctrl!.variant!.hasInput).pair ==
                  0)) {
        routeAnalyzerLoopback(ctrl!, target!, tap, onDisplaced: onDisplaced);
      }
    }
    await saved;
  }

  void dispose() {
    _disposed = true;
  }
}

/// Only confirmed MIDI values identify a live capture pair.
List<CapturePair> analyzerCapturePairs(Adi2Controller? ctrl, int channels) {
  if (ctrl?.variant == null || ctrl!.variant!.isDac) return const [];
  return resolveCapturePairs(channels, {
    for (final address in [
      Adi2Addr.line,
      Adi2Addr.ph12,
      if (ctrl.variant!.hasPhones34) Adi2Addr.ph34,
    ])
      if (hasOwnLoopback(ctrl.variant!, address))
        address: ctrl.offline
            ? ctrl.value(address, OutIdx.loopback)
            : ctrl.confirmedValue(address, OutIdx.loopback),
  });
}
