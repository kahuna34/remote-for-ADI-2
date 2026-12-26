import 'package:adi2_remote/ui/linux_audio_settings.dart';

import 'linux_audio_rate.dart';
import 'linux_child_shutdown.dart';

import 'package:adi2_remote/analyzer/linux_capture_activity.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';

// Die kompatible API der bereits eingetragenen Desktop-Pakete hält alle
// Fenster- und Tray-Aufrufe an einer Stelle.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bonsoir/bonsoir.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:adi2_remote/host/host_pairing.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart' show buildTheme, dts;

import 'package:adi2_remote/update/update_check.dart';
import 'package:adi2_remote/update/open_update.dart';

import 'package:adi2_remote/main.dart' show Adi2RemoteApp;
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/app_info.dart';
import 'package:adi2_remote/ui/eq_display_mode.dart';
import 'package:adi2_remote/ui/responsive_layout.dart';

import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:adi2_remote/app_settings.dart';

import 'auxiliary_window_arguments.dart';

import 'auxiliary_windows.dart';
import 'window_preferences.dart';

import 'host_preferences.dart';

import 'package:adi2_remote/desktop/host_interface.dart';
import 'package:adi2_remote/desktop/desktop_autostart.dart';
import 'package:adi2_remote/desktop/window_resize.dart';
import 'package:adi2_remote/desktop/desktop_host_selection.dart';

import 'desktop_activation.dart';
import 'desktop_instance.dart';
import 'host_startup.dart';
import 'host_info.dart';

import 'host_menu.dart';
import 'host_tray.dart';
import 'host_update.dart';

import 'package:adi2_remote/update/app_updates.dart';

import 'autostart.dart';
import 'desktop_midi.dart';
import 'desktop_pairing_card.dart';
import 'lan_address.dart';
import 'browser_access.dart';
import 'browser_pairing_controls.dart';
import 'host_log.dart';
import 'host_server.dart';
import 'host_devices.dart';
import 'device_window_routes.dart';

import 'package:adi2_remote/device/adi2_controller.dart';

import 'host_device_startup.dart';
import 'window_height.dart';
import 'desktop_device_start_page.dart';

import 'package:adi2_remote/desktop/desktop_windows.dart';

