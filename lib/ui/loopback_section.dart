import 'desktop/desktop_popup.dart';
import 'desktop/desktop_widgets.dart';
import 'desktop/desktop_loopback_flow.dart';

import 'package:flutter/material.dart';

import '../device/adi2_controller.dart';
import '../analyzer/analyzer_controller.dart';
import '../device/loopback.dart';
import '../device/loopback_routing.dart';
import 'loopback_feedback.dart';
import '../l10n/l10n.dart';
import '../protocol/adi2_params.dart';
import 'outputs_page.dart';
import 'param_tile.dart';
import 'theme.dart';

class LoopbackSection extends StatelessWidget {
  const LoopbackSection({
    super.key,
    required this.ctrl,
    this.desktop = false,
    this.desktopCompact = false,
    this.analyzer,
  });

  final Adi2Controller ctrl;
  final AnalyzerController? analyzer;
  final bool desktop, desktopCompact;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([ctrl, ?analyzer?.presentation]),
    builder: (context, _) {
      final v = ctrl.variant!;
      final outputs = outputsFor(v)
          .where((o) => loopbackOutputs(ctrl).contains(o.address))
          .toList();
      if (outputs.isEmpty) return const SizedBox.shrink();
      if (desktop) {
        final routable = outputs
            .where((o) => hasOwnLoopback(v, o.address))
            .toList();
        if (routable.isEmpty) return const SizedBox.shrink();
        return DesktopCard(
          key: const ValueKey('desktop-loopback-card'),
          title: tr('Loopback zu USB'),
          trailing: Tooltip(
            message: tr(
              'Loudness im Loopback hängt von Volume und VOL-Ref ab; Post FX enthält keine Volume-Absenkung.',
            ),
            child: Text('Loudness', style: dts(10, color: Palette.muted)),
          ),
          compact: desktopCompact,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Ausgangssignal per USB am Computer aufnehmen.'),
                style: dts(desktopCompact ? 11 : 12, color: Palette.muted),
              ),
              SizedBox(height: desktopCompact ? 6 : 12),
              DesktopLoopbackFlow(
                ctrl: ctrl,
                outputs: v.isDac ? [routable.first] : routable,
                captureChannels: analyzer?.hasCaptureLayout == true
                    ? analyzer!.captureChannels
                    : null,
              ),
              const SizedBox(height: 6),
              Text(
                tr(
                  'Pre FX: vor Effekten · Post FX: nach Effekten, vor Volume · −6 dB: mit Pegelreserve',
                ),
                style: dts(10, color: Palette.muted),
              ),
              if (v.hasInput && ctrl.usbMultichannel == false)
                Text(
                  tr(
                    '3/4 und 5/6 nur mit CC-Modus Multi-channel (am Gerät ohne USB-Verbindung umstellen).',
                  ),
                  style: dts(10, color: Palette.muted),
                ),
            ],
          ),
        );
      }
      return Panel(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr('Loopback zu USB'),
                    style: ts(16, weight: 600),
                  ),
                ),
                IconButton(
                  tooltip: tr('Info'),
                  icon: const Icon(Icons.info_outline),
                  onPressed: () => showDesktopPopup<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (context) => SafeArea(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr('Loopback zu USB'),
                              style: ts(20, weight: 600),
                            ),
                            const SizedBox(height: 12),
                            for (final text in [
                              tr(
                                'Ausgangssignal per USB am Computer aufnehmen.',
                              ),
                              tr('pre FX = vor EQ/Effekten'),
                              tr('post FX = nach EQ/Effekten'),
                              tr(
                                'post −6 dB = nach EQ/Effekten mit 6 dB Reserve',
                              ),
                              tr('USB-Ziel = Aufnahmekanäle am Computer'),
                              if (v.hasInput)
                                tr(
                                  '3/4 und 5/6 nur mit CC-Modus Multi-channel. Am Gerät unter SETUP → Options → Device Mode / DSD → CC-Mode umstellen; dafür darf keine USB-Verbindung bestehen.',
                                ),
                            ])
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('•  ', style: ts(14)),
                                    Expanded(child: Text(text, style: ts(14))),
                                  ],
                                ),
                              ),
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: Text(tr('Schließen')),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Text(
              tr('Loopback-Quelle für die USB-Aufnahme wählen.'),
              style: ts(13, color: Palette.muted),
            ),
            const SizedBox(height: 12),
            for (final o in (v.isDac ? [outputs.first] : outputs)) ...[
              if (o != outputs.first) const Divider(height: 24),
              _LoopbackOutput(
                key: ValueKey('loopback-${o.address}'),
                ctrl: ctrl,
                output: o,
                hasInput: v.hasInput,
              ),
            ],
          ],
        ),
      );
    },
  );
}

