import 'package:flutter/material.dart';

import '../app_settings.dart';
import '../device/adi2_controller.dart';
import '../l10n/l10n.dart';
import 'desktop/desktop_popup.dart';

/// Shared by the phone settings and the desktop header/popover.
class BrowserInterfaceSetting extends StatelessWidget {
  const BrowserInterfaceSetting({super.key, this.ctrl, this.onSwitch});
  final Adi2Controller? ctrl;
  final VoidCallback? onSwitch;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: AppSettings.instance,
    builder: (context, _) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(tr('Oberfläche')),
        const SizedBox(width: 8),
        if (usesDesktopPopups)
          SizedBox(
            width: 160,
            child: DesktopDropdown<BrowserInterface>(
              key: const ValueKey('browser-interface-setting'),
              value: AppSettings.instance.browserInterface,
              items: [
                DesktopChoiceItem(
                  BrowserInterface.automatic,
                  tr('Automatisch'),
                ),
                DesktopChoiceItem(BrowserInterface.desktop, tr('Desktop')),
                DesktopChoiceItem(BrowserInterface.phone, tr('Handy')),
              ],
              onChanged: (value) {
                ctrl?.stopAllVolumeRamps();
                onSwitch?.call();
                AppSettings.instance.setBrowserInterface(value);
              },
            ),
          )
        else
          DropdownButton<BrowserInterface>(
            key: const ValueKey('browser-interface-setting'),
            value: AppSettings.instance.browserInterface,
            isDense: true,
            items: [
              DropdownMenuItem(
                value: BrowserInterface.automatic,
                child: Text(tr('Automatisch')),
              ),
              DropdownMenuItem(
                value: BrowserInterface.desktop,
                child: Text(tr('Desktop')),
              ),
              DropdownMenuItem(
                value: BrowserInterface.phone,
                child: Text(tr('Handy')),
              ),
            ],
            onChanged: (value) {
              if (value == null) return;
              ctrl?.stopAllVolumeRamps();
              onSwitch?.call();
              AppSettings.instance.setBrowserInterface(value);
            },
          ),
      ],
    ),
  );
}
