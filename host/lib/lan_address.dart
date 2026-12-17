import 'dart:convert';
import 'dart:io';

/// One selection for QR/display, browser listeners/subnets and mDNS. If the
/// strict filter finds nothing, retain the previous ranked IPv4 fallback.
List<String> rankLanAddresses(
  List<(String, String)> interfaces, {
  String? defaultInterface,
}) {
  final eligible = interfaces.where((entry) => isPhysicalLan(entry)).toList();
  final ranked = eligible.isEmpty ? [...interfaces] : eligible;
  ranked.sort((a, b) {
    if (eligible.isNotEmpty && defaultInterface != null) {
      final preferred = (a.$1 == defaultInterface ? 0 : 1).compareTo(
        b.$1 == defaultInterface ? 0 : 1,
      );
      if (preferred != 0) return preferred;
    }
    return _score(a).compareTo(_score(b));
  });
  return ranked.map((entry) => entry.$2).toSet().toList();
}

final _virtual = RegExp(
  r'vpn|nordlynx|tailscale|wireguard|zerotier|hamachi|openvpn|'
  r'utun|wg\d|virtual|vethernet|hyper-v|vmware|virtualbox|vbox|docker|wsl|'
  r'loopback|parallels|bridge|vnic|vmnet|^tun|^tap|^ppp|^br-|^veth',
  caseSensitive: false,
);

bool isPhysicalLan((String, String) entry) {
  if (_virtual.hasMatch(entry.$1)) return false;
  final address = InternetAddress.tryParse(entry.$2);
  if (address == null ||
      address.type != InternetAddressType.IPv4 ||
      address.isLoopback ||
      address.isLinkLocal ||
      address.isMulticast ||
      address.rawAddress.first == 0) {
    return false;
  }
  return address.rawAddress.first < 224;
}

int _score((String, String) entry) {
  final (name, address) = entry;
  final parts = address.split('.').map(int.tryParse).toList();
  if (parts.length != 4 || parts.any((p) => p == null)) return 90;
  final a = parts[0]!, b = parts[1]!;
  final int range;
  if (a == 192 && b == 168) {
    range = 0;
  } else if (a == 172 && b >= 16 && b <= 31) {
    range = 1;
  } else if (a == 10) {
    range = 2;
  } else if (a == 100 && b >= 64 && b <= 127) {
    range = 5;
  } else if (a == 169 && b == 254) {
    range = 30;
  } else {
    range = 3;
  }
  return range + (_virtual.hasMatch(name) ? 10 : 0);
}

/// OS route tables supply interface names, never an address guessed from a
/// connection to an external service. Failure only removes the preference.
Future<String?> defaultLanInterface() async {
  try {
    final ProcessResult result;
    if (Platform.isMacOS) {
      result = await Process.run('/sbin/route', [
        '-n',
        'get',
        'default',
      ]).timeout(const Duration(seconds: 2));
    } else if (Platform.isWindows) {
      result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r"Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1 -ExpandProperty InterfaceAlias",
      ]).timeout(const Duration(seconds: 2));
    } else {
      result = await Process.run('ip', [
        '-j',
        '-4',
        'route',
        'show',
        'default',
      ]).timeout(const Duration(seconds: 2));
    }
    if (result.exitCode != 0) return null;
    return parseDefaultLanInterface(
      '${result.stdout}',
      Platform.operatingSystem,
    );
  } catch (_) {
    return null;
  }
}

String? parseDefaultLanInterface(String output, String platform) {
  if (platform == 'macos') {
    return RegExp(
      r'^\s*interface:\s*(\S+)',
      multiLine: true,
    ).firstMatch(output)?.group(1);
  }
  if (platform == 'linux') {
    final routes = (jsonDecode(output) as List).whereType<Map>().toList();
    routes.sort(
      (a, b) =>
          ((a['metric'] as num?) ?? 0).compareTo((b['metric'] as num?) ?? 0),
    );
    return routes.map((r) => r['dev']).whereType<String>().firstOrNull;
  }
  final name = output.trim();
  return name.isEmpty ? null : name;
}

Future<List<InternetAddress>> hostLanAddresses({
  List<NetworkInterface>? interfaces,
  Future<String?> Function()? defaultInterfaceQuery,
}) async {
  final entries =
      interfaces ??
      await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: true,
      );
  return [
    for (final address in rankLanAddresses(
      [
        for (final interface in entries)
          for (final address in interface.addresses)
            if (address.type == InternetAddressType.IPv4 && !address.isLoopback)
              (interface.name, address.address),
      ],
      defaultInterface: await (defaultInterfaceQuery ?? defaultLanInterface)(),
    ))
      InternetAddress(address),
  ];
}
