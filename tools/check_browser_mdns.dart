// Pure Dart packet/link checks; no sockets or Flutter engine needed.
import 'dart:io';
import 'dart:typed_data';

// Host is a separate package; this CLI runs with the root package config.
// ignore: avoid_relative_lib_imports
import '../host/lib/browser_access.dart';
// ignore: avoid_relative_lib_imports
import '../host/lib/browser_mdns.dart';

void main() {
  var checks = 0;
  void check(bool valid, String label) {
    checks++;
    if (!valid) throw StateError(label);
  }

  const name = 'adi2-host.local';
  final addresses = [
    InternetAddress('192.168.1.23'),
    InternetAddress('10.0.0.2'),
  ];
  final expectedNsec = [
    9,
    ...'adi2-host'.codeUnits,
    5,
    ...'local'.codeUnits,
    0,
    0,
    1,
    0x40,
  ];
  for (final type in [1, 28, 255]) {
    for (final legacy in [false, true]) {
      final query = mdnsPacket(name, [], probe: true, id: 4321);
      ByteData.sublistView(query).setUint16(query.length - 4, type);
      final packet = MdnsPacket.parse(query);
      final bytes = mdnsAnswer(packet, name, addresses, legacy: legacy)!;
      final header = ByteData.sublistView(bytes);
      final answer = MdnsPacket.parse(bytes);
      check(answer.flags == 0x8400, 'Authoritative NOERROR');
      check(answer.id == (legacy ? 4321 : 0), 'Response ID');
      check(answer.questions.length == (legacy ? 1 : 0), 'Question section');
      check(header.getUint16(6) == (type == 28 ? 1 : 2), 'Answer count');
      check(header.getUint16(10) == (type == 28 ? 0 : 1), 'Additional count');
      final nsec = answer.records.singleWhere((r) => r.type == 47);
      check(
        nsec.name == name && nsec.ttl == (legacy ? 10 : 120),
        'NSEC owner and TTL',
      );
      check(nsec.dnsClass == (legacy ? 1 : 0x8001), 'NSEC cache flush');
      check(
        nsec.data.toString() == expectedNsec.toString(),
        'NSEC self name, bitmap A only',
      );
      check(
        answer.records.where((r) => r.type == 1).length == (type == 28 ? 0 : 2),
        'AAAA negative / A positive',
      );
      check(
        mdnsAnswer(packet, 'other.local', addresses) == null,
        'No unrelated response',
      );
      check(
        mdnsAnswer(answer, name, addresses) == null,
        'No answer to response',
      );
      check(!mdnsConflicts(answer, name, addresses), 'NSEC does not conflict');
    }
  }
  for (final ttl in [0, 120]) {
    final announcement = MdnsPacket.parse(
      mdnsPacket(name, addresses, ttl: ttl),
    );
    check(announcement.records.length == 3, 'A + NSEC announcement');
    check(
      announcement.records.every((r) => r.ttl == ttl),
      'Announcement / goodbye TTL',
    );
  }
  final probe = MdnsPacket.parse(mdnsPacket(name, addresses, probe: true));
  check(probe.records.every((r) => r.type == 1), 'Probes contain no NSEC');
  for (final port in [80, 47322]) {
    for (final ip in ['192.168.10.5', '10.4.0.2']) {
      final links = browserPairingLinks(
        address: ip,
        hostname: name,
        port: port,
        token: 'same-token',
      );
      final suffix = port == 80 ? '' : ':$port';
      check(
        links.primary == 'http://$ip$suffix/#pair=same-token',
        'Primary IP, port and token',
      );
      check(
        links.name == 'http://$name$suffix/#pair=same-token',
        'Secondary name',
      );
    }
  }
  stdout.writeln(
    'OK: $checks checks (A/AAAA/ANY, NSEC bitmap, legacy DNS, announcements, goodbye, IP/name links).',
  );
}
