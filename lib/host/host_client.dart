import 'host_midi_result.dart';
import 'host_devices.dart';
export 'host_devices.dart';

import 'dart:async';

import 'host_analyzer_protocol.dart';

import 'dart:convert';

import 'host_socket.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'host_protocol.dart';
import 'host_player_protocol.dart';
import '../media/now_playing.dart';

class HostCredentials {
  const HostCredentials(
    this.host,
    this.deviceId,
    this.key, {
    this.targetDevice,
  });
  final HostEndpoint host;
  final String deviceId, key;
  final String? targetDevice;
  HostCredentials forDevice(String id) =>
      HostCredentials(host, deviceId, key, targetDevice: id);
  Map<String, dynamic> toJson() => {
    'host': host.toJson(),
    'deviceId': deviceId,
    'key': key,
    if (targetDevice != null) 'targetDevice': targetDevice,
  };
  factory HostCredentials.fromJson(Map<String, dynamic> j) => HostCredentials(
    HostEndpoint.fromJson(j['host'] as Map<String, dynamic>),
    j['deviceId'] as String,
    j['key'] as String,
    targetDevice: j['targetDevice'] as String?,
  );
}

typedef HostSocketConnector = Future<WebSocket> Function(Uri uri);

Future<WebSocket> _connectHostSocket(Uri uri) => WebSocket.connect(
  uri.toString(),
  // Keine Kompression: verschlüsselte Nutzdaten, siehe Host.
  compression: CompressionOptions.compressionOff,
);

/// Abriss verwirft die gesamte Sitzung. Die nächste Verbindung verlangt
/// einen neuen Challenge-Response und einen neuen Geräteabgleich im Controller.
class HostClient extends ChangeNotifier {
  HostClient({HostSocketConnector? connectSocket, this.connectionLog})
    : _connectSocket = connectSocket ?? _connectHostSocket;
  final HostSocketConnector _connectSocket;
  final void Function(String)? connectionLog;

  /// Fixed diagnostic events only; never include frames, keys or credentials.
  void logConnectionEvent(String event) {
    try {
      connectionLog?.call(event);
    } catch (_) {
      // Diagnostics must never affect the transport.
    }
  }

  final packets = StreamController<Uint8List>.broadcast(sync: true);
  final midiResults = StreamController<HostMidiResult>.broadcast(sync: true);
  bool midiResultsAvailable = false;
  final analyzerEvents = StreamController<Map<String, dynamic>>.broadcast(
    sync: true,
  );

  /// Nur die Darstellung überbrücken; jede TCP-Sitzung wird neu authentifiziert.
  bool reconnecting = false;
  void setReconnecting(bool value) {
    if (reconnecting == value) return;
    reconnecting = value;
    if (!value && !connected) _clearPlayer();
    notifyListeners();
  }

  bool playerAvailable = false;
  NowPlayingInfo? playerInfo;
  final Set<Object> _playerOwners = {};
  Timer? _playerStopTimer;
  bool _playerSubscribed = false;
  void subscribePlayer(Object owner) {
    if (!playerAvailable || (!connected && !reconnecting)) return;
    _playerStopTimer?.cancel();
    _playerStopTimer = null;
    _playerOwners.add(owner);
    if (reconnecting) return;
    if (!_playerSubscribed) {
      _playerSubscribed = true;
      send('player_subscribe');
    }
  }

  void unsubscribePlayer(Object owner) {
    if (_playerOwners.remove(owner) && _playerOwners.isEmpty) {
      _playerStopTimer = Timer(const Duration(milliseconds: 500), () {
        _playerStopTimer = null;
        if (_playerSubscribed && connected) send('player_unsubscribe');
        _playerSubscribed = false;
        if (!reconnecting) playerInfo = null;
      });
    }
  }

  void playerCommand(String command) {
    if (connected &&
        !reconnecting &&
        playerAvailable &&
        _playerOwners.isNotEmpty &&
        hostPlayerCommands.contains(command)) {
      send('player_command', {'command': command});
    }
  }

