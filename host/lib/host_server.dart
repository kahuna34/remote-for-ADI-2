import 'package:adi2_remote/desktop/host_interface.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:flutter/foundation.dart';

import 'host_log.dart';
import 'lan_address.dart';
import 'browser_access.dart';
import 'browser_assets.dart';
import 'browser_certificate.dart';
import 'browser_mdns.dart';
import 'host_analyzer.dart';
import 'isolated_host_analyzer.dart';
import 'host_player.dart';

import 'package:adi2_remote/host/host_player_protocol.dart';

import 'package:adi2_remote/host/host_analyzer_protocol.dart';

import 'volume_filter.dart';

abstract class HostMidiPort {
  Stream<Uint8List> get packets;
  Future<String> open();
  Future<void> close();
  void send(Uint8List data);
}

class HostUsbException implements Exception {
  const HostUsbException(this.type);
  final String type;
}

class _Peer {
  _Peer(this.socket, {this.loopback = false, this.browser = false});
  final bool loopback, browser;
  final WebSocket socket;
  final challenge = randomToken();
  final created = DateTime.now();
  HostEnvelope? envelope;
  String? deviceId, clientName;
  Duration? authenticatedAt, lastHeartbeat, lastAlive;
  bool active = true;
  bool supportsDeviceSwitch = false;
  bool supportsDeviceSelection = false;
  HostServer? owner;
  int routeEpoch = 0;
  void send(String type, [Map<String, dynamic> payload = const {}]) {
    if (!active) return;
    socket.add(
      envelope?.seal(type, payload) ?? jsonEncode({'type': type, ...payload}),
    );
  }
}

class HostServer extends ChangeNotifier {
  HostServer({
    required this.id,
    required this.name,
    required this.pairing,
    required this.midi,
    required this.persist,
    HostVolumeFilter? filter,
    HostAnalyzer? analyzer,
    HostPlayer? player,
    this.closeDelay = const Duration(seconds: 3),
  }) : player =
           player ??
           HostPlayer(
             source: Platform.isLinux
                 ? LinuxHostPlayerSource()
                 : NativeHostPlayerSource(),
           ),
       filter = filter ?? HostVolumeFilter(),
       analyzer =
           analyzer ??
           (Platform.isLinux
               ? IsolatedHostAnalyzer()
               : HostAnalyzer(capture: NativeHostAnalyzerCapture()));
  // Only the root owns listeners, pairing and network services. Child runtimes
  // reuse the proven single-device polling/filter path without binding ports.
  HostServer? _parent;
  HostServer get _root => _parent ?? this;
  final Map<String, HostServer> _devices = {};
  String? targetId, targetLabel;
  bool devicePresent = true;
  int _routeSerial = 0;
  Iterable<_Peer> get _allSessions => _parent == null
      ? {..._sessions, for (final d in _devices.values) ...d._sessions}
      : _root._allSessions;
  List<Map<String, dynamic>> get deviceList => [
    if (targetId != null)
      {'id': targetId, 'label': targetLabel, 'connected': devicePresent},
    for (final d in _devices.values)
      {'id': d.targetId, 'label': d.targetLabel, 'connected': d.devicePresent},
  ];

  void describeDevice(String identifier, String label, {bool present = true}) {
    targetId = identifier;
    targetLabel = label;
    devicePresent = present;
    _root._announceDevices();
  }

  void setDevicePresent(String id, bool present) {
    final runtime = _runtime(id);
    if (runtime == null || runtime.devicePresent == present) return;
    runtime.devicePresent = present;
    _announceDevices();
  }

  void addDevice(HostServer runtime) {
    if (_parent != null ||
        runtime.targetId == null ||
        runtime.id != id ||
        !identical(runtime.pairing, pairing)) {
      throw ArgumentError('Invalid device runtime');
    }
    runtime._parent = this;
    _devices[runtime.targetId!] = runtime;
    runtime.addListener(notifyListeners);
    _announceDevices();
  }

  void _announceDevices() {
    for (final peer in _allSessions.toList()) {
      if (peer.envelope != null && peer.supportsDeviceSelection) {
        _send(peer, 'devices', {
          'devices': deviceList,
          'selectedDevice': peer.owner?.targetId,
        });
      }
    }
    notifyListeners();
  }

  HostServer? _runtime(Object? identifier) =>
      identifier == null || identifier == targetId
      ? this
      : _devices[identifier];

  bool get _multipleDevices => _root.deviceList.length > 1;

  void _deviceMissing(_Peer peer) {
    peer.routeEpoch = ++_root._routeSerial;
    _send(peer, 'device_missing', {'deviceEpoch': peer.routeEpoch});
  }

