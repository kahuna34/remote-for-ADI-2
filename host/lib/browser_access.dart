import 'dart:async';
import 'dart:io';

import 'dart:typed_data';

import 'browser_certificate.dart';
import 'browser_mdns.dart';
import 'lan_subnet.dart';
import 'host_log.dart';

import 'package:adi2_remote/l10n/l10n.dart';

const browserDefaultPort = 80;
const browserFallbackPort = 47322;

/// Shared HTTP/upgrade guard. A private IP outside the actual interface
/// subnets is still foreign. Loopback is permitted for local browser use.
int? browserRequestRejection({
  required InternetAddress? remote,
  required List<LanSubnet> subnets,
  required String? host,
  required Set<String> allowedHosts,
}) =>
    remote == null ||
        !browserRemoteAllowed(remote, subnets) ||
        !allowedHosts.contains(host)
    ? HttpStatus.forbidden
    : null;

String browserHostname(String systemName) {
  final label = systemName
      .toLowerCase()
      .split('.')
      .first
      .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (label.isEmpty) throw StateError('No usable system hostname');
  final bounded = label
      .substring(0, label.length.clamp(0, 63))
      .replaceAll(RegExp(r'-+$'), '');
  return '$bounded.local';
}

Future<String> systemBrowserHostname() async {
  // macOS's LocalHostName is the name advertised by the system mDNS service.
  if (Platform.isMacOS) {
    final result = await Process.run('/usr/sbin/scutil', [
      '--get',
      'LocalHostName',
    ]);
    if (result.exitCode == 0 && (result.stdout as String).trim().isNotEmpty) {
      return browserHostname((result.stdout as String).trim());
    }
  }
  return browserHostname(Platform.localHostname);
}

bool isLanAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168);
}

String browserPairingUrl(
  String address,
  int port,
  String token, {
  bool secure = false,
}) => Uri(
  scheme: secure ? 'https' : 'http',
  host: address,
  port: port,
  path: '/',
  fragment: 'pair=${Uri.encodeQueryComponent(token)}',
).toString();

/// One selected LAN interface supplies both the QR and primary link. The mDNS
/// name is an optional memorable alternative, never a resolution prerequisite.
({String primary, String? name}) browserPairingLinks({
  required String address,
  required String? hostname,
  required int port,
  required String token,
  bool secure = false,
}) => (
  primary: browserPairingUrl(address, port, token, secure: secure),
  name: hostname == null
      ? null
      : browserPairingUrl(hostname, port, token, secure: secure),
);

/// Opt-in LAN access. HTTP port 80 binds anyIPv4 with a subnet guard; all
/// other ports bind individual LAN addresses. HTTP by default, TLS optional. No
/// redirects, remote resources, credential-bearing query strings or caching.
class BrowserAccess {
  BrowserAccess({
    required this.onSocket,
    required this.certificate,
    required this.assetLoader,
    this.secure = false,
    this.mdnsFactory = BrowserMdns.new,
    this.log = HostLog.write,
  });
  final void Function(WebSocket socket) onSocket;
  final BrowserCertificate certificate;
  final bool secure;
  final BrowserMdns Function() mdnsFactory;
  final void Function(String) log;
  String get scheme => secure ? 'https' : 'http';
  final Future<Map<String, Uint8List>> Function() assetLoader;
  final List<HttpServer> _servers = [];
  List<InternetAddress> _lan = [];
  List<LanSubnet> _subnets = [];
  BrowserMdns? _mdns;
  Timer? _mdnsRetry;
  Future<void>? _mdnsStarting;
  String? get mdnsName => _mdns?.name;
  void Function()? onNameChanged;
  Map<String, Uint8List> _assets = {};
  bool get enabled => _servers.isNotEmpty;
  int get port => _servers.firstOrNull?.port ?? 0;
  List<String> get addresses => [for (final address in _lan) address.address];

  Future<void> start({
    required List<InternetAddress> addresses,
    required String hostname,
    int port = browserDefaultPort,
    bool testLoopback = false,
    List<LanSubnet>? subnets,
  }) async {
    if (enabled) return;
    var lan = addresses
        .where((a) => isLanAddress(a) || (testLoopback && a.isLoopback))
        .toSet();
    if (lan.isEmpty) {
      // Preserve the previous link-local fallback when no LAN address exists.
      lan = addresses
          .where((a) => a.type == InternetAddressType.IPv4 && a.isLinkLocal)
          .toSet();
    }
    if (lan.isEmpty) throw StateError('No LAN interface available');
    _lan = lan.toList();
    _subnets = subnets ?? await browserSubnets(_lan);
    _assets = await assetLoader();
    if (!_assets.containsKey('index.html') ||
        !_assets.containsKey('main.dart.js')) {
      throw StateError('Browser build unavailable');
    }
    final context = secure
        ? await certificate.load(lan.map((a) => a.address).toList(), hostname)
        : null;
    final preferredPort = secure && port == browserDefaultPort
        ? browserFallbackPort
        : port;
    final ports = [
      preferredPort,
      if (!secure && preferredPort == browserDefaultPort) browserFallbackPort,
    ];
    for (final candidate in ports) {
      try {
        // macOS permits unprivileged port 80 on INADDR_ANY. Every request,
        // including upgrades, still passes the interface-subnet and Host guard.
        final bindings = !secure && candidate == browserDefaultPort
            ? [InternetAddress.anyIPv4]
            : lan;
        for (final address in bindings) {
          final selectedPort = _servers.isEmpty ? candidate : this.port;
          final server = context == null
              ? await HttpServer.bind(address, selectedPort)
              : await HttpServer.bindSecure(address, selectedPort, context);
          _servers.add(server);
          server.listen((request) async {
            try {
              await _serve(request, lan, hostname);
            } catch (_) {
              try {
                await request.response.close();
              } catch (_) {}
            }
          });
        }
        final mdns = _mdns = mdnsFactory();
        await (_mdnsStarting = _startMdns(mdns));
        return;
      } on SocketException {
        await _closeServers();
        if (candidate == ports.last) {
          _assets = {};
          rethrow;
        }
      } catch (_) {
        await stop();
        rethrow;
      }
    }
  }