final _hostAppKey = GlobalKey<_HostAppState>();
final _windowReady = Completer<void>();
final _appMounted = Completer<void>();
DesktopInstance? _instance;
final _surfaceUpdates = Completer<UpdateCheck>();
bool get _usesHostUpdates => Platform.isMacOS || Platform.isWindows;
final _hostSelection = Completer<DesktopHostSelection>();
final _hostDevices = Completer<HostDevices>();
String get _releaseVersion => Platform.isLinux ? appVersion : hostVersion;
Future<HostPreferences> _preferences() async => HostPreferences(
  await SharedPreferences.getInstance(),
  platform: Platform.operatingSystem,
);

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (hostHasInterface) {
    AuxiliaryWindowArguments? window;
    try {
      window = AuxiliaryWindowArguments.parse(arguments);
    } on FormatException {
      stderr.writeln('Invalid auxiliary window arguments');
      exit(64);
    }
    if (window != null) {
      try {
        await runAuxiliaryWindow(window);
      } catch (_) {
        // Do not leave an invisible Flutter process after a failed handshake,
        // and never print socket responses or local credentials.
        stderr.writeln('Local auxiliary window startup failed');
        exit(1);
      }
      return;
    }
    final windowPreferences = WindowPreferenceService(
      SharedPreferencesStorePlatform.instance,
    );
    if (opensSurfaceAtStartup(arguments)) {
      await DesktopActivation.prepareSecondLaunch();
    }
    _instance = await DesktopInstance.acquire(
      runtimeDirectory: DesktopInstance.runtimeDirectory,
      onWindowRequest: (kind, request) async {
        if (Platform.isLinux && request['method'] == 'quit') {
          await _windowReady.future;
          unawaited(_hostAppKey.currentState!._quitLinux());
          return true;
        }
        if (kind == AuxiliaryWindow.device &&
            const ['openDevice', 'switchDevice'].contains(request['method'])) {
          final fleet = await _hostDevices.future;
          final target = request['targetDevice'];
          if (target is! String || !fleet.devices.containsKey(target)) {
            throw const FormatException('Unknown window device');
          }
          await _windowReady.future;
          final app = _hostAppKey.currentState!;
          if (request['method'] == 'openDevice') {
            await app._selectMidiDevice(target);
            return true;
          }
          final window = request['windowId'];
          if (window is! String ||
              app._deviceRoutes.deviceFor(window) == null) {
            throw const FormatException('Unknown device window');
          }
          final switched = await app._deviceRoutes.select(window, target);
          return switched
              ? {...fleet.local!.forDevice(target).toJson(), 'local': true}
              : null;
        }
        if (kind == AuxiliaryWindow.device &&
            request['method'] == 'pairClient') {
          await _windowReady.future;
          HostLog.write(trf('Menü: {key}', {'key': 'pair (device window)'}));
          await _hostAppKey.currentState!._show(true);
          return true;
        }
        if (request['method'] == 'credentials') {
          final selection = await _hostSelection.future.timeout(
            const Duration(seconds: 15),
          );
          final target = request['targetDevice'] as String?;
          if (target != null) {
            final fleet = await _hostDevices.future;
            if (!fleet.devices.containsKey(target) || fleet.local == null) {
              throw const FormatException('Unknown window device');
            }
            return {...fleet.local!.forDevice(target).toJson(), 'local': true};
          }
          if (selection.isLocal) {
            final fleet = await _hostDevices.future;
            final device = selection.current?.targetDevice ?? fleet.primaryId;
            if (device != null) {
              return {
                ...selection.local.forDevice(device).toJson(),
                'local': true,
              };
            }
          }
          return selection.windowCredentials();
        }
        return windowPreferences.handle(kind, request);
      },
      show: opensSurfaceAtStartup(arguments),
      onShow: () async {
        await _windowReady.future;
        await _hostAppKey.currentState?._openSurface();
      },
    );
    if (_instance == null) exit(0);
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    EqDisplayMode.setTablet(
      view.physicalSize.shortestSide / view.devicePixelRatio >=
          tabletBreakpoint,
    );
    EqDisplayMode.initialize();
  }
  HostLog.write(
    'Start $_releaseVersion ${Platform.operatingSystem} args=$arguments',
  );
  FlutterError.onError = (details) {
    HostLog.write('Flutter-Fehler: ${details.exceptionAsString()}');
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    HostLog.write('Fehler: $error');
    return false;
  };
  await AppLang.instance.load();
  final prefs = await _preferences();
  await prefs.migrate();
  var id = prefs.getString('host_id');
  if (id == null) {
    id = randomToken(16);
    if (!await prefs.setString('host_id', id)) throw StateError('Host-ID');
  }
  final pairing = HostPairing();
  final saved = jsonDecode(prefs.getString('paired_devices') ?? '[]') as List;
  for (final data in saved) {
    final device = PairedDevice.fromJson(data as Map<String, dynamic>);
    pairing.devices[device.id] = device;
  }
  final midi = DesktopMidi(
    enumerateAll: true,
    preferredDevice: prefs.getString('midi_device'),
    savePreferredDevice: (key) async {
      if (!await prefs.setString('midi_device', key)) {
        throw StateError('MIDI preference persistence failed');
      }
    },
  );
  try {
    await midi.detect();
  } catch (_) {
    /* Retry through periodic discovery. */
  }
  final firstDevice = midi.devices
      .where((d) => d.id == midi.selectedDevice)
      .firstOrNull;
  if (firstDevice != null) {
    midi.preferredDevice = firstDevice.key;
    midi.pinned = true;
  }
  late final HostServer server;
  final audioRate = Platform.isLinux
      ? LinuxAudioRate(
          system: NativeLinuxAudioSystem(),
          configHome:
              Platform.environment['XDG_CONFIG_HOME'] ??
              '${Platform.environment['HOME']}/.config',
          restartCapture: () => server.restartAudioCaptures(),
          withCapturesPaused: (action) =>
              server.withAudioCapturesPaused(action),
          stopCaptures: () => server.stopAudioCaptures(),
          save: (rate, follow) async {
            await prefs.setInt('usb_rate', rate);
            await prefs.setBool('follow_spdif', follow);
          },
          saveForced: (mark) async {
            if (mark == null) {
              await prefs.remove('usb_rate_forced');
            } else {
              await prefs.setString('usb_rate_forced', mark);
            }
          },
        )
      : null;
  if (audioRate != null) {
    final savedRate = prefs.getInt('usb_rate') ?? 0;
    audioRate.selectedRate = linuxUsbRates.contains(savedRate) ? savedRate : 0;
    // A previous session cannot authorize a new global rate change.
    audioRate.followSpdif = false;
    await audioRate.detect();
  }
  server = HostServer(
    audioRate: audioRate,
    id: id,
    name: Platform.localHostname,
    pairing: pairing,
    midi: midi,
    analyzer: firstDevice == null ? null : deviceAnalyzer(firstDevice),
    persist: () async {
      if (!await prefs.setString(
        'paired_devices',
        jsonEncode(pairing.devices.values.map((d) => d.toJson()).toList()),
      )) {
        throw StateError('Persistenz');
      }
    },
  );
  // Needs the server: releasing the rate restarts a running recording.
  if (audioRate != null) {
    unawaited(audioRate.resumeLeftover(prefs.getString('usb_rate_forced')));
  }
  if (firstDevice != null) {
    server.describeDevice(hostDeviceId(firstDevice.key), firstDevice.label);
  }
  HostCredentials? localHost;
  if (hostHasInterface) {
    final local = pairing.ensureLocal();
    await server.persist();
    // The actual (possibly fallback) TCP port is filled after server.start().
    localHost = HostCredentials(
      HostEndpoint(id: id, name: server.name, address: '127.0.0.1', port: 0),
      local.id,
      local.key,
    );
  }
  midi.onLost = server.usbLost;
  String? discoveryError;
  try {
    await server.start();
  } on SocketException catch (error) {
    // Auch wenn der Ausweichport nicht gebunden werden kann, bleibt das
    // Tray-Menü zum Anzeigen des Fehlers und zum Beenden verfügbar.
    discoveryError = trf('Host-Fehler {fehler}', {'fehler': error});
    server.status = discoveryError;
  }
  if (prefs.getBool('browser_access') ?? false) {
    try {
      await server.setBrowserEnabled(
        true,
        secure: prefs.getBool('browser_https') ?? false,
      );
    } catch (_) {
      discoveryError = tr('Browser-Zugang konnte nicht gestartet werden');
    }
  }
  final broadcast = BonsoirBroadcast(
    printLogs: false,
    service: BonsoirService(
      name: server.name,
      type: hostServiceType,
      port: server.port,
      attributes: {'id': id, 'version': '1'},
    ),
  );
  if (server.port != 0) {
    try {
      await broadcast.initialize().timeout(const Duration(seconds: 5));
      await broadcast.start().timeout(const Duration(seconds: 5));
    } catch (_) {
      discoveryError = Platform.isLinux
          ? tr(
              'Netzwerksuche fehlgeschlagen. avahi-daemon installieren und starten; manuelle Adresse verwenden.',
            )
          : tr('Netzwerksuche fehlgeschlagen. Manuelle Adresse verwenden.');
    }
  }
  if (localHost != null) {
    localHost = HostCredentials(
      HostEndpoint(
        id: id,
        name: server.name,
        address: '127.0.0.1',
        port: server.port,
      ),
      localHost.deviceId,
      localHost.key,
    );
    if (server.targetId != null) {
      localHost = localHost.forDevice(server.targetId!);
    }
    final selection = DesktopHostSelection(localHost);
    await selection.load();
    _hostSelection.complete(selection);
  }
  final fleet = HostDevices(
    server: server,
    primary: midi,
    local: localHost,
    startup: HostDeviceStartup(prefs),
  );
  _hostDevices.complete(fleet);
  try {
    await fleet.refresh();
  } catch (_) {
    /* Discovery retries after startup. */
  }
  if (_usesHostUpdates) {
    AppUpdates.instance.useHostChecker(
      _surfaceUpdates.future,
      onEnabledChanged: (value) async {
        await (await _preferences()).setBool('host_update_check', value);
        await _hostAppKey.currentState?._menu();
      },
    );
  }
  runApp(
    HostApp(
      key: _hostAppKey,
      localHost: localHost,
      desktopSelection: hostHasInterface ? await _hostSelection.future : null,
      server: server,
      fleet: fleet,
      midi: midi,
      broadcast: broadcast,
      discoveryError: discoveryError,
    ),
  );
  // Das Fenster erst nach dem Start des Servers einrichten: Auf macOS kann das
  // Fenster-Plugin vor dem ersten Frame warten.
  unawaited(() async {
    await _setupWindow();
    await _appMounted.future;
    _windowReady.complete();
    if (hostHasInterface && opensSurfaceAtStartup(arguments)) {
      await _hostAppKey.currentState?._openSurface();
    }
  }());
}

Future<void> _setupWindow() async {
  try {
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    await windowManager.setSkipTaskbar(true);
    await windowManager.setTitle('Remote for ADI-2');
    if (hostHasInterface) {
      // Mindesthöhe 560: Am Desktop gilt ab 600 px Breite immer die
      // Tablet-Geometrie (kein Umschalten nach der Höhe); sie braucht in
      // „Nur Gerät“ etwa 510 px Innenhöhe.
      await windowManager.setMinimumSize(const Size(640, 560));
      final prefs = await _preferences();
      dynamic bounds;
      try {
        final fleet = await _hostDevices.future;
        bounds = jsonDecode(
          prefs.getString('device_${fleet.primaryId}_window_bounds') ??
              prefs.getString('window_bounds') ??
              'null',
        );
      } on FormatException {
        // Fall back to the default geometry after an interrupted preferences write.
      }
      if (bounds is List &&
          bounds.length == 4 &&
          bounds.every((v) => v is num && v.isFinite) &&
          bounds[2] >= 640 &&
          bounds[3] >= 560) {
        await restoreBounds(
          windowManager,
          Rect.fromLTWH(
            (bounds[0] as num).toDouble(),
            (bounds[1] as num).toDouble(),
            (bounds[2] as num).toDouble(),
            (bounds[3] as num).toDouble(),
          ),
        );
      } else {
        await windowManager.setSize(const Size(1200, 800));
        await windowManager.center();
      }
    } else {
      await windowManager.setSize(const Size(440, 600));
    }
    await windowManager.hide();
  } catch (_) {
    // Ohne Fensterfunktionen bleibt der Host über das Menü erreichbar.
  }
}

