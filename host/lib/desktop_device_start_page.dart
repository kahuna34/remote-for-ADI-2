import 'dart:math' as math;

import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';

/// The chooser uses its own compact window geometry, independent of the shell.
Size desktopDeviceChooserSize(int count) => Size(
  count > 1 ? 760 : 420,
  (164 + ((count + 1) ~/ 2) * 172).clamp(360, 680).toDouble(),
);

class DesktopDeviceStartPage extends StatelessWidget {
  const DesktopDeviceStartPage({
    super.key,
    required this.devices,
    required this.remember,
    required this.onRemember,
    required this.onSelect,
    this.busy = false,
  });

  final List<HostDevice> devices;
  final bool remember, busy;
  final ValueChanged<bool> onRemember;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Palette.bg,
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Gerät wählen'), style: dts(24, weight: 600)),
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, box) {
                    final columns = box.maxWidth >= 560 ? 2 : 1;
                    final width = math.max(
                      0.0,
                      (box.maxWidth - (columns - 1) * 16) / columns,
                    );
                    return Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 16,
                      runSpacing: 16,
                      children: [
                        for (final device in devices)
                          SizedBox(
                            width: width,
                            height: 156,
                            child: _card(device),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 20),
                const Divider(height: 1),
                CheckboxListTile(
                  value: remember,
                  onChanged: busy
                      ? null
                      : (value) => onRemember(value ?? false),
                  title: Text(tr('Auswahl merken'), style: dts(13)),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  activeColor: Palette.amber,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _card(HostDevice device) {
    // Only the native chooser receives the full name; menus keep public labels.
    final match = RegExp(r'^(.*?)\s+\((\d+)\)(?:\s.*)?$')
        .firstMatch(device.label);
    final model = match?.group(1) ?? device.label;
    final serial = match?.group(2)?.trim();
    return Material(
      color: Palette.surf,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: const BorderSide(color: Palette.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('host-device-card-${device.id}'),
        onTap: !busy && device.connected ? () => onSelect(device.id) : null,
        hoverColor: Palette.amber.withValues(alpha: 0.08),
        focusColor: Palette.amber.withValues(alpha: 0.14),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.usb,
                size: 26,
                color: device.connected ? Palette.amber : Palette.muted,
              ),
              const Spacer(),
              Text(
                model,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: dts(
                  19,
                  weight: 600,
                  color: device.connected ? Palette.text : Palette.muted,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  if (serial != null) ...[
                    Flexible(
                      child: Text(
                        serial,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dts(11, color: Palette.muted),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Text(
                    device.connected ? tr('Verbunden') : tr('Getrennt'),
                    style: dts(11, color: Palette.muted),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
