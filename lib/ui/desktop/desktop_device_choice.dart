import 'package:flutter/material.dart';

import '../../desktop/desktop_host_actions.dart';
import '../../host/host_client.dart';
import '../../l10n/l10n.dart';
import '../theme.dart';
import 'desktop_popup.dart';

/// Local selection changes the current window. Remote selection uses
/// the client's persisted route without changing any other client's device.
class DesktopDeviceChoice extends StatelessWidget {
  const DesktopDeviceChoice({
    super.key,
    required this.local,
    required this.child,
    this.style,
    this.host,
  });
  final bool local;
  final HostClient? host;
  final Widget child;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final actions = DesktopHostActions.maybeOf(context);
    final remote = host;
    final remoteChoice =
        remote != null &&
        remote.credentials?.targetDevice == null &&
        remote.devices.length > 1;
    final localChoice =
        local &&
        actions != null &&
        actions.devices.length > 1 &&
        actions.onSelectDevice != null;
    if (!remoteChoice && !localChoice) return child;

    final devices = remoteChoice
        ? [
            for (final device in remote.devices)
              DesktopHostDevice(
                id: device.id,
                label: device.label,
                connected: device.connected,
              ),
          ]
        : actions!.devices;
    final current = remoteChoice
        ? remote.selectedDevice
        : actions!.selectedDevice;
    final selected = devices.where((d) => d.id == current).firstOrNull;
    final enabled = remoteChoice
        ? remote.connected && !remote.deviceChanging
        : !actions!.deviceChanging;
    return Tooltip(
      message: tr('Gerät wechseln'),
      child: OutlinedButton(
        key: const ValueKey('desktop-device-menu-button'),
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(0, 32)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 8),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: const WidgetStatePropertyAll(Palette.text),
          backgroundColor: const WidgetStatePropertyAll(Palette.surf2),
          side: const WidgetStatePropertyAll(BorderSide(color: Palette.line)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          ),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.focused)
                ? Palette.amber.withValues(alpha: 0.14)
                : null,
          ),
        ),
        onPressed: !enabled
            ? null
            : () async {
                final anchor = usesDesktopPopups
                    ? desktopPopupAnchor(context)
                    : null;
                final items = [
                  for (final device in devices)
                    DesktopChoiceItem(
                      device.id,
                      '${device.label} · ${device.connected ? tr('Verbunden') : tr('Getrennt')}',
                      enabled: device.connected,
                    ),
                ];
                var newWindow = false;
                String? id;
                if (remoteChoice) {
                  id = await showDesktopChoice<String>(
                    context: context,
                    title: tr('Gerät auswählen'),
                    value: current,
                    anchor: anchor,
                    items: items,
                  );
                } else {
                  final choice = await showDesktopPopup<(String?, bool)>(
                    context: context,
                    width: 380,
                    anchor: anchor,
                    builder: (ctx) => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          child: Text(
                            tr('Gerät auswählen'),
                            style: dts(16, weight: 600),
                          ),
                        ),
                        for (final item in items)
                          ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(6),
                            ),
                            enabled: item.enabled,
                            selected: item.value == current,
                            selectedTileColor: Palette.amber.withValues(
                              alpha: 0.08,
                            ),
                            title: Text(
                              item.label,
                              style: dts(
                                13,
                                color: item.enabled
                                    ? Palette.text
                                    : Palette.muted,
                              ),
                            ),
                            trailing: item.value == current
                                ? const Icon(
                                    Icons.check,
                                    size: 18,
                                    color: Palette.amber,
                                  )
                                : null,
                            onTap: item.enabled
                                ? () => Navigator.pop(ctx, (item.value, false))
                                : null,
                          ),
                        if (actions!.onOpenDeviceWindow != null) ...[
                          const Divider(height: 20),
                          ListTile(
                            key: const ValueKey('desktop-open-device-window'),
                            dense: true,
                            title: Text(
                              tr('In neuem Fenster öffnen…'),
                              style: dts(13),
                            ),
                            trailing: const Icon(Icons.chevron_right, size: 18),
                            onTap: () => Navigator.pop(ctx, (null, true)),
                          ),
                        ],
                      ],
                    ),
                  );
                  if (choice == null || !context.mounted) return;
                  newWindow = choice.$2;
                  id = choice.$1;
                  if (newWindow) {
                    id = await showDesktopChoice<String>(
                      context: context,
                      title: tr('In neuem Fenster öffnen…'),
                      value: current,
                      anchor: anchor,
                      items: items,
                    );
                  }
                }
                if (id == null || !context.mounted) return;
                if (remoteChoice) {
                  remote.selectDevice(id);
                } else {
                  try {
                    await (newWindow
                        ? actions!.onOpenDeviceWindow!
                        : actions!.onSelectDevice!)(id);
                  } catch (_) {
                    if (!context.mounted) return;
                    await showDesktopDialog<void>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: Text(
                          tr('Gerätefenster konnte nicht geöffnet werden'),
                          style: dts(16, weight: 600),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            child: Text(tr('Schließen'), style: dts(13)),
                          ),
                        ],
                      ),
                    );
                  }
                }
              },
        child: Row(
          children: [
            const Icon(Icons.usb, size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: selected == null
                  ? child
                  : FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        selected.label,
                        maxLines: 1,
                        style: style ?? dts(13, weight: 600),
                      ),
                    ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down, size: 24),
          ],
        ),
      ),
    );
  }
}