  Future<void> reconnectDevices() async {
    for (final runtime in [this, ..._devices.values]) {
      if (runtime._usbOpen ||
          !runtime.devicePresent ||
          runtime._sessions.isEmpty ||
          _stopping) {
        continue;
      }
      try {
        await runtime._openForPeer(runtime._sessions.first);
        for (final peer in runtime._sessions.toList()) {
          if (peer.envelope != null) {
            _send(peer, 'device_changed', {
              'deviceName': runtime._deviceName!,
              'deviceEpoch': peer.routeEpoch,
              'selectedDevice': runtime.targetId,
            });
          }
        }
      } catch (_) {
        /* A busy or absent port is retried on the next discovery. */
      }
    }
  }

  Future<void> _selectDevice(_Peer peer, Object? identifier) async {
    final target = _root._runtime(identifier);
    if (identifier is! String || target == null || !target.devicePresent) {
      return;
    }
    HostLog.write(
      'Client ${peer.clientName ?? '?'}: '
      'Geraet ${target.targetLabel ?? 'ADI-2'} gewaehlt; Vollstand ausstehend',
    );
    final old = peer.owner!;
    // Invalidate queued writes before waiting for native analyzer teardown.
    old._sessions.remove(peer);
    old.filter.release(peer);
    peer.routeEpoch = ++_root._routeSerial;
    peer.owner = target;
    target._sessions.add(peer);
    _send(peer, 'device_changing', {'deviceEpoch': peer.routeEpoch});
    await old.analyzer.stop(peer);
    if (!identical(old, target) && old._sessions.isEmpty) {
      old._resetDeviceState();
    }
    if (!peer.active) return;
    try {
      await target._openForPeer(peer);
      if (!peer.active) return;
      _send(peer, 'device_changed', {
        'deviceName': target._deviceName!,
        'deviceEpoch': peer.routeEpoch,
        'selectedDevice': target.targetId,
      });
      _root._announceDevices();
    } catch (_) {
      target._deviceMissing(peer);
      _root._announceDevices();
    }
  }

  Future<void> _openForPeer(_Peer peer) async {
    _closeTimer?.cancel();
    final generation = _usbGeneration;
    _usbWork = _usbWork.catchError((Object _) {}).then((_) async {
      if (!peer.active || !_sessions.contains(peer) || _stopping) return;
      if (!_usbOpen) {
        final name = await midi.open();
        if (_sessions.isEmpty || _stopping || generation != _usbGeneration) {
          await midi.close();
          return;
        }
        _deviceName = name;
        _usbOpen = true;
      }
    });
    await _usbWork;
    if (!_usbOpen) throw const HostUsbException('usb_missing');
    _ensureSessionRuntime();
  }

  HostAnalyzer analyzer;
  final HostPlayer player;
  final String id, name;
  final HostPairing pairing;
  final HostMidiPort midi;
  final Future<void> Function() persist;
  final HostVolumeFilter filter;
  final Duration closeDelay;
  final Set<_Peer> _peers = {};
  final Stopwatch _localClock = Stopwatch()..start();
  Stopwatch get _clock => _parent?._clock ?? _localClock;
  HttpServer? _server;
  BrowserAccess? _browserAccess;
  bool get browserEnabled => _browserAccess?.enabled == true;
  bool get browserSecure => _browserAccess?.secure ?? false;
  String? _browserHostname;
  String? get browserName => _browserAccess?.mdnsName ?? _browserHostname;
  String? get browserComputerName => _browserHostname;
  int get browserPort => _browserAccess?.port ?? 0;
  List<String> get browserAddresses => _browserAccess?.addresses ?? const [];
  Future<void> _browserWork = Future.value();
  Future<void> setBrowserEnabled(
    bool enabled, {
    bool secure = false,
    BrowserCertificate? certificate,
    List<InternetAddress>? addresses,
    int port = browserDefaultPort,
    bool testLoopback = false,
    Future<Map<String, Uint8List>> Function()? assetLoader,
    BrowserMdns Function()? mdnsFactory,
  }) {
    final work = _browserWork.catchError((Object _) {}).then((_) async {
      if (_stopping && enabled) throw StateError('Host stopping');
      await _setBrowserEnabled(
        enabled,
        secure: secure,
        certificate: certificate,
        addresses: addresses,
        port: port,
        testLoopback: testLoopback,
        assetLoader: assetLoader,
        mdnsFactory: mdnsFactory,
      );
    });
    _browserWork = work;
    return work;
  }

