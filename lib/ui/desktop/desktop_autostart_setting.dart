import 'package:flutter/material.dart';

import '../../desktop/desktop_autostart.dart';
import '../../l10n/l10n.dart';
import 'desktop_widgets.dart';

/// Shared by the quick menu and All Settings, including OS readback/errors.
class DesktopAutostartSetting extends StatelessWidget {
  const DesktopAutostartSetting({super.key});
  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<DesktopAutostart?>(
        valueListenable: DesktopAutostart.registration,
        builder: (context, bridge, _) => bridge == null
            ? const SizedBox.shrink()
            : ListenableBuilder(
                listenable: bridge,
                builder: (context, _) => DesktopToggle(
                  key: const ValueKey('desktop-autostart'),
                  label: tr('Autostart'),
                  value: bridge.value ?? false,
                  onChanged: bridge.value == null || bridge.busy
                      ? null
                      : (value) async {
                          try {
                            await bridge.setEnabled(value);
                          } catch (error) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    trf('Autostart fehlgeschlagen {fehler}', {
                                      'fehler': error,
                                    }),
                                  ),
                                ),
                              );
                            }
                          }
                        },
                ),
              ),
      );
}
