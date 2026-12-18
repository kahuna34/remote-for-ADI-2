import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../device/adi2_controller.dart';
import '../../l10n/l10n.dart';
import '../eq_page.dart';
import '../outputs_page.dart';
import '../theme.dart';
import 'desktop_popup.dart';
import 'desktop_eq_preset_guard.dart';
import 'desktop_widgets.dart';

/// The auxiliary process owns only its host client; device edits still go
/// through the same EqPage and controller paths as the desktop overview.
class DesktopEqWindow extends StatelessWidget {
  const DesktopEqWindow({super.key, required this.controller});
  final Adi2Controller controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller,
      controller.selectedOutputChanges,
    ]),
    builder: (context, _) {
      final variant = controller.variant;
      if (variant == null || !controller.hasDeviceDisplay) {
        return Center(child: Text(tr('Warte auf Gerät …'), style: dts(16)));
      }
      final outputs = outputsFor(variant);
      final selected =
          outputs
              .where((output) => output.address == controller.selectedOutput)
              .firstOrNull ??
          outputs.last;
      final panel = LayoutBuilder(
        builder: (context, box) {
          final scale = math.min(
            1.0,
            math.min(box.maxWidth / 1000, box.maxHeight / 660),
          );
          return FittedBox(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: box.maxWidth / scale,
              height: box.maxHeight / scale,
              child: DesktopTextScale(
                scale: scale,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(tr('EQ'), style: dts(22, weight: 600)),
                          ),
                          SizedBox(
                            width: 280,
                            child: DesktopDropdown<int>(
                              key: const ValueKey('desktop-eq-window-output'),
                              label: tr('Ausgang'),
                              value: selected.address,
                              items: [
                                for (final output in outputs)
                                  DesktopChoiceItem(
                                    output.address,
                                    output.name,
                                  ),
                              ],
                              onChanged: controller.hostReconnecting
                                  ? null
                                  : (address) =>
                                        controller.selectedOutput = address,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: EqPage(
                          key: ValueKey((
                            'desktop-window-eq',
                            selected.address,
                          )),
                          ctrl: controller,
                          channelAddr: selected.address,
                          title: selected.name,
                          embedded: true,
                          desktop: true,
                          desktopPresets: false,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
      return Focus(
        onKeyEvent: (_, event) => handleDesktopEqHistoryKey(
          controller.eqHistory(selected.address),
          event,
        ),
        child: panel,
      );
    },
  );
}
