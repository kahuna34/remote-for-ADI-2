import 'package:flutter/material.dart';

import '../host/host_client.dart';
import '../l10n/l10n.dart';
import 'host_device_choice.dart';
import 'theme.dart';

/// Shared entry view for browser and native clients awaiting a device choice.
class HostDeviceStartPage extends StatelessWidget {
  const HostDeviceStartPage({
    super.key,
    required this.host,
    this.desktop = false,
  });

  final HostClient host;
  final bool desktop;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) => HostDeviceStartView(
      devices: host.devices,
      desktop: desktop,
      enabled: host.connected && !host.deviceChanging,
      onSelect: host.selectDevice,
      actions: [HostDeviceChoice(host: host)],
    ),
  );
}

/// The desktop host uses the same cards without constructing a connected
/// device controller before the user has chosen a device.
class HostDeviceStartView extends StatelessWidget {
  const HostDeviceStartView({
    super.key,
    required this.devices,
    required this.onSelect,
    this.desktop = false,
    this.enabled = true,
    this.actions = const [],
    this.footer,
  });

  final List<HostDevice> devices;
  final ValueChanged<String> onSelect;
  final bool desktop, enabled;
  final List<Widget> actions;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        tr('Gerät wählen'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: desktop ? dts(21, weight: 600) : null,
      ),
      actions: actions,
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: LayoutBuilder(
          builder: (context, box) {
            final columns = box.maxWidth >= 640 ? 2 : 1;
            final width = (box.maxWidth - 32 - (columns - 1) * 16) / columns;
            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!devices.any((device) => device.connected))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(tr('Am Host wurde kein ADI-2 gefunden')),
                    ),
                  Wrap(
                    spacing: 16,
                    runSpacing: 16,
                    children: [
                      for (final device in devices)
                        SizedBox(
                          width: width,
                          child: Card(
                            shape: desktop
                                ? const RoundedRectangleBorder()
                                : null,
                            child: InkWell(
                              key: ValueKey('host-device-card-${device.id}'),
                              onTap: enabled && device.connected
                                  ? () => onSelect(device.id)
                                  : null,
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.usb, size: 32),
                                    const SizedBox(height: 12),
                                    Text(
                                      device.label,
                                      style: desktop
                                          ? dts(18, weight: 600)
                                          : Theme.of(context)
                                                .textTheme
                                                .titleLarge,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      device.connected
                                          ? tr('Verbunden')
                                          : tr('Getrennt'),
                                      style: desktop ? dts(14) : null,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (footer != null) ...[const SizedBox(height: 16), footer!],
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
}
