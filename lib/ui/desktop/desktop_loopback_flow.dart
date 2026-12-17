import 'package:flutter/material.dart';

import '../../device/adi2_controller.dart';
import '../../device/loopback.dart';
import '../../device/loopback_routing.dart';
import '../../l10n/l10n.dart';
import '../../protocol/adi2_params.dart';
import '../../protocol/usb_record_channels.dart';
import '../outputs_page.dart';
import '../theme.dart';

/// Each output owns its tap and destination segments. The recording rows below
/// report device routes independently of whether USB capture is running.
class DesktopLoopbackFlow extends StatelessWidget {
  const DesktopLoopbackFlow({
    super.key,
    required this.ctrl,
    required this.outputs,
    this.captureChannels,
    this.showRecordingPairs = true,
  });
  final Adi2Controller ctrl;
  final List<OutputInfo> outputs;
  final int? captureChannels;
  final bool showRecordingPairs;

  @override
  Widget build(BuildContext context) {
    final c = ctrl;
    final hasInput = c.variant!.hasInput;
    final outputs = this.outputs
        .where((o) => hasOwnLoopback(c.variant!, o.address))
        .toList();
    final usbMulti = c.usbMultichannelFor(captureChannels) ?? c.usbMultichannel;
    final stereo = usbMulti == false;
    final routes = {
      for (final o in outputs)
        o.address: decodeLoopback(
          c.value(
            hasInput ? o.address : dacLoopbackAddress(c)!,
            OutIdx.loopback,
          )!,
          hasInput: hasInput,
        ),
    };
    final enabled = !c.hostReconnecting && !c.analyzerSelfTestActive;
    final pairCount = hasInput ? usbRecordInputs.length : 1;
    const taps = ['', 'Pre FX', 'Post FX', 'Post FX −6 dB'];
    const tapDescriptions = ['', 'pre FX', 'post FX', 'post FX −6 dB'];

    Widget segment({
      required Key key,
      required String label,
      required bool active,
      required VoidCallback? onPressed,
    }) => Expanded(
      child: OutlinedButton(
        key: key,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
          shape: const RoundedRectangleBorder(),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: active ? Palette.amber : Palette.text,
          disabledForegroundColor: Palette.muted.withValues(alpha: .4),
          backgroundColor: active
              ? Palette.amber.withValues(alpha: .12)
              : Palette.bg,
          side: BorderSide(color: active ? Palette.amber : Palette.line),
        ),
        onPressed: onPressed,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, style: dts(10)),
        ),
      ),
    );

    return Column(
      key: const ValueKey('desktop-loopback-flow'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final o in outputs)
          Padding(
            key: ValueKey('desktop-loopback-output-${o.address}'),
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    hasInput ? o.name : tr('Gilt für alle Ausgänge'),
                    style: dts(11, weight: 600),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  flex: 5,
                  child: Row(
                    children: [
                      for (var tap = 1; tap <= 3; tap++)
                        segment(
                          key: ValueKey(
                            'desktop-loopback-tap-${o.address}-$tap',
                          ),
                          label: tr(taps[tap]),
                          active: routes[o.address]!.tap == tap,
                          onPressed: !enabled
                              ? null
                              : () {
                                  final route = routes[o.address]!;
                                  final pair = route.tap == 0
                                      ? firstFreeLoopbackPair(
                                          c,
                                          o.address,
                                          stereo: stereo,
                                        )
                                      : route.pair;
                                  if (loopbackOccupants(
                                    c,
                                    o.address,
                                    pair,
                                  ).isEmpty) {
                                    setLoopbackRoute(
                                      c,
                                      o.address,
                                      tap: tap,
                                      pair: pair,
                                    );
                                  }
                                },
                        ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    Icons.arrow_forward,
                    size: 16,
                    color: Palette.muted,
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Row(
                    children: [
                      for (var target = -1; target < pairCount; target++)
                        segment(
                          key: ValueKey(
                            'desktop-loopback-target-${o.address}-$target',
                          ),
                          label: target < 0 ? tr('Aus') : usbRecordPair(target),
                          active: target < 0
                              ? routes[o.address]!.tap == 0
                              : routes[o.address]!.tap != 0 &&
                                    routes[o.address]!.pair == target,
                          onPressed:
                              !enabled ||
                                  target >= 0 &&
                                      (stereo && target > 0 ||
                                          loopbackOccupants(
                                            c,
                                            o.address,
                                            target,
                                          ).isNotEmpty)
                              ? null
                              : () => setLoopbackRoute(
                                  c,
                                  o.address,
                                  tap: target < 0
                                      ? 0
                                      : routes[o.address]!.tap == 0
                                      ? 2
                                      : routes[o.address]!.tap,
                                  pair: target < 0 ? 0 : target,
                                ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (showRecordingPairs) const Divider(height: 8),
        for (var pair = 0; showRecordingPairs && pair < pairCount; pair++)
          Builder(
            builder: (context) {
              final owners = outputs
                  .where(
                    (o) =>
                        routes[o.address]!.tap != 0 &&
                        routes[o.address]!.pair == pair,
                  )
                  .toList();
              final owner = owners.length == 1 ? owners.single : null;
              final input = hasInput ? tr(usbRecordInputs[pair].label) : null;
              final source = owners.length > 1
                  ? tr('Loopback unbekannt')
                  : owner == null
                  ? input
                  : trf(
                      hasInput
                          ? '{Ausgang} (Loopback, {Abgriff})'
                          : 'Loopback ({Abgriff})',
                      {
                        'Ausgang': owner.name,
                        'Abgriff': tr(
                          tapDescriptions[routes[owner.address]!.tap],
                        ),
                      },
                    );
              final label = 'USB ${usbRecordPair(pair)}';
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      source == null ? label : '$label · $source',
                      key: ValueKey('desktop-loopback-pair-$pair'),
                      style: dts(14, weight: 600),
                    ),
                    if (owner != null && input != null)
                      Text(
                        trf('statt {Eingang}', {'Eingang': input}),
                        key: ValueKey('desktop-loopback-instead-$pair'),
                        style: dts(10, color: Palette.muted),
                      ),
                    if (stereo && pair > 0)
                      Text(
                        tr('Im Stereo-Modus nicht verfügbar'),
                        style: dts(10, color: Palette.muted),
                      ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
