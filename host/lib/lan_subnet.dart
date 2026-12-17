import 'dart:convert';
import 'dart:io';

int _ipv4(InternetAddress address) =>
    address.rawAddress.fold(0, (value, byte) => (value << 8) | byte);

class LanSubnet {
  LanSubnet(this.address, this.prefix) {
    if (address.type != InternetAddressType.IPv4 || prefix < 1 || prefix > 32) {
      throw ArgumentError('Invalid LAN subnet');
    }
  }
  final InternetAddress address;
  final int prefix;
  bool contains(InternetAddress remote) =>
      remote.type == InternetAddressType.IPv4 &&
      (_ipv4(remote) >> (32 - prefix)) == (_ipv4(address) >> (32 - prefix));
}

/// Dart exposes interface addresses but no netmasks. Read the OS interface
/// table, never infer a /8 or /16 from an RFC1918 address. Missing masks fail
/// closed to the interface's own address (/32).
Future<List<LanSubnet>> browserSubnets(List<InternetAddress> addresses) async {
  final prefixes = <String, int>{};
  try {
    if (Platform.isMacOS) {
      final result = await Process.run('/sbin/ifconfig', ['-a']);
      for (final m in RegExp(
        r'inet (\d+\.\d+\.\d+\.\d+) netmask 0x([0-9a-f]+)',
      ).allMatches('${result.stdout}')) {
        final mask = int.parse(
          m[2]!,
          radix: 16,
        ).toRadixString(2).padLeft(32, '0');
        if (RegExp(r'^1+0*$').hasMatch(mask)) {
          prefixes[m[1]!] = !mask.contains('0') ? 32 : mask.indexOf('0');
        }
      }
    } else {
      final result = Platform.isWindows
          ? await Process.run('powershell.exe', [
              '-NoProfile',
              '-NonInteractive',
              '-Command',
              'Get-NetIPAddress -AddressFamily IPv4 | Select-Object IPAddress,PrefixLength | ConvertTo-Json -Compress',
            ])
          : await Process.run('ip', ['-j', '-4', 'address', 'show']);
      final decoded = jsonDecode('${result.stdout}');
      final rows = decoded is List ? decoded : [decoded];
      for (final row in rows) {
        if (Platform.isWindows) {
          prefixes[row['IPAddress'] as String] = row['PrefixLength'] as int;
        } else {
          for (final info in row['addr_info'] as List) {
            prefixes[info['local'] as String] = info['prefixlen'] as int;
          }
        }
      }
    }
  } catch (_) {
    // Keep serving local requests if the OS command is unavailable.
  }
  return [for (final a in addresses) LanSubnet(a, prefixes[a.address] ?? 32)];
}

bool browserRemoteAllowed(InternetAddress remote, List<LanSubnet> subnets) =>
    remote.isLoopback || subnets.any((subnet) => subnet.contains(remote));