  Map<String, dynamic>? linuxAudio;
  bool analyzerAvailable = false;
  int analyzerVersion = 0;
  String? analyzerPlatform;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  HostEnvelope? _envelope;
  Timer? _heartbeat;
  Completer<void>? _pendingConnection;
  bool _foreground = true;
  int _generation = 0;
  bool get connected => _envelope != null;
  String? deviceName, error;
  bool deviceChanging = false;
  bool? _deviceConnected;
  bool get deviceConnected =>
      connected &&
      !deviceChanging &&
      !needsDeviceSelection &&
      _deviceConnected != false;
  List<HostDevice> devices = const [];
  String? selectedDevice;
  final _deviceChoices = <String, String>{};
  bool _hasDeviceList = false;
  bool _deviceStateAvailable = false;
  String? _routeDevice, _pendingDevice;

  /// The host's legacy default route is not a user choice.
  bool get needsDeviceSelection =>
      _hasDeviceList &&
      selectedDevice == null &&
      credentials?.targetDevice == null;

  String _choiceKey(String hostId) => 'host_device_choice_v1.$hostId';

  Future<void> _rememberDevice(String id) async {
    final hostId = credentials!.host.id;
    _deviceChoices[hostId] = id;
    if (credentials!.targetDevice != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_choiceKey(hostId), id);
    } catch (_) {
      // A storage failure must not interrupt the authenticated session.
    }
  }

  void selectDevice(String id) {
    if (!connected ||
        deviceChanging ||
        selectedDevice == id ||
        !devices.any((d) => d.id == id && d.connected)) {
      return;
    }
    linkedOutputs = null;
    selectedDevice = id;
    unawaited(_rememberDevice(id));
    deviceRevision++;
    _syncDeviceRoute(refresh: _deviceStateAvailable);
    notifyListeners();
  }

  void _syncDeviceRoute({bool refresh = false}) {
    final target = selectedDevice;
    if (!_hasDeviceList || target == null || !connected) return;
    if (_routeDevice == target && !refresh) return;
    deviceChanging = true;
    if (_pendingDevice == target) return;
    _pendingDevice = target;
    send('select_device', {'targetDevice': target});
  }

  void _requestDeviceState() {
    if (!_deviceStateAvailable || !deviceConnected || selectedDevice == null) {
      return;
    }
    send('device_state', {
      'targetDevice': selectedDevice,
      'deviceEpoch': _deviceEpoch,
    });
  }

  bool _isCurrentDeviceData(Map<String, dynamic> data) =>
      deviceConnected &&
      (data['targetDevice'] == null ||
          data['targetDevice'] == selectedDevice) &&
      (data['deviceEpoch'] == null || data['deviceEpoch'] == _deviceEpoch);

  void _readDevices(Map<String, dynamic> data) {
    if (data['selectedDevice'] is String) {
      _routeDevice = data['selectedDevice'] as String;
    }
    if (data['devices'] != null) {
      _hasDeviceList = true;
      devices = HostDevice.decode(data['devices']);
      final previous = selectedDevice;
      final pinned = credentials!.targetDevice;
      final preferred = pinned ?? _deviceChoices[credentials!.host.id];
      if (pinned != null) {
        selectedDevice = pinned;
      } else if (preferred != null) {
        final remembered = devices
            .where((d) => d.id == preferred && d.connected)
            .firstOrNull;
        selectedDevice = remembered?.id;
      } else {
        final available = devices.where((d) => d.connected).toList();
        selectedDevice = available.length == 1 ? available.single.id : null;
      }
      if (preferred == null && selectedDevice != null) {
        unawaited(_rememberDevice(selectedDevice!));
      }
      if (connected && previous != selectedDevice) deviceRevision++;
      if (selectedDevice == null) {
        deviceChanging = false;
        _pendingDevice = null;
      }
    }
  }

  Set<int>? linkedOutputs;
  bool volumeLinkAvailable = false;
  int deviceRevision = 0;
  int analyzerRevision = 0;

  void setVolumeLinked(int address, bool on) => send('set_volume_link', {
    'address': address,
    'on': on,
    'deviceEpoch': _deviceEpoch,
  });
  int? _deviceEpoch;
  (String, int)? _lastDevice;
  bool _recordDeviceEpoch(String hostId, int? epoch) {
    final old = _lastDevice;
    _lastDevice = epoch == null ? null : (hostId, epoch);
    return old != null && old.$1 == hostId && old.$2 != epoch;
  }

  HostCredentials? credentials;
  String? get hostName => credentials?.host.name;

  static Future<HostCredentials> pair(
    HostEndpoint host,
    String code,
    String name, {
    HostSocketConnector? connectSocket,
  }) async {
    final socket = await (connectSocket ?? _connectHostSocket)(host.uri)
        .timeout(const Duration(seconds: 5));
    final messages = StreamIterator<dynamic>(socket);
    try {
      if (!await messages.moveNext().timeout(const Duration(seconds: 5))) {
        throw const FormatException('Host nicht erreichbar');
      }
      final hello = decodeHostMessage(messages.current);
      if (hello['type'] != 'hello' ||
          (host.id.isNotEmpty && hello['hostId'] != host.id)) {
        throw const FormatException('Host-ID stimmt nicht ueberein');
      }
      final deviceId = randomToken(16);
      socket.add(
        jsonEncode({
          'type': 'pair',
          'code': code,
          'deviceId': deviceId,
          'name': name,
        }),
      );
      if (!await messages.moveNext().timeout(const Duration(seconds: 5))) {
        throw const FormatException('Kopplung abgebrochen');
      }
      final reply = decodeHostMessage(messages.current);
      if (reply['type'] != 'paired') throw FormatException('${reply['type']}');
      return HostCredentials(
        HostEndpoint(
          id: hello['hostId'] as String,
          name: hello['name'] as String,
          address: host.address,
          port: host.port,
          secure: host.secure,
        ),
        deviceId,
        reply['key'] as String,
      );
    } finally {
      await messages.cancel();
      await socket.close();
    }
  }

  Future<void> connect(HostCredentials value) async {
    _disconnect(preservePresentation: reconnecting);
    credentials = value;
    error = null;
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_choiceKey(value.host.id));
      if (saved != null) _deviceChoices[value.host.id] = saved;
    } catch (_) {}
    if (generation != _generation) return;
    final ready = Completer<void>();
    _pendingConnection = ready;
    WebSocket? socket;
    try {
      socket = await _connectSocket(value.host.uri)
          .timeout(const Duration(seconds: 5));
      if (generation != _generation) {
        await socket.close();
        return;
      }
      _socket = socket;
      String? key;
      List<String>? context;
      _subscription = socket.listen(
        (frame) {
          if (generation != _generation) return;
          _lastReceived.reset();
          try {
            final message = decodeHostMessage(frame);
            if (_envelope != null) {
              final data = _envelope!.open(message);
              if (data['type'] == 'linux_audio') {
                linuxAudio = Map<String, dynamic>.from(data)..remove('type');
                notifyListeners();
              }
              if (data['type'] == 'device_missing' ||
                  data['type'] == 'usb_missing') {
                if (_deviceConnected == false) return;
                logConnectionEvent('Am Host wurde kein ADI-2 gefunden');
                _deviceConnected = false;
                deviceChanging = false;
                deviceName = null;
                _deviceEpoch = data['deviceEpoch'] as int?;
                deviceRevision++;
                notifyListeners();
              }
              if (data['type'] == 'devices') {
                _readDevices(data);
                _syncDeviceRoute();
                notifyListeners();
              }
              if (data['type'] == 'device_changing' ||
                  data['type'] == 'device_changed') {
                if (data['type'] == 'device_changed' &&
                    _deviceConnected == false) {
                  logConnectionEvent('ADI-2 am Host verbunden');
                }
                _readDevices(data);
                deviceChanging =
                    data['type'] == 'device_changing' ||
                    (_hasDeviceList &&
                        selectedDevice != null &&
                        selectedDevice != _routeDevice);
                if (!deviceChanging) _pendingDevice = null;
                _deviceConnected = !deviceChanging;
                _deviceEpoch = data['deviceEpoch'] as int?;
                _recordDeviceEpoch(value.host.id, _deviceEpoch);
                deviceName = deviceChanging
                    ? null
                    : data['deviceName'] as String;
                deviceRevision++;
                notifyListeners();
                if (data['type'] == 'device_changed') _requestDeviceState();
              }
              if (data['type'] == 'player_state' &&
                  playerAvailable &&
                  _playerSubscribed) {
                // Ein unlesbarer Player-Status trennt nie die Verbindung.
                try {
                  playerInfo = decodeHostPlayerState(data, playerInfo);
                  notifyListeners();
                } on FormatException catch (e) {
                  debugPrint('Player-Status verworfen: $e');
                }
              }
              if (data['type'] == 'analyzer_reset' &&
                  _isCurrentDeviceData(data)) {
                analyzerRevision++;
                notifyListeners();
              }
              if (data['type'] == 'analyzer_stopped') {
                _analyzerStops.remove(data['requestId'])?.complete();
              }
              if (data['type'] == 'analyzer_metadata' ||
                  data['type'] == 'analyzer_frame' ||
                  data['type'] == 'analyzer_error') {
                if (_isCurrentDeviceData(data)) {
                  if (data['type'] == 'analyzer_frame') {
                    analyzerFramesReceived++;
                  }
                  analyzerEvents.add(data);
                }
              }
              if (data['type'] == 'volume_link' && _isCurrentDeviceData(data)) {
                final outputs = data['outputs'];
                if (outputs is List &&
                    outputs.every((a) => const [3, 6, 9].contains(a))) {
                  linkedOutputs = outputs.cast<int>().toSet();
                  notifyListeners();
                }
              }
              if (data['type'] == 'midi' && _isCurrentDeviceData(data)) {
                packets.add(decodeMidi(data['data']));
              }
              if (data['type'] == 'midi_result') {
                midiResults.add(HostMidiResult.decode(data));
              }
              if (data['type'] == 'usb_busy' || data['type'] == 'revoked') {
                throw FormatException('${data['type']}');
              }
            } else if (message['type'] == 'hello') {
              if (message['hostId'] != value.host.id) {
                throw const FormatException('Host-ID stimmt nicht ueberein');
              }
              context = authContext(
                value.host.id,
                value.deviceId,
                message['challenge'] as String,
                randomToken(),
              );
              key = sessionKey(value.key, context!);
              socket!.add(
                jsonEncode({
                  'type': 'auth',
                  'deviceSwitchVersion': 1,
                  'deviceSelectionVersion': 1,
                  if (value.targetDevice ?? _deviceChoices[value.host.id]
                      case final String target) ...{
                    'targetDevice': target,
                    'targetProof': hostMac(value.key, [
                      'device',
                      ...context!,
                      target,
                    ]),
                  },
                  'deviceId': value.deviceId,
                  'nonce': context!.last,
                  'proof': hostMac(value.key, ['client', ...context!]),
                }),
              );
            } else if (message['type'] == 'authenticated' && key != null) {
              if (!secureEquals(
                message['proof'] as String,
                hostMac(value.key, ['server', ...context!]),
              )) {
                throw const FormatException('Host-Nachweis ungueltig');
              }
              _readDevices(message);
              _deviceConnected = message['deviceConnected'] != false;
              deviceName = _deviceConnected == false
                  ? null
                  : message['deviceName'] as String;
              _deviceEpoch = message['deviceEpoch'] as int?;
              // A switch during a network outage must also clear the old
              // controller, even if both devices have the same port name.
              if (_recordDeviceEpoch(value.host.id, _deviceEpoch)) {
                deviceRevision++;
              }
              deviceChanging = false;
              midiResultsAvailable = message['midiResultVersion'] == 1;
              volumeLinkAvailable = message['volumeLinkVersion'] == 1;
              _deviceStateAvailable = message['deviceStateVersion'] == 1;
              analyzerVersion = negotiateHostAnalyzerVersion(
                message['analyzerVersion'],
              );
              analyzerAvailable = analyzerVersion > 0;
              playerAvailable =
                  !kIsWeb &&
                  negotiateHostPlayerVersion(message['playerVersion']) > 0;
              analyzerPlatform = message['analyzerPlatform'] as String?;
              _envelope = HostEnvelope(
                key!,
                outgoing: 'client',
                incoming: 'server',
              );
              _syncDeviceRoute();
              // Initialize controller listeners before the host's snapshot can
              // arrive, including the saved route on a fresh page load.
              if (_deviceStateAvailable && deviceConnected) deviceRevision++;
              _startHeartbeat();
              _startSilenceWatch(message['alive'] == true);
              ready.complete();
              logConnectionEvent('Verbunden');
              if (_deviceConnected == false) {
                logConnectionEvent('Am Host wurde kein ADI-2 gefunden');
              }
              notifyListeners();
              _requestDeviceState();
            } else {
              throw FormatException('${message['type']}');
            }
          } catch (e) {
            if (!ready.isCompleted) ready.completeError(e);
            _lost(e.toString(), cause: 'Nachrichtenfehler');
          }
        },
        onDone: () {
          if (generation != _generation) return;
          if (!ready.isCompleted) {
            ready.completeError(StateError('Host getrennt'));
          }
          _lost(
            'Host getrennt (Code ${socket?.closeCode}, '
            '${socket?.closeReason ?? ''})',
          );
        },
        onError: (Object e) {
          if (generation != _generation) return;
          if (!ready.isCompleted) ready.completeError(e);
          _lost(e.toString(), cause: 'Socketfehler');
        },
      );
      await ready.future.timeout(const Duration(seconds: 8));
    } catch (_) {
      if (generation == _generation) {
        _disconnect(preservePresentation: reconnecting);
      }
      rethrow;
    } finally {
      if (identical(_pendingConnection, ready)) _pendingConnection = null;
    }
  }

  final _lastReceived = Stopwatch()..start();
  Timer? _silenceWatch;

  /// Bei ausbleibenden Lebenszeichen entscheidet der Transport-Watchdog.
  /// MIDI-/Analyzer-Watchdogs dürfen ihm keinen sichtbaren Reset vorwegnehmen.
  bool get awaitingSilenceTimeout =>
      _silenceWatch != null && _lastReceived.elapsed >= hostAliveInterval * 2;

  /// Erkennt Verbindungen, bei denen nur noch die App sendet, aber vom Host
  /// nichts mehr ankommt (WLAN hält einzelne Verbindungen fest). Nur bei
  /// Hosts, die regelmäßig 'alive' senden.
  void _startSilenceWatch(bool hostSendsAlive) {
    _silenceWatch?.cancel();
    _silenceWatch = null;
    if (!hostSendsAlive) return;
    _lastReceived.reset();
    _silenceWatch = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_foreground || !connected) {
        _lastReceived.reset();
        return;
      }
      if (_lastReceived.elapsed >= hostSilenceTimeout) {
        _lost('Host antwortet nicht', cause: 'keine Lebenszeichen');
      }
    });
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    if (!_foreground || !connected) return;
    _sendHeartbeat();
    _heartbeat = Timer.periodic(hostHeartbeatInterval, (_) => _sendHeartbeat());
  }

  /// Empfangene Analyzer-Bilder seit dem letzten analyzer_start; der Host
  /// drosselt damit, wenn Bilder sich im WLAN stauen.
  int analyzerFramesReceived = 0;

  int _analyzerStopSerial = 0;
  final _analyzerStops = <int, Completer<void>>{};

  /// Local device-window switches wait for native capture teardown before
  /// opening another route. Other subscribers keep their shared recording.
  Future<void> stopAnalyzerAndWait() async {
    if (!connected || !analyzerAvailable) return;
    final request = ++_analyzerStopSerial;
    final done = Completer<void>();
    _analyzerStops[request] = done;
    send('analyzer_stop', {'requestId': request});
    try {
      await done.future.timeout(const Duration(seconds: 5));
    } finally {
      _analyzerStops.remove(request);
    }
  }

  void _sendHeartbeat() => send('heartbeat', {'af': analyzerFramesReceived});

  void setForeground(bool value) {
    _foreground = value;
    _heartbeat?.cancel();
    if (value) {
      _startHeartbeat();
    } else {
      send('release');
    }
  }

  void send(String type, [Map<String, dynamic> payload = const {}]) {
    if (_hasDeviceList &&
        (needsDeviceSelection || deviceChanging) &&
        (type == 'midi' || type == 'analyzer_start')) {
      return;
    }
    if (type == 'analyzer_start') analyzerFramesReceived = 0;
    final envelope = _envelope, socket = _socket;
    if (envelope == null || socket == null) return;
    try {
      socket.add(envelope.seal(type, payload));
    } catch (error) {
      _lost(error.toString(), cause: 'Sendefehler');
    }
  }

  void sendMidi(Uint8List bytes) {
    if (deviceChanging || !deviceConnected) return;
    send('midi', {
      'data': base64Encode(bytes),
      if (_deviceEpoch != null) 'deviceEpoch': _deviceEpoch,
    });
  }

  void _lost(String why, {String cause = 'Socket geschlossen'}) {
    // Im Logcat sichtbar (auch Release), damit Abbrüche nachvollziehbar sind.
    debugPrint('Host-Verbindung verloren: $why');
    logConnectionEvent('Verbindung verloren ($cause)');
    error = why;
    _disconnect(preservePresentation: true);
    if (!reconnecting) _clearPlayer();
  }

  void disconnect() {
    error = null;
    reconnecting = false;
    _disconnect();
  }

  void _disconnect({bool preservePresentation = false}) {
    final pending = _pendingConnection;
    _pendingConnection = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
    _generation++;
    _heartbeat?.cancel();
    _heartbeat = null;
    _silenceWatch?.cancel();
    _silenceWatch = null;
    _envelope = null;
    _subscription?.cancel();
    _subscription = null;
    _socket?.close();
    _socket = null;
    for (final done in _analyzerStops.values) {
      done.completeError(StateError('Analyzer connection closed'));
    }
    _analyzerStops.clear();
    linuxAudio = null;
    _deviceConnected = null;
    deviceName = null;
    devices = const [];
    linkedOutputs = null;
    volumeLinkAvailable = false;
    _hasDeviceList = false;
    _deviceStateAvailable = false;
    _routeDevice = null;
    _pendingDevice = null;
    selectedDevice = null;
    deviceChanging = false;
    _deviceEpoch = null;
    if (!preservePresentation) _clearPlayer();
    _playerSubscribed = false;
    analyzerAvailable = false;
    midiResultsAvailable = false;
    analyzerVersion = 0;
    analyzerPlatform = null;
    notifyListeners();
  }

  void _clearPlayer() {
    playerAvailable = false;
    playerInfo = null;
    _playerStopTimer?.cancel();
    _playerStopTimer = null;
    _playerSubscribed = false;
    _playerOwners.clear();
  }

  @override
  void dispose() {
    disconnect();
    packets.close();
    midiResults.close();
    analyzerEvents.close();
    super.dispose();
  }
}