class HostApp extends StatefulWidget {
  const HostApp({
    super.key,
    required this.server,
    required this.fleet,
    required this.midi,
    required this.broadcast,
    this.discoveryError,
    this.localHost,
    this.desktopSelection,
    this.autostart,
    this.lanAddresses = hostLanAddresses,
    this.tray,
    this.window,
    this.deviceWindows,
  });
  final HostCredentials? localHost;
  final DesktopHostSelection? desktopSelection;
  final HostAutostart? autostart;
  final Future<List<InternetAddress>> Function() lanAddresses;
  final TrayManager? tray;
  final WindowManager? window;
  final DesktopAuxiliaryWindows Function(String deviceId, String windowId)?
  deviceWindows;
  final HostServer server;
  final HostDevices fleet;
  final DesktopMidi midi;
  final BonsoirBroadcast broadcast;
  final String? discoveryError;
  @override
  State<HostApp> createState() => _HostAppState();
}

class _HostAppState extends State<HostApp> with TrayListener, WindowListener {
  late final _tray = HostTray(legacy: widget.tray);
  WindowManager get _window => widget.window ?? windowManager;
  late DesktopAuxiliaryWindows? _desktopWindows =
      hostHasInterface && widget.localHost != null
      ? DesktopAuxiliaryWindows()
      : null;
  final _deviceWindows = <String, DesktopAuxiliaryWindows>{};
  int _nextDeviceWindow = 0;
  String? _mainDeviceId;
  late final _surfaceController = Adi2Controller(
    host: HostClient(
      connectionLog: (event) => HostLog.write('Oberfläche: $event'),
    ),
    localHost: widget.localHost,
    desktopSelection: widget.desktopSelection,
  );
  late final DeviceWindowRoutes _deviceRoutes = DeviceWindowRoutes(
    present: (window) async {
      if (window == 'main') {
        await _presentSurface();
      } else {
        await _deviceWindows[window]!.open(AuxiliaryWindow.device);
      }
    },
    // Child callers apply the returned credentials in their own process.
    change: (window, device) async {
      if (window == 'main') await _changeMainDevice(device);
    },
    create: (device) async {
      if (device == widget.fleet.primaryId && !_surfaceCreated) {
        _mainDeviceId = device;
        await _presentSurface();
        return 'main';
      }
      final window = hostDeviceId('device-window:${_nextDeviceWindow++}');
      final windows =
          widget.deviceWindows?.call(device, window) ??
          DesktopAuxiliaryWindows(deviceId: device, windowId: window);
      _deviceWindows[window] = windows;
      windows.addListener(() {
        if (!windows.isOpen(AuxiliaryWindow.device)) {
          _deviceRoutes.remove(window);
          _deviceWindows.remove(window);
        }
      });
      try {
        await windows.open(AuxiliaryWindow.device);
      } catch (_) {
        _deviceWindows.remove(window);
        rethrow;
      }
      return window;
    },
  );

  Future<void> _changeMainDevice(String id) async {
    _geometrySave?.cancel();
    _surfaceController.stopAllVolumeRamps();
    await _storeGeometry();
    await _surfaceController.host.stopAnalyzerAndWait();
    // Disconnect before settings are reloaded; pending work from the previous
    // device must never be replayed against the new route.
    await _surfaceController.saveOfflineState();
    _surfaceController.disconnect();
    await _desktopWindows?.closeAll();
    _desktopWindows = DesktopAuxiliaryWindows();
    _mainDeviceId = id;
    AppSettings.instance.devicePreferenceNamespace =
        '${hostPreferencePrefixFor(Platform.operatingSystem)}device_${id}_preferences';
    await AppSettings.instance.load(reload: true);
    await _surfaceController.connectHost(
      widget.localHost!.forDevice(id),
      readOnlySync: true,
    );
    if (mounted) setState(() {});
    await _updateDeviceTitle();
  }

  Future<void> _switchDevice(String id) async {
    if (_choosingBusy) return;
    setState(() => _choosingBusy = true);
    try {
      if (_surfaceController.offline) {
        await _changeMainDevice(id);
        _deviceRoutes.attach('main', id);
      } else {
        await _deviceRoutes.select('main', id);
      }
    } finally {
      if (mounted) setState(() => _choosingBusy = false);
    }
  }

  Future<void> _updateDeviceTitle() async {
    final id = _mainDeviceId ?? widget.fleet.primaryId;
    final device = widget.fleet.devices[id];
    if (device == null) return;
    final connected = server.deviceList.any(
      (d) => d['id'] == id && d['connected'] == true,
    );
    await _window.setTitle(
      '${device.label}${connected ? '' : ' · ${tr('Getrennt')}'}',
    );
  }

  bool _choosingDevice = false, _choosingBusy = false;
  int _managementRequest = 0;
  Future<void> _openDevice(String id) async {
    final request = _managementRequest;
    await widget.fleet.startup?.choose(id);
    await widget.fleet.activateDevice(id);
    final selection = widget.desktopSelection;
    if (_choosingDevice && selection != null && !selection.isLocal) {
      await selection.select(selection.local);
    }
    if (!mounted || request != _managementRequest) return;
    await _deviceRoutes.open(id);
    // A pairing action made while the child handshake was pending wins over
    // the old request to hide the chooser/main window.
    if (!mounted || request != _managementRequest) return;
    if (_mainDeviceId == id) return;
    if (_choosingDevice || (_management && _windowVisible)) {
      await _hideWindow();
      if (mounted) setState(() => _choosingDevice = false);
    }
  }

  String get _geometryKey => _choosingDevice || widget.fleet.primaryId == null
      ? 'window_bounds'
      : 'device_${_mainDeviceId ?? widget.fleet.primaryId}_window_bounds';
  late final HostAutostart _autostart;
  late final DesktopAutostart _autostartBridge;
  bool get _automatic => _autostartBridge.value ?? false;

  void _autostartChanged() => unawaited(_menu());
  bool _surfaceCreated = false, _management = true, _windowVisible = false;
  Timer? _geometrySave;

  int _analyzerFps = AppSettings.instance.linuxAnalyzerFps;
  void _analyzerSettingsChanged() {
    final fps = AppSettings.instance.linuxAnalyzerFps;
    if (_analyzerFps == fps) return;
    _analyzerFps = fps;
    unawaited(_desktopWindows?.refreshPreferences());
  }

  void _hostSelectionChanged() {
    final selection = widget.desktopSelection;
    if (selection?.isLocal == true) {
      _mainDeviceId =
          selection!.current?.targetDevice ??
          _mainDeviceId ??
          widget.fleet.primaryId;
      if (_surfaceCreated && _mainDeviceId != null) {
        _deviceRoutes.attach('main', _mainDeviceId!);
      }
    } else {
      _deviceRoutes.remove('main');
    }
    unawaited(_desktopWindows?.refreshConnection());
  }

  Future<void> _openSurface() async {
    if (!hostHasInterface || !mounted) return;
    final startup = widget.fleet.startup;
    if (_surfaceCreated && !_choosingDevice || startup == null) {
      await _presentSurface();
      return;
    }
    await startup.openSurface(
      openDevice: _selectMidiDevice,
      showChooser: () => _presentSurface(chooser: true),
      showDefault: _presentSurface,
    );
  }

