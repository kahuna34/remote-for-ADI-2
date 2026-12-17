// Gemeinsames LAN-Protokoll. MIDI bleibt HMAC-authentifiziert; die neuen
// Analyzer- und Player-Nutzdaten werden zusätzlich verschlüsselt. Erstkopplung bleibt offen.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'host_analyzer_cipher.dart';

const hostServiceType = '_adi2remote._tcp';
const hostDefaultPort = 47321;
// Two Base64 layers plus the maximum artwork and UTF-8 metadata.
/// Player-Zustand mit Cover: 72 KiB für Smartphones (kleines Cover);
/// die eigene Linux-Oberfläche über 127.0.0.1 bekommt das große Cover
/// (bis 600 kB; Base64 im Zustand und erneut im Umschlag).
const hostMaxPlayerFrameLength = 1150000;
const hostHeartbeatInterval = Duration(milliseconds: 300);

/// Der Host meldet sich in diesem Abstand ('alive'), wenn er es im
/// Handshake ankündigt. Bleibt jede Nachricht [hostSilenceTimeout] aus,
/// gilt die Verbindung als hängend und die App verbindet neu.
const hostAliveInterval = Duration(seconds: 1);
const hostSilenceTimeout = Duration(seconds: 5);
const hostGrantLifetime = Duration(seconds: 1);
const hostPairingLifetime = Duration(minutes: 2);

String randomToken([int bytes = 32]) => base64UrlEncode(
  List<int>.generate(bytes, (_) => Random.secure().nextInt(256)),
);

String hostMac(String key, Object data) => base64UrlEncode(
  Hmac(
    sha256,
    base64Url.decode(key),
  ).convert(utf8.encode(jsonEncode(data))).bytes,
);

bool secureEquals(String a, String b) {
  var difference = a.length ^ b.length;
  for (var i = 0; i < a.length; i++) {
    difference |= a.codeUnitAt(i) ^ (i < b.length ? b.codeUnitAt(i) : 0);
  }
  return difference == 0;
}

List<String> authContext(
  String hostId,
  String deviceId,
  String challenge,
  String nonce,
) => ['adi2-host-v1', hostId, deviceId, challenge, nonce];

String sessionKey(String key, List<String> context) =>
    hostMac(key, ['session', ...context]);

Map<String, dynamic> decodeHostMessage(dynamic frame) {
  if (frame is! String || frame.length > hostMaxPlayerFrameLength) {
    throw const FormatException('Ungueltiger Nachrichtenrahmen');
  }
  final value = jsonDecode(frame);
  if (value is! Map<String, dynamic> ||
      value['type'] is! String ||
      (frame.length > 32768 && value['type'] != 'player_state')) {
    throw const FormatException('Ungueltiger Umschlag');
  }
  return value;
}

Uint8List decodeMidi(Object? encoded) {
  if (encoded is! String) throw const FormatException('MIDI fehlt');
  final data = base64Decode(encoded);
  if (data.length < 7 ||
      data.length > 4096 ||
      data.first != 0xf0 ||
      data.last != 0xf7 ||
      data.sublist(1, data.length - 1).any((b) => b > 127)) {
    throw const FormatException('Vollstaendige SysEx erwartet');
  }
  return data;
}

/// Strikt fortlaufend, richtungsgebunden, ohne Sende- oder Wiederholpuffer.
class HostEnvelope {
  HostEnvelope(this.key, {required this.outgoing, required this.incoming});
  final String key, outgoing, incoming;
  int _sent = 0, _received = 0;

  String seal(String type, [Map<String, dynamic> payload = const {}]) {
    final sequence = ++_sent;
    final plain = jsonEncode(payload);
    final body = (type.startsWith('analyzer_') || type.startsWith('player_'))
        ? base64Encode(_analyzerCrypt(utf8.encode(plain), outgoing, sequence))
        : plain;
    return jsonEncode({
      'type': type,
      'seq': sequence,
      'body': body,
      'mac': hostMac(key, [outgoing, sequence, type, body]),
    });
  }

  Uint8List _analyzerCrypt(List<int> data, String direction, int sequence) {
    final encryptionKey = base64Url.decode(
      hostMac(key, ['analyzer-chacha20-v1', direction]),
    );
    // Uint64 accessors throw on Dart's JavaScript runtime. Keep the same
    // 64-bit little-endian nonce as native hosts using web-safe 32-bit words.
    // Division is intentional: JavaScript bit shifts discard the high word.
    final nonce = ByteData(12)
      ..setUint32(4, sequence & 0xffffffff, Endian.little)
      ..setUint32(8, sequence ~/ 0x100000000, Endian.little);
    return hostAnalyzerCipher(data, encryptionKey, nonce.buffer.asUint8List());
  }

  Map<String, dynamic> open(Map<String, dynamic> message) {
    final type = message['type'];
    final seq = message['seq'];
    final body = message['body'];
    final mac = message['mac'];
    if (seq is! int ||
        seq != _received + 1 ||
        body is! String ||
        mac is! String ||
        !secureEquals(mac, hostMac(key, [incoming, seq, type, body]))) {
      throw const FormatException('Sequenz oder HMAC ungueltig');
    }
    // Verify HMAC before decrypting. Legacy message types retain their exact
    // wire format, including pairing and MIDI.
    final plain =
        ((type as String).startsWith('analyzer_') || type.startsWith('player_'))
        ? utf8.decode(_analyzerCrypt(base64Decode(body), incoming, seq))
        : body;
    final payload = jsonDecode(plain);
    if (payload is! Map<String, dynamic>) {
      throw const FormatException('Ungueltige Nutzdaten');
    }
    _received = seq;
    return {...payload, 'type': type};
  }
}

class HostEndpoint {
  const HostEndpoint({
    required this.id,
    required this.name,
    required this.address,
    required this.port,
    this.secure = false,
  });
  final String id, name, address;
  final int port;
  final bool secure;
  Uri get uri => Uri(
    scheme: secure ? 'wss' : 'ws',
    host: address,
    port: port,
    path: '/adi2',
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'address': address,
    'port': port,
    if (secure) 'secure': true,
  };
  factory HostEndpoint.fromJson(Map<String, dynamic> j) => HostEndpoint(
    id: j['id'] as String,
    name: j['name'] as String,
    address: j['address'] as String,
    port: j['port'] as int,
    secure: j['secure'] == true,
  );
}
