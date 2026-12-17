import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../../app_settings.dart';
import '../../device/adi2_controller.dart';
import '../../l10n/l10n.dart';
import '../theme.dart';
import '../browser_interface_setting.dart';

class DesktopDesignSwitch extends StatelessWidget {
  const DesktopDesignSwitch({super.key, required this.ctrl, this.onSwitch});
  final VoidCallback? onSwitch;
  final Adi2Controller ctrl;

  @override
  Widget build(BuildContext context) => kIsWeb
      ? FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: BrowserInterfaceSetting(ctrl: ctrl, onSwitch: onSwitch),
        )
      : ListenableBuilder(
          listenable: AppSettings.instance,
          builder: (context, _) => FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final desktop in [true, false]) ...[
                  if (!desktop)
                    const SizedBox(
                      height: 12,
                      child: VerticalDivider(width: 8),
                    ),
                  TextButton(
                    key: ValueKey(desktop ? 'design-desktop' : 'design-smart'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 28),
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor:
                          AppSettings.instance.desktopDesign == desktop
                          ? Palette.amber
                          : Palette.muted,
                      textStyle: dts(11),
                    ),
                    onPressed: () {
                      onSwitch?.call();
                      ctrl.stopAllVolumeRamps();
                      AppSettings.instance.setDesktopDesign(desktop);
                    },
                    child: Text(desktop ? tr('Desktop') : tr('Kompakt')),
                  ),
                ],
              ],
            ),
          ),
        );
}