  Future<void> _startMdns(BrowserMdns mdns) async {
    mdns.onFailure = () {
      log('mDNS: responder stopped: ${mdns.failure}');
      onNameChanged?.call();
      _retryMdns(mdns);
    };
    try {
      final name = await mdns.start(_lan);
      if (_mdns != mdns || !enabled) {
        await mdns.stop();
        return;
      }
      log(
        trf('mDNS: {name} angekündigt ({ip})', {
          'name': name,
          'ip': _lan.map((a) => a.address).join(', '),
        }),
      );
      onNameChanged?.call();
    } catch (error) {
      log('mDNS: adi2-host.local failed: $error');
      await mdns.stop(); // Computer name and IP remain usable.
      _retryMdns(mdns);
    }
  }

  void _retryMdns(BrowserMdns mdns) {
    if (_mdns != mdns || !enabled) return;
    _mdnsRetry?.cancel();
    // Recover from a transient bind/interface failure without a device/window
    // action. Disabling browser access cancels both startup and retries.
    _mdnsRetry = Timer(const Duration(seconds: 5), () {
      if (_mdns == mdns && enabled) {
        _mdnsStarting = _startMdns(mdns);
      }
    });
  }

  Future<void> _serve(
    HttpRequest request,
    Set<InternetAddress> addresses,
    String hostname,
  ) async {
    final response = request.response;
    response.headers.set('Cache-Control', 'no-store');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.headers.set('X-Content-Type-Options', 'nosniff');
    response.headers.set('X-Frame-Options', 'DENY');
    response.headers.set(
      'Content-Security-Policy',
      "frame-ancestors 'none'; object-src 'none'; base-uri 'self'",
    );
    final remote = request.connectionInfo?.remoteAddress;
    final host = request.headers.value(HttpHeaders.hostHeader);
    final allowedHosts = {
      for (final a in addresses) '${a.address}:$port',
      '$hostname:$port',
      if (mdnsName != null) '$mdnsName:$port',
      if (port == (secure ? 443 : 80)) ...[
        for (final a in addresses) a.address,
        hostname,
        ?mdnsName,
      ],
    };
    if (!enabled ||
        browserRequestRejection(
              remote: remote,
              subnets: _subnets,
              host: host,
              allowedHosts: allowedHosts,
            ) !=
            null) {
      response.statusCode = HttpStatus.forbidden;
    } else if (request.uri.path == '/adi2' &&
        WebSocketTransformer.isUpgradeRequest(request)) {
      // Browsers must originate from this exact endpoint. Native clients
      // without Origin continue to use the existing app listener.
      if (request.headers.value('origin') !=
          Uri.parse('$scheme://$host').origin) {
        response.statusCode = HttpStatus.forbidden;
      } else {
        onSocket(
          await WebSocketTransformer.upgrade(
            request,
            maxPayloadLength: 32768,
            compression: CompressionOptions.compressionOff,
          ),
        );
        return;
      }
    } else if (request.method != 'GET' && request.method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
    } else {
      final path = request.uri.path == '/'
          ? 'index.html'
          : request.uri.path.substring(1);
      final bytes = _assets[path];
      if (bytes == null || path.split('/').contains('..')) {
        response.statusCode = HttpStatus.notFound;
      } else {
        response.headers.set('Content-Type', _mime(path));
        response.contentLength = bytes.length;
        if (request.method == 'GET') response.add(bytes);
      }
    }
    await response.close();
  }

  String _mime(String path) => switch (path.split('.').last) {
    'html' => 'text/html; charset=utf-8',
    'js' => 'text/javascript; charset=utf-8',
    'json' => 'application/json',
    'wasm' => 'application/wasm',
    'css' => 'text/css',
    'png' => 'image/png',
    'svg' => 'image/svg+xml',
    'ttf' => 'font/ttf',
    'woff2' => 'font/woff2',
    _ => 'application/octet-stream',
  };

  Future<void> _closeServers() async {
    final servers = _servers.toList();
    _servers.clear();
    for (final server in servers) {
      await server.close(force: true);
    }
  }

  Future<void> stop() async {
    _mdnsRetry?.cancel();
    _mdnsRetry = null;
    final mdns = _mdns;
    _mdns = null;
    await mdns?.stop();
    await _mdnsStarting;
    _mdnsStarting = null;
    await _closeServers();
    _lan = [];
    _subnets = [];
    _assets = {};
  }
}
