@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:adi2_remote/host/browser_endpoint.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/host/host_socket.dart' as transport;
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

@JS('Object.defineProperty')
external JSAny _defineProperty(
  JSObject target,
  JSString name,
  JSObject descriptor,
);
@JS('Reflect.deleteProperty')
external JSBoolean _deleteProperty(JSObject target, JSString name);

class _Socket extends Stream<dynamic> implements transport.WebSocket {
  final input = StreamController<dynamic>();
  late _Socket peer;
  bool closed = false;
  @override
  void add(dynamic data) => peer.input.add(data);
  @override
  Future<void> close([int? code, String? reason]) async {
    if (closed) return;
    closed = peer.closed = true;
    unawaited(input.close());
    unawaited(peer.input.close());
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => input.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('Round 38 browser pairing, localStorage and authentication without SubtleCrypto', () async {
    // getRandomValues is available over HTTP; SubtleCrypto requires a Secure
    // Context. Disable it explicitly even when the runner uses localhost.
    _defineProperty(
      web.window.crypto,
      'subtle'.toJS,
      {'value': null, 'configurable': true}.jsify() as JSObject,
    );
    addTearDown(() => _deleteProperty(web.window.crypto, 'subtle'.toJS));
    expect(web.window.crypto.getProperty<JSAny?>('subtle'.toJS), isNull);
    final pairing = HostPairing();
    final token = pairing.issue(browser: true);
    final page = Uri.parse('http://adi2-test.local/');
    final endpoint = browserPairingEndpoint(page, token);
    Future<transport.WebSocket> connect(Uri uri) async {
      expect(browserSocketMatchesOrigin(page, uri), isTrue);
      final client = _Socket(), server = _Socket();
      client.peer = server;
      server.peer = client;
      final challenge = randomToken();
      server.listen((frame) {
        final message = decodeHostMessage(frame);
        if (message['type'] == 'pair') {
          final paired = pairing.redeem(
            message['code'] as String,
            message['deviceId'] as String,
            'Browser',
            browser: true,
          )!;
          server.add(jsonEncode({'type': 'paired', 'key': paired.key}));
        } else if (message['type'] == 'auth') {
          final device = pairing.devices[message['deviceId']]!;
          final context = authContext(
            'host',
            device.id,
            challenge,
            message['nonce'] as String,
          );
          expect(message['proof'], hostMac(device.key, ['client', ...context]));
          server.add(
            jsonEncode({
              'type': 'authenticated',
              'deviceName': 'ADI-2',
              'analyzerVersion': 2,
              'proof': hostMac(device.key, ['server', ...context]),
            }),
          );
        }
      });
      server.add(
        jsonEncode({
          'type': 'hello',
          'hostId': 'host',
          'name': 'Host',
          'challenge': challenge,
        }),
      );
      return client;
    }

    final issued = await HostClient.pair(
      endpoint,
      token,
      'Browser',
      connectSocket: connect,
    );
    const storageKey = 'adi2-round38-test-key';
    web.window.localStorage.setItem(storageKey, jsonEncode(issued.toJson()));
    addTearDown(() => web.window.localStorage.removeItem(storageKey));
    final credentials = HostCredentials.fromJson(
      jsonDecode(web.window.localStorage.getItem(storageKey)!)
          as Map<String, dynamic>,
    );
    final paired = pairing.devices[credentials.deviceId]!;
    expect(credentials.host.secure, isFalse);
    final authenticated = HostClient(connectSocket: connect);
    addTearDown(authenticated.dispose);
    await authenticated.connect(credentials);
    expect(authenticated.connected, isTrue);
    expect(authenticated.analyzerAvailable, isTrue);
    expect(authenticated.analyzerVersion, 2);
    final context = authContext(
      'host',
      credentials.deviceId,
      randomToken(),
      randomToken(),
    );
    expect(
      hostMac(credentials.key, ['client', ...context]),
      hostMac(paired.key, ['client', ...context]),
    );
    final key = sessionKey(credentials.key, context);
    final client = HostEnvelope(key, outgoing: 'client', incoming: 'server');
    final server = HostEnvelope(key, outgoing: 'server', incoming: 'client');
    final message = client.seal('midi', {'data': 'device-command'});
    expect(server.open(decodeHostMessage(message))['data'], 'device-command');
    expect(pairing.redeem(token, 'again', 'Browser', browser: true), isNull);
  });
}
