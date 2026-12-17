import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_host/browser_mdns.dart';
import 'package:adi2_host/lan_address.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mdns_socket_fake.dart';

void main() {
  final addresses = [
    InternetAddress('192.168.1.23'),
    InternetAddress('10.0.0.2'),
  ];

  test('responder binds, probes, answers and closes its socket', () async {
    final socket = FakeMdnsSocket();
    final mdns = BrowserMdns(
      socketFactory: () async => socket,
      interfaceLister: () async => [FakeMdnsInterface(addresses)],
    );
    addTearDown(mdns.stop);
    expect(await mdns.start(addresses), 'adi2-host.local');
    expect(socket.multicastHops, 255);
    expect(socket.joined, hasLength(1));
    expect(
      socket.sent.where((p) => !MdnsPacket.parse(p).response),
      hasLength(3),
    );
    expect(socket.closed, isFalse);
    socket.incoming.add(
      Datagram(
        mdnsPacket('adi2-host.local', [], probe: true),
        InternetAddress('192.168.1.99'),
        5353,
      ),
    );
    final before = socket.sent.length;
    socket.events.add(RawSocketEvent.read);
    await Future<void>.delayed(Duration.zero);
    expect(socket.sent.length, before + 1);
    expect(MdnsPacket.parse(socket.sent.last).response, isTrue);
    await mdns.stop();
    expect(socket.closed, isTrue);
    expect(mdns.name, isNull);
    expect(
      MdnsPacket.parse(socket.sent.last).records.every((r) => r.ttl == 0),
      isTrue,
    );
  });

  test('multicast setup failure closes socket and retains the cause', () async {
    final socket = FakeMdnsSocket()
      ..joinError = const SocketException('multicast unavailable');
    final mdns = BrowserMdns(
      socketFactory: () async => socket,
      interfaceLister: () async => [FakeMdnsInterface(addresses)],
    );
    await expectLater(mdns.start(addresses), throwsA(same(socket.joinError)));
    expect(socket.closed, isTrue);
    expect(mdns.name, isNull);
  });

  test(
    'asynchronous socket failure reports cause and closes responder',
    () async {
      final socket = FakeMdnsSocket();
      final mdns = BrowserMdns(
        socketFactory: () async => socket,
        interfaceLister: () async => [FakeMdnsInterface(addresses)],
      );
      addTearDown(mdns.stop);
      var failures = 0;
      mdns.onFailure = () => failures++;
      await mdns.start(addresses);
      const error = SocketException('network down');
      socket.events.addError(error);
      await Future<void>.delayed(Duration.zero);
      expect(mdns.failure, same(error));
      expect(failures, 1);
      expect(socket.closed, isTrue);
      expect(mdns.name, isNull);
    },
  );

  test('mDNS records contain only the shared LAN selection in route order', () {
    final selected = rankLanAddresses([
      ('bridge100', '192.168.64.1'),
      ('vnic0', '10.211.55.1'),
      ('en0', '192.168.1.5'),
      ('en1', '10.20.0.4'),
      ('en2', '169.254.1.2'),
      ('utun0', '10.5.0.1'),
    ], defaultInterface: 'en1').map(InternetAddress.new).toList();
    final query = MdnsPacket.parse(
      mdnsPacket('adi2-host.local', [], probe: true),
    );
    final answer = MdnsPacket.parse(
      mdnsAnswer(query, 'adi2-host.local', selected)!,
    );
    expect(
      answer.records
          .where((r) => r.type == 1)
          .map((r) => InternetAddress.fromRawAddress(r.data).address),
      ['10.20.0.4', '192.168.1.5'],
    );
  });

  test(
    'A question gets all LAN A records, unrelated questions get no answer',
    () {
      final query = mdnsPacket('adi2-host.local', [], probe: true);
      ByteData.sublistView(query).setUint16(query.length - 4, 1);
      final parsed = MdnsPacket.parse(query);
      expect(parsed.questions.single.type, 1);
      final answer = MdnsPacket.parse(
        mdnsAnswer(parsed, 'adi2-host.local', addresses)!,
      );
      expect(answer.response, isTrue);
      expect(answer.flags, 0x8400);
      expect(
        answer.records
            .where((r) => r.type == 1)
            .map((r) => InternetAddress.fromRawAddress(r.data).address),
        ['192.168.1.23', '10.0.0.2'],
      );
      expect(
        answer.records
            .where((r) => r.type == 1)
            .every(
              (r) =>
                  r.name == 'adi2-host.local' &&
                  r.type == 1 &&
                  r.dnsClass == 0x8001 &&
                  r.ttl == 120,
            ),
        isTrue,
      );
      expect(mdnsAnswer(parsed, 'other.local', addresses), isNull);
      expect(mdnsAnswer(answer, 'adi2-host.local', addresses), isNull);
      final goodbye = MdnsPacket.parse(
        mdnsPacket('adi2-host.local', addresses, ttl: 0),
      );
      expect(goodbye.records.every((r) => r.ttl == 0), isTrue);
      expect(mdnsConflicts(goodbye, 'adi2-host.local', []), isFalse);
    },
  );

  test('Round 49 AAAA gets NSEC with self name and only the A bit', () {
    for (final legacy in [false, true]) {
      final query = mdnsPacket('adi2-host.local', [], probe: true, id: 4321);
      ByteData.sublistView(query).setUint16(query.length - 4, 28);
      final packet = MdnsPacket.parse(query);
      final bytes = mdnsAnswer(
        packet,
        'adi2-host.local',
        addresses,
        legacy: legacy,
      )!;
      final header = ByteData.sublistView(bytes);
      expect(header.getUint16(6), 1); // NSEC directly in Answer section.
      expect(header.getUint16(8), 0);
      expect(header.getUint16(10), 0);
      final reply = MdnsPacket.parse(bytes);
      expect(reply.flags, 0x8400); // Authoritative NOERROR, no NXDOMAIN.
      expect(reply.id, legacy ? 4321 : 0);
      expect(reply.questions.length, legacy ? 1 : 0);
      final record = reply.records.single;
      expect(record.name, 'adi2-host.local');
      expect(record.type, 47);
      expect(record.dnsClass, legacy ? 1 : 0x8001);
      expect(record.ttl, legacy ? 10 : 120);
      expect(record.data, [
        9,
        ...'adi2-host'.codeUnits,
        5,
        ...'local'.codeUnits,
        0,
        0,
        1,
        0x40,
      ]);
      expect(mdnsAnswer(packet, 'other.local', addresses), isNull);
      expect(mdnsAnswer(reply, 'adi2-host.local', addresses), isNull);
    }
  });

  test('Round 49 A answers and announcements include additional NSEC; probes do not', () {
    final query = mdnsPacket('adi2-host.local', [], probe: true);
    ByteData.sublistView(query).setUint16(query.length - 4, 1);
    final packets = [
      mdnsAnswer(MdnsPacket.parse(query), 'adi2-host.local', addresses)!,
      mdnsPacket('adi2-host.local', addresses),
      mdnsPacket('adi2-host.local', addresses, ttl: 0),
    ];
    for (final bytes in packets) {
      expect(ByteData.sublistView(bytes).getUint16(6), addresses.length);
      expect(ByteData.sublistView(bytes).getUint16(10), 1);
      final records = MdnsPacket.parse(bytes).records;
      expect(records.map((r) => r.type), [1, 1, 47]);
      expect(records.last.data.last, 0x40);
      expect(
        mdnsConflicts(MdnsPacket.parse(bytes), 'adi2-host.local', addresses),
        isFalse,
      );
    }
    expect(
      MdnsPacket.parse(mdnsPacket('adi2-host.local', addresses, probe: true))
          .records
          .every((r) => r.type == 1),
      isTrue,
    );
  });

  test('Probe collision advances to next available name', () async {
    final attempted = <String>[];
    final name = await selectBrowserMdnsName((name) async {
      attempted.add(name);
      final packet = MdnsPacket.parse(
        mdnsPacket(
          name,
          name == 'adi2-host.local'
              ? [InternetAddress('192.168.1.99')]
              : addresses,
        ),
      );
      return !mdnsConflicts(packet, name, addresses);
    });
    expect(attempted, ['adi2-host.local', 'adi2-host-2.local']);
    expect(name, 'adi2-host-2.local');
    expect(browserConflictName(3), 'adi2-host-3.local');
    final probe = MdnsPacket.parse(mdnsPacket(name, addresses, probe: true));
    expect(probe.response, isFalse);
    expect(probe.questions.single.type, 255);
    expect(mdnsConflicts(probe, name, []), isTrue);
  });

  test(
    'Compressed names are decoded, pointer loops and truncation rejected',
    () {
      final query = mdnsPacket('adi2-host.local', [], probe: true);
      final compressed = Uint8List.fromList([
        ...query,
        0xc0,
        0x0c,
        0,
        1,
        0x80,
        1,
        0,
        0,
        0,
        120,
        0,
        4,
        192,
        168,
        1,
        23,
      ]);
      ByteData.sublistView(compressed).setUint16(6, 1);
      expect(
        MdnsPacket.parse(compressed).records.single.name,
        'adi2-host.local',
      );
      final loop = Uint8List.fromList([
        ...query.sublist(0, 12),
        0xc0,
        0x0c,
        0,
        1,
        0,
        1,
      ]);
      expect(() => MdnsPacket.parse(loop), throwsFormatException);
      expect(() => MdnsPacket.parse(Uint8List(3)), throwsRangeError);
    },
  );
}
