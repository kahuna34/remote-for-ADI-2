import 'dart:io';

import 'package:adi2_host/lan_address.dart';
import 'package:adi2_host/browser_access.dart';
import 'package:adi2_host/lan_subnet.dart';
import 'package:flutter_test/flutter_test.dart';

class _Address extends Fake implements InterfaceAddress {
  _Address(String ip) : value = InternetAddress(ip);
  final InternetAddress value;
  @override
  String get address => value.address;
  @override
  InternetAddressType get type => value.type;
  @override
  bool get isLoopback => value.isLoopback;
}

class _Interface implements NetworkInterface {
  _Interface(this.name, List<String> ips)
    : addresses = ips.map(_Address.new).toList();
  @override
  final String name;
  @override
  final List<InterfaceAddress> addresses;
  @override
  int get index => 1;
}

void main() {
  test('Physical LAN excludes VPN and link-local addresses', () {
    expect(
      rankLanAddresses([
        ('NordLynx', '10.5.0.2'),
        ('Ethernet 3', '169.254.109.224'),
        ('Tailscale', '100.123.153.42'),
        ('Ethernet', '192.168.0.8'),
        ('OpenVPN Data Channel Offload for NordVPN', '169.254.30.101'),
      ]),
      ['192.168.0.8'],
    );
  });

  test('Physical 10/8 LAN excludes WSL and VPN', () {
    expect(
      rankLanAddresses([
        ('NordLynx', '10.5.0.2'),
        ('WLAN', '10.0.0.23'),
        ('vEthernet (WSL)', '172.20.0.1'),
      ]),
      ['10.0.0.23'],
    );
  });

  test('All specified virtual interface families are excluded', () {
    const virtual = [
      'bridge100',
      'vnic0',
      'vmnet1',
      'utun3',
      'tun0',
      'tap0',
      'ppp0',
      'docker0',
      'br-abc123',
      'veth123',
      'vEthernet (Default Switch)',
      'Parallels Shared',
      'VMware Network Adapter VMnet8',
    ];
    for (final name in virtual) {
      expect(
        rankLanAddresses([
          (name, '192.168.64.1'),
          ('en0', '10.20.0.4'),
        ], defaultInterface: name),
        ['10.20.0.4'],
        reason: name,
      );
    }
  });

  test(
    'Default route outranks address ranges only among eligible interfaces',
    () {
      expect(
        rankLanAddresses([
          ('en0', '192.168.1.5'),
          ('en1', '10.20.0.4'),
          ('utun0', '10.5.0.1'),
          ('en2', '169.254.1.2'),
        ], defaultInterface: 'en1'),
        ['10.20.0.4', '192.168.1.5'],
      );
      expect(
        rankLanAddresses([
          ('en0', '192.168.1.5'),
          ('utun0', '10.5.0.1'),
        ], defaultInterface: 'utun0'),
        ['192.168.1.5'],
      );
    },
  );

  test('No physical LAN retains the previous nonempty ranked fallback', () {
    expect(
      rankLanAddresses([
        ('en2', '169.254.1.2'),
        ('NordLynx', '10.5.0.1'),
        ('vEthernet (WSL)', '172.20.0.1'),
      ]),
      ['172.20.0.1', '10.5.0.1', '169.254.1.2'],
    );
    expect(rankLanAddresses([]), isEmpty);
  });

  test(
    'Invalid, loopback, multicast and IPv6 cannot displace physical LAN',
    () {
      expect(
        rankLanAddresses([
          ('en0', '192.168.1.5'),
          ('lo0', '127.0.0.1'),
          ('en1', '224.0.0.1'),
          ('en2', '::1'),
          ('en3', '999.1.2.3'),
          ('en4', '0.0.0.0'),
        ]),
        ['192.168.1.5'],
      );
    },
  );

  test('Duplicate addresses appear once', () {
    expect(rankLanAddresses([('en0', '192.168.1.5'), ('en0', '192.168.1.5')]), [
      '192.168.1.5',
    ]);
  });

  test('Default route parsers handle macOS, Windows and Linux metrics', () {
    expect(
      parseDefaultLanInterface('gateway: 10.1.1.1\n interface: en7\n', 'macos'),
      'en7',
    );
    expect(parseDefaultLanInterface('Ethernet 2\r\n', 'windows'), 'Ethernet 2');
    expect(
      parseDefaultLanInterface(
        '[{"dev":"eth0","metric":600},{"dev":"wlan0","metric":100}]',
        'linux',
      ),
      'wlan0',
    );
    expect(parseDefaultLanInterface('[]', 'linux'), isNull);
    expect(parseDefaultLanInterface('no route', 'macos'), isNull);
    expect(parseDefaultLanInterface(' ', 'windows'), isNull);
  });

  test(
    'Shared OS interface selection preserves default route and fallback',
    () async {
      final selected = await hostLanAddresses(
        interfaces: [
          _Interface('bridge100', ['192.168.64.1']),
          _Interface('en0', ['192.168.1.5', '::1']),
          _Interface('en1', ['10.20.0.4', '169.254.1.2']),
          _Interface('lo0', ['127.0.0.1']),
        ],
        defaultInterfaceQuery: () async => 'en1',
      );
      expect(selected.map((a) => a.address), ['10.20.0.4', '192.168.1.5']);
      final fallback = await hostLanAddresses(
        interfaces: [
          _Interface('bridge100', ['192.168.64.1']),
        ],
        defaultInterfaceQuery: () async => null,
      );
      expect(fallback.map((a) => a.address), ['192.168.64.1']);
    },
  );

  test('Selected address list also constrains listener subnets', () {
    final selected = rankLanAddresses([
      ('en0', '10.20.0.4'),
      ('bridge100', '192.168.64.1'),
      ('en1', '169.254.1.2'),
    ]);
    final subnets = [
      for (final ip in selected) LanSubnet(InternetAddress(ip), 24),
    ];
    expect(
      browserRemoteAllowed(InternetAddress('10.20.0.99'), subnets),
      isTrue,
    );
    expect(
      browserRemoteAllowed(InternetAddress('192.168.64.99'), subnets),
      isFalse,
    );
    expect(
      browserRemoteAllowed(InternetAddress('169.254.1.99'), subnets),
      isFalse,
    );
    expect(isLanAddress(InternetAddress('169.254.1.2')), isFalse);
  });
}
