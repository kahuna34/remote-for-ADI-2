import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/desktop/desktop_popup.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'browser_pairing_controls.dart';

/// Presentation of the host's existing pairing session. Issuing, redeeming and
/// revoking credentials remain with HostApp/HostServer.
class DesktopPairingCard extends StatelessWidget {
  const DesktopPairingCard({
    super.key,
    required this.pairing,
    required this.showCode,
    required this.valid,
    required this.secondsLeft,
    required this.qrData,
    required this.endpoint,
    required this.address,
    required this.addresses,
    required this.status,
    required this.onAddress,
    required this.onNewCode,
    required this.onRemove,
    required this.onClose,
    this.error,
    this.browser = false,
    this.browserControls,
    this.fallbackEndpoint,
    this.advancedControls,
  });

  final HostPairing pairing;
  final bool showCode, valid;
  final bool browser;
  final Widget? browserControls;
  final Widget? advancedControls;
  final int secondsLeft;
  final String qrData, endpoint, status;
  final String? address, error, fallbackEndpoint;
  final List<String> addresses;
  final ValueChanged<String> onAddress;
  final VoidCallback onNewCode, onClose;
  final ValueChanged<PairedDevice> onRemove;

  ButtonStyle get _buttonStyle => TextButton.styleFrom(
    minimumSize: const Size(0, 34),
    padding: const EdgeInsets.symmetric(horizontal: 12),
    side: const BorderSide(color: Palette.line),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
    child: Focus(
      autofocus: true,
      child: Center(
        child: Dialog(
          key: const ValueKey('desktop-pairing-dialog'),
          backgroundColor: Palette.surf,
          surfaceTintColor: Colors.transparent,
          clipBehavior: Clip.antiAlias,
          insetPadding: const EdgeInsets.all(24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Palette.line),
          ),
          child: ConstrainedBox(
            key: const ValueKey('desktop-pairing-card'),
            constraints: const BoxConstraints(maxWidth: 820, maxHeight: 720),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 12, 12),
                  child: Row(
                    children: [
                      const Icon(Icons.devices, color: Palette.amber, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          showCode
                              ? tr('Client koppeln…')
                              : tr('Gekoppelte Geräte…'),
                          style: ts(20, weight: 600),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('desktop-pairing-close'),
                        style: _buttonStyle,
                        onPressed: onClose,
                        icon: const Icon(Icons.close, size: 18),
                        label: Text(tr('Schließen')),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ?browserControls,
                        Text(status, style: ts(12, color: Palette.muted)),
                        if (error != null) ...[
                          const SizedBox(height: 8),
                          Text(error!, style: ts(13, color: Palette.red)),
                        ],
                        if (showCode) ...[
                          const SizedBox(height: 20),
                          LayoutBuilder(
                            builder: (context, box) {
                              final details = _codeDetails();
                              final qr = valid && address != null
                                  ? Container(
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: QrImageView(
                                        key: const ValueKey(
                                          'desktop-pairing-qr',
                                        ),
                                        data: qrData,
                                        size: 210,
                                        backgroundColor: Colors.white,
                                      ),
                                    )
                                  : null;
                              if (box.maxWidth < 580) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (qr != null) ...[
                                      Center(child: qr),
                                      const SizedBox(height: 20),
                                    ],
                                    details,
                                  ],
                                );
                              }
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (qr != null) ...[
                                    qr,
                                    const SizedBox(width: 28),
                                  ],
                                  Expanded(child: details),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 16),
                          if (!browser)
                            Text(
                              tr(
                                'Stufe 1 überträgt im lokalen Netzwerk ohne Verschlüsselung.',
                              ),
                              style: ts(11, color: Palette.muted),
                            ),
                        ],
                        const SizedBox(height: 24),
                        Text(
                          tr('Gekoppelte Geräte…'),
                          style: ts(14, weight: 600),
                        ),
                        const SizedBox(height: 10),
                        if (pairing.externalDevices.isEmpty)
                          Text(
                            tr('Keine gekoppelten Geräte'),
                            style: ts(12, color: Palette.muted),
                          ),
                        for (final device in pairing.externalDevices)
                          Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            decoration: BoxDecoration(
                              color: Palette.surf2,
                              border: Border.all(color: Palette.line),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: ListTile(
                              leading: Icon(
                                device.browser
                                    ? Icons.language
                                    : Icons.smartphone,
                                size: 20,
                              ),
                              title: Text(device.name, style: ts(13)),
                              trailing: TextButton.icon(
                                style: _buttonStyle,
                                key: ValueKey(
                                  'desktop-pairing-remove-${device.id}',
                                ),
                                onPressed: () => onRemove(device),
                                icon: const Icon(Icons.link_off, size: 16),
                                label: Text(tr('Entfernen')),
                              ),
                            ),
                          ),
                        ?advancedControls,
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _codeDetails() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (addresses.length > 1) ...[
        DesktopDropdown<String>(
          key: const ValueKey('desktop-pairing-address'),
          value: address,
          items: [for (final a in addresses) DesktopChoiceItem(a, a)],
          onChanged: onAddress,
        ),
        const SizedBox(height: 8),
      ],
      if (browser) ...[
        if (endpoint.isNotEmpty)
          BrowserPairingAddresses(
            link: endpoint,
            nameLink: fallbackEndpoint,
            desktop: true,
          ),
      ] else
        SelectableText(
          endpoint,
          key: const ValueKey('desktop-pairing-endpoint'),
          style: ts(12, color: Palette.muted),
        ),
      const SizedBox(height: 12),
      if (valid) ...[
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: SelectableText(
            browser ? pairing.browserShortCode! : pairing.code!,
            key: const ValueKey('desktop-pairing-code'),
            style: dts(40, weight: 600, spacing: 8),
          ),
        ),
        const SizedBox(height: 8),
        Text(tr('Warte auf Gerät …'), style: ts(14, color: Palette.amber)),
        const SizedBox(height: 4),
        Text(
          trf('Noch {n} Sekunden gültig', {'n': secondsLeft}),
          style: ts(12, color: Palette.muted),
        ),
      ] else
        Text(
          tr('Code abgelaufen oder verwendet'),
          style: ts(14, color: Palette.muted),
        ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const ValueKey('desktop-pairing-new-code'),
          style: _buttonStyle,
          onPressed: onNewCode,
          icon: const Icon(Icons.refresh, size: 16),
          label: Text(tr('Neuer Code')),
        ),
      ),
    ],
  );
}
