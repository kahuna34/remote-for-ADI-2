import 'package:adi2_remote/analyzer/linux_capture_activity.dart';
// Each process has one window, so the legacy window API is safe here.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'host_log.dart';

import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/app_settings.dart';
import 'package:adi2_remote/ui/eq_display_mode.dart';
import 'package:adi2_remote/ui/responsive_layout.dart';
import 'package:adi2_remote/main.dart' show Adi2RemoteApp;
import 'package:adi2_remote/desktop/desktop_windows.dart';
import 'package:adi2_remote/desktop/desktop_host_actions.dart';
import 'package:adi2_remote/device/adi2_controller.dart';
import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/analyzer_panel.dart';
import 'package:adi2_remote/ui/player_window_view.dart';
import 'package:adi2_remote/ui/desktop/desktop_eq_window.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:window_manager/legacy.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'auxiliary_window_arguments.dart';
import 'window_preferences.dart';
import 'desktop_instance.dart';
import 'desktop_activation.dart';

import 'package:adi2_remote/desktop/host_interface.dart';

import 'auxiliary_processes.dart';
import 'window_height.dart';

export 'auxiliary_processes.dart' show DesktopAuxiliaryWindows;

/// Returns before the instance lock, MIDI, host server, tray and update services.
Future<void> runAuxiliaryWindow(AuxiliaryWindowArguments args) async {
  final runtime = DesktopInstance.runtimeDirectory;
  final response = await DesktopInstance.request(runtime, {
    'window': args.kind.name,
    if (args.deviceId != null) 'targetDevice': args.deviceId,
    'method': 'credentials',
  });
  final credentials = decodeWindowCredentials(response);
  final local = (response as Map)['local'] == true;
  SharedPreferencesStorePlatform.instance = WindowPreferences(
    kind: args.kind,
    deviceId: args.deviceId ?? credentials.targetDevice,
    runtimeDirectory: runtime,
  );
  await AppSettings.instance.load(reload: true);
  await AppLang.instance.load();
  if (args.kind == AuxiliaryWindow.device) {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    EqDisplayMode.setTablet(
      view.physicalSize.shortestSide / view.devicePixelRatio >=
          tabletBreakpoint,
    );
    EqDisplayMode.initialize();
  }
  runApp(
    _AuxiliaryApp(
      kind: args.kind,
      credentials: credentials,
      local: local,
      deviceId: args.deviceId ?? credentials.targetDevice,
      routeDeviceId: args.deviceId,
      windowId: args.windowId ?? args.deviceId,
    ),
  );
}

class _AuxiliaryApp extends StatefulWidget {
  const _AuxiliaryApp({
    required this.kind,
    required this.credentials,
    required this.local,
    this.deviceId,
    this.routeDeviceId,
    this.windowId,
  });
  final String? deviceId, routeDeviceId, windowId;
  final AuxiliaryWindow kind;
  final HostCredentials credentials;
  final bool local;
  @override
  State<_AuxiliaryApp> createState() => _AuxiliaryAppState();
}

class _AuxiliaryAppState extends State<_AuxiliaryApp> with WindowListener {
  late final _ctrl = Adi2Controller(
    host: HostClient(
      connectionLog: (event) => HostLog.write('Oberfläche: $event'),
    ),
    windowHost: widget.credentials,
    windowHostLocal: widget.local,
  );
  late String? _deviceId = widget.deviceId;
  late String? _routeDeviceId = widget.routeDeviceId;
  late var _windows = DesktopAuxiliaryWindows(deviceId: _deviceId);
  bool _switchingDevice = false;

  Future<void> _selectDevice(String id) async {
    if (_switchingDevice) return;
    setState(() => _switchingDevice = true);
    _ctrl.stopAllVolumeRamps();
    try {
      final response = await DesktopInstance.request(
        DesktopInstance.runtimeDirectory,
        {
          'window': AuxiliaryWindow.device.name,
          'method': 'switchDevice',
          'windowId': widget.windowId,
          'targetDevice': id,
        },
      );
      // The target already belongs to another window, which was focused.
      if (response == null || id == _deviceId) return;
      _save?.cancel();
      await _ctrl.host.stopAnalyzerAndWait();
      _ctrl.disconnect();
      await _storeGeometry();
      await _windows.closeAll();
      _deviceId = id;
      _routeDeviceId = id;
      _windows = DesktopAuxiliaryWindows(deviceId: id);
      SharedPreferencesStorePlatform.instance = WindowPreferences(
        kind: widget.kind,
        deviceId: id,
        runtimeDirectory: DesktopInstance.runtimeDirectory,
      );
      await (await SharedPreferences.getInstance()).reload();
      await AppSettings.instance.load(reload: true);
      await _ctrl.followWindowHost(
        decodeWindowCredentials(response),
        local: true,
        readOnlySync: true,
      );
      _deviceTitle = null;
      _updateTitle();
    } finally {
      if (mounted) setState(() => _switchingDevice = false);
    }
  }

