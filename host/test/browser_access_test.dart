import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adi2_host/browser_access.dart';
import 'package:adi2_host/browser_certificate.dart';
import 'package:adi2_host/browser_mdns.dart';
import 'package:adi2_host/lan_subnet.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

class _Mdns extends BrowserMdns {
  @override
  Future<String> start(List<InternetAddress> addresses) async {
    name = 'adi2-host.local';
    return name!;
  }

  @override
  Future<void> stop() async {
    name = null;
  }
}

class _RetryMdns extends _Mdns {
  var starts = 0;
  @override
  Future<String> start(List<InternetAddress> addresses) async {
    if (++starts == 1) throw const SocketException('UDP 5353 unavailable');
    return super.start(addresses);
  }
}

void main() {
  test(
    'mDNS logs the cause, retries independently, and stops with browser access',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'adi2-mdns-retry-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final mdns = _RetryMdns();
      final messages = <String>[];
      final access = BrowserAccess(
        onSocket: (socket) => socket.close(),
        certificate: BrowserCertificate(directory),
        assetLoader: () async => {
          'index.html': Uint8List(1),
          'main.dart.js': Uint8List(1),
        },
        mdnsFactory: () => mdns,
        log: messages.add,
      );
      addTearDown(access.stop);
      await access.start(
        addresses: [InternetAddress.loopbackIPv4],
        hostname: 'computer.local',
        port: 0,
        testLoopback: true,
      );
      expect(access.enabled, isTrue);
      expect(access.mdnsName, isNull);
      expect(messages.single, contains('UDP 5353 unavailable'));
      final port = access.port;
      for (var n = 0; n < 65 && access.mdnsName == null; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(mdns.starts, 2);
      expect(access.mdnsName, 'adi2-host.local');
      expect(access.port, port);
      expect(
        messages.last,
        trf('mDNS: {name} angekündigt ({ip})', {
          'name': 'adi2-host.local',
          'ip': '127.0.0.1',
        }),
      );
      await access.stop();
      expect(access.enabled, isFalse);
      expect(access.mdnsName, isNull);
    },
  );

  test('Round 49 primary and QR URL use the selected IP, name stays secondary', () {
    for (final port in [80, 47322]) {
      for (final ip in ['192.168.10.5', '10.4.0.2']) {
        final links = browserPairingLinks(
          address: ip,
          hostname: 'adi2-host.local',
          port: port,
          token: 'same-token',
        );
        expect(
          links.primary,
          'http://$ip${port == 80 ? '' : ':$port'}/#pair=same-token',
        );
        expect(
          links.name,
          'http://adi2-host.local${port == 80 ? '' : ':$port'}/#pair=same-token',
        );
        expect(
          Uri.parse(links.primary).fragment,
          Uri.parse(links.name!).fragment,
        );
      }
    }
    final secure = browserPairingLinks(
      address: '192.168.1.2',
      hostname: null,
      port: 443,
      token: 'token',
      secure: true,
    );
    expect(secure.primary, 'https://192.168.1.2/#pair=token');
    expect(secure.name, isNull);
  });
  test('Port 80 guard rejects foreign public and private subnets with 403', () {
    final subnets = [
      LanSubnet(InternetAddress('192.168.10.5'), 24),
      LanSubnet(InternetAddress('10.4.0.2'), 23),
    ];
    int? guard(String ip, {String host = 'adi2-host.local'}) =>
        browserRequestRejection(
          remote: InternetAddress(ip),
          subnets: subnets,
          host: host,
          allowedHosts: {'adi2-host.local'},
        );
    for (final ip in [
      '192.168.11.5',
      '10.5.0.2',
      '8.8.8.8',
      '::1:2',
      '0.0.0.0',
    ]) {
      expect(guard(ip), HttpStatus.forbidden);
    }
    for (final ip in ['192.168.10.99', '10.4.1.99', '127.0.0.1', '::1']) {
      expect(guard(ip), isNull);
    }
    expect(
      guard('192.168.10.99', host: 'attacker.local'),
      HttpStatus.forbidden,
    );
  });

  test(
    'HTTP port 80 uses anyIPv4 while advertised addresses stay LAN-only',
    () async {
      final dir = await Directory.systemTemp.createTemp('adi2-browser-port80-');
      addTearDown(() => dir.delete(recursive: true));
      final mdns = _Mdns();
      final access = BrowserAccess(
        certificate: BrowserCertificate(dir),
        mdnsFactory: () => mdns,
        assetLoader: () async => {
          'index.html': Uint8List(1),
          'main.dart.js': Uint8List(1),
        },
        onSocket: (socket) => socket.close(),
      );
      addTearDown(access.stop);
      var available = false;
      try {
        final probe = await HttpServer.bind(InternetAddress.anyIPv4, 80);
        available = true;
        await probe.close(force: true);
      } on SocketException {
        /* fallback is expected on this platform */
      }
      await access.start(
        addresses: [InternetAddress.loopbackIPv4],
        hostname: 'computer.local',
        testLoopback: true,
      );
      expect(access.port, available ? 80 : browserFallbackPort);
      expect(access.addresses, ['127.0.0.1']);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      client.connectionFactory = (uri, proxyHost, proxyPort) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, uri.port);
      final socket = await WebSocket.connect(
        'ws://adi2-host.local:${access.port}/adi2',
        customClient: client,
        headers: {
          'Origin': Uri(
            scheme: 'http',
            host: 'adi2-host.local',
            port: access.port,
          ).origin,
        },
      );
      await socket.close();
      await expectLater(
        WebSocket.connect(
          'ws://adi2-host.local:${access.port}/adi2',
          customClient: client,
          headers: {'Origin': 'http://attacker.local'},
        ),
        throwsA(isA<WebSocketException>()),
      );
      expect(access.mdnsName, 'adi2-host.local');
      await mdns.stop();
      mdns.onFailure?.call();
      expect(access.mdnsName, isNull);
      final fallback = await client.getUrl(
        Uri.parse('http://computer.local:${access.port}/'),
      );
      final response = await fallback.close();
      expect(response.statusCode, 200);
      await response.drain<void>();
      final stale = await client.getUrl(
        Uri.parse('http://adi2-host.local:${access.port}/'),
      );
      final rejected = await stale.close();
      expect(rejected.statusCode, 403);
      await rejected.drain<void>();
      await access.stop();
      expect(access.mdnsName, isNull);
    },
  );

  test(
    'Browser short code shares expiry, attempt limit and single use with QR',
    () {
      var now = DateTime(2026);
      final pairing = HostPairing(now: () => now);
      final token = pairing.issue(browser: true);
      final code = pairing.browserShortCode!;
      expect(RegExp(r'^\d{6}$').hasMatch(code), isTrue);
      expect(pairing.redeem(code, 'app', 'App'), isNull);
      expect(
        pairing.redeem(code, 'web', 'Browser', browser: true)!.browser,
        isTrue,
      );
      expect(pairing.redeem(token, 'other', 'Browser', browser: true), isNull);
      pairing.issue(browser: true);
      final expired = pairing.browserShortCode!;
      now = now.add(hostPairingLifetime);
      expect(pairing.redeem(expired, 'web2', 'Browser', browser: true), isNull);
      pairing.issue(browser: true);
      for (var i = 0; i < 5; i++) {
        expect(
          pairing.redeem('wrong', 'web2', 'Browser', browser: true),
          isNull,
        );
      }
      expect(
        pairing.redeem(
          pairing.browserShortCode!,
          'web2',
          'Browser',
          browser: true,
        ),
        isNull,
      );
    },
  );

  test('Round 38 computer-name URL, default ports and optional HTTPS', () {
    final name = browserHostname('ADI2-Desktop.LOCAL');
    expect(name, 'adi2-desktop.local');
    expect(browserHostname('ADI2 Desktop.example.org'), 'adi2-desktop.local');
    expect(
      browserPairingUrl(name, 80, 'token'),
      'http://adi2-desktop.local/#pair=token',
    );
    expect(
      browserPairingUrl(name, 47322, 'token'),
      'http://adi2-desktop.local:47322/#pair=token',
    );
    expect(
      browserPairingUrl(name, 47322, 'token', secure: true),
      'https://adi2-desktop.local:47322/#pair=token',
    );
    expect(browserDefaultPort, 80);
    expect(browserFallbackPort, 47322);
  });

  test(
    'Round 38 occupied or unprivileged port 80 falls back to 47322',
    () async {
      HttpServer? occupied;
      try {
        // Occupy the production listener's wildcard address. On macOS an
        // unprivileged loopback bind can fail while anyIPv4 still succeeds.
        occupied = await HttpServer.bind(InternetAddress.anyIPv4, 80);
      } on SocketException {
        // Already occupied or requires privileges: either condition also forces
        // the production listener onto its fallback port.
      }
      addTearDown(() async {
        await occupied?.close(force: true);
      });
      final dir = await Directory.systemTemp.createTemp('adi2-browser-http-');
      addTearDown(() => dir.delete(recursive: true));
      final access = BrowserAccess(
        certificate: BrowserCertificate(dir),
        mdnsFactory: _Mdns.new,
        assetLoader: () async => {
          'index.html': Uint8List(1),
          'main.dart.js': Uint8List(1),
        },
        onSocket: (socket) => socket.close(),
      );
      addTearDown(access.stop);
      await access.start(
        addresses: [InternetAddress.loopbackIPv4],
        hostname: 'adi2-test.local',
        testLoopback: true,
      );
      expect(access.secure, isFalse);
      expect(access.port, browserFallbackPort);
      expect(await dir.list().isEmpty, isTrue);
    },
  );

  test('Browser URL uses HTTP and a single-use high-entropy fragment', () {
    final pairing = HostPairing();
    final token = pairing.issue(browser: true);
    expect(base64Url.decode(token).length, 32);
    final uri = Uri.parse(browserPairingUrl('192.168.1.23', 47322, token));
    expect(uri.scheme, 'http');
    expect(uri.host, '192.168.1.23');
    expect(uri.port, 47322);
    expect(uri.path, '/');
    expect(uri.query, isEmpty);
    expect(Uri.splitQueryString(uri.fragment)['pair'], token);
    expect(pairing.redeem(token, 'app', 'App'), isNull);
    final device = pairing.redeem(token, 'browser', 'Browser', browser: true)!;
    expect(device.browser, isTrue);
    expect(device.local, isFalse);
    expect(pairing.externalDevices.single.id, device.id);
    expect(PairedDevice.fromJson(device.toJson()).browser, isTrue);
    expect(pairing.redeem(token, 'other', 'Browser', browser: true), isNull);
    pairing.revoke(device.id);
    expect(pairing.externalDevices, isEmpty);
  });

  test(
    'Secure endpoint survives credential persistence, legacy remains WS',
    () {
      final endpoint = HostEndpoint(
        id: 'host',
        name: 'Host',
        address: '192.168.1.23',
        port: 47322,
        secure: true,
      );
      expect(HostEndpoint.fromJson(endpoint.toJson()).uri.scheme, 'wss');
      expect(
        HostEndpoint(
          id: '',
          name: '',
          address: '127.0.0.1',
          port: 1,
        ).uri.scheme,
        'ws',
      );
    },
  );

  test('Browser listener accepts LAN addresses only', () {
    for (final ip in ['192.168.1.2', '10.0.0.2', '172.16.0.2']) {
      expect(isLanAddress(InternetAddress(ip)), isTrue);
    }
    for (final ip in [
      '0.0.0.0',
      '169.254.2.3',
      '8.8.8.8',
      '172.32.0.2',
      '127.0.0.1',
      '::1',
      '::',
    ]) {
      expect(isLanAddress(InternetAddress(ip)), isFalse);
    }
  });

  test('Certificate generated once, reused, SAN and user-only permissions', () async {
    final dir = await Directory.systemTemp.createTemp('adi2-browser-cert-');
    addTearDown(() => dir.delete(recursive: true));
    final certificate = BrowserCertificate(dir);
    await certificate.load(['192.168.1.23', '10.0.0.2'], 'adi2-host.local');
    final identity = File(
      '${dir.path}/${Platform.isWindows ? 'identity.pfx' : 'private-key.pem'}',
    );
    final original = await identity.readAsBytes();
    await certificate.load(['192.168.1.99'], 'adi2-host.local');
    expect(await identity.readAsBytes(), original);
    if (!Platform.isWindows) {
      expect((await dir.stat()).mode & 0x1ff, 0x1c0); // 0700
      expect((await identity.stat()).mode & 0x1ff, 0x180); // 0600
      final details = await Process.run('openssl', [
        'x509',
        '-in',
        '${dir.path}/certificate.pem',
        '-noout',
        '-text',
      ]);
      expect(details.exitCode, 0);
      expect(details.stdout, contains('IP Address:192.168.1.23'));
      expect(details.stdout, contains('IP Address:10.0.0.2'));
      expect(details.stdout, contains('DNS:adi2-host.local'));
    }
  });

  for (final secure in [false, true]) {
    test(
      '${secure ? 'HTTPS' : 'HTTP'} static files, strict Origin, no traversal, disabled closes port',
      () async {
        final dir = await Directory.systemTemp.createTemp('adi2-browser-tls-');
        addTearDown(() => dir.delete(recursive: true));
        var sockets = 0;
        final scheme = secure ? 'https' : 'http';
        final socketScheme = secure ? 'wss' : 'ws';
        final access = BrowserAccess(
          secure: secure,
          certificate: BrowserCertificate(dir),
          assetLoader: () async => {
            'index.html': Uint8List.fromList(utf8.encode('<html>ADI-2</html>')),
            'main.dart.js': Uint8List(1),
          },
          onSocket: (socket) {
            sockets++;
            socket.close();
          },
        );
        addTearDown(access.stop);
        expect(access.enabled, isFalse);
        expect(access.port, 0);
        // No production bind to loopback; explicitly allowed in this integration test.
        await expectLater(
          access.start(
            addresses: [InternetAddress.loopbackIPv4],
            hostname: 'adi2-test.local',
          ),
          throwsStateError,
        );
        await access.start(
          addresses: [InternetAddress.loopbackIPv4],
          hostname: 'adi2-test.local',
          port: 0,
          testLoopback: true,
        );
        final port = access.port;
        final client = HttpClient()..badCertificateCallback = (_, _, _) => true;
        addTearDown(() => client.close(force: true));
        Future<HttpClientResponse> get(String path, {String? host}) async {
          final request = await client.getUrl(
            Uri.parse('$scheme://127.0.0.1:$port$path'),
          );
          if (host != null) request.headers.set('Host', host);
          return request.close();
        }

        final response = await get('/');
        expect(response.statusCode, 200);
        expect(response.headers.contentType!.mimeType, 'text/html');
        expect(response.headers.value('Cache-Control'), 'no-store');
        expect(await utf8.decoder.bind(response).join(), '<html>ADI-2</html>');
        for (final path in [
          '/../private-key.pem',
          '/certificate.pem',
          '/missing',
        ]) {
          final denied = await get(path);
          expect(denied.statusCode, 404);
          await denied.drain<void>();
        }
        final named = await get('/', host: 'adi2-test.local:$port');
        expect(named.statusCode, 200);
        await named.drain<void>();
        if (!secure) expect(await dir.list().isEmpty, isTrue);
        final foreign = await get('/', host: 'attacker.example:$port');
        expect(foreign.statusCode, 403);
        await foreign.drain<void>();
        for (final origin in [
          null,
          'http://attacker.example',
          'https://attacker.example',
          '${secure ? 'http' : 'https'}://127.0.0.1:$port',
        ]) {
          await expectLater(
            WebSocket.connect(
              '$socketScheme://127.0.0.1:$port/adi2',
              customClient: client,
              headers: {'Origin': ?origin},
            ),
            throwsA(isA<WebSocketException>()),
          );
        }
        final socket = await WebSocket.connect(
          '$socketScheme://127.0.0.1:$port/adi2',
          customClient: client,
          headers: {'Origin': '$scheme://127.0.0.1:$port'},
        );
        await socket.close();
        expect(sockets, 1);
        await access.stop();
        expect(access.enabled, isFalse);
        await expectLater(
          Socket.connect(InternetAddress.loopbackIPv4, port),
          throwsA(isA<SocketException>()),
        );
      },
    );
  }
}
