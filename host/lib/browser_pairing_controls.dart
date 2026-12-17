import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Both host views display only the authority; the token stays in QR/copy data.
class BrowserPairingAddresses extends StatelessWidget {
  const BrowserPairingAddresses({
    super.key,
    required this.link,
    this.nameLink,
    this.desktop = false,
  });

  final String link;
  final String? nameLink;
  final bool desktop;

  String _shortAddress(String link) {
    final uri = Uri.parse(link);
    return uri.port == 80 ? uri.host : '${uri.host}:${uri.port}';
  }

  Widget _copy(String link, String label) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: () => Clipboard.setData(ClipboardData(text: link)),
      icon: const Icon(Icons.copy, size: 16),
      label: Text(tr(label), style: desktop ? dts(12) : null),
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SelectableText(
        _shortAddress(link),
        key: ValueKey('${desktop ? 'desktop' : 'legacy'}-pairing-endpoint'),
        style: desktop
            ? dts(26, weight: 600)
            : const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
      ),
      if (nameLink != null) ...[
        const SizedBox(height: 4),
        SelectableText(
          _shortAddress(nameLink!),
          key: ValueKey('${desktop ? 'desktop' : 'legacy'}-pairing-fallback'),
          style: desktop ? dts(20) : const TextStyle(fontSize: 22),
        ),
      ],
      const SizedBox(height: 8),
      Text(
        tr('Im Browser öffnen und Code eingeben'),
        style: desktop ? dts(14) : null,
      ),
      _copy(link, 'Link kopieren'),
      if (nameLink != null) _copy(nameLink!, 'Name-Link kopieren'),
    ],
  );
}

/// Choosing Browser is also the explicit opt-in to LAN browser access.
/// Returning to App leaves existing browser connections and credentials active.
class BrowserPairingSelector extends StatelessWidget {
  const BrowserPairingSelector({
    super.key,
    required this.browser,
    required this.busy,
    required this.enabled,
    required this.enable,
    required this.onSelected,
    this.textStyle,
  });

  final bool browser, busy;
  final bool Function() enabled;
  final Future<void> Function() enable;
  final ValueChanged<bool> onSelected;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) => SegmentedButton<bool>(
    segments: [
      ButtonSegment(value: false, label: Text(tr('App'), style: textStyle)),
      ButtonSegment(value: true, label: Text(tr('Browser'), style: textStyle)),
    ],
    selected: {browser},
    onSelectionChanged: busy
        ? null
        : (selection) async {
            final next = selection.single;
            if (next && !enabled()) {
              await enable();
              if (!context.mounted || !enabled()) return;
            }
            if (context.mounted) onSelected(next);
          },
  );
}

class BrowserAdvancedSettings extends StatelessWidget {
  const BrowserAdvancedSettings({
    super.key,
    required this.enabled,
    required this.secure,
    required this.busy,
    required this.onEnabled,
    required this.onSecure,
    this.textStyle,
  });

  final bool enabled, secure, busy;
  final ValueChanged<bool> onEnabled, onSecure;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    key: const ValueKey('browser-advanced'),
    title: Text(tr('Erweitert'), style: textStyle),
    children: [
      SwitchListTile(
        title: Text(tr('Browser-Zugang'), style: textStyle),
        value: enabled,
        onChanged: busy ? null : onEnabled,
      ),
      SwitchListTile(
        title: Text(
          tr('HTTPS verwenden (selbstsigniertes Zertifikat)'),
          style: textStyle,
        ),
        value: secure,
        onChanged: busy || !enabled ? null : onSecure,
      ),
    ],
  );
}