  Future<void> _presentSurface({bool chooser = false}) async {
    if (!hostHasInterface || !mounted) return;
    final request = _managementRequest;
    if (_surfaceCreated) await AppSettings.instance.load(reload: true);
    if (!mounted || request != _managementRequest) return;
    if (!chooser && widget.desktopSelection?.isLocal == true) {
      _mainDeviceId ??= widget.fleet.primaryId;
      if (_mainDeviceId != null) {
        await widget.desktopSelection!.select(
          widget.localHost!.forDevice(_mainDeviceId!),
        );
      }
    }
    if (!mounted || request != _managementRequest) return;
    final wasChooser = _choosingDevice, wasVisible = _windowVisible;
    setState(() {
      _choosingDevice = chooser;
      if (!chooser) _surfaceCreated = true;
      _management = false;
      _windowVisible = true;
    });
    _countdown?.cancel();
    if (chooser) {
      await _window.setTitle(tr('Gerät wählen'));
      await _window.setMinimumSize(const Size(360, 300));
      await _window.setSize(desktopDeviceChooserSize(server.deviceList.length));
      await _window.center();
    } else {
      _mainDeviceId ??= widget.fleet.primaryId;
      if (_mainDeviceId != null && widget.desktopSelection?.isLocal == true) {
        _deviceRoutes.attach('main', _mainDeviceId!);
      }
      await _window.setMinimumSize(const Size(640, 560));
      if (wasChooser) {
        final prefs = await _preferences();
        if (!mounted || request != _managementRequest) return;
        List? bounds;
        try {
          bounds = jsonDecode(prefs.getString(_geometryKey) ?? 'null') as List?;
        } catch (_) {}
        if (bounds != null &&
            bounds.length == 4 &&
            bounds.every((v) => v is num && v.isFinite) &&
            bounds[2] >= 640 &&
            bounds[3] >= 560) {
          await restoreBounds(
            _window,
            Rect.fromLTWH(
              (bounds[0] as num).toDouble(),
              (bounds[1] as num).toDouble(),
              (bounds[2] as num).toDouble(),
              (bounds[3] as num).toDouble(),
            ),
          );
        } else {
          await _window.setSize(const Size(1200, 800));
          await _window.center();
        }
      }
      // Leave a window alone that is already open at the user's size.
      if (wasChooser || !wasVisible) {
        try {
          await limitWindowHeight(_window);
        } catch (error) {
          HostLog.write('Fensterhöhe konnte nicht angepasst werden: $error');
        }
      }
      if (!mounted || request != _managementRequest) return;
      await _updateDeviceTitle();
    }
    if (!mounted || request != _managementRequest) return;
    await _window.setSkipTaskbar(false);
    if (await _window.isMinimized()) await _window.restore();
    await _window.show();
    if (Platform.isLinux) LinuxCaptureActivity.setVisible(true);
    await _window.focus();
    await DesktopActivation.present();
    await _menu();
  }

  Future<void> _hideWindow() async {
    if (hostHasInterface && mounted) setState(() => _windowVisible = false);
    _countdown?.cancel();
    if (Platform.isLinux) LinuxCaptureActivity.setVisible(false);
    await _window.hide();
    await DesktopActivation.hide();
    if (hostHasInterface) {
      await _window.setSkipTaskbar(true);
      await _menu();
    }
  }

  void _rememberGeometry() {
    if (!hostHasInterface) return;
    _geometrySave?.cancel();
    _geometrySave = Timer(const Duration(milliseconds: 300), () async {
      try {
        await _storeGeometry();
      } catch (error) {
        HostLog.write(
          'Fensterposition konnte nicht gespeichert werden: $error',
        );
      }
    });
  }

  Future<void> _storeGeometry() async {
    if (!hostHasInterface ||
        await _window.isMaximized() ||
        await _window.isMinimized()) {
      return;
    }
    final bounds = await rememberedBounds(_window);
    final prefs = await _preferences();
    await prefs.setString(
      _geometryKey,
      jsonEncode([bounds.left, bounds.top, bounds.width, bounds.height]),
    );
  }

  @override
  void onWindowMoved() => _rememberGeometry();
  @override
  void onWindowResized() => _rememberGeometry();

  /// Jeder Größenschritt pausiert kurz Daueranimationen (Analyzer).
  @override
  void onWindowResize() => WindowResize.instance.step();

  UpdateCheck? _updates;
  UpdateResult? _availableUpdate;
  String? _updateNotice;
  bool _pairing = true;
  String? _error;
  List<String> _addresses = [];
  String? _address;
  Timer? _countdown;
  Timer? _detectTimer, _stallTimer;
  String? _adi2;
  bool _detected = false;
  bool _detecting = false, _exiting = false;
  Future<void> _menuWork = Future.value();
  HostServer get server => widget.server;

