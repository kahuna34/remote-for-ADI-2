import 'dart:math';

import 'host_protocol.dart';
import '../l10n/l10n.dart';

class PairedDevice {
  const PairedDevice(
    this.id,
    this.name,
    this.key, {
    this.local = false,
    this.browser = false,
  });
  final bool local, browser;
  final String id, name, key;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'key': key,
    if (local) 'local': true,
    if (browser) 'browser': true,
  };
  factory PairedDevice.fromJson(Map<String, dynamic> j) => PairedDevice(
    j['id'] as String,
    j['name'] as String,
    j['key'] as String,
    local: j['local'] == true,
    browser: j['browser'] == true,
  );
}

class HostPairing {
  HostPairing({DateTime Function()? now}) : now = now ?? DateTime.now;
  final DateTime Function() now;
  final Map<String, PairedDevice> devices = {};
  String? code;
  String? browserShortCode;
  DateTime? expires;
  int _attempts = 0;
  bool browserCode = false;

  Iterable<PairedDevice> get externalDevices =>
      devices.values.where((d) => !d.local);

  /// Only the host creates this credential; QR redemption can never replace it.
  PairedDevice ensureLocal() {
    final existing = devices.values.where((d) => d.local).firstOrNull;
    if (existing != null) return existing;
    final device = PairedDevice(
      randomToken(16),
      tr('Diese Oberfläche'),
      randomToken(),
      local: true,
    );
    devices[device.id] = device;
    return device;
  }

  String issue({bool browser = false}) {
    browserCode = browser;
    code = browser
        ? randomToken()
        : Random.secure().nextInt(1000000).toString().padLeft(6, '0');
    browserShortCode = browser
        ? Random.secure().nextInt(1000000).toString().padLeft(6, '0')
        : null;
    expires = now().add(hostPairingLifetime);
    _attempts = 0;
    return code!;
  }

  PairedDevice? redeem(
    String candidate,
    String id,
    String name, {
    bool browser = false,
  }) {
    if (browser != browserCode ||
        code == null ||
        expires == null ||
        !now().isBefore(expires!)) {
      return null;
    }
    if (++_attempts > 5) {
      browserShortCode = null;
      code = null;
      return null;
    }
    if (!(secureEquals(candidate, code!) ||
            (browser &&
                browserShortCode != null &&
                secureEquals(candidate, browserShortCode!))) ||
        id.isEmpty ||
        name.length > 100 ||
        devices[id]?.local == true) {
      return null;
    }
    browserShortCode = null;
    code = null; // vor jedem asynchronen Speichern verbraucht
    final device = PairedDevice(id, name, randomToken(), browser: browser);
    devices[id] = device;
    return device;
  }

  void revoke(String id) => devices.remove(id);
}
