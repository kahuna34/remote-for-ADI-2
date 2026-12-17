import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'lan_address.dart';

String browserConflictName(int number) =>
    'adi2-host${number == 1 ? '' : '-$number'}.local';

Future<String> selectBrowserMdnsName(
  Future<bool> Function(String) available,
) async {
  for (var number = 1; number <= 100; number++) {
    final name = browserConflictName(number);
    if (await available(name)) return name;
  }
  throw StateError('No free mDNS name');
}

Uint8List? mdnsAnswer(
  MdnsPacket packet,
  String name,
  List<InternetAddress> addresses, {
  bool legacy = false,
}) {
  if (packet.response ||
      !packet.questions.any(
        (q) =>
            q.name == name &&
            (q.type == 1 || q.type == 28 || q.type == 255) &&
            (q.dnsClass & 0x7fff) == 1,
      )) {
    return null;
  }
  return mdnsPacket(
    name,
    addresses,
    id: legacy ? packet.id : 0,
    questions: legacy ? packet.questions : const [],
    ttl: legacy ? 10 : 120,
    cacheFlush: !legacy,
    nsecOnly: !packet.questions.any(
      (q) =>
          q.name == name &&
          (q.type == 1 || q.type == 255) &&
          (q.dnsClass & 0x7fff) == 1,
    ),
  );
}

class MdnsQuestion {
  MdnsQuestion(this.name, this.type, this.dnsClass);
  final String name;
  final int type, dnsClass;
}

class MdnsRecord extends MdnsQuestion {
  MdnsRecord(super.name, super.type, super.dnsClass, this.ttl, this.data);
  final int ttl;
  final Uint8List data;
}

/// Bounded DNS decoder, including compression pointers used by OS responders.
class MdnsPacket {
  MdnsPacket(this.id, this.flags, this.questions, this.records);
  final int id, flags;
  final List<MdnsQuestion> questions;
  final List<MdnsRecord> records;
  bool get response => flags & 0x8000 != 0;

  static MdnsPacket parse(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    var offset = 0;
    int u16() {
      final n = data.getUint16(offset);
      offset += 2;
      return n;
    }

    String name() {
      var cursor = offset;
      var jumped = false;
      final labels = <String>[];
      final visited = <int>{};
      while (true) {
        if (!visited.add(cursor) || visited.length > 128) {
          throw const FormatException('DNS pointer loop');
        }
        final size = bytes[cursor++];
        if (size == 0) {
          if (!jumped) offset = cursor;
          break;
        }
        if (size & 0xc0 == 0xc0) {
          final pointer = ((size & 63) << 8) | bytes[cursor++];
          if (!jumped) offset = cursor;
          jumped = true;
          cursor = pointer;
        } else {
          if (size > 63) throw const FormatException('Invalid DNS label');
          labels.add(
            String.fromCharCodes(bytes.sublist(cursor, cursor + size)),
          );
          cursor += size;
        }
      }
      return labels.join('.').toLowerCase();
    }

    final id = u16(), flags = u16(), questions = u16();
    final records = u16() + u16() + u16();
    if (questions + records > 256) throw const FormatException('DNS too large');
    final qs = <MdnsQuestion>[];
    for (var i = 0; i < questions; i++) {
      qs.add(MdnsQuestion(name(), u16(), u16()));
    }
    final rs = <MdnsRecord>[];
    for (var i = 0; i < records; i++) {
      final label = name(), type = u16(), dnsClass = u16();
      final ttl = data.getUint32(offset);
      offset += 4;
      final length = u16();
      rs.add(
        MdnsRecord(
          label,
          type,
          dnsClass,
          ttl,
          Uint8List.fromList(bytes.sublist(offset, offset + length)),
        ),
      );
      offset += length;
    }
    return MdnsPacket(id, flags, qs, rs);
  }
}

