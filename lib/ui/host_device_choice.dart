import 'package:flutter/material.dart';

import '../host/host_client.dart';
import '../l10n/l10n.dart';

/// Shared by the phone, browser and remote desktop header. Local device windows
/// retain their fixed route; remote clients choose independently of one another.
class HostDeviceChoice extends StatelessWidget {
  const HostDeviceChoice({super.key, required this.host});
  final HostClient host;

  @override
  Widget build(BuildContext context) {
    if (host.devices.length < 2 || host.credentials?.targetDevice != null) {
      return const SizedBox.shrink();
    }
    final current = host.devices
        .where((d) => d.id == host.selectedDevice)
        .firstOrNull;
    return PopupMenuButton<String>(
      key: const ValueKey('host-device-choice'),
      tooltip: tr('Gerät auswählen'),
      enabled: host.connected && !host.deviceChanging,
      initialValue: host.selectedDevice,
      onSelected: host.selectDevice,
      itemBuilder: (_) => [
        for (final device in host.devices)
          CheckedPopupMenuItem(
            value: device.id,
            checked: device.id == host.selectedDevice,
            enabled: device.connected,
            child: Text(
              '${device.label}${device.connected ? '' : ' · ${tr('Getrennt')}'}',
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Text(
                current?.label ?? tr('Gerät auswählen'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 16),
          ],
        ),
      ),
    );
  }
}
