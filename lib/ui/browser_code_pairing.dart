import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../host/browser_endpoint.dart';
import '../host/host_protocol.dart';
import '../l10n/l10n.dart';

/// Same-origin code entry; the caller uses the same save/connect path as links.
class BrowserCodePairing extends StatefulWidget {
  const BrowserCodePairing({super.key, required this.onPair, this.location});
  final Future<void> Function(HostEndpoint host, String code) onPair;
  final Uri? location;

  @override
  State<BrowserCodePairing> createState() => _BrowserCodePairingState();
}

class _BrowserCodePairingState extends State<BrowserCodePairing> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    if (_busy) return;
    final code = _code.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = tr('Sechsstelligen Kopplungscode eingeben'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onPair(
        browserHostEndpoint(widget.location ?? Uri.base),
        code,
      );
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error.toString().contains('not_paired')
              ? tr('Kopplungscode falsch, abgelaufen oder bereits verwendet')
              : error.toString().contains(
                  tr('Kopplung konnte nicht gespeichert werden'),
                )
              ? tr('Kopplung konnte nicht gespeichert werden')
              : tr('Host nicht erreichbar'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(tr('Code aus dem Host eingeben oder QR-Code scannen')),
      TextField(
        key: const ValueKey('browser-pairing-code'),
        controller: _code,
        enabled: !_busy,
        maxLength: 6,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: tr('Kopplungscode')),
        onSubmitted: (_) => _pair(),
      ),
      FilledButton(
        key: const ValueKey('browser-pairing-submit'),
        onPressed: _busy ? null : _pair,
        child: Text(tr('Koppeln und verbinden')),
      ),
      if (_busy) const LinearProgressIndicator(),
      if (_error != null)
        Text(
          _error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
    ],
  );
}