Uint8List mdnsPacket(
  String name,
  List<InternetAddress> addresses, {
  bool probe = false,
  int ttl = 120,
  int id = 0,
  List<MdnsQuestion> questions = const [],
  bool cacheFlush = true,
  bool nsecOnly = false,
}) {
  // RFC 6762 section 6.1: we own this name (ANY probes), but only have A.
  // AAAA gets NSEC directly; A/ANY and announcements carry it as additional.
  final nsec = !probe && addresses.isNotEmpty;
  final answerAddresses = nsecOnly ? <InternetAddress>[] : addresses;
  final out = BytesBuilder();
  void u16(int n) => out.add([(n >> 8) & 255, n & 255]);
  void u32(int n) =>
      out.add([(n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255]);
  void label([String? value]) {
    for (final part in (value ?? name).split('.')) {
      out.addByte(part.length);
      out.add(part.codeUnits);
    }
    out.addByte(0);
  }

  u16(id);
  u16(probe ? 0 : 0x8400);
  u16(probe ? 1 : questions.length);
  u16(
    probe
        ? 0
        : nsecOnly
        ? (nsec ? 1 : 0)
        : addresses.length,
  );
  u16(probe ? addresses.length : 0);
  u16(nsec && !nsecOnly ? 1 : 0);
  if (probe) {
    label();
    u16(255);
    u16(1);
  } else {
    for (final question in questions) {
      label(question.name);
      u16(question.type);
      u16(question.dnsClass & 0x7fff);
    }
  }
  for (final address in answerAddresses) {
    label();
    u16(1);
    u16(probe || !cacheFlush ? 1 : 0x8001);
    u32(ttl);
    u16(4);
    out.add(address.rawAddress);
  }
  if (nsec) {
    label();
    u16(47); // NSEC
    u16(cacheFlush ? 0x8001 : 1);
    u32(ttl);
    // Uncompressed next-domain name equals the owner; window 0, A bit only.
    u16(name.length + 2 + 3);
    label();
    out.add([0, 1, 0x40]);
  }
  return out.takeBytes();
}

bool mdnsConflicts(MdnsPacket packet, String name, List<InternetAddress> own) =>
    packet.records.any(
      (r) =>
          r.name == name &&
          r.ttl > 0 &&
          (r.dnsClass & 0x7fff) == 1 &&
          (r.type == 28 ||
              (r.type == 1 &&
                  r.data.length == 4 &&
                  !own.any(
                    (a) =>
                        a.address ==
                        InternetAddress.fromRawAddress(r.data).address,
                  ))),
    );

/// IPv4 responder sharing UDP 5353 with the OS (RFC 6762 sections 8, 15).
class BrowserMdns {
  BrowserMdns({
    Future<RawDatagramSocket> Function()? socketFactory,
    Future<List<NetworkInterface>> Function()? interfaceLister,
  }) : _socketFactory = socketFactory ?? _bindSocket,
       _interfaceLister = interfaceLister ?? _listInterfaces;

  static Future<RawDatagramSocket> _bindSocket() => RawDatagramSocket.bind(
    InternetAddress.anyIPv4,
    5353,
    reuseAddress: true,
    reusePort: true,
  );

  static Future<List<NetworkInterface>> _listInterfaces() =>
      NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: true,
      );

  final Future<RawDatagramSocket> Function() _socketFactory;
  final Future<List<NetworkInterface>> Function() _interfaceLister;
  RawDatagramSocket? _socket;
  List<NetworkInterface> _interfaces = [];
  List<InternetAddress> _addresses = [];
  String? name;
  String? _candidate;
  bool _conflict = false;
  Timer? _refresh;
  Timer? _announceAgain;
  void Function()? onFailure;
  Object? failure;
  final _group = InternetAddress('224.0.0.251');

  void _multicast(Uint8List bytes) {
    for (final interface in _interfaces) {
      final address = interface.addresses.firstWhere(
        (a) => _addresses.any((b) => b.address == a.address),
      );
      _socket!.setRawOption(
        RawSocketOption(
          RawSocketOption.levelIPv4,
          RawSocketOption.IPv4MulticastInterface,
          address.rawAddress,
        ),
      );
      _socket!.send(bytes, _group, 5353);
    }
  }

  Future<String> start(List<InternetAddress> addresses) async {
    failure = null;
    final interfaces = await _interfaceLister();
    // HTTP already selected these addresses. Do not select again against a
    // potentially changed route table during startup.
    _addresses = addresses
        .where(
          (a) => interfaces.any(
            (i) => i.addresses.any((b) => a.address == b.address),
          ),
        )
        .toList();
    final hasPhysical = interfaces.any(
      (i) => i.addresses.any(
        (a) =>
            _addresses.any((b) => a.address == b.address) &&
            isPhysicalLan((i.name, a.address)),
      ),
    );
    _interfaces = interfaces
        .where(
          (i) => i.addresses.any(
            (a) =>
                _addresses.any((b) => a.address == b.address) &&
                (!hasPhysical || isPhysicalLan((i.name, a.address))),
          ),
        )
        .toList();
    if (_interfaces.isEmpty) throw StateError('No mDNS LAN interface');
    try {
      final socket = _socket = await _socketFactory();
      socket.multicastHops = 255;
      for (final interface in _interfaces) {
        socket.joinMulticast(_group, interface);
      }
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          Datagram? datagram;
          while (_socket == socket && (datagram = socket.receive()) != null) {
            try {
              _receive(datagram!);
            } on FormatException {
              /* malformed DNS */
            } on RangeError {
              /* truncated DNS */
            } on SocketException catch (error) {
              _failed(error);
              return;
            }
          }
        },
        onError: (Object error) => _failed(error),
        onDone: () => _failed(StateError('mDNS socket closed')),
      );
      final selected = await selectBrowserMdnsName((candidate) async {
        _candidate = candidate;
        _conflict = false;
        await Future<void>.delayed(
          Duration(milliseconds: Random().nextInt(251)),
        );
        for (var probe = 0; probe < 3 && !_conflict; probe++) {
          if (_socket == null) throw StateError('mDNS closed');
          _multicast(mdnsPacket(_candidate!, _addresses, probe: true));
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        return !_conflict;
      });
      if (_socket == null) throw StateError('mDNS closed');
      name = selected;
      _multicast(mdnsPacket(name!, _addresses));
      _refresh = Timer.periodic(const Duration(seconds: 60), (_) {
        try {
          _multicast(mdnsPacket(name!, _addresses));
        } catch (error) {
          _failed(error);
        }
      });
      _announceAgain = Timer(const Duration(seconds: 1), () {
        if (name == null) return;
        try {
          _multicast(mdnsPacket(name!, _addresses));
        } catch (error) {
          _failed(error);
        }
      });
      return name!;
    } catch (error) {
      failure = error;
      await stop();
      rethrow;
    }
  }

  void _receive(Datagram datagram) {
    final packet = MdnsPacket.parse(datagram.data);
    if (_candidate != null && mdnsConflicts(packet, _candidate!, _addresses)) {
      _conflict = true;
      if (name != null) _failed(StateError('mDNS name conflict: $name'));
      return;
    }
    if (name == null) return;
    final answer = mdnsAnswer(
      packet,
      name!,
      _addresses,
      legacy: datagram.port != 5353,
    );
    if (answer == null) return;
    if (datagram.port != 5353) {
      _socket!.send(answer, datagram.address, datagram.port);
    } else {
      _multicast(answer);
    }
  }

  void _failed(Object error) {
    if (_socket == null) return;
    failure = error;
    final callback = onFailure;
    onFailure = null;
    unawaited(stop());
    callback?.call();
  }

  Future<void> stop() async {
    _refresh?.cancel();
    _refresh = null;
    _announceAgain?.cancel();
    _announceAgain = null;
    if (name != null && _socket != null) {
      try {
        _multicast(mdnsPacket(name!, _addresses, ttl: 0));
      } catch (_) {}
    }
    name = null;
    final socket = _socket;
    _socket = null;
    socket?.close();
  }
}