  Future<void> _setBrowserEnabled(
    bool enabled, {
    bool secure = false,
    BrowserCertificate? certificate,
    List<InternetAddress>? addresses,
    int port = browserDefaultPort,
    bool testLoopback = false,
    Future<Map<String, Uint8List>> Function()? assetLoader,
    BrowserMdns Function()? mdnsFactory,
  }) async {
    if (!enabled) {
      await _browserAccess?.stop();
      for (final peer in _peers.where((p) => p.browser).toList()) {
        _drop(peer);
      }
      if (pairing.browserCode) {
        pairing.code = null;
        pairing.browserShortCode = null;
      }
      notifyListeners();
      return;
    }
    if (browserEnabled && browserSecure == secure) return;
    if (browserEnabled) await _setBrowserEnabled(false);
    _browserHostname = await systemBrowserHostname();
    _browserAccess = BrowserAccess(
      secure: secure,
      onSocket: (socket) {
        if (_peers.length >= 64 || !browserEnabled) {
          socket.close();
          return;
        }
        accept(socket, browser: true);
      },
      certificate:
          certificate ?? BrowserCertificate(BrowserCertificate.dataDirectory),
      assetLoader: assetLoader ?? loadBrowserAssets,
      mdnsFactory: mdnsFactory ?? BrowserMdns.new,
    );
    _browserAccess!.onNameChanged = notifyListeners;
    final lan = addresses ?? await hostLanAddresses();
    await _browserAccess!.start(
      addresses: lan,
      hostname: _browserHostname!,
      port: port,
      testLoopback: testLoopback,
    );
    notifyListeners();
  }

  StreamSubscription<Uint8List>? _rx;
  // Enthält auch reservierte Plätze während midi.open().
  final Set<_Peer> _sessions = {};
  static const maxSessions = 4;
  String? _deviceName;
  Future<void> _usbWork = Future.value();
  Timer? _closeTimer;
  Timer? _leaseTimer;
  bool _stopping = false;
  bool _usbOpen = false;
  int _usbGeneration = 0;
  bool _switchingDevice = false;
  bool get switchingDevice => _switchingDevice;
  Timer? _deviceNotice;
  bool get deviceNotice => _deviceNotice?.isActive == true;

  /// Preserve authenticated peers, but invalidate all work for the old USB
  /// session before waiting for native teardown or preference persistence.
  Future<void> switchDevice(Future<void> Function() select) async {
    if (_switchingDevice || _stopping) return;
    _switchingDevice = true;
    final generation = ++_usbGeneration;
    _usbOpen = false;
    _deviceName = null;
    _resetDeviceState();
    _closeTimer?.cancel();
    _deviceNotice?.cancel();
    _pollTimer?.cancel();
    _pollTimer = null;
    final closing = midi.close();
    for (final peer in _sessions.toList()) {
      if (peer.envelope != null) {
        if (peer.supportsDeviceSwitch) {
          _send(peer, 'device_changing', {'deviceEpoch': generation});
        } else {
          // Legacy clients cannot clear their controller in place. Reconnect
          // them through the existing fresh-read handshake; retain pairing.
          _send(peer, 'usb_missing');
          _drop(peer);
        }
      }
    }
    status = 'Verbinde …';
    notifyListeners();
    final previous = _usbWork;
    final work = () async {
      await previous.catchError((Object _) {});
      await closing;
      if (_stopping || generation != _usbGeneration) return;
      await select();
      if (_sessions.isNotEmpty) {
        final name = await midi.open();
        if (_stopping || generation != _usbGeneration) {
          await midi.close();
          return;
        }
        _deviceName = name;
        _usbOpen = true;
        // Reset clients before the first probe can deliver device data.
        for (final peer in _sessions.toList()) {
          if (peer.envelope != null) {
            _send(peer, 'device_changed', {
              'deviceName': name,
              'deviceEpoch': generation,
            });
          }
        }
      }
      status = tr('Gerät gewechselt');
      _deviceNotice = Timer(const Duration(seconds: 3), () {
        status = _sessions.isEmpty ? 'Bereit' : 'Clients verbunden';
        notifyListeners();
      });
    }();
    _usbWork = work;
    try {
      await work;
    } catch (error) {
      usbLost();
      rethrow;
    } finally {
      _switchingDevice = false;
      if (!_stopping) {
        _ensureSessionRuntime();
        notifyListeners();
      }
    }
  }

  /// Das Gerät meldet Änderungen anderer Software (z. B. RME ADI-2 Remote)
  /// nicht von selbst. Während einer Sitzung fragt der Host daher den Stand
  /// alle 0,1 s ab und reicht die Antworten sofort an das Smartphone weiter.
  /// Jede Anfrage verschiebt aber die Statusmeldung des Geräts (etwa 1 s nach
  /// der letzten Nachricht). Deshalb ruht die Abfrage in jedem Zyklus kurz.
  static const pollInterval = Duration(milliseconds: 100);
  static const pollCycle = Duration(milliseconds: 10000);
  static const pollPause = Duration(milliseconds: 1300);
  Timer? _pollTimer;
  int? _deviceModel;
  // Only device readbacks belong in the snapshot; client writes and preset
  // transfer addresses must never become the new client's live settings.
  final Map<int, Adi2Param> _stateParams = {};
  final Map<int, Uint8List> _stateNames = {};
  Uint8List? _stateStatus;
  Duration _lastDeviceRx = Duration.zero, _lastPoll = Duration.zero;
  Duration _pollEpoch = Duration.zero;

