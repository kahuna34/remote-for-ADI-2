import 'package:flutter/material.dart';

import '../../desktop/desktop_host_actions.dart';
import '../../device/adi2_controller.dart';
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
    this.controller,
  });
  final Adi2Controller? controller;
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
    final c = controller;
    final demo = c?.demoDevices ?? const <String, (dynamic, String)>{};
    final usb = c == null || c.embeddedHost
        ? <DesktopHostDevice>[]
        : [
            for (final d in Adi2Controller.autoConnectCandidates(
              c.devices,
              Theme.of(context).platform,
            ))
              DesktopHostDevice(id: d.id, label: d.name),
          ];
    final available = [
      if (local && actions != null)
        ...actions.devices
      else if (remote != null) ...[
        for (final d in remote.devices)
          DesktopHostDevice(id: d.id, label: d.label, connected: d.connected),
      ] else
        ...usb,
      for (final entry in demo.entries)
        DesktopHostDevice(
          id: entry.key,
          label: '${entry.value.$2} · ${tr('Demo')}',
        ),
    ];
    final demoChoice = demo.isNotEmpty && available.length > 1;
    if (!remoteChoice && !localChoice && !demoChoice && usb.length < 2) {
      return child;
    }

    final devices = c != null
        ? available
        : remoteChoice
        ? [
            for (final device in remote.devices)
              DesktopHostDevice(
                id: device.id,
                label: device.label,
                connected: device.connected,
              ),
          ]
        : actions!.devices;
    final current =
        c?.selectedDemoDevice ??
        (remoteChoice
            ? remote.selectedDevice
            : local
            ? actions?.selectedDevice
            : c?.device?.id);
    final selected = devices.where((d) => d.id == current).firstOrNull;
    final enabled = remoteChoice
        ? remote.connected && !remote.deviceChanging
        : actions?.deviceChanging != true;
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
                Widget? trailing(
                  BuildContext popupContext,
                  DesktopChoiceItem<String> item,
                ) {
                  final entry = demo[item.value];
                  if (entry == null) return null;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (item.value == current)
                        const Icon(Icons.check, size: 18, color: Palette.amber),
                      IconButton(
                        key: ValueKey('desktop-demo-remove-${item.value}'),
                        tooltip: tr('Demo-Gerät entfernen'),
                        icon: const Icon(
                          Icons.close,
                          size: 16,
                          color: Palette.muted,
                        ),
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () async {
                          final confirmed = await showDesktopDialog<bool>(
                            context: popupContext,
                            builder: (dialogContext) => AlertDialog(
                              title: Text(tr('Demo-Gerät entfernen?')),
                              content: Text(
                                trf(
                                  '„{name}“ wird aus der Geräteauswahl entfernt. Vorbereitete Einstellungen bleiben gespeichert.',
                                  {'name': entry.$2},
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, false),
                                  child: Text(tr('Abbrechen')),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    foregroundColor: Palette.red,
                                  ),
                                  onPressed: () =>
                                      Navigator.pop(dialogContext, true),
                                  child: Text(tr('Entfernen')),
                                ),
                              ],
                            ),
                          );
                          if (confirmed != true) return;
                          await c!.removeDemoDevice(item.value);
                          if (popupContext.mounted) Navigator.pop(popupContext);
                        },
                      ),
                    ],
                  );
                }

                var newWindow = false;
                String? id;
                if (remoteChoice || actions == null) {
                  id = await showDesktopChoice<String>(
                    context: context,
                    title: tr('Gerät auswählen'),
                    value: current,
                    anchor: anchor,
                    items: items,
                    trailingBuilder: trailing,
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
                            trailing:
                                trailing(ctx, item) ??
                                (item.value == current
                                    ? const Icon(
                                        Icons.check,
                                        size: 18,
                                        color: Palette.amber,
                                      )
                                    : null),
                            onTap: item.enabled
                                ? () => Navigator.pop(ctx, (item.value, false))
                                : null,
                          ),
                        if (actions.onOpenDeviceWindow != null) ...[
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
                      trailingBuilder: trailing,
                    );
                  }
                }
                if (id == null || !context.mounted) return;
                if (demo.containsKey(id)) {
                  await c!.selectDemoDevice(id);
                } else if (remoteChoice) {
                  remote.selectDevice(id);
                } else if (actions == null) {
                  final d = c!.devices.where((d) => d.id == id).firstOrNull;
                  if (d != null) await c.connect(d);
                } else {
                  try {
                    await (newWindow
                        ? actions.onOpenDeviceWindow!
                        : actions.onSelectDevice!)(id);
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