  Timer? _save;
  HostConnectionWatchdog? _watchdog;
  StreamSubscription<String>? _commands;
  Future<void> _controlWork = Future.value();
  bool _closing = false;
  String get _boundsKey =>
      '${hostPreferencePrefixFor(Platform.operatingSystem)}${widget.kind.name}${_deviceId == null ? '' : '_$_deviceId'}_window_bounds';

  @override
  void initState() {
    super.initState();
    unawaited(
      _initialize().catchError((Object _) {
        // Startup errors must not leave an invisible, untracked process behind.
        exit(1);
      }),
    );
  }

  Future<void> _initialize() async {
    final prefs = await SharedPreferences.getInstance();
    List<double>? bounds;
    try {
      final data = jsonDecode(prefs.getString(_boundsKey) ?? 'null');
      if (data is List &&
          data.length == 4 &&
          data.every((v) => v is num && v.isFinite) &&
          data[2] >= 360 &&
          data[3] >= 300) {
        bounds = data.cast<num>().map((v) => v.toDouble()).toList();
      }
    } on FormatException {
      // Corrupt or interrupted geometry writes fall back to the default size.
    }
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    await windowManager.setTitle(switch (widget.kind) {
      AuxiliaryWindow.analyzer => tr('Remote for ADI-2 – Analyzer'),
      AuxiliaryWindow.player => tr('Remote for ADI-2 – Player'),
      AuxiliaryWindow.eq => tr('Remote for ADI-2 – EQ'),
      AuxiliaryWindow.device => tr('Remote for ADI-2'),
    });
    await windowManager.setMinimumSize(
      widget.kind == AuxiliaryWindow.device
          ? const Size(640, 560)
          : widget.kind == AuxiliaryWindow.eq
          ? const Size(760, 560)
          : const Size(360, 300),
    );
    final displays = native.DisplayManager.instance.getAll();
    final areas = displays.map((display) {
      final area = display.workArea;
      return Rect.fromLTWH(area.x, area.y, area.width, area.height);
    }).toList();
    final restored = restoreAuxiliaryBounds(bounds, areas);
    if (restored != null) {
      await restoreBounds(windowManager, restored);
    } else {
      await windowManager.setSize(const Size(900, 600));
      await windowManager.center();
    }
    if (widget.kind != AuxiliaryWindow.device) {
      _watchdog = HostConnectionWatchdog(
        connected: () => _ctrl.host.connected,
        onLost: () => unawaited(_close()),
      );
    }
    if (widget.kind != AuxiliaryWindow.device) unawaited(_ctrl.start());
    _ctrl.addListener(_updateTitle);
    _commands = stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            _controlWork = _controlWork
                .then((_) async {
                  if (line == 'adi2-window-v1 present' && !_closing) {
                    if (await windowManager.isMinimized()) {
                      await windowManager.restore();
                    }
                    await windowManager.setSkipTaskbar(false);
                    await windowManager.show();
                    await windowManager.focus();
                    await DesktopActivation.present();
                  } else if (line == 'adi2-window-v1 connection' && !_closing) {
                    // Drop the old route before requesting the new one. In
                    // particular a forgotten pairing cannot keep controlling A.
                    _ctrl.disconnect();
                    final response = await DesktopInstance.request(
                      DesktopInstance.runtimeDirectory,
                      {
                        'window': widget.kind.name,
                        'method': 'credentials',
                        if (_routeDeviceId != null)
                          'targetDevice': _routeDeviceId,
                      },
                    );
                    await _ctrl.followWindowHost(
                      decodeWindowCredentials(response),
                      local: (response as Map)['local'] == true,
                    );
                  } else if (line == 'adi2-window-v1 preferences' &&
                      !_closing) {
                    await AppSettings.instance.load(reload: true);
                  } else if (line == 'adi2-window-v1 close') {
                    await _close();
                  }
                })
                .catchError((Object _) => exit(1));
          },
          onDone: () => unawaited(_close()),
          onError: (Object _) => unawaited(_close()),
        );
    stdout.writeln('adi2-window-v1 ready');
    await stdout.flush();
  }

  String? _deviceTitle, _lastTitle;
  void _updateTitle() {
    if (widget.kind != AuxiliaryWindow.device) return;
    final selected = _ctrl.host.devices
        .where((d) => d.id == _deviceId)
        .firstOrNull;
    _deviceTitle = selected?.label ?? _deviceTitle;
    if (_deviceTitle == null) return;
    final title =
        '$_deviceTitle${_ctrl.host.connected && _ctrl.host.deviceConnected ? '' : ' · ${tr('Getrennt')}'}';
    if (title == _lastTitle) return;
    _lastTitle = title;
    unawaited(windowManager.setTitle(title));
  }

  @override
  void onWindowMinimize() {
    if (Platform.isLinux) LinuxCaptureActivity.setMinimized(true);
  }

  @override
  void onWindowRestore() {
    if (Platform.isLinux) LinuxCaptureActivity.setMinimized(false);
  }

  @override
  void onWindowClose() => unawaited(_close());
  @override
  void onWindowMove() => _geometryChanged();
  @override
  void onWindowResize() => _geometryChanged();
  void _geometryChanged() {
    if (_closing) return;
    _save?.cancel();
    _save = Timer(
      const Duration(milliseconds: 350),
      () => unawaited(_storeGeometry().catchError((Object _) {})),
    );
  }

  Future<void> _storeGeometry() async {
    final rect = await rememberedBounds(windowManager);
    final bounds = [rect.left, rect.top, rect.width, rect.height];
    if (bounds.any((v) => !v.isFinite) || bounds[2] < 360 || bounds[3] < 300) {
      return;
    }
    await (await SharedPreferences.getInstance()).setString(
      _boundsKey,
      jsonEncode(bounds),
    );
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _save?.cancel();
    try {
      await _windows.closeAll();
      await _storeGeometry().timeout(const Duration(milliseconds: 400));
    } finally {
      exit(0);
    }
  }

  @override
  void dispose() {
    _save?.cancel();
    _watchdog?.dispose();
    unawaited(_commands?.cancel());
    windowManager.removeListener(this);
    _ctrl.removeListener(_updateTitle);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: AppLang.instance,
    builder: (context, _) => widget.kind == AuxiliaryWindow.device
        ? ListenableBuilder(
            listenable: _ctrl.host,
            builder: (context, _) => DesktopHostActions(
              clientCount: 0,
              onQuit: Platform.isLinux
                  ? () => unawaited(
                      DesktopInstance.request(
                        DesktopInstance.runtimeDirectory,
                        {
                          'window': AuxiliaryWindow.device.name,
                          'method': 'quit',
                        },
                      ),
                    )
                  : null,
              // Device windows run in their own process; the host process
              // owns pairing and opens its window on request.
              onPair: () => unawaited(
                DesktopInstance.request(DesktopInstance.runtimeDirectory, {
                  'window': AuxiliaryWindow.device.name,
                  'method': 'pairClient',
                }).catchError((Object _) => null),
              ),
              devices: [
                for (final device in _ctrl.host.devices)
                  DesktopHostDevice(
                    id: device.id,
                    label: device.label,
                    connected: device.connected,
                  ),
              ],
              selectedDevice: _deviceId,
              deviceChanging: _switchingDevice,
              onSelectDevice: _selectDevice,
              onOpenDeviceWindow: (id) async {
                await DesktopInstance.request(
                  DesktopInstance.runtimeDirectory,
                  {
                    'window': AuxiliaryWindow.device.name,
                    'method': 'openDevice',
                    'targetDevice': id,
                  },
                );
              },
              child: Adi2RemoteApp(
                localHost: widget.credentials,
                controller: _ctrl,
                desktopWindows: _windows,
              ),
            ),
          )
        : MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(),
            home: Scaffold(
              body: SafeArea(
                child: switch (widget.kind) {
                  AuxiliaryWindow.analyzer
                      when hostHasInterface &&
                          AppSettings.instance.desktopDesign =>
                    DesktopAnalyzerWindow(deviceController: _ctrl),
                  AuxiliaryWindow.analyzer => AnalyzerPanel(
                    deviceController: _ctrl,
                    expanded: true,
                    desktopPeaks: true,
                    allowFullscreen: false,
                  ),
                  AuxiliaryWindow.player => PlayerWindowView(controller: _ctrl),
                  AuxiliaryWindow.eq => DesktopEqWindow(controller: _ctrl),
                  AuxiliaryWindow.device => const SizedBox.shrink(),
                },
              ),
            ),
          ),
  );
}

/// Prefer the saved monitor; clamp geometry after a monitor is unplugged.
Rect? restoreAuxiliaryBounds(List<double>? bounds, List<Rect> areas) {
  if (bounds == null || areas.isEmpty) return null;
  final saved = Rect.fromLTWH(bounds[0], bounds[1], bounds[2], bounds[3]);
  final area = areas.where((a) => a.overlaps(saved)).firstOrNull ?? areas.first;
  final width = saved.width.clamp(360.0, area.width < 360 ? 360.0 : area.width);
  final height = saved.height.clamp(
    300.0,
    area.height < 300 ? 300.0 : area.height,
  );
  return Rect.fromLTWH(
    saved.left.clamp(
      area.left,
      area.right - width < area.left ? area.left : area.right - width,
    ),
    saved.top.clamp(
      area.top,
      area.bottom - height < area.top ? area.top : area.bottom - height,
    ),
    width,
    height,
  );
}