  /// Eine Abfrage beantwortet das Gerät mit mehreren Nachrichten (Ausgänge
  /// zuerst, EQ und weitere Werte danach). Eine neue Anfrage vor dem Ende
  /// bricht die Antwort ab. Deshalb erst wieder fragen, wenn es kurz still war.
  /// Gemessen am ADI-2/4 (2026-11-16): bis zu 90 ms zwischen den Teilen
  /// einer Antwort. Mit 40 ms wurde die Antwort vor Phones 1/2 und 3/4
  /// abgebrochen; deren Werte kamen nur alle 10 s (in der Statuspause) an.
  static const quietBeforePoll = Duration(milliseconds: 120);

  /// Lautstärke steht in den ersten Teilen der Antwort, EQ und Dim weiter
  /// hinten (komplette Antwort etwa 0,7 s). Deshalb im Wechsel: einige schnelle
  /// Abfragen für die Lautstärke, dann eine vollständige Antwort abwarten.
  static const quickPolls = 4;
  int _quick = 0;

  static bool pollDue(
    Duration now,
    Duration lastRx,
    Duration lastPoll, {
    bool waitForFull = true,
  }) =>
      pollActiveAt(now) &&
      now - lastPoll >= pollInterval &&
      (!waitForFull || now - lastRx >= quietBeforePoll);
  String status = 'Bereit';
  List<String> get connectedNames => List.unmodifiable([
    for (final peer in _allSessions)
      if (peer.envelope != null &&
          pairing.devices[peer.deviceId]?.local != true)
        peer.clientName!,
  ]);
  int get port => _server?.port ?? 0;

  // Include handshakes and authentication before midi.open() has completed.
  bool get hasSession => _root._peers.isNotEmpty || _allSessions.isNotEmpty;
  bool get isMidiOpen => _usbOpen;

  Future<void> start({
    InternetAddress? address,
    int port = hostDefaultPort,
  }) async {
    try {
      _server = await HttpServer.bind(address ?? InternetAddress.anyIPv4, port);
    } on SocketException {
      _server = await HttpServer.bind(address ?? InternetAddress.anyIPv4, 0);
    }
    _ensureSessionRuntime();
    _server!.listen((request) async {
      if (_stopping ||
          request.uri.path != '/adi2' ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      if (_peers.length >= 64) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        return;
      }
      final loopback = request.connectionInfo?.remoteAddress.isLoopback == true;
      try {
        accept(
          await WebSocketTransformer.upgrade(
            request,
            maxPayloadLength: 32768,
            // Keine permessage-deflate-Kompression: Nutzdaten sind
            // verschlüsselt (nicht komprimierbar), und mit Kompression kam es
            // am Tablet zu Protokollfehlern (1002) und Abbrüchen.
            compression: CompressionOptions.compressionOff,
          ),
          loopback: loopback,
        );
      } catch (_) {
        // Ein abgebrochener HTTP-Handshake beendet nur diesen Verbindungsversuch.
      }
    });
  }

  /// Abfragefenster: am Ende jedes Zyklus eine Pause für die Statusmeldung.
  static bool pollActiveAt(Duration elapsed) =>
      elapsed.inMilliseconds % pollCycle.inMilliseconds <
      pollCycle.inMilliseconds - pollPause.inMilliseconds;