class _LoopbackOutput extends StatelessWidget {
  const _LoopbackOutput({
    super.key,
    required this.ctrl,
    required this.output,
    required this.hasInput,
  });

  final Adi2Controller ctrl;
  final OutputInfo output;
  final bool hasInput;

  @override
  Widget build(BuildContext context) {
    final stereo = ctrl.usbMultichannel == false;
    final selection = decodeLoopback(
      ctrl.value(
        hasInput ? output.address : dacLoopbackAddress(ctrl)!,
        OutIdx.loopback,
      )!,
      hasInput: hasInput,
    );
    Future<void> set(int tap, int pair) async {
      // Belegtes Paar nur nach Rückfrage übernehmen.
      final occupants = tap == 0
          ? const <int>[]
          : loopbackOccupants(ctrl, output.address, pair);
      if (occupants.isNotEmpty &&
          !await confirmLoopbackTakeover(context, ctrl, occupants, pair)) {
        return;
      }
      setLoopbackRoute(
        ctrl,
        output.address,
        tap: tap,
        pair: pair,
        onDisplaced: (address, pair) {
          if (context.mounted) {
            showLoopbackDisplaced(context, ctrl, address, pair);
          }
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          hasInput ? output.name : tr('Loopback-Quelle'),
          style: ts(15, weight: 600),
        ),
        if (!hasInput)
          Text(
            tr('Gilt für alle Ausgänge'),
            style: ts(13, color: Palette.muted),
          ),
        const SizedBox(height: 8),
        ParamChoices(
          labels: [tr('Aus'), tr('pre FX'), tr('post FX'), tr('post −6 dB')],
          selected: selection.tap,
          // Beim Einschalten ein freies Paar wählen, statt ein belegtes
          // (das gespeicherte 1/2 eines ausgeschalteten Loopbacks) zu nehmen.
          onSelected: (tap) => set(
            tap,
            hasInput && selection.tap == 0 && tap != 0
                ? firstFreeLoopbackPair(
                    ctrl,
                    output.address,
                    stereo: stereo,
                    fallback: selection.pair,
                  )
                : selection.pair,
          ),
        ),
        if (hasInput && selection.tap != 0) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Text(tr('USB-Ziel'), style: ts(13, color: Palette.muted)),
              const SizedBox(width: 10),
              if (hasInput)
                Expanded(
                  child: ParamChoices(
                    labels: [tr('1/2'), tr('3/4'), tr('5/6')],
                    subtitles: [
                      for (var pair = 0; pair < 3; pair++)
                        loopbackOccupants(ctrl, output.address, pair).isEmpty
                            ? null
                            : trf('belegt: {Ausgang}', {
                                'Ausgang':
                                    loopbackOccupants(
                                          ctrl,
                                          output.address,
                                          pair,
                                        )
                                        .map(
                                          (a) => outputsFor(ctrl.variant!)
                                              .firstWhere((o) => o.address == a)
                                              .name,
                                        )
                                        .join(', '),
                              }),
                    ],
                    selected: selection.pair,
                    markedIndices: const {2},
                    disabledIndices: stereo ? const {1, 2} : const {},
                    onSelected: (pair) => set(selection.tap, pair),
                  ),
                )
              else
                Text(tr('1/2'), style: ts(13)),
            ],
          ),
          if (hasInput && stereo) ...[
            const SizedBox(height: 6),
            Text(
              tr(
                '3/4 und 5/6 nur mit CC-Modus Multi-channel (am Gerät ohne USB-Verbindung umstellen).',
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ts(12, color: Palette.muted),
            ),
            if (stereo && selection.pair > 0)
              Text(
                tr('5/6 (im Stereo-Modus nicht verfügbar)'),
                style: ts(12, color: Palette.muted),
              ),
          ],
        ],
      ],
    );
  }
}