  @override
  void initState() {
    super.initState();
    if (Platform.isLinux) {
      LinuxCaptureActivity.setVisible(false);
      for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
        _exitSignals.add(signal.watch().listen((_) => unawaited(_quitLinux())));
      }
    }
    DesktopActivation.onReopen(() async {
      await _windowReady.future;
      await _openSurface();
    });
    AppSettings.instance.addListener(_analyzerSettingsChanged);
    widget.desktopSelection?.addListener(_hostSelectionChanged);
    if (!_appMounted.isCompleted) _appMounted.complete();
    _error = widget.discoveryError;
    _autostart =
        widget.autostart ??
        HostAutostart(
          platform: Platform.operatingSystem,
          executable: Platform.resolvedExecutable,
          appImage: Platform.isLinux ? Platform.environment['APPIMAGE'] : null,
          configHome: Platform.isLinux
              ? Platform.environment['XDG_CONFIG_HOME']
              : null,
          home: Platform.environment['HOME'] ?? '',
        );
    _autostartBridge = DesktopAutostart(
      read: _autostart.enabled,
      write: _autostart.setEnabled,
    )..addListener(_autostartChanged);
    DesktopAutostart.registration.value = _autostartBridge;
    _tray.addListener(this);
    _window.addListener(this);
    server.addListener(_changed);
    widget.midi.onDevicesChanged = _changed;
    unawaited(_detect());
    _detectTimer = Timer.periodic(
      DesktopMidi.discoveryInterval,
      (_) => unawaited(_detect()),
    );
    unawaited(_initialize());
    // Überwachung: Kommt die Ereignisschleife mehr als 3 s zu spät dran
    // (Menüklicks und Exit würden dann nicht reagieren), ins Log schreiben.
    var lastTick = DateTime.now();
    var stalled = false;
    _stallTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = DateTime.now();
      final late = now.difference(lastTick) - const Duration(seconds: 1);
      lastTick = now;
      if (late > const Duration(seconds: 3)) {
        stalled = true;
        HostLog.write(
          'Ereignisschleife blockiert: ${late.inMilliseconds} ms '
          '(Clients ${server.connectedNames.length})',
        );
      } else if (stalled) {
        stalled = false;
        HostLog.write('Ereignisschleife wieder normal');
      }
    });
  }

  Future<void> _initialize() async {
    try {
      // Mac: einfarbiges Vorlagenbild, macOS färbt es wie die anderen
      // Menüleisten-Symbole (weiß bei dunkler, schwarz bei heller Leiste).
      await _tray.setIcon(
        Platform.isWindows
            ? 'assets/host.ico'
            : Platform.isMacOS
            ? 'assets/host_tray.png'
            : 'assets/images/app_icon.png',
        isTemplate: Platform.isMacOS,
      );
      await _tray.setToolTip(
        Platform.isLinux ? 'Remote for ADI-2' : 'Remote for ADI-2 Host',
      );
      final automatic = await _autostart.refreshEnabledPath();
      // Windows: Autostart beim ersten Start einschalten (abschaltbar im Menü).
      if (Platform.isWindows && !automatic) {
        final prefs = await _preferences();
        if (!(prefs.getBool('autostart_default_applied') ?? false)) {
          try {
            await _autostart.setEnabled(true);
            HostLog.write('Autostart standardmäßig eingeschaltet');
          } catch (e) {
            HostLog.write('Autostart fehlgeschlagen: $e');
          }
          await prefs.setBool('autostart_default_applied', true);
        }
      } else if (Platform.isWindows) {
        final prefs = await _preferences();
        await prefs.setBool('autostart_default_applied', true);
      }
      await _autostartBridge.refresh();
      _addresses = [for (final a in await widget.lanAddresses()) a.address];
      _address = _addresses.firstOrNull;
      await _menu();
      try {
        await _initializeUpdates();
      } catch (_) {
        // Automatic update failures stay silent.
      }
      if (mounted) setState(() {});
    } catch (e) {
      await _showError(trf('Host-Fehler {fehler}', {'fehler': e}));
    } finally {
      if (_usesHostUpdates && !_surfaceUpdates.isCompleted) {
        _surfaceUpdates.complete(
          UpdateCheck(
            installedVersion: hostVersion,
            platform: UpdatePlatform.other,
            enabled: false,
            fetcher: () async => throw StateError('Host updates unavailable'),
          ),
        );
      }
    }
  }

  Future<void> _initializeUpdates() async {
    final prefs = await _preferences();
    if (!mounted) return;
    final cachedVersion = prefs.getString('host_available_update_version');
    final cachedUrl = Uri.tryParse(
      prefs.getString('host_available_update_url') ?? '',
    );
    // Ein alter gespeicherter ZIP-Link wird mit den neuen Asset-Regeln geprüft.
    final refreshWindowsUrl =
        Platform.isWindows &&
        cachedVersion != null &&
        prefs.getInt('host_update_asset_format') != 1;
    final refreshLinuxUrl =
        Platform.isLinux && prefs.getInt('host_update_asset_format') != 2;
    if (!refreshWindowsUrl &&
        !refreshLinuxUrl &&
        cachedVersion != null &&
        isNewerVersion(_releaseVersion, cachedVersion) &&
        cachedUrl?.scheme == 'https' &&
        cachedUrl!.host.isNotEmpty) {
      _availableUpdate = UpdateResult(
        UpdateStatus.available,
        version: cachedVersion,
        url: cachedUrl,
      );
    }
    _updates = UpdateCheck(
      installedVersion: _releaseVersion,
      platform: Platform.isMacOS
          ? UpdatePlatform.macos
          : Platform.isLinux
          ? UpdatePlatform.linux
          : UpdatePlatform.other,
      host: true,
      linuxDeb:
          Platform.isLinux && isLinuxDebInstall(Platform.resolvedExecutable),
      fetcher: Platform.isWindows ? fetchWindowsHostRelease : null,
      enabled: prefs.getBool('host_update_check') ?? true,
      lastCheck: refreshWindowsUrl || refreshLinuxUrl
          ? null
          : DateTime.tryParse(prefs.getString('host_last_update_check') ?? ''),
      onState: () async {
        final last = _updates?.lastCheck;
        if (last != null) {
          await prefs.setString(
            'host_last_update_check',
            last.toIso8601String(),
          );
        }
      },
      onResult: (result) {
        if (_usesHostUpdates) AppUpdates.instance.hostResultChanged();
        if (!mounted) return;
        if (result.status == UpdateStatus.available) {
          _availableUpdate = result;
          unawaited(_showUpdateNotice(result));
        } else if (result.status == UpdateStatus.current) {
          _availableUpdate = null;
          unawaited(_clearUpdateNotice());
        }
      },
    );
    await _menu();
    if (_availableUpdate != null) await _showUpdateNotice(_availableUpdate!);
    if (_usesHostUpdates) {
      _updates!.result = _availableUpdate;
      _updates!.resultWasAutomatic = true;
      _surfaceUpdates.complete(_updates!);
    }
    _updates!.start();
  }

  Future<void> _clearUpdateNotice() async {
    try {
      final prefs = await _preferences();
      await prefs.remove('host_available_update_version');
      await prefs.remove('host_available_update_url');
      _updateNotice = null;
      await _menu();
      await _tray.setToolTip(
        Platform.isLinux ? 'Remote for ADI-2' : 'Remote for ADI-2 Host',
      );
    } catch (_) {}
  }

  Future<void> _showUpdateNotice(UpdateResult result) async {
    try {
      final prefs = await _preferences();
      await prefs.setString('host_available_update_version', result.version!);
      await prefs.setString('host_available_update_url', result.url.toString());
      if (Platform.isWindows) await prefs.setInt('host_update_asset_format', 1);
      if (Platform.isLinux) await prefs.setInt('host_update_asset_format', 2);
      await _menu();
      if (_updateNotice != result.version) {
        _updateNotice = result.version;
        await _tray.setToolTip(
          '${Platform.isLinux ? 'Remote for ADI-2' : 'Remote for ADI-2 Host'} · ${trf('Version {version} verfügbar', {'version': result.version})}',
        );
      }
    } catch (_) {
      // Update hints never open a window or interrupt the host.
    }
  }

  /// Prüft regelmäßig, ob und welcher ADI-2 angeschlossen ist.
  Future<void> _detect() async {
    if (_detecting || _exiting) return;
    _detecting = true;
    try {
      await widget.fleet.refresh();
      final found = widget.midi.devices
          .where((d) => hostDeviceId(d.key) == widget.fleet.primaryId)
          .firstOrNull
          ?.label;
      // Discovery never opens additional device windows.
      if (_choosingDevice &&
          _windowVisible &&
          !_management &&
          !widget.fleet.startup!.needsChoice) {
        await _openSurface();
      }
      if (!mounted || _exiting) return;
      if (!_detected || found != _adi2) {
        HostLog.write('Erkennung: ${found ?? 'kein ADI-2'}');
        _detected = true;
        _adi2 = found;
        unawaited(_menu());
      }
    } catch (_) {
      // A failed PnP read is not evidence of removal or a stale WinMM list.
      if (!Platform.isWindows) {
        if (!_detected || _adi2 != null) {
          _detected = true;
          _adi2 = null;
          if (mounted) unawaited(_menu());
        }
      }
    } finally {
      _detecting = false;
    }
  }

  Future<void> _selectMidiDevice(String id) async {
    if (_choosingBusy) return;
    if (mounted) setState(() => _choosingBusy = true);
    try {
      final target = widget.midi.devices
          .where((d) => d.id == id || hostDeviceId(d.key) == id)
          .firstOrNull;
      if (target != null) {
        await _openDevice(hostDeviceId(target.key));
      } else if (widget.fleet.devices.containsKey(id)) {
        await _openDevice(id);
      }
    } catch (_) {
      await _showError(tr('Gerätefenster konnte nicht geöffnet werden'));
    } finally {
      if (mounted) setState(() => _choosingBusy = false);
    }
  }

  Future<void> _setRememberStartupDevice(bool value) async {
    if (_choosingBusy) return;
    if (mounted) setState(() => _choosingBusy = true);
    try {
      await widget.fleet.startup?.setRemember(value);
      if (mounted) setState(() {});
      await _menu();
    } catch (_) {
      await _showError(tr('Gerätewahl konnte nicht gespeichert werden'));
    } finally {
      if (mounted) setState(() => _choosingBusy = false);
    }
  }

  void _changed() {
    // Discovery and browser state updates must not overwrite management titles.
    if (!_management) {
      if (_choosingDevice) {
        unawaited(_window.setTitle(tr('Gerät wählen')));
      } else {
        unawaited(_updateDeviceTitle());
      }
    }
    if (mounted) setState(() {});
    unawaited(_menu());
  }

  Future<void> _menu() {
    if (_exiting) return Future.value();
    // Jede Aktualisierung hängt an der vorigen. Bleibt ein Aufruf im
    // Menüleisten-Plugin hängen, darf er nicht alle späteren blockieren
    // (Menü zeigte dann dauerhaft „kein ADI-2“ und keine Clients).
    _menuWork = _menuWork
        .timeout(const Duration(seconds: 3), onTimeout: () {})
        .catchError((Object _) {})
        .then(
          (_) => _tray.setContextMenu(
            Menu(
              items: buildHostMenu(
                clientNames: server.connectedNames,
                browserEnabled: server.browserEnabled,
                rmeDevice: _adi2,
                deviceWindows: true,
                midiDevices: [
                  for (final d in server.deviceList)
                    DesktopHostDevice(
                      id: d['id'] as String,
                      label:
                          '${d['label']}${d['connected'] == false ? ' · ${tr('Getrennt')}' : ''}',
                    ),
                ],
                selectedMidiDevice: widget.midi.selectedDevice,
                switchingDevice: server.switchingDevice,
                status: server.status,
                error: _error,
                port: server.port,
                version: _releaseVersion,
                hasInterface: hostHasInterface,
                surfaceOpen: _windowVisible && !_management,
                windows: Platform.isWindows,
                autostart: _automatic,
                rememberStartupDevice: widget.fleet.startup?.remember ?? false,
                updatesEnabled: _updates?.enabled ?? true,
                availableVersion: _availableUpdate?.version,
              ),
            ),
          ),
        );
    return _menuWork;
  }

  bool _browserPairing = false;
  bool _browserBusy = false;
  void _issuePairing() => server.pairing.issue(browser: _browserPairing);
  void _applyPairingSelection(bool browser) {
    setState(() {
      _browserPairing = browser;
      if (browser && !server.browserAddresses.contains(_address)) {
        _address =
            _addresses.where(server.browserAddresses.contains).firstOrNull ??
            server.browserAddresses.firstOrNull;
      }
      _issuePairing();
    });
  }

  Future<void> _toggleBrowser(bool enabled) async {
    if (_browserBusy) return;
    setState(() => _browserBusy = true);
    try {
      // Save only successfully enabled state. Disabling closes listeners first.
      await server.setBrowserEnabled(
        enabled,
        secure: (await _preferences()).getBool('browser_https') ?? false,
      );
      if (!await (await _preferences()).setBool('browser_access', enabled)) {
        await server.setBrowserEnabled(false);
        throw StateError('Browser preference persistence failed');
      }
      if (!enabled && mounted) _applyPairingSelection(false);
    } catch (_) {
      await _showError(tr('Browser-Zugang konnte nicht gestartet werden'));
    } finally {
      if (mounted) setState(() => _browserBusy = false);
    }
  }

  Future<void> _toggleBrowserHttps(bool secure) async {
    if (_browserBusy) return;
    setState(() => _browserBusy = true);
    final previous = server.browserSecure;
    try {
      if (server.browserEnabled) {
        await server.setBrowserEnabled(true, secure: secure);
      }
      if (!await (await _preferences()).setBool('browser_https', secure)) {
        if (server.browserEnabled) {
          await server.setBrowserEnabled(true, secure: previous);
        }
        throw StateError('Browser preference persistence failed');
      }
      if (_pairing && _browserPairing) _issuePairing();
    } catch (_) {
      await _showError(tr('Browser-Zugang konnte nicht gestartet werden'));
    } finally {
      if (mounted) setState(() => _browserBusy = false);
    }
  }

  Future<void> _show(bool pairing) async {
    if (!mounted || _exiting) {
      HostLog.write(
        trf('Kopplungsfenster: fehlgeschlagen ({grund})', {
          'grund': _exiting ? 'exiting' : 'unmounted',
        }),
      );
      return;
    }
    var phase = 'pairing';
    try {
      _managementRequest++;
      if (pairing) _issuePairing();
      setState(() {
        _pairing = pairing;
        _management = true;
        _windowVisible = true;
      });
      _countdown?.cancel();
      _countdown = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
      phase = 'title';
      await _window.setTitle(
        pairing ? tr('Client koppeln…') : tr('Gekoppelte Geräte…'),
      );
      // Management also needs usable bounds before a device window exists.
      if (_choosingDevice) {
        phase = 'bounds';
        await _window.setMinimumSize(const Size(640, 560));
        await _window.setSize(const Size(900, 800));
        await _window.center();
      }
      phase = 'taskbar';
      await _window.setSkipTaskbar(false);
      phase = 'restore';
      if (await _window.isMinimized()) await _window.restore();
      phase = 'show';
      await _window.show();
      if (Platform.isLinux) LinuxCaptureActivity.setVisible(true);
      phase = 'focus';
      await _window.focus();
      phase = 'activation';
      await DesktopActivation.present();
      HostLog.write(tr('Kopplungsfenster: geöffnet'));
    } catch (error) {
      HostLog.write(
        trf('Kopplungsfenster: fehlgeschlagen ({grund})', {
          'grund': '$phase: ${error.runtimeType}',
        }),
      );
    }
    unawaited(_menu().catchError((Object _) {}));
  }

  Future<void> _closeManagement() async {
    _countdown?.cancel();
    if (hostHasInterface) {
      await _openSurface();
    } else {
      await _hideWindow();
    }
  }

  Future<void> _revokePairedDevice(PairedDevice device) async {
    try {
      await server.revoke(device.id);
      if (device.browser &&
          !server.pairing.externalDevices.any((d) => d.browser)) {
        await _toggleBrowser(false);
      }
    } catch (e) {
      await _showError(trf('Widerruf fehlgeschlagen {fehler}', {'fehler': e}));
    }
  }

  Future<void> _showError(String error) async {
    if (mounted) {
      setState(() {
        _error = error;
        _management = true;
        _windowVisible = true;
      });
    }
    try {
      await _menu();
    } catch (_) {
      // Auch bei ausgefallenem Tray bleibt das Fehlerfenster erreichbar.
    }
    await _window.setSkipTaskbar(false);
    if (await _window.isMinimized()) await _window.restore();
    await _window.show();
    if (Platform.isLinux) LinuxCaptureActivity.setVisible(true);
    await _window.focus();
    await DesktopActivation.present();
  }

  @override
  void onWindowMinimize() {
    if (Platform.isLinux) LinuxCaptureActivity.setMinimized(true);
  }

  @override
  void onWindowRestore() {
    if (Platform.isLinux) LinuxCaptureActivity.setMinimized(false);
  }

  final _exitSignals = <StreamSubscription<ProcessSignal>>[];
  Future<void>? _linuxShutdown;
  Future<void> _quitLinux() => _linuxShutdown ??= _shutdownLinux();

  Future<void> _shutdownLinux() async {
    _exiting = true;
    _detectTimer?.cancel();
    _stallTimer?.cancel();
    _geometrySave?.cancel();
    LinuxCaptureActivity.setVisible(false);
    try {
      await server.audioRate?.shutdown().timeout(const Duration(seconds: 7));
    } catch (_) {
      HostLog.write('Audio: Zurücksetzen beim Beenden nicht abgeschlossen');
    }
    final children = await LinuxChildShutdown.capture();
    Future<void>? finishing;
    Future<void> finish() => finishing ??= () async {
      await children.terminate();
      exit(0);
    }();
    final deadline = Timer(
      const Duration(seconds: 3),
      () => unawaited(finish()),
    );
    Future<void> step(Future<void> Function() action) async {
      try {
        await action().timeout(const Duration(milliseconds: 500));
      } catch (_) {}
    }

    // Start the barriers together; no geometry/player timeout can postpone the
    // capture shutdown. The kernel parent-death guard covers any late recorder.
    await Future.wait([
      step(server.stop),
      if (_desktopWindows != null) step(_desktopWindows!.closeAll),
      for (final windows in _deviceWindows.values) step(windows.closeAll),
      step(_storeGeometry),
    ]);
    widget.fleet.dispose();
    if (_instance != null) await step(_instance!.close);
    if (widget.broadcast.isReady) await step(widget.broadcast.stop);
    await step(_tray.destroy);
    deadline.cancel();
    await finish();
  }

  @override
  void onWindowClose() {
    unawaited(_management ? _closeManagement() : _hideWindow());
  }

  @override
  void onTrayIconMouseDown() => unawaited(
    trayLeftClickOpensSurface(defaultTargetPlatform)
        ? _openSurface()
        : _popUpMenu(),
  );
  @override
  void onTrayIconRightMouseDown() => unawaited(_popUpMenu());

  /// Vor dem Öffnen den aktuellen Stand (Gerät, Clients) eintragen.
  Future<void> _popUpMenu() async {
    try {
      await _menu().timeout(const Duration(milliseconds: 500));
    } catch (_) {
      // Lieber das bisherige Menü zeigen als gar keins.
    }
    await _tray.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem item) async {
    HostLog.write(trf('Menü: {key}', {'key': item.key ?? '-'}));
    if (item.key?.startsWith('midi:') == true) {
      await _selectMidiDevice(item.key!.substring(5));
      return;
    }
    switch (item.key) {
      case 'surface':
        if (_windowVisible && !_management) {
          await _hideWindow();
        } else {
          await _openSurface();
        }
      case 'pair':
        await _show(true);
      case 'devices':
        await _show(false);
      case 'browser':
        await _toggleBrowser(!server.browserEnabled);
      case 'autostart':
        try {
          await _autostartBridge.setEnabled(!_automatic);
        } catch (e) {
          await _showError(
            trf('Autostart fehlgeschlagen {fehler}', {'fehler': e}),
          );
        }
        await _menu();
      case 'remember-startup-device':
        await _setRememberStartupDevice(
          !(widget.fleet.startup?.remember ?? false),
        );
      case 'updates':
        final updates = _updates;
        if (updates == null) return;
        updates.enabled = !updates.enabled;
        final prefs = await _preferences();
        await prefs.setBool('host_update_check', updates.enabled);
        if (_usesHostUpdates) AppUpdates.instance.hostResultChanged();
        await _menu();
        if (updates.enabled) await updates.check();
      case 'download-update':
        final url = _availableUpdate?.url;
        if (url != null && !await openUpdate(url)) {
          try {
            await _tray.setToolTip(
              tr('Download-Link konnte nicht geöffnet werden'),
            );
          } catch (_) {}
        }
      case 'quit':
        if (Platform.isLinux) {
          await _quitLinux();
          return;
        }
        _exiting = true;
        _detectTimer?.cancel();
        _stallTimer?.cancel();
        // Beenden darf nie hängen: hält ein Teil (Server, Analyzer, Player,
        // Fenster) beim Aufräumen an, endet der Host trotzdem nach 3 s.
        Timer(const Duration(seconds: 3), () => exit(0));
        Future<void> step(Future<void> Function() f) async {
          try {
            await f().timeout(const Duration(seconds: 2));
          } catch (_) {}
        }

        _geometrySave?.cancel();
        await step(_storeGeometry);
        if (_desktopWindows != null) await step(_desktopWindows!.closeAll);
        await step(
          () => Future.wait(_deviceWindows.values.map((w) => w.closeAll())),
        );
        widget.fleet.dispose();
        if (_instance != null) await step(_instance!.close);
        await step(server.stop);
        if (widget.broadcast.isReady) await step(widget.broadcast.stop);
        await step(_tray.destroy);
        await step(_window.destroy);
        exit(0);
    }
  }

  @override
  void dispose() {
    if (identical(DesktopAutostart.registration.value, _autostartBridge)) {
      DesktopAutostart.registration.value = null;
    }
    _autostartBridge.removeListener(_autostartChanged);
    for (final subscription in _exitSignals) {
      unawaited(subscription.cancel());
    }
    _autostartBridge.dispose();
    AppSettings.instance.removeListener(_analyzerSettingsChanged);
    widget.desktopSelection?.removeListener(_hostSelectionChanged);
    _geometrySave?.cancel();
    _updates?.stop();
    _countdown?.cancel();
    _detectTimer?.cancel();
    _stallTimer?.cancel();
    server.removeListener(_changed);
    _tray.removeListener(this);
    widget.midi.onDevicesChanged = null;
    _surfaceController.dispose();
    widget.fleet.dispose();
    _window.removeListener(this);
    super.dispose();
  }

  TextStyle? get _browserTextStyle =>
      hostHasInterface && AppSettings.instance.desktopDesign ? dts(13) : null;

  Widget _pairingSelector() => BrowserPairingSelector(
    browser: _browserPairing,
    busy: _browserBusy,
    enabled: () => server.browserEnabled,
    enable: () => _toggleBrowser(true),
    onSelected: _applyPairingSelection,
    textStyle: _browserTextStyle,
  );
  Widget _browserAdvanced() => BrowserAdvancedSettings(
    enabled: server.browserEnabled,
    secure: server.browserSecure,
    busy: _browserBusy,
    onEnabled: _toggleBrowser,
    onSecure: _toggleBrowserHttps,
    textStyle: _browserTextStyle,
  );
  Widget _audioSettings() {
    final audio = server.audioRate;
    if (audio == null) return const SizedBox.shrink();
    return LinuxAudioControls(
      listenable: audio,
      read: () => audio.state,
      send: (payload) => unawaited(
        audio.configure(
          deviceId: _mainDeviceId ?? widget.fleet.primaryId,
          deviceName: _surfaceController.host.deviceConnected
              ? _surfaceController.host.deviceName
              : null,
          rate: payload['rate'] as int?,
          follow: payload['follow'] as bool?,
          confirmed: payload['confirmed'] == true,
          reset: payload['reset'] == true,
          revision: payload['revision'] as int?,
        ),
      ),
    );
  }

  Widget _browserHint() => ListTile(
    leading: const Icon(Icons.info_outline),
    title: Text(
      tr(
        server.browserSecure
            ? 'Beim ersten Öffnen warnt der Browser vor dem Zertifikat – einmal bestätigen.'
            : 'Browser-Verbindung per HTTP im lokalen Netz unverschlüsselt.',
      ),
      style: _browserTextStyle,
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (Platform.isLinux) {
      LinuxCaptureActivity.setSurfaceVisible(
        !_exiting && _surfaceCreated && !_management && !_choosingDevice,
      );
    }
    final expires = server.pairing.expires;
    final valid =
        server.pairing.code != null &&
        expires != null &&
        DateTime.now().isBefore(expires);
    final appQr = jsonEncode({
      'type': 'adi2-pair-v1',
      'id': server.id,
      'name': server.name,
      'address': _address,
      'port': server.port,
      'code': server.pairing.code,
    });
    final pairingAddresses = _browserPairing
        ? _addresses.where(server.browserAddresses.contains).toList()
        : _addresses;
    final browserLinks =
        _browserPairing && valid && _address != null && server.browserEnabled
        ? browserPairingLinks(
            address: _address!,
            hostname: server.browserName,
            port: server.browserPort,
            token: server.pairing.code!,
            secure: server.browserSecure,
          )
        : null;
    final browserLink = browserLinks?.primary;
    final browserNameLink = browserLinks?.name;
    final qr = _browserPairing ? (browserLink ?? '') : appQr;
    final endpoint = _browserPairing
        ? (browserLink ?? '')
        : '${_address ?? server.name}:${server.port}';
    final status = server.connectedNames.isEmpty
        ? hostStatusText(server.status, server.connectedNames.length)
        : '${hostStatusText(server.status, server.connectedNames.length)} · ${server.connectedNames.join(', ')}';
    final legacy = Scaffold(
      appBar: AppBar(
        title: Text(
          _pairing ? tr('Client koppeln…') : tr('Gekoppelte Geräte…'),
        ),
        actions: [
          IconButton(
            tooltip: tr('Schließen'),
            icon: const Icon(Icons.close),
            onPressed: _closeManagement,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(status),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_pairing) ...[
            _pairingSelector(),
            if (_browserPairing) _browserHint(),
            if (pairingAddresses.length > 1)
              DropdownButton<String>(
                value: _address,
                isExpanded: true,
                items: pairingAddresses
                    .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                    .toList(),
                onChanged: (a) => setState(() => _address = a),
              ),
            if (_browserPairing) ...[
              if (browserLink != null)
                BrowserPairingAddresses(
                  link: browserLink,
                  nameLink: browserNameLink,
                ),
            ] else
              SelectableText(endpoint),
            if (valid) ...[
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: SelectableText(
                  _browserPairing
                      ? server.pairing.browserShortCode!
                      : server.pairing.code!,
                  style: const TextStyle(fontSize: 36, letterSpacing: 8),
                ),
              ),
              Text(
                trf('Noch {n} Sekunden gültig', {
                  'n': expires
                      .difference(DateTime.now())
                      .inSeconds
                      .clamp(0, 120),
                }),
              ),
              if (_address != null)
                Center(
                  child: QrImageView(
                    data: qr,
                    size: 210,
                    backgroundColor: Colors.white,
                  ),
                ),
            ] else
              Text(tr('Code abgelaufen oder verwendet')),
            FilledButton(
              onPressed: () => setState(() {
                _issuePairing();
              }),
              child: Text(tr('Neuer Code')),
            ),
            if (!_browserPairing)
              Text(
                tr(
                  'Stufe 1 überträgt im lokalen Netzwerk ohne Verschlüsselung.',
                ),
              ),
          ] else ...[
            for (final device in server.pairing.externalDevices)
              ListTile(
                title: Text(device.name),
                trailing: TextButton(
                  onPressed: () => _revokePairedDevice(device),
                  child: Text(tr('Widerrufen')),
                ),
              ),
            if (server.pairing.externalDevices.isEmpty)
              Text(tr('Keine gekoppelten Geräte')),
          ],
          _browserAdvanced(),
          _audioSettings(),
        ],
      ),
    );
    final management = MaterialApp(
      key: const ValueKey('host-management'),
      title: 'Remote for ADI-2',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: hostHasInterface && AppSettings.instance.desktopDesign
          ? Scaffold(
              body: DesktopPairingCard(
                pairing: server.pairing,
                showCode: _pairing,
                valid: valid,
                secondsLeft: valid
                    ? expires.difference(DateTime.now()).inSeconds.clamp(0, 120)
                    : 0,
                qrData: qr,
                browser: _browserPairing,
                browserControls: Column(
                  children: [
                    if (_pairing) _pairingSelector(),
                    if (_pairing && _browserPairing) _browserHint(),
                  ],
                ),
                advancedControls: Column(
                  children: [_browserAdvanced(), _audioSettings()],
                ),
                endpoint: endpoint,
                fallbackEndpoint: browserNameLink,
                address: _address,
                addresses: pairingAddresses,
                status: status,
                error: _error,
                onAddress: (address) => setState(() => _address = address),
                onNewCode: () => setState(_issuePairing),
                onRemove: _revokePairedDevice,
                onClose: _closeManagement,
              ),
            )
          : CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape):
                    _closeManagement,
              },
              child: Focus(autofocus: true, child: legacy),
            ),
    );
    if (!hostHasInterface) return management;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          if (_surfaceCreated)
            Offstage(
              offstage: _management || _choosingDevice,
              child: ExcludeFocus(
                excluding: _management || _choosingDevice,
                child: TickerMode(
                  enabled: !_management && !_choosingDevice && _windowVisible,
                  child: DesktopHostActions(
                    clientCount: server.connectedNames.length,
                    clients: [
                      for (final name in server.connectedNames)
                        DesktopHostClient(name: name),
                    ],
                    version: _releaseVersion,
                    devices: [
                      for (final device in server.deviceList)
                        DesktopHostDevice(
                          id: device['id'] as String,
                          label: device['label'] as String,
                          connected: device['connected'] == true,
                        ),
                    ],
                    selectedDevice: _mainDeviceId ?? widget.fleet.primaryId,
                    onSelectDevice: _switchDevice,
                    onOpenDeviceWindow: _selectMidiDevice,
                    deviceChanging: _choosingBusy || server.switchingDevice,
                    deviceNotice: server.deviceNotice,
                    onPair: () => _show(true),
                    onQuit: Platform.isLinux
                        ? () => unawaited(_quitLinux())
                        : null,
                    child: Adi2RemoteApp(
                      localHost: widget.localHost,
                      controller: _surfaceController,
                      desktopSelection: widget.desktopSelection,
                      desktopWindows: _desktopWindows,
                    ),
                  ),
                ),
              ),
            ),
          if (_management) management,
          if (_choosingDevice && !_management)
            MaterialApp(
              key: const ValueKey('host-device-chooser'),
              title: tr('Gerät wählen'),
              debugShowCheckedModeBanner: false,
              theme: buildTheme(),
              home: DesktopDeviceStartPage(
                busy: _choosingBusy,
                devices: [
                  for (final device in server.deviceList)
                    HostDevice(
                      id: device['id'] as String,
                      label: DesktopMidi.displayName(
                        widget.fleet.devices[device['id']]?.captureName ??
                            device['label'] as String,
                      ),
                      connected: device['connected'] == true,
                    ),
                ]..sort((a, b) => a.id.compareTo(b.id)),
                onSelect: (id) => unawaited(_selectMidiDevice(id)),
                remember: widget.fleet.startup?.remember ?? false,
                onRemember: (value) =>
                    unawaited(_setRememberStartupDevice(value)),
              ),
            ),
        ],
      ),
    );
  }
}