  void _ensureSessionRuntime() {
    _rx ??= midi.packets.listen(
      (bytes) {
        if (!_usbOpen || _sessions.isEmpty) return;
        final message = parseSysex(bytes);
        _deviceModel = message?.deviceId ?? _deviceModel;
        switch (message) {
          case Adi2ParamsMessage(:final params)
              when bytes[5] == Adi2Cmd.paramsToRemote:
            for (final p in params) {
              if (p.address < Adi2Addr.presetEqL) _stateParams[p.key] = p;
            }
          case Adi2NameMessage(:final slot)
              when bytes[5] == Adi2Cmd.nameToRemote:
            _stateNames[slot] = Uint8List.fromList(bytes);
          case Adi2StatusMessage():
            _stateStatus = Uint8List.fromList(bytes);
          default:
            break;
        }
        _lastDeviceRx = _clock.elapsed;
        filter.observe(bytes);
        final payload = {'data': base64Encode(bytes)};
        for (final peer in _sessions.toList()) {
          if (peer.envelope != null) _send(peer, 'midi', payload);
        }
      },
      onError: (Object error) {
        usbLost();
      },
    );
    _pollTimer ??= Timer.periodic(const Duration(milliseconds: 20), (_) {
      _poll();
    });
    _leaseTimer ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
      for (final peer in _sessions.toList()) {
        if (peer.envelope == null) continue;
        if (_sessionTimedOut(peer)) {
          HostLog.write(
            'Client ${peer.clientName ?? '?'} getrennt: kein Lebenszeichen',
          );
          _send(peer, 'session_expired');
          _drop(peer);
        } else {
          if (_leaseExpired(peer)) {
            // Nur die Freigabe zum Anheben endet; die Verbindung bleibt.
            filter.release(peer);
          }
          // Lebenszeichen des Hosts: Die App erkennt daran eine einseitig
          // hängende Verbindung (WLAN) und baut sie neu auf.
          final now = _clock.elapsed;
          if (peer.lastAlive == null ||
              now - peer.lastAlive! >= hostAliveInterval) {
            peer.lastAlive = now;
            _send(peer, 'alive');
          }
        }
      }
    });
  }

  // Bis zur ersten Antwort werden die Modell-Probes der Apps gesammelt.
  // Danach gibt es unabhängig von der Clientzahl genau einen Abfragezyklus.
  final Set<int> _probeModels = {};
  int _probeIndex = 0;
  final Map<String, Uint8List> _requests = {};
  Uint8List? _specificRequest;
  static const presetQuiet = Duration(milliseconds: 250);

  void _sendDeviceState(_Peer peer) {
    if (!_usbOpen || peer.owner != this || !devicePresent) return;
    final model = _deviceModel;
    var sent = 0;
    final packets = <Uint8List>[
      if (model != null)
        for (final bytes in buildSetParams(model, _stateParams.values.toList()))
          bytes..[5] = Adi2Cmd.paramsToRemote,
      ..._stateNames.values,
      if (_stateStatus case final Uint8List status) status,
    ];
    for (final bytes in packets) {
      if (_send(peer, 'midi', {'data': base64Encode(bytes)})) sent++;
    }
    // Prime the runtime even when no local controller has ever opened it.
    // Use the existing scheduler, including its quiet window for the complete
    // response and its status pause. No parallel MIDI polling loop.
    _probeModels.addAll(Adi2Model.values.map((m) => m.id));
    _quick = quickPolls;
    _poll();
    HostLog.write(
      'Client ${peer.clientName ?? '?'}: '
      'Geraet ${targetLabel ?? 'ADI-2'} gewaehlt; '
      'Vollstand gesendet: ${sent > 0 ? 'ja ($sent MIDI-Pakete)' : 'nein (noch keine Geraetedaten)'}; '
      'frischer Vollstand angefordert',
    );
  }

  void _request(Uint8List bytes) {
    if (bytes.length == 8 && bytes[6] == 0x09) {
      _probeModels.add(bytes[4]);
    } else {
      // Presets/Namen gehören nicht zu Request All. Identische laufende oder
      // wartende Requests zusammenfassen, andere nach Antwortende senden.
      final key = base64Encode(bytes);
      if (_specificRequest != null &&
          key == base64Encode(_specificRequest!) &&
          _clock.elapsed - _lastPoll < presetQuiet) {
        return;
      }
      if (_requests.length < 32) _requests[key] = bytes;
    }
    _poll();
  }

  void _poll() {
    if (!_usbOpen || !_sessions.any((p) => p.envelope != null)) return;
    final now = _clock.elapsed;
    final specific = _specificRequest != null;
    if (specific &&
        (now - _lastPoll < presetQuiet || now - _lastDeviceRx < presetQuiet)) {
      return;
    }
    if (!pollDue(
      now - _pollEpoch,
      _lastDeviceRx - _pollEpoch,
      _lastPoll - _pollEpoch,
      waitForFull: specific || _requests.isNotEmpty || _quick == 0,
    )) {
      return;
    }
    Uint8List bytes;
    if (_requests.isNotEmpty) {
      final key = _requests.keys.first;
      bytes = _requests.remove(key)!;
      _specificRequest = bytes;
      _quick = 0;
    } else {
      final models = _probeModels.toList();
      final model =
          _deviceModel ??
          (models.isEmpty ? null : models[_probeIndex++ % models.length]);
      if (model == null) return;
      bytes = buildRequestAll(model);
      _specificRequest = null;
      _quick = (_quick + 1) % (quickPolls + 1);
    }
    _lastPoll = now;
    midi.send(bytes);
  }

  /// Nach einer Änderung sofort abfragen und die vollständige Antwort
  /// (~0,7 s, EQ und Dim stehen hinten) ohne schnelle Folgeabfragen
  /// durchlaufen lassen. Das Gerät bleibt die Quelle: Andere Clients sehen
  /// die Änderung erst, wenn das Gerät sie meldet.
  void _pollAfterWrite() {
    if (_specificRequest != null || _requests.isNotEmpty) return;
    _quick = quickPolls;
    final now = _clock.elapsed;
    if (now - _lastPoll >= afterWriteGap) _lastPoll = now - pollInterval;
  }

  /// Mindestabstand der Sofortabfrage zur vorigen Abfrage, damit eine
  /// Lautstärkerampe nicht jede Antwort abbricht.
  static const afterWriteGap = Duration(milliseconds: 50);

  void _resetDeviceState() {
    filter.reset();
    _deviceModel = null;
    _stateParams.clear();
    _stateNames.clear();
    _stateStatus = null;
    _probeModels.clear();
    _probeIndex = 0;
    _requests.clear();
    _specificRequest = null;
    _lastDeviceRx = _lastPoll = _clock.elapsed;
    _pollEpoch = _lastPoll;
    _quick = 0;
  }

  /// Gemeinsamer Sitzungseinstieg für TCP-WebSockets und In-Memory-Tests.
  void accept(WebSocket socket, {bool loopback = false, bool browser = false}) {
    if (_stopping) {
      unawaited(socket.close());
      return;
    }
    _ensureSessionRuntime();
    final peer = _Peer(socket, loopback: loopback, browser: browser);
    // Keine WebSocket-Pings: dart:io trennte damit laufende Sitzungen am
    // Tablet (Code 1001), obwohl Lebenszeichen ankamen. Tote Verbindungen
    // erkennt sessionTimeout über die Lebenszeichen der App.
    _peers.add(peer);
    _send(peer, 'hello', {
      'hostId': id,
      'name': name,
      'challenge': peer.challenge,
    });
    final timeout = Timer(const Duration(seconds: 10), () {
      if (peer.envelope == null) _drop(peer);
    });
    // Abbruch bleibt auch während eines asynchronen USB-Öffnens sichtbar.
    // Nur Datenverarbeitung wird serialisiert, onDone pausiert dabei nie.
    var work = Future<void>.value();
    peer.socket.listen(
      (frame) {
        work = work.then((_) => _receive(peer, frame));
      },
      onDone: () {
        timeout.cancel();
        if (peer.envelope != null && peer.active) {
          HostLog.write(
            'Client ${peer.clientName ?? '?'}: Verbindung beendet '
            '(Code ${peer.socket.closeCode}, ${peer.socket.closeReason ?? ''})',
          );
        }
        _drop(peer);
      },
      onError: (Object error) {
        timeout.cancel();
        HostLog.write('Client ${peer.clientName ?? '?'}: Socketfehler $error');
        _drop(peer);
      },
    );
  }

  /// Verbindung erst nach längerer Funkstille trennen. WLAN-Pakete kommen
  /// oft über eine Sekunde verzögert; der Lautstärkeschutz hängt allein an
  /// der kurzen Freigabe ([hostGrantLifetime]).
  static const sessionTimeout = Duration(seconds: 15);

  bool _sessionTimedOut(_Peer peer) {
    final last = peer.lastHeartbeat ?? peer.authenticatedAt;
    return last != null && _clock.elapsed - last >= sessionTimeout;
  }

  bool _leaseExpired(_Peer peer) {
    final last = peer.lastHeartbeat ?? peer.authenticatedAt;
    return last != null && _clock.elapsed - last >= hostGrantLifetime;
  }

  Future<void> _receive(_Peer peer, dynamic frame) async {
    if (!peer.active || _stopping) return;
    if (peer.envelope != null && peer.owner != null && peer.owner != this) {
      return peer.owner!._receive(peer, frame);
    }
    try {
      final message = decodeHostMessage(frame);
      if (peer.envelope != null) {
        if (!_sessions.contains(peer) ||
            !pairing.devices.containsKey(peer.deviceId) ||
            _sessionTimedOut(peer)) {
          _drop(peer);
          return;
        }
        final data = peer.envelope!.open(message);
        switch (data['type']) {
          case 'select_device':
            if (peer.supportsDeviceSelection) {
              await _root._selectDevice(peer, data['targetDevice']);
            }

          case 'device_state':
            if (peer.supportsDeviceSelection &&
                data['targetDevice'] == targetId &&
                data['deviceEpoch'] == peer.routeEpoch) {
              _sendDeviceState(peer);
            }

          case 'heartbeat':
            peer.lastHeartbeat = _clock.elapsed;
            if (_usbOpen && !_switchingDevice) filter.heartbeat(peer);
            analyzer.acknowledge(peer, data['af']);
          case 'release':
            filter.release(peer);
            _drop(peer);
          case 'player_subscribe':
            if (peer.browser) return;
            player.subscribe(
              peer,
              (type, payload) => _send(peer, type, payload),
              large: peer.loopback,
            );
          case 'player_unsubscribe':
            player.unsubscribe(peer);
          case 'player_command':
            if (peer.browser) return;
            player.command(peer, data['command']);
          case 'analyzer_start':
            final analyzerEpoch = peer.routeEpoch;
            unawaited(
              analyzer.start(
                peer,
                hostAnalyzerResolution(data['bandResolution']),
                (type, payload) {
                  if (peer.owner == this &&
                      _sessions.contains(peer) &&
                      (targetId == null || peer.routeEpoch == analyzerEpoch)) {
                    _send(peer, type, {
                      ...payload,
                      if (targetId != null) 'deviceEpoch': analyzerEpoch,
                    });
                  }
                },
                version:
                    negotiateHostAnalyzerVersion(data['analyzerVersion']) == 2
                    ? 2
                    : 1,
                bars: data['bars'] == true,
                minFrequency: data['minHz'] == 16 ? 16 : 20,
                dcBand: data['dcBand'] == true,
                sourcePair:
                    data['sourcePair'] is int &&
                        (data['sourcePair'] as int) >= 0 &&
                        (data['sourcePair'] as int) < 4
                    ? data['sourcePair'] as int
                    : 0,
                levelsOnly: data['levelsOnly'] == true,
                fps:
                    hostHasInterface &&
                        pairing.devices[peer.deviceId]?.local == true
                    ? (data['fps'] == 60 ? 60 : 30)
                    : null,
              ),
            );
          case 'analyzer_stop':
            await analyzer.stop(peer);
            if (data['requestId'] case final int request) {
              _send(peer, 'analyzer_stopped', {'requestId': request});
            }
          case 'midi':
            if (_switchingDevice ||
                (peer.supportsDeviceSwitch &&
                    data['deviceEpoch'] !=
                        (targetId == null
                            ? _usbGeneration
                            : peer.routeEpoch)) ||
                (data['deviceEpoch'] != null &&
                    data['deviceEpoch'] !=
                        (targetId == null
                            ? _usbGeneration
                            : peer.routeEpoch))) {
              return;
            }
            if (!_usbOpen) {
              _send(peer, 'usb_missing');
              return;
            }
            final requested = decodeMidi(data['data']);
            final bytes = filter.filter(
              requested,
              client: peer,
              localSetupAccess:
                  hostHasInterface &&
                  peer.loopback &&
                  pairing.devices[peer.deviceId]?.local == true,
            );
            if (filter.limited) _send(peer, 'volume_limited');
            if (bytes != null && peer.active && _sessions.contains(peer)) {
              if (bytes[5] == Adi2Cmd.request) {
                _request(bytes);
              } else {
                midi.send(bytes);
                _pollAfterWrite();
              }
            }
            // Tell only the writing client what the safety filter actually
            // forwarded. This is not a device confirmation. In particular the
            // last ramp tick must not look complete while the host is behind.
            if (requested.length >= 7 &&
                requested[5] == Adi2Cmd.paramsToDevice &&
                peer.active &&
                _sessions.contains(peer)) {
              _send(peer, 'midi_result', {
                'requested': base64Encode(requested),
                'sent': bytes == null ? null : base64Encode(bytes),
              });
            }
          default:
            throw const FormatException('Unbekannter Nachrichtentyp');
        }
        return;
      }
      if (message['type'] == 'pair') {
        final device = pairing.redeem(
          message['code'] as String,
          message['deviceId'] as String,
          peer.browser ? 'Browser' : message['name'] as String,
          browser: peer.browser,
        );
        if (device == null) {
          _send(peer, 'not_paired');
          _drop(peer);
          return;
        }
        try {
          await persist();
        } catch (_) {
          pairing.revoke(device.id);
          rethrow;
        }
        _send(peer, 'paired', {'key': device.key});
        _drop(peer);
        notifyListeners();
        return;
      }
      if (message['type'] != 'auth' ||
          DateTime.now().difference(peer.created) >=
              const Duration(seconds: 10)) {
        _send(peer, 'not_paired');
        _drop(peer);
        return;
      }
      final device = pairing.devices[message['deviceId']];
      if (device == null ||
          (device.local && !peer.loopback) ||
          (device.browser != peer.browser)) {
        _send(peer, 'not_paired');
        _drop(peer);
        return;
      }
      final context = authContext(
        id,
        device.id,
        peer.challenge,
        message['nonce'] as String,
      );
      if (!secureEquals(
        message['proof'] as String,
        hostMac(device.key, ['client', ...context]),
      )) {
        _send(peer, 'not_paired');
        _drop(peer);
        return;
      }
      if (!device.local &&
          _allSessions
                  .where((p) => pairing.devices[p.deviceId]?.local != true)
                  .length >=
              maxSessions) {
        _send(peer, 'busy');
        _drop(peer);
        return;
      }
      peer.supportsDeviceSwitch = message['deviceSwitchVersion'] == 1;
      peer.supportsDeviceSelection =
          peer.supportsDeviceSwitch && message['deviceSelectionVersion'] == 1;
      peer.deviceId = device.id;
      peer.clientName = device.name;
      if (message['targetDevice'] case final String target) {
        if (!secureEquals(
          message['targetProof'] as String? ?? '',
          hostMac(device.key, ['device', ...context, target]),
        )) {
          _drop(peer);
          return;
        }
      }
      final runtime = _root._runtime(message['targetDevice']) ?? _root;
      peer.owner = runtime;
      if (runtime.targetId != null) peer.routeEpoch = ++_root._routeSerial;
      runtime._sessions.add(peer); // reserve before the first await
      try {
        await runtime._openForPeer(peer);
      } catch (error) {
        final type = error is HostUsbException ? error.type : 'usb_busy';
        runtime.status = type == 'usb_missing'
            ? 'Kein ADI-2 gefunden'
            : 'USB-MIDI belegt';
        if (!peer.supportsDeviceSelection || !_multipleDevices) {
          _send(peer, type);
          _drop(peer);
          notifyListeners();
          return;
        }
      }
      if (!peer.active || !runtime._sessions.contains(peer) || _stopping) {
        return;
      }
      if (!_send(peer, 'authenticated', {
        'deviceName': runtime._deviceName ?? runtime.targetLabel ?? 'ADI-2',
        'deviceConnected': runtime._usbOpen,
        'deviceEpoch': runtime.targetId == null
            ? runtime._usbGeneration
            : peer.routeEpoch,
        if (_root.targetId != null) ...{
          'devices': _root.deviceList,
          'selectedDevice': runtime.targetId,
        },
        'analyzerVersion': hostAnalyzerVersion,
        'playerVersion': peer.browser ? 0 : hostPlayerVersion,
        'midiResultVersion': 1,
        if (_root.targetId != null) 'deviceStateVersion': 1,
        'alive': true,
        'analyzerPlatform': Platform.operatingSystem,
        'proof': hostMac(device.key, ['server', ...context]),
      })) {
        return;
      }
      peer.envelope = HostEnvelope(
        sessionKey(device.key, context),
        outgoing: 'server',
        incoming: 'client',
      );
      peer.authenticatedAt = _clock.elapsed;
      status = 'Clients verbunden';
      notifyListeners();
    } catch (error) {
      HostLog.write('Client ${peer.clientName ?? '?'} getrennt: $error');
      _drop(peer);
    }
  }

  bool _send(
    _Peer peer,
    String type, [
    Map<String, dynamic> payload = const {},
  ]) {
    try {
      final owner = peer.owner;
      peer.send(type, {
        ...payload,
        if (peer.supportsDeviceSelection &&
            owner?.targetId != null &&
            (type == 'midi' || type.startsWith('analyzer_'))) ...{
          'targetDevice': owner!.targetId,
          'deviceEpoch': payload['deviceEpoch'] ?? peer.routeEpoch,
        },
      });
      return true;
    } catch (_) {
      // Ein bereits schließender Socket darf den Broadcast nicht unterbrechen.
      _drop(peer);
      return false;
    }
  }

  void _drop(_Peer peer) {
    if (peer.owner != null && peer.owner != this) {
      peer.owner!._drop(peer);
      return;
    }
    if (!peer.active) return;
    peer.active = false;
    _root._peers.remove(peer);
    unawaited(peer.socket.close());
    if (!_sessions.remove(peer)) return;
    filter.release(peer);
    player.unsubscribe(peer);
    unawaited(analyzer.stop(peer));
    if (_sessions.isEmpty) {
      _resetDeviceState();
      if (status == 'Clients verbunden') status = 'Bereit';
      _closeTimer?.cancel();
      _closeTimer = Timer(closeDelay, () {
        _usbWork = _usbWork.catchError((Object _) {}).then((_) async {
          if (_sessions.isEmpty) {
            _usbOpen = false;
            _deviceName = null;
            await midi.close();
          }
        });
      });
    }
    notifyListeners();
  }

  void usbLost() {
    _deviceNotice?.cancel();
    _usbGeneration++;
    _resetDeviceState();
    _usbOpen = false;
    _deviceName = null;
    status = 'Kein ADI-2 gefunden';
    _usbWork = _usbWork.catchError((Object _) {}).then((_) => midi.close());
    devicePresent = false;
    for (final peer in _sessions.toList()) {
      if (peer.envelope != null &&
          peer.supportsDeviceSelection &&
          _multipleDevices) {
        _deviceMissing(peer);
        unawaited(analyzer.stop(peer));
      } else {
        _send(peer, 'usb_missing');
        _drop(peer);
      }
    }
    _root._announceDevices();
    notifyListeners();
  }

  Future<void> revoke(String deviceId) async {
    final previous = pairing.devices[deviceId];
    pairing.revoke(deviceId);
    for (final peer in _allSessions.toList()) {
      if (peer.deviceId == deviceId) {
        _send(peer, 'revoked');
        _drop(peer);
      }
    }
    try {
      await persist();
    } catch (_) {
      if (previous != null) pairing.devices[deviceId] = previous;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> stop() async {
    _stopping = true;
    _deviceNotice?.cancel();
    await _browserWork.catchError((Object _) {});
    await _browserAccess?.stop();
    filter.reset();
    _leaseTimer?.cancel();
    _pollTimer?.cancel();
    for (final peer in {..._peers, ..._sessions}.toList()) {
      _drop(peer);
    }
    _closeTimer?.cancel();
    await _rx?.cancel();
    await _server?.close(force: true);
    await _usbWork.catchError((Object _) {});
    _usbOpen = false;
    if (_parent == null) {
      for (final runtime in _devices.values) {
        runtime.removeListener(notifyListeners);
        await runtime.stop();
      }
      await player.dispose();
    }
    await analyzer.dispose();
    await midi.close();
  }
}
