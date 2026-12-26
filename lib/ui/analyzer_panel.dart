import 'linux_audio_settings.dart';
import '../analyzer/dac_spdif_input.dart';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;

import 'desktop/desktop_popup.dart';
import '../desktop/host_interface.dart';
import '../desktop/desktop_windows.dart';
import 'loopback_feedback.dart';
import '../dev/analyzer_selftest_diagnostics.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../analyzer/analyzer_controller.dart';
import '../analyzer/analyzer_dsp.dart';
import '../analyzer/analyzer_routing.dart';
import '../app_settings.dart';
import '../device/adi2_controller.dart';
import '../device/loopback.dart';
import '../protocol/adi2_params.dart';
import '../l10n/l10n.dart';
import 'analyzer_controls.dart';
import 'outputs_page.dart' show outputsFor;
import 'desktop/desktop_widgets.dart';
import 'eq_display_mode.dart';
import 'responsive_layout.dart';
import 'player_bar.dart';
import 'analyzer_player_overlay.dart';
import '../media/now_playing.dart';
import 'theme.dart';

part 'desktop/desktop_analyzer.dart';

/// One capture owner survives compact/fullscreen transitions, but stops when
/// hidden by another page, a tab change, backgrounding, or removal.
/// On the Mac a visible window that merely lost focus is `inactive`; the
/// analyzer keeps running there. Mobile apps only run while resumed.
bool analyzerRunsIn(AppLifecycleState state) =>
    state == AppLifecycleState.resumed ||
    (state == AppLifecycleState.inactive && hostHasInterface);

/// „Peak hold“: Tippen schaltet um, langes Drücken setzt die Marken zurück.
class AnalyzerPeakHoldChip extends StatelessWidget {
  const AnalyzerPeakHoldChip({
    super.key,
    required this.controller,
    this.compact = false,
    this.size,
  });
  final AnalyzerController controller;
  final bool compact;
  final Size? size;

  void _reset(BuildContext context) {
    controller.resetPeaks();
    HapticFeedback.selectionClick();
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(tr('Peak-Marken zurückgesetzt')),
          duration: const Duration(seconds: 1),
        ),
      );
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    key: const ValueKey('analyzer-peak-hold'),
    onLongPress: () => _reset(context),
    onSecondaryTap: hostHasInterface ? () => _reset(context) : null,
    child: compact
        ? Tooltip(
            message: hostHasInterface
                ? tr('Peak hold – Rechtsklick: zurücksetzen')
                : tr('Peak hold – lang drücken: zurücksetzen'),
            triggerMode: TooltipTriggerMode.manual,
            child: IconButton(
              constraints: const BoxConstraints.tightFor(width: 40, height: 40),
              style: IconButton.styleFrom(
                fixedSize: const Size.square(40),
                minimumSize: const Size.square(40),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              padding: EdgeInsets.zero,
              iconSize: 18,
              visualDensity: VisualDensity.standard,
              color: controller.peakHold ? Palette.amber : Palette.muted,
              icon: const Icon(Icons.push_pin_outlined),
              onPressed: () => controller.setPeakHold(!controller.peakHold),
            ),
          )
        : _SmallTextButton(
            label: tr('Peak hold'),
            selected: controller.peakHold,
            size: size,
            onPressed: () => controller.setPeakHold(!controller.peakHold),
          ),
  );
}

/// No controller, capture owner or subscription is created for this slot.
class AnalyzerWindowPlaceholder extends StatelessWidget {
  const AnalyzerWindowPlaceholder({super.key, this.expanded = false});
  final bool expanded;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: expanded ? null : headerSlotHeight(context),
    child: Center(
      child: Text(
        tr('Analyzer im eigenen Fenster'),
        key: const ValueKey('analyzer-window-placeholder'),
        style: (usesDesktopPopups ? dts : ts)(14, color: Palette.muted),
      ),
    ),
  );
}

class AnalyzerPanel extends StatefulWidget {
  const AnalyzerPanel({
    super.key,
    this.controller,
    this.deviceController,
    this.np,
    this.expanded = false,
    this.allowFullscreen = true,
    this.compactDisplay = false,
    this.subtleControls = false,
    this.showLevelValues = true,
    this.desktopOverview = false,
    this.desktopPeaks = false,
    this.padding,
  });
  final bool expanded;
  final bool allowFullscreen;
  final bool compactDisplay;
  final bool subtleControls;
  final bool showLevelValues;
  final bool desktopOverview;
  final bool desktopPeaks;
  final EdgeInsetsGeometry? padding;
  final Adi2Controller? deviceController;
  final NowPlaying? np;
  final AnalyzerController? controller;
  @override
  State<AnalyzerPanel> createState() => _AnalyzerPanelState();
}

class _AnalyzerPanelState extends State<AnalyzerPanel>
    with WidgetsBindingObserver {
  late final AnalyzerController _controller;
  late AnalyzerRouting _routing;
  DesktopWindows? _windows;
  bool _current = true, _foreground = true, _waitForPortrait = false;
  bool _scheduled = false, _controlsOpen = false;
  bool _fullscreenCurrent = false;
  bool _fullscreenDisposed = false, _resourcesDisposed = false;
  Route<void>? _fullscreen;
  bool _calibrationPromptScheduled = false, _calibrationPromptOpen = false;

  void _scheduleCalibrationPrompt() {
    if (_calibrationPromptScheduled ||
        _calibrationPromptOpen ||
        !mounted ||
        !_canOfferCalibration) {
      return;
    }
    _calibrationPromptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _calibrationPromptScheduled = false;
      if (mounted) unawaited(_offerCalibration());
    });
  }

  bool get _canOfferCalibration =>
      _foreground &&
      (_current || _fullscreenCurrent) &&
      !_controlsOpen &&
      widget.deviceController?.state == ConnState.connected &&
      widget.deviceController?.analyzerSelfTestActive == false &&
      // Testton kommt per USB vom Smartphone; über den Host nicht möglich.
      widget.deviceController?.viaHost != true &&
      _controller.canCalibrate;

  Future<void> _offerCalibration() async {
    if (!_canOfferCalibration || _calibrationPromptOpen) return;
    final key = _controller.calibrationIdentity!.key;
    final settings = AppSettings.instance;
    if (!settings.claimAnalyzerCalibrationPrompt(key)) return;
    _calibrationPromptOpen = true;
    _controlsOpen = true;
    try {
      final answer = await showDesktopDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => ListenableBuilder(
          listenable: Listenable.merge([_controller, widget.deviceController!]),
          builder: (context, _) => AlertDialog(
            scrollable: true,
            title: Text(tr('Analyzer kalibrieren?')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr(
                    'Für genaue Pegel empfohlen, dauert wenige Sekunden. Kalibrierung jederzeit in den Analyzer-Einstellungen.',
                  ),
                ),
                AnalyzerCalibrationHint(
                  controller: _controller,
                  deviceController: widget.deviceController,
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(tr('Nein')),
              ),
              FilledButton(
                onPressed:
                    _controller.canCalibrate &&
                        _controller.calibrationIdentity?.key == key &&
                        widget.deviceController?.state == ConnState.connected &&
                        widget.deviceController?.analyzerSelfTestActive == false
                    ? () => Navigator.pop(context, true)
                    : null,
                child: Text(tr('Ja')),
              ),
            ],
          ),
        ),
      );
      if (answer == null) return;
      await settings.answerAnalyzerCalibrationPrompt(key, answer);
      if (!mounted ||
          answer != true ||
          _controller.calibrationIdentity?.key != key ||
          widget.deviceController?.analyzerSelfTestActive == true ||
          widget.deviceController?.state != ConnState.connected) {
        return;
      }
      await showDesktopDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: AnalyzerCalibrationSetting(
            controller: _controller,
            deviceController: widget.deviceController,
            startAutomatically: true,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('Schließen')),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                'Pegelkalibrierung konnte nicht gespeichert werden. Erneut versuchen.',
              ),
            ),
          ),
        );
      }
    } finally {
      settings.releaseAnalyzerCalibrationPrompt(key);
      _calibrationPromptOpen = false;
      _controlsOpen = false;
      if (mounted) _schedule();
    }
  }

  void _syncSource() {
    unawaited(_controller.setDeviceSource(widget.deviceController));
  }

  void _deviceChanged() {
    _syncSource();
    _scheduleCalibrationPrompt();
  }

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? AnalyzerController();
    _routing = AnalyzerRouting(
      widget.deviceController,
      onDisplaced: (a, p) {
        if (mounted) {
          showLoopbackDisplaced(context, widget.deviceController!, a, p);
        }
      },
    );
    _controller.addListener(_scheduleCalibrationPrompt);
    widget.deviceController?.addListener(_deviceChanged);
    _syncSource();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || analyzerRunsIn(lifecycle);
    WidgetsBinding.instance.addObserver(this);
    AppSettings.instance.addListener(_schedule);
  }

  @override
  void didUpdateWidget(AnalyzerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deviceController != widget.deviceController) {
      oldWidget.deviceController?.removeListener(_deviceChanged);
      widget.deviceController?.addListener(_deviceChanged);
      _syncSource();
      _routing.dispose();
      _routing = AnalyzerRouting(
        widget.deviceController,
        onDisplaced: (a, p) {
          if (mounted) {
            showLoopbackDisplaced(context, widget.deviceController!, a, p);
          }
        },
      );
      _updateActivity();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        (defaultTargetPlatform != TargetPlatform.linux ||
            TickerMode.valuesOf(context).enabled);
    _windows = DesktopWindowScope.maybeOf(context);
    _updateActivity();
    MediaQuery.orientationOf(context);
    _schedule();
  }

  @override
  void didChangeMetrics() => _schedule();
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = analyzerRunsIn(state);
    _updateActivity();
  }

  void _updateActivity() {
    _controller.setMeterOnlyFor(
      this,
      !widget.expanded &&
          !_fullscreenCurrent &&
          AppSettings.instance.analyzerMainView == AnalyzerMainView.levels,
    );
    _scheduleCalibrationPrompt();
    final active =
        _foreground && (_current || _fullscreenCurrent || _controlsOpen);
    _routing.setActive(active);
    unawaited(
      _controller.setActiveFor(
        this,
        _foreground && (_current || _fullscreenCurrent || _controlsOpen),
      ),
    );
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _updateActivity();
      final size = MediaQuery.sizeOf(context);
      if (size.height >= size.width) _waitForPortrait = false;
      final auto =
          widget.allowFullscreen &&
          AppSettings.instance.autoFullscreenEq &&
          !isTablet(context);
      EqDisplayMode.allowRotation(this, _current && auto && !_waitForPortrait);
      if (_foreground &&
          _current &&
          auto &&
          !_waitForPortrait &&
          size.width > size.height &&
          _fullscreen == null &&
          !_controlsOpen) {
        unawaited(_open(automatic: true));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _showControls({
    bool loopbackOnly = false,
    Rect? desktopAnchor,
  }) async {
    _controlsOpen = true;
    try {
      await showAnalyzerSettings(
        context,
        _controller,
        widget.deviceController,
        loopbackOnly: loopbackOnly,
        routing: _routing,
        desktopAnchor: desktopAnchor,
      );
    } finally {
      _controlsOpen = false;
      if (mounted) _schedule();
    }
  }

  Future<void> _open({bool automatic = false}) async {
    if (!widget.allowFullscreen || _fullscreen != null) return;
    _fullscreenDisposed = false;
    final route = MaterialPageRoute<void>(
      settings: const RouteSettings(name: 'analyzer-fullscreen'),
      builder: (_) => _AnalyzerFullscreen(
        controller: _controller,
        automatic: automatic,
        desktopPeaks: widget.desktopOverview || widget.desktopPeaks,
        desktop: usesDesktopPopups,
        routing: _routing,
        deviceController: widget.deviceController,
        np: widget.np,
        onDisposed: () {
          _fullscreenDisposed = true;
          if (!mounted) _disposeResources();
        },
        onVisibilityChanged: (visible) {
          _fullscreenCurrent = visible;
          if (mounted) {
            _updateActivity();
          } else {
            _routing.setActive(visible);
          }
        },
      ),
    );
    _fullscreen = route;
    await Navigator.of(context).push(route);
    await route.completed;
    _fullscreen = null;
    _fullscreenCurrent = false;
    if (!mounted) {
      _disposeResources();
      return;
    }
    _waitForPortrait = true;
    EqDisplayMode.allowRotation(this, false);
    if (mounted) _schedule();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_scheduleCalibrationPrompt);
    widget.deviceController?.removeListener(_deviceChanged);
    AppSettings.instance.removeListener(_schedule);
    EqDisplayMode.allowRotation(this, false);
    unawaited(
      _windows?.isOpen(AuxiliaryWindow.analyzer) == true
          ? _controller.detachForWindow(this)
          : _controller.setActiveFor(this, false),
    );
    _controller.setMeterOnlyFor(this, false);
    // Rotation rebuilds the tablet page under this route. The fullscreen owns
    // its capture activity and retains these resources until it closes.
    if (_fullscreen == null || _fullscreenDisposed) _disposeResources();
    super.dispose();
  }

  void _disposeResources() {
    if (_resourcesDisposed) return;
    _resourcesDisposed = true;
    _routing.dispose();
    if (widget.controller == null) _controller.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.desktopOverview
      ? _buildDesktopAnalyzer(context)
      : _buildStandardPanel(context);

  Widget _buildStandardPanel(BuildContext context) => Padding(
    // Gleicher Seitenabstand wie Player und Status (20), damit die Kästen
    // im Kopfbereich deckungsgleich sind.
    padding: widget.padding ?? const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: SizedBox(
      height: widget.expanded ? null : headerSlotHeight(context) - 8,
      child: Panel(
        child: InkWell(
          onTap: () {
            if (widget.allowFullscreen &&
                !AppSettings.instance.analyzerPlayerOnTap) {
              _open();
            }
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsets.zero,
                child: _AnalyzerControlStyle(
                  subtle: widget.subtleControls,
                  child: AnalyzerDisplay(
                    controller: _controller,
                    desktopPeaks: widget.desktopPeaks,
                    compact: !widget.expanded || widget.compactDisplay,
                    showLevelValues: widget.showLevelValues,
                    actions: !widget.expanded || widget.compactDisplay
                        // Kompakt auf allen Geräten dieselben Knöpfe.
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _SmallIconButton(
                                tooltip: tr('Analyzer-Einstellungen'),
                                icon: Icons.settings_outlined,
                                onPressed: _showControls,
                              ),
                              if (widget.allowFullscreen)
                                _SmallIconButton(
                                  tooltip: tr('Vollbild'),
                                  icon: Icons.fullscreen,
                                  onPressed: _open,
                                ),
                            ],
                          )
                        : Align(
                            alignment: Alignment.centerRight,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: tr('Analyzer-Einstellungen'),
                                  constraints: BoxConstraints.tightFor(
                                    width: widget.expanded ? 40 : 28,
                                    height: widget.expanded ? 40 : 28,
                                  ),
                                  style: IconButton.styleFrom(
                                    fixedSize: Size.square(
                                      widget.expanded ? 40 : 28,
                                    ),
                                    minimumSize: Size.square(
                                      widget.expanded ? 40 : 28,
                                    ),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  padding: EdgeInsets.zero,
                                  iconSize: 18,
                                  visualDensity: VisualDensity.standard,
                                  icon: const Icon(Icons.settings_outlined),
                                  onPressed: _showControls,
                                ),
                                if (widget.allowFullscreen)
                                  IconButton(
                                    tooltip: tr('Vollbild'),
                                    constraints: BoxConstraints.tightFor(
                                      width: widget.expanded ? 40 : 28,
                                      height: widget.expanded ? 40 : 28,
                                    ),
                                    style: IconButton.styleFrom(
                                      fixedSize: Size.square(
                                        widget.expanded ? 40 : 28,
                                      ),
                                      minimumSize: Size.square(
                                        widget.expanded ? 40 : 28,
                                      ),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    padding: EdgeInsets.zero,
                                    iconSize: 18,
                                    visualDensity: VisualDensity.standard,
                                    icon: const Icon(Icons.fullscreen),
                                    onPressed: _open,
                                  ),
                              ],
                            ),
                          ),
                    deviceController: widget.deviceController,
                    np: widget.np,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _AnalyzerFullscreen extends StatefulWidget {
  const _AnalyzerFullscreen({
    required this.controller,
    required this.automatic,
    required this.desktopPeaks,
    required this.desktop,
    required this.routing,
    required this.onVisibilityChanged,
    required this.onDisposed,
    this.deviceController,
    this.np,
  });
  final AnalyzerController controller;
  final bool automatic;
  final bool desktopPeaks;
  final bool desktop;
  final AnalyzerRouting routing;
  final ValueChanged<bool> onVisibilityChanged;
  final VoidCallback onDisposed;
  final Adi2Controller? deviceController;
  final NowPlaying? np;
  @override
  State<_AnalyzerFullscreen> createState() => _AnalyzerFullscreenState();
}

class _AnalyzerFullscreenState extends State<_AnalyzerFullscreen>
    with WidgetsBindingObserver {
  bool _spectrumOnly = false;
  bool _foreground = true, _current = true, _controlsOpen = false;

  void _updateActivity() {
    final active = _foreground && (_current || _controlsOpen);
    widget.onVisibilityChanged(active);
    unawaited(widget.controller.setActiveFor(this, active));
  }

  Future<void> _showControls({Rect? desktopAnchor}) async {
    _controlsOpen = true;
    _updateActivity();
    try {
      await showAnalyzerSettings(
        context,
        widget.controller,
        widget.deviceController,
        routing: widget.routing,
        desktopAnchor: desktopAnchor,
      );
    } finally {
      _controlsOpen = false;
      if (mounted) {
        // The route's inherited isCurrent value may still describe the sheet
        // during its closing frame. Read the navigator's current route now.
        _current = ModalRoute.of(context)?.isCurrent ?? true;
        _updateActivity();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = analyzerRunsIn(state);
    _updateActivity();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        (defaultTargetPlatform != TargetPlatform.linux ||
            TickerMode.valuesOf(context).enabled);
    _updateActivity();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    EqDisplayMode.enterFullscreen(this, automatic: widget.automatic);
  }

  @override
  void didChangeMetrics() {
    if (!widget.automatic) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final size = MediaQuery.sizeOf(context);
      if (size.height > size.width && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    EqDisplayMode.leaveFullscreen(this);
    widget.onVisibilityChanged(false);
    unawaited(widget.controller.setActiveFor(this, false));
    widget.onDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: AnimatedBuilder(
        animation: widget.controller.presentation,
        builder: (context, _) => widget.desktop
            ? _DesktopAnalyzerView(
                controller: widget.controller,
                deviceController: widget.deviceController,
                np: widget.np,
                routing: widget.routing,
                fullscreen: true,
                onFullscreen: () => Navigator.pop(context),
                onSettings: (anchor) => _showControls(desktopAnchor: anchor),
              )
            : _spectrumOnly
            ? GestureDetector(
                key: const ValueKey('analyzer-spectrum-only'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _spectrumOnly = false),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnalyzerDisplay(
                      controller: widget.controller,
                      desktopPeaks: widget.desktopPeaks,
                      deviceController: widget.deviceController,
                      np: widget.np,
                      spectrumOnly: true,
                    ),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: IconButton(
                        tooltip: tr('Bedienleiste anzeigen'),
                        icon: const Icon(Icons.tune),
                        onPressed: () => setState(() => _spectrumOnly = false),
                      ),
                    ),
                  ],
                ),
              )
            : Column(
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final toolbar = Wrap(
                        spacing: 20,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _toolSelector(widget.controller),
                          for (final option
                              in widget.controller.view.toolbarOptions)
                            option(context),
                        ],
                      );
                      final quickControls = SizedBox(
                        width: math.min(
                          240,
                          math.max(80, constraints.maxWidth * .34),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: AnalyzerBallisticsSetting(
                                controller: widget.controller,
                                inline: true,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AnalyzerLoopbackControls(
                                ctrl: widget.deviceController,
                                inline: true,
                                routing: widget.routing,
                              ),
                            ),
                          ],
                        ),
                      );
                      final actions = Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          quickControls,
                          IconButton(
                            tooltip: tr('Nur Spektrum'),
                            icon: const Icon(Icons.hide_source),
                            onPressed: () =>
                                setState(() => _spectrumOnly = true),
                          ),
                          IconButton(
                            tooltip: tr('Analyzer-Einstellungen'),
                            constraints: const BoxConstraints.tightFor(
                              width: 40,
                              height: 40,
                            ),
                            style: IconButton.styleFrom(
                              fixedSize: const Size.square(40),
                              minimumSize: const Size.square(40),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            visualDensity: VisualDensity.standard,
                            icon: const Icon(Icons.settings_outlined),
                            onPressed: _showControls,
                          ),
                          IconButton(
                            tooltip: tr('Vollbild schließen'),
                            constraints: const BoxConstraints.tightFor(
                              width: 40,
                              height: 40,
                            ),
                            style: IconButton.styleFrom(
                              fixedSize: const Size.square(40),
                              minimumSize: const Size.square(40),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            padding: EdgeInsets.zero,
                            iconSize: 18,
                            visualDensity: VisualDensity.standard,
                            icon: const Icon(Icons.fullscreen_exit),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      );
                      return Padding(
                        key: const ValueKey('analyzer-fullscreen-toolbar'),
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: constraints.maxWidth < 640
                            ? Column(
                                children: [
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: actions,
                                  ),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: toolbar,
                                  ),
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(child: toolbar),
                                  actions,
                                ],
                              ),
                      );
                    },
                  ),
                  Expanded(
                    child: AnalyzerDisplay(
                      controller: widget.controller,
                      desktopPeaks: widget.desktopPeaks,
                      deviceController: widget.deviceController,
                      np: widget.np,
                      routing: widget.routing,
                      showToolSelector: false,
                    ),
                  ),
                ],
              ),
      ),
    ),
  );
}

String? _analyzerSourceHint(
  AnalyzerController controller,
  Adi2Controller? device,
) {
  if (device == null || device.offline || device.variant == null) return null;
  if (device.variant!.isDac) return controller.spdifInputWarning(device);
  final address = device.variant!.hasInput
      ? analyzerCapturePairs(
          device,
          controller.captureChannels,
        ).where((r) => r.index == controller.sourcePair).firstOrNull?.output
      : analyzerLoopbackSource(device)?.address;
  final source = address == null ? null : device.nonUsbOutputSource(address);
  if (source == null) return null;
  return trf('Quelle ist {quelle}, nicht USB.', {'quelle': source});
}

class _AnalyzerSourceHint extends StatelessWidget {
  const _AnalyzerSourceHint(
    this.text, {
    this.short,
    this.compact = false,
    this.onTap,
  });
  final String text;

  /// Shown instead of [text], which then only appears in the tooltip.
  final String? short;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      short ?? text,
      key: const ValueKey('analyzer-source-hint'),
      maxLines: compact ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      style: (usesDesktopPopups ? dts : ts)(
        compact ? 11 : 13,
        color: Palette.amber,
      ).copyWith(decoration: onTap == null ? null : TextDecoration.underline),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Tooltip(
        message: onTap == null
            ? text
            : '$text\n${tr('Klicken, um die USB-Samplingrate anzupassen.')}',
        child: onTap == null
            ? label
            : MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(onTap: onTap, child: label),
              ),
      ),
    );
  }
}

/// Public presentation surface also permits deterministic status widget tests.
class AnalyzerDisplay extends StatelessWidget {
  const AnalyzerDisplay({
    super.key,
    required this.controller,
    this.compact = false,
    this.desktopPeaks = false,
    this.spectrumOnly = false,
    this.routing,
    this.deviceController,
    this.np,
    this.actions,
    this.showToolSelector = true,
    this.showLevelValues = true,
  });
  final AnalyzerController controller;
  final bool compact, spectrumOnly;
  final bool desktopPeaks;
  final AnalyzerRouting? routing;
  final Adi2Controller? deviceController;
  final NowPlaying? np;
  final Widget? actions;
  final bool showToolSelector;
  final bool showLevelValues;
  static String analyzerSourceStatusText(AnalyzerController controller) {
    if (controller.inputErrorDetail == 'capture_rate_unknown') {
      return tr(
        'Die Abtastrate der Linux-Aufnahme konnte nicht ermittelt werden.',
      );
    }
    if (controller.inputErrorCode == 'deviceBusy') {
      return tr(
        'Das ADI-2 wird gerade von einem anderen Programm exklusiv benutzt.',
      );
    }
    if (controller.inputErrorCode == 'analyzer_capture_ambiguous') {
      return tr('Aufnahmegerät nicht eindeutig');
    }
    if (!controller.viaHost) {
      final detail = controller.inputErrorDetail;
      final base = statusText(controller.status);
      return detail == null ? base : '$base\n$detail';
    }
    if (controller.inputErrorCode == 'analyzer_unsupported') {
      return tr(
        'Dieser Host unterstützt den Analyzer noch nicht. Host aktualisieren.',
      );
    }
    if (controller.inputErrorCode == 'analyzer_disconnected') {
      return tr('Keine Verbindung zum Host.');
    }
    if (controller.status == AnalyzerStatus.permissionRequired) {
      return controller.hostPlatform == 'windows'
          ? tr(
              'Am Host: Datenschutz → Mikrofon → Desktop-Apps Zugriff erlauben.',
            )
          : tr(
              'Am Mac: Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon → Remote for ADI-2 Host erlauben.',
            );
    }
    if (controller.status == AnalyzerStatus.usbUnavailable ||
        controller.status == AnalyzerStatus.captureFailed) {
      if (controller.hostPlatform == 'linux' &&
          controller.inputErrorDetail != null) {
        return '${tr('Keine ADI-2-USB-Aufnahme am Host verfügbar. Gerät und Aufnahmeformat prüfen.')}\n${controller.inputErrorDetail}';
      }
      return tr(
        'Keine ADI-2-USB-Aufnahme am Host verfügbar. Gerät und Aufnahmeformat prüfen.',
      );
    }
    return statusText(controller.status);
  }

  static String statusText(AnalyzerStatus status) => switch (status) {
    AnalyzerStatus.permissionRequired => tr('Aufnahmeberechtigung fehlt'),
    AnalyzerStatus.deviceBusy => tr(
      'Das ADI-2 wird gerade von einem anderen Programm exklusiv benutzt.',
    ),
    AnalyzerStatus.usbUnavailable => tr('USB-Aufnahme nicht verfügbar'),
    AnalyzerStatus.captureFailed => tr(
      'USB-Aufnahme unterbrochen. Erneut versuchen.',
    ),
    AnalyzerStatus.silent => tr('Kein Signal. Loopback aktivieren.'),
    AnalyzerStatus.idle ||
    AnalyzerStatus.starting => tr('USB-Aufnahme wird vorbereitet …'),
    AnalyzerStatus.running => tr('USB 1/2'),
  };

  Future<void> _permission(BuildContext context) async {
    if (controller.viaHost) {
      await controller.requestPermission();
      return;
    }
    final accepted = await showDesktopDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('USB-Audio aufnehmen')),
        content: Text(
          tr(
            'Der Analyzer benötigt die Aufnahmeberechtigung für das USB-Audio des ADI-2. Das Handy-Mikrofon wird nicht verwendet. Audio wird nur bei sichtbarem Analyzer analysiert und nicht gespeichert.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Abbrechen')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Berechtigung erteilen')),
          ),
        ],
      ),
    );
    if (accepted == true) await controller.requestPermission();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: Listenable.merge([
        controller.presentation,
        AppSettings.instance,
        analyzerDeveloperMode,
        ?deviceController,
      ]),
      builder: (context, _) {
        final f = controller.frame;
        final inputDevice = deviceController?.variant?.hasInput == true;
        final captureRoute = analyzerCapturePairs(
          deviceController,
          controller.captureChannels,
        ).where((r) => r.index == controller.sourcePair).firstOrNull;
        final analogRoute = inputDevice && controller.sourcePair == 0
            ? analogCaptureRoute(deviceController!)
            : null;
        // A confirmed loopback is still a valid analyzer source. Only claim
        // Analog 1/2 after the same checks as the input meters, including all
        // outputs and pending writes. Unknown/colliding routes show a hint.
        final analogHint =
            analogRoute == null ||
                analogRoute.analog ||
                captureRoute?.output != null
            ? null
            : analogRoute.loopbacks.isNotEmpty
            ? trf('Aufnahme 1/2 durch Loopback von {Ausgang} belegt', {
                'Ausgang': outputsFor(deviceController!.variant!)
                    .where((o) => analogRoute.loopbacks.contains(o.address))
                    .map((o) => o.name)
                    .join(', '),
              })
            : tr('Aufnahme 1/2 nicht als Analog-Eingang bestätigt');
        final source = inputDevice
            ? outputsFor(deviceController!.variant!)
                  .where((o) => o.address == captureRoute?.output)
                  .firstOrNull
            : analyzerLoopbackSource(deviceController);
        final tap = inputDevice
            ? captureRoute?.tap ?? 0
            : source == null
            ? 0
            : decodeLoopback(
                deviceController!.value(source.address, OutIdx.loopback)!,
                hasInput: deviceController!.variant!.hasInput,
              ).tap;
        final inputLabel = dacSpdifInputLabel(deviceController);
        final sourceText =
            inputLabel ??
            analogHint ??
            (source != null
                ? '${deviceController?.variant?.isDac == true ? tr('Gilt für alle Ausgänge') : source.name} · ${tr('Loopback')} · ${tr(['Aus', 'pre FX', 'post FX', 'post −6 dB'][tap])}'
                : deviceController?.variant?.isDac == true
                ? tr('Loopback aus')
                : tr('Analogeingang'));
        final captureLabel =
            controller.captureChannels > 2 && analogHint == null
            ? analyzerCaptureSourceLabel(
                deviceController,
                controller.captureChannels,
                controller.sourcePair,
              )
            : '${tr('USB 1/2')} · $sourceText';
        final loopbackLabel =
            inputLabel ?? trf('Loopback: {Quelle}', {'Quelle': captureLabel});
        final hasData =
            f != null &&
            (controller.status == AnalyzerStatus.running ||
                controller.status == AnalyzerStatus.silent);
        final sourceHint = _analyzerSourceHint(controller, deviceController);
        return Padding(
          padding: EdgeInsets.all(
            spectrumOnly
                ? 0
                : compact
                ? 8
                : 16,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => _AnalyzerInfoOverlay(
              enabled: compact,
              maxHeight: math.max(0, constraints.maxHeight - 36),
              info: [
                if (hasData && !spectrumOnly)
                  [
                    '$loopbackLabel · ${f.sampleRate / 1000} kHz',
                    if (controller.calibrationOffset != 0)
                      trf('kalibriert {offset} dB', {
                        'offset': analyzerCalibrationDb(
                          controller.calibrationOffset,
                        ),
                      }),
                    if (controller.status == AnalyzerStatus.silent)
                      controller.captureChannels > 2
                          ? tr('Kein Signal.')
                          : source == null && inputLabel == null
                          ? tr('Kein Signal. Loopback aktivieren.')
                          : tr('Kein Signal.'),
                  ].join(' · '),
                if (!hasData && compact)
                  deviceController?.offline == true
                      ? tr('Im Demo-Modus ist der Analyzer nicht verfügbar.')
                      : analyzerSourceStatusText(controller),
                if (analyzerDeveloperMode.value &&
                    controller.diagnosticText.isNotEmpty)
                  controller.diagnosticText,
              ].join('\n'),
              warning: controller.status != AnalyzerStatus.running,
              builder: (context, infoToggle) {
                final viewToggle = _SmallIconButton(
                  key: const ValueKey('analyzer-main-view-toggle'),
                  tooltip: switch (_nextMainView(context)) {
                    AnalyzerMainView.spectrum => tr('Spektrum anzeigen'),
                    AnalyzerMainView.levels => tr('Pegel anzeigen'),
                    AnalyzerMainView.both => tr('Spektrum und Pegel anzeigen'),
                  },
                  icon: switch (_nextMainView(context)) {
                    AnalyzerMainView.spectrum => Icons.show_chart,
                    AnalyzerMainView.levels => Icons.equalizer,
                    AnalyzerMainView.both => Icons.view_week_outlined,
                  },
                  onPressed: () => AppSettings.instance.setAnalyzerMainView(
                    _nextMainView(context),
                  ),
                );
                // Desktop, Spektrum und Pegel: Peak/RMS oben in der rechten
                // Spalte, darunter Peak hold/Zurücksetzen und die Symbole –
                // keine eigene Knopfzeile, das Spektrum nutzt die volle Höhe
                // und der Kopf ist so hoch wie Status und Player.
                final side =
                    compact &&
                    hostHasInterface &&
                    !_phone(context) &&
                    hasData &&
                    _mainView(context) == AnalyzerMainView.both;
                final sideControls = side
                    ? Column(
                        key: const ValueKey('analyzer-side-controls'),
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: _AnalyzerPeakControls(
                              controller: controller,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [infoToggle, viewToggle, ?actions],
                          ),
                        ],
                      )
                    : null;
                return Column(
                  children: [
                    if (!compact && !spectrumOnly && actions != null)
                      Row(
                        children: [
                          Expanded(child: _toolSelector(controller)),
                          actions!,
                        ],
                      ),
                    if (!compact && !spectrumOnly) ...[
                      // Keep the complete header visible on short landscape screens,
                      // including enlarged text, while reserving room for the plot.
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: math.max(
                            0,
                            (constraints.maxHeight -
                                    40 -
                                    (actions != null ? 40 : 0)) /
                                2,
                          ),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topLeft,
                          child: SizedBox(
                            width: constraints.maxWidth,
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final controls = _FullscreenControls(
                                  controller: controller,
                                  deviceController: deviceController,
                                  routing: routing,
                                  showToolSelector:
                                      showToolSelector && actions == null,
                                );
                                final levels = !hasData
                                    ? null
                                    : analogHint != null
                                    ? _AnalyzerLevelHint(analogHint)
                                    : _HorizontalLevels(
                                        controller: controller,
                                        color: analyzerColor(deviceController),
                                      );
                                if (constraints.maxWidth < 600) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      controls,
                                      if (levels != null) ...[
                                        const SizedBox(height: 8),
                                        levels,
                                      ],
                                    ],
                                  );
                                }
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: controls),
                                    if (levels != null) ...[
                                      const SizedBox(width: 16),
                                      Expanded(child: levels),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (sourceHint != null)
                      _AnalyzerSourceHint(
                        sourceHint,
                        short: controller.spdifInputWarning(
                          deviceController,
                          short: true,
                        ),
                        compact: compact,
                        // Linux: Hinweis selbst stellt die USB-Samplingrate ein.
                        onTap:
                            deviceController != null &&
                                deviceController!.host.linuxAudio?['enabled'] ==
                                    true &&
                                dacSpdifLockedRate(deviceController) != null
                            ? () => setLinuxAudio(
                                context,
                                deviceController!.host,
                                rate: dacSpdifLockedRate(deviceController),
                                follow: true,
                              )
                            : null,
                      ),
                    if (sourceHint != null &&
                        deviceController != null &&
                        dacSpdifLockedRate(deviceController) != null)
                      LinuxAudioRateButton(
                        host: deviceController!.host,
                        rate: dacSpdifLockedRate(deviceController)!,
                      ),
                    Expanded(
                      child: hasData
                          ? compact
                                ? _compactData(
                                    context,
                                    f,
                                    side: sideControls,
                                    levelsHint: analogHint,
                                  )
                                : Row(children: [Expanded(child: _spectrum())])
                          : Stack(
                              children: [
                                Center(
                                  child: SingleChildScrollView(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          deviceController?.offline == true
                                              ? tr(
                                                  'Im Demo-Modus ist der Analyzer nicht verfügbar.',
                                                )
                                              : controller.phoneMicrophone &&
                                                    controller.inputRejected
                                              ? tr(
                                                  'Quelle: Handy-Mikrofon – ADI-2-Aufnahme nicht verfügbar',
                                                )
                                              : controller.inputErrorCode ==
                                                        'routeMismatch' &&
                                                    controller
                                                            .diagnostics['routedDevice']
                                                        is Map
                                              ? trf(
                                                  'Aufnahme läuft über {device} statt über den ADI-2',
                                                  {
                                                    'device':
                                                        (controller
                                                                .diagnostics['routedDevice']
                                                            as Map)['name'],
                                                  },
                                                )
                                              : analyzerSourceStatusText(
                                                  controller,
                                                ),
                                          textAlign: TextAlign.center,
                                          style: (usesDesktopPopups ? dts : ts)(
                                            compact ? 12 : 16,
                                            color: Palette.muted,
                                          ),
                                        ),
                                        if (deviceController?.offline == true)
                                          const SizedBox.shrink()
                                        else if (controller.status ==
                                            AnalyzerStatus.permissionRequired)
                                          TextButton(
                                            onPressed: () =>
                                                _permission(context),
                                            child: Text(
                                              tr(
                                                controller.viaHost
                                                    ? 'Erneut versuchen'
                                                    : 'Berechtigung erteilen',
                                              ),
                                            ),
                                          )
                                        else if (controller.status ==
                                                AnalyzerStatus.usbUnavailable ||
                                            controller.status ==
                                                AnalyzerStatus.captureFailed ||
                                            controller.status ==
                                                AnalyzerStatus.deviceBusy)
                                          TextButton(
                                            onPressed: controller.retry,
                                            child: Text(tr('Erneut versuchen')),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    if (compact && !side) ...[
                      const SizedBox(height: 4),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 28),
                        child: Row(
                          key: const ValueKey('analyzer-compact-buttons'),
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                // Schmale Telefone: verkleinern statt abschneiden.
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: hasData && !_levelsOnly
                                      ? _AnalyzerPeakControls(
                                          controller: controller,
                                        )
                                      : const SizedBox(),
                                ),
                              ),
                            ),
                            // Abstand, damit „Zurücksetzen“ auf schmalen Telefonen
                            // (iPhone SE) nicht direkt am Info-Knopf klebt.
                            const SizedBox(width: 12),
                            infoToggle,
                            viewToggle,
                            ?actions,
                          ],
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        );
      },
    ),
  );

  bool _phone(BuildContext context) => !isTablet(context);
  bool get _levelsOnly =>
      AppSettings.instance.analyzerMainView == AnalyzerMainView.levels;

  AnalyzerMainView _mainView(BuildContext context) {
    final selected = AppSettings.instance.analyzerMainView;
    return _phone(context) && selected == AnalyzerMainView.both
        ? AnalyzerMainView.spectrum
        : selected;
  }

  AnalyzerMainView _nextMainView(BuildContext context) =>
      switch (_mainView(context)) {
        AnalyzerMainView.spectrum => AnalyzerMainView.levels,
        AnalyzerMainView.levels =>
          _phone(context) ? AnalyzerMainView.spectrum : AnalyzerMainView.both,
        AnalyzerMainView.both => AnalyzerMainView.spectrum,
      };

  Widget _compactData(
    BuildContext context,
    AnalyzerFrame frame, {
    Widget? side,
    String? levelsHint,
  }) {
    final view = _mainView(context);
    final levels = levelsHint != null
        ? _AnalyzerLevelHint(levelsHint)
        : _CompactLevels(
            controller: controller,
            color: analyzerColor(deviceController),
            top: side != null,
            showValues: showLevelValues,
          );
    if (view == AnalyzerMainView.levels) return levels;
    return Row(
      children: [
        Expanded(child: _spectrum()),
        if (view == AnalyzerMainView.both)
          SizedBox(
            key: const ValueKey('analyzer-meter-column'),
            width: math.max(
              250,
              MediaQuery.textScalerOf(context).scale(14) * 20,
            ),
            child: side == null
                ? levels
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      levels,
                      const Spacer(),
                      Align(alignment: Alignment.centerRight, child: side),
                    ],
                  ),
          ),
      ],
    );
  }

  Widget _spectrum() => _AnalyzerSpectrum(
    controller: controller,
    compact: compact,
    desktopPeaks: desktopPeaks,
    deviceController: deviceController,
    np: np,
  );
}

class _AnalyzerLevelHint extends StatelessWidget {
  const _AnalyzerLevelHint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        text,
        key: const ValueKey('analyzer-levels-hint'),
        textAlign: TextAlign.center,
        style: (usesDesktopPopups ? dts : ts)(12, color: Palette.muted),
      ),
    ),
  );
}

/// Cache the axes across status/device rebuilds as well as audio repaints.
class _AnalyzerSpectrum extends StatefulWidget {
  const _AnalyzerSpectrum({
    required this.controller,
    required this.compact,
    this.deviceController,
    this.np,
    this.desktop = false,
    this.desktopPeaks = false,
  });
  final AnalyzerController controller;
  final bool compact;
  final bool desktop;
  final bool desktopPeaks;
  final Adi2Controller? deviceController;
  final NowPlaying? np;
  @override
  State<_AnalyzerSpectrum> createState() => _AnalyzerSpectrumState();
}

class _AnalyzerSpectrumState extends State<_AnalyzerSpectrum> {
  Object? _scaleKey;
  AnalyzerSpectrumScale? _scale;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      // Overlay and painter share the actual plot rectangle,
      // excluding axes, meters and the information line.
      final key = (
        bounds.biggest,
        widget.compact,
        AppSettings.instance.analyzerRange,
        widget.controller.bars,
        widget.controller.bandResolution,
        tr('dB'),
        usesDesktopPopups
            ? MediaQuery.textScalerOf(context)
            : TextScaler.noScaling,
      );
      if (_scaleKey != key) {
        _scaleKey = key;
        _scale = AnalyzerSpectrumScale(
          size: bounds.biggest,
          compact: widget.compact,
          desktop: usesDesktopPopups,
          range: AppSettings.instance.analyzerRange,
          bars: widget.controller.bars,
          resolution: widget.controller.bandResolution,
          textScaler: usesDesktopPopups
              ? MediaQuery.textScalerOf(context)
              : TextScaler.noScaling,
        );
      }
      final scale = _scale!;
      return Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              key: const ValueKey('analyzer-spectrum-grid'),
              painter: _SpectrumGridPainter(
                scale,
                AppSettings.instance.analyzerRange,
              ),
            ),
          ),
          RepaintBoundary(
            child: ExcludeSemantics(
              child: CustomPaint(
                key: const ValueKey('analyzer-spectrum'),
                painter: _SpectrumPainter(
                  widget.controller,
                  compact: widget.compact,
                  // Auch im Desktop-Design die gewählte Analyzer-Farbe.
                  color: analyzerColor(widget.deviceController),
                  desktop: widget.desktop,
                  desktopPeaks: widget.desktop || widget.desktopPeaks,
                  scale: scale,
                ),
              ),
            ),
          ),
          if (!scale.area.isEmpty)
            Positioned.fromRect(
              rect: scale.area,
              child: AnalyzerPlayerOverlay(
                np: widget.np,
                deviceController: widget.deviceController,
                child: const ColoredBox(
                  key: ValueKey('analyzer-plot'),
                  color: Colors.transparent,
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// The expanded information overlays only this display, keeping its plot stable.
class _AnalyzerInfoOverlay extends StatefulWidget {
  const _AnalyzerInfoOverlay({
    required this.enabled,
    required this.maxHeight,
    required this.info,
    required this.builder,
    this.warning = false,
  });
  final bool enabled, warning;
  final double maxHeight;
  final String info;
  final Widget Function(BuildContext, Widget) builder;

  @override
  State<_AnalyzerInfoOverlay> createState() => _AnalyzerInfoOverlayState();
}

class _AnalyzerInfoOverlayState extends State<_AnalyzerInfoOverlay> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final child = widget.builder(
      context,
      widget.enabled
          ? _SmallIconButton(
              key: const ValueKey('analyzer-info-toggle'),
              leadingPadding: 0,
              tooltip: _expanded
                  ? tr('Informationen zuklappen')
                  : tr('Informationen aufklappen'),
              icon: Icons.info_outline,
              color: widget.warning ? Palette.amber : Palette.muted,
              onPressed: () => setState(() => _expanded = !_expanded),
            )
          : IconButton(
              key: const ValueKey('analyzer-info-toggle'),
              tooltip: _expanded
                  ? tr('Informationen zuklappen')
                  : tr('Informationen aufklappen'),
              constraints: const BoxConstraints.tightFor(width: 24, height: 24),
              style: IconButton.styleFrom(
                fixedSize: const Size.square(24),
                minimumSize: const Size.square(24),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.standard,
              ),
              padding: EdgeInsets.zero,
              iconSize: 18,
              color: widget.warning ? Palette.amber : Palette.muted,
              icon: const Icon(Icons.info_outline),
              onPressed: () => setState(() => _expanded = !_expanded),
            ),
    );
    if (widget.info.isEmpty || !widget.enabled) {
      return Column(
        children: [
          Expanded(child: child),
          if (widget.info.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 40),
              child: SingleChildScrollView(
                child: Text(
                  widget.info,
                  key: const ValueKey('analyzer-diagnostics'),
                  textAlign: TextAlign.center,
                  style: (usesDesktopPopups ? dts : ts)(
                    12,
                    color: Palette.muted,
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return Stack(
      children: [
        child,
        if (_expanded)
          Positioned(
            left: 0,
            right: 0,
            bottom: 32,
            child: Material(
              elevation: 4,
              color: Palette.surf2,
              borderRadius: BorderRadius.circular(6),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = false),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: widget.maxHeight),
                  child: Scrollbar(
                    child: SingleChildScrollView(
                      key: const ValueKey('analyzer-info-expanded'),
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        widget.info,
                        key: const ValueKey('analyzer-diagnostics'),
                        style: (usesDesktopPopups ? dts : ts)(
                          11,
                          color: Palette.text,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Compact meters keep their labels at native text scale and use all width.
class _CompactLevels extends StatelessWidget {
  const _CompactLevels({
    required this.controller,
    required this.color,
    this.top = false,
    this.showValues = true,
  });
  final AnalyzerController controller;
  final Color color;

  /// Oben in der Spalte statt mittig (Desktop mit Seitenspalte).
  final bool top;
  final bool showValues;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: Column(
      key: const ValueKey('analyzer-compact-levels'),
      mainAxisSize: top ? MainAxisSize.min : MainAxisSize.max,
      mainAxisAlignment: top
          ? MainAxisAlignment.start
          : MainAxisAlignment.center,
      children: [
        if (showValues)
          Text(
            tr('Peak / RMS · dBFS'),
            style: (usesDesktopPopups ? dts : ts)(
              10,
              color: Palette.muted,
              height: 1,
            ),
          ),
        for (var ch = 0; ch < 2; ch++)
          AnalyzerLevelBar(
            controller: controller,
            channel: ch,
            color: color,
            height: 10,
            compactRow: true,
            showValues: showValues,
          ),
      ],
    ),
  );
}

Widget _toolSelector(AnalyzerController controller) =>
    AnalyzerChoices<AnalyzerView>(
      key: const ValueKey('analyzer-tool'),
      values: AnalyzerView.values,
      value: controller.view,
      label: (tool) => tool.title,
      onSelected: controller.setView,
    );

class _AnalyzerPeakControls extends StatelessWidget {
  const _AnalyzerPeakControls({required this.controller});
  final AnalyzerController controller;

  @override
  Widget build(BuildContext context) {
    final labels = [tr('Peak hold'), tr('Zurücksetzen')];
    final size = Size.fromHeight(
      math
          .max(28, MediaQuery.textScalerOf(context).scale(11) * 1.2 + 8)
          .ceilToDouble(),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnalyzerPeakHoldChip(controller: controller, size: size),
        const SizedBox(width: 8),
        _SmallTextButton(
          key: const ValueKey('analyzer-peak-reset'),
          label: labels.last,
          size: size,
          onPressed: controller.peakHold ? controller.resetPeaks : null,
        ),
        const SizedBox(width: 8),
        ClipResetButton(controller: controller),
      ],
    );
  }
}

/// Wrapping controls use the available column width in either presentation.
class _FullscreenControls extends StatelessWidget {
  const _FullscreenControls({
    required this.controller,
    this.deviceController,
    this.routing,
    this.showToolSelector = true,
  });
  final AnalyzerController controller;
  final Adi2Controller? deviceController;
  final AnalyzerRouting? routing;
  final bool showToolSelector;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        key: const ValueKey('analyzer-view-controls'),
        spacing: 16,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (showToolSelector) _toolSelector(controller),
          ...controller.view.viewControls(controller),
          if (controller.view.hasPeakHold)
            FittedBox(
              fit: BoxFit.scaleDown,
              child: _AnalyzerPeakControls(controller: controller),
            ),
        ],
      ),
    ],
  );
}

/// Fullscreen levels occupy the header; the plot keeps all available width.
class _HorizontalLevels extends StatelessWidget {
  const _HorizontalLevels({required this.controller, required this.color});
  final Color color;
  final AnalyzerController controller;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: Column(
      key: const ValueKey('analyzer-fullscreen-levels'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          tr('Peak / RMS · dBFS'),
          style: (usesDesktopPopups ? dts : ts)(12, color: Palette.muted),
        ),
        for (var ch = 0; ch < 2; ch++)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(
              children: [
                SizedBox(
                  key: ValueKey('analyzer-channel-$ch'),
                  width: 18,
                  child: Text(
                    tr(ch == 0 ? 'L' : 'R'),
                    style: (usesDesktopPopups ? dts : ts)(18),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: AnalyzerLevelBar(
                    key: ValueKey('analyzer-track-$ch'),
                    controller: controller,
                    channel: ch,
                    color: color,
                    height: 18,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  key: ValueKey('analyzer-values-$ch'),
                  width: 112,
                  child: Row(
                    children: [
                      for (var metric = 0; metric < 2; metric++) ...[
                        if (metric == 1)
                          Text(
                            ' / ',
                            style: (usesDesktopPopups ? dts : ts)(18),
                          ),
                        Expanded(
                          child: _AnalyzerNumber(
                            key: ValueKey('analyzer-number-$ch-$metric'),
                            controller: controller,
                            channel: ch,
                            metric: metric,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

/// Label geometry is shared by line and bar plots and adapts to local bounds.
class AnalyzerSpectrumScale {
  AnalyzerSpectrumScale({
    required Size size,
    required bool compact,
    required int range,
    required bool bars,
    required AnalyzerBandResolution resolution,
    TextScaler textScaler = TextScaler.noScaling,
    bool desktop = false,
  }) {
    final style = (desktop ? dts : ts)(compact ? 8 : 10, color: Palette.muted);
    textStyle = style.copyWith(fontSize: textScaler.scale(style.fontSize!));
    Size measure(String value) {
      final painter = TextPainter(
        text: TextSpan(text: value, style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      final result = painter.size;
      painter.dispose();
      return result;
    }

    final labelSize = measure('−100');
    area = Rect.fromLTRB(
      labelSize.width + 6,
      labelSize.height + 4,
      size.width - 8,
      size.height - labelSize.height - 4,
    );
    unitLabel = Offset.zero & measure(tr('dB'));
    final low = resolution.dcCutoff;
    final cell = area.width / resolution.count;
    final high = resolution.centre(resolution.count - 1) * resolution.edgeRatio;
    frequencyX = (hz) {
      if (bars && hz == 0) {
        return analyzerBarBounds(area, resolution, 0).center.dx;
      }
      final fraction =
          (bars ? math.log(hz / low) / math.log(high / low) : logFrequency(hz))
              .clamp(0.0, 1.0);
      return area.left +
          (bars ? cell : 0) +
          fraction * (area.width - (bars ? cell : 0));
    };
    if (area.width <= 0 || area.height <= 0) return;
    // Auch mit der 32-px-Knopfzeile müssen die dB-Beschriftungen in kurzen
    // Graphen auseinanderbleiben. Nur Teiler des Bereichs verwenden, damit
    // sowohl 0 dB als auch das untere Skalenende beschriftet bleiben.
    final step =
        [
          for (var candidate = 10; candidate <= range; candidate += 10)
            if (range % candidate == 0) candidate,
        ].firstWhere(
          (candidate) =>
              area.height * candidate / range >= labelSize.height + 2,
          orElse: () => range,
        );
    for (var db = 0; db >= -range; db -= step) {
      final y = area.bottom - (db + range) / range * area.height;
      final valueSize = measure(db == 0 ? '0' : '−${db.abs()}');
      levelLabels[db] = Rect.fromLTWH(
        area.left - valueSize.width - 5,
        y - valueSize.height / 2,
        valueSize.width,
        valueSize.height,
      );
    }
    final frequencies = [
      if (bars) 0.0,
      16.0,
      20.0,
      50.0,
      100.0,
      200.0,
      500.0,
      1000.0,
      2000.0,
      5000.0,
      10000.0,
      20000.0,
    ];
    Rect bounds(double hz) {
      final label = measure(frequencyText(hz));
      return Rect.fromLTWH(
        (frequencyX(hz) - label.width / 2).clamp(
          area.left,
          size.width - label.width,
        ),
        area.bottom + 3,
        label.width,
        label.height,
      );
    }

    final last = bounds(frequencies.last);
    var right = double.negativeInfinity;
    for (final hz in frequencies) {
      final rect = bounds(hz);
      if (rect.left < right + 4 ||
          (hz != frequencies.last && rect.right + 4 > last.left)) {
        continue;
      }
      frequencyLabels[hz] = rect;
      right = rect.right;
    }
  }
  late final Rect area, unitLabel;
  late final TextStyle textStyle;
  late final double Function(double) frequencyX;
  final frequencyLabels = <double, Rect>{};
  final levelLabels = <int, Rect>{};
  static String frequencyText(double hz) => hz == 0
      ? 'DC'
      : hz >= 1000
      ? '${(hz / 1000).toInt()}k'
      : '${hz.toInt()}';
}

/// Static axes and text keep their own cached display list between audio frames.
class _SpectrumGridPainter extends CustomPainter {
  _SpectrumGridPainter(this.scale, this.range);
  final AnalyzerSpectrumScale scale;
  final int range;
  @override
  void paint(Canvas canvas, Size size) {
    final area = scale.area;
    if (area.isEmpty) return;
    final grid = Paint()
      ..color = Palette.line
      ..strokeWidth = 0.6;
    final text = TextPainter(textDirection: TextDirection.ltr);
    void label(String value, Rect bounds) {
      text.text = TextSpan(text: value, style: scale.textStyle);
      text.layout();
      text.paint(canvas, bounds.topLeft);
    }

    double y(double db) =>
        area.bottom - ((db + range) / range).clamp(0, 1) * area.height;
    for (var db = 0; db >= -range; db -= 10) {
      canvas.drawLine(
        Offset(area.left, y(db.toDouble())),
        Offset(area.right, y(db.toDouble())),
        grid,
      );
    }
    label(tr('dB'), scale.unitLabel);
    for (final entry in scale.levelLabels.entries) {
      label(entry.key == 0 ? '0' : '−${entry.key.abs()}', entry.value);
    }
    for (final entry in scale.frequencyLabels.entries) {
      final hz = entry.key;
      canvas.drawLine(
        Offset(scale.frequencyX(hz), area.top),
        Offset(scale.frequencyX(hz), area.bottom),
        grid,
      );
      label(AnalyzerSpectrumScale.frequencyText(hz), entry.value);
    }
    text.dispose();
  }

  @override
  bool shouldRepaint(_SpectrumGridPainter oldDelegate) =>
      scale != oldDelegate.scale || range != oldDelegate.range;
}

class _SpectrumPainter extends CustomPainter {
  _SpectrumPainter(
    this.controller, {
    required this.compact,
    required this.color,
    required this.scale,
    this.desktop = false,
    this.desktopPeaks = false,
  }) : super(repaint: controller);
  final AnalyzerSpectrumScale scale;
  final Color color;
  final AnalyzerController controller;
  final bool compact;
  final bool desktop;
  final bool desktopPeaks;
  Color get peakColor => analyzerPeakColor(color);
  @override
  void paint(Canvas canvas, Size size) {
    final area = scale.area;
    if (area.width <= 0 || area.height <= 0) return;
    final resolution = controller.bandResolution;
    final range = AppSettings.instance.analyzerRange;
    double y(double db) =>
        area.bottom - ((db + range) / range).clamp(0, 1) * area.height;
    final frame = controller.frame;
    if (frame == null) return;
    canvas.save();
    canvas.clipRect(area);
    final envelope = controller.bars ? controller.bands : controller.spectrum;
    void draw(List<double> values, bool held) {
      final paint = Paint()
        ..color = held ? peakColor : color
        ..strokeWidth = held ? 1 : 1.5
        ..style = PaintingStyle.stroke;
      if (controller.bars) {
        for (var i = 0; i < values.length; i++) {
          final bounds = analyzerBarBounds(area, resolution, i);
          final left = bounds.left, right = bounds.right;

          if (held) {
            canvas.drawLine(
              Offset(left, y(values[i])),
              Offset(right, y(values[i])),
              paint,
            );
          } else {
            final rect = Rect.fromLTRB(
              left,
              y(values[i]),
              math.max(left, right),
              area.bottom,
            );
            paint.style = PaintingStyle.fill;
            if (desktop) {
              // Verlauf aus der gewählten Analyzer-Farbe (unten dunkler).
              paint.shader = LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [
                  Color.lerp(color, Colors.black, 0.48)!,
                  Color.lerp(color, Colors.black, 0.2)!,
                  color,
                ],
                stops: const [0, 0.55, 1],
              ).createShader(area);
            }
            canvas.drawRect(rect, paint);
          }
        }
      } else {
        final columns = frame.logSpectrum
            ? resampleLogSpectrum(values, area.width.ceil() + 1)
            : logSpectrumDb(values, frame.binHz, area.width.ceil() + 1);
        final bassValues = held
            ? controller.bassSpectrum.held
            : controller.bassSpectrum.values;
        if (bassValues.isNotEmpty && frame.bassBinHz > 0) {
          final bass = logSpectrumDb(
            bassValues,
            frame.bassBinHz,
            columns.length,
          );
          for (var i = 0; i < columns.length; i++) {
            final hz = frequencyAt(i / (columns.length - 1));
            final blend = ((hz - 250) / 100).clamp(0.0, 1.0);
            columns[i] = bass[i] * (1 - blend) + columns[i] * blend;
          }
        }
        final path = Path();
        for (var i = 0; i < columns.length; i++) {
          final dx = area.left + area.width * i / (columns.length - 1);
          if (i == 0) {
            path.moveTo(dx, y(columns[i]));
          } else {
            path.lineTo(dx, y(columns[i]));
          }
        }
        canvas.drawPath(path, paint);
      }
    }

    draw(envelope.values, false);
    if (controller.peakHold) draw(envelope.held, true);
    canvas.restore();
  }

  @override
  bool shouldRebuildSemantics(_SpectrumPainter oldDelegate) => false;

  @override
  bool shouldRepaint(_SpectrumPainter oldDelegate) =>
      controller != oldDelegate.controller ||
      compact != oldDelegate.compact ||
      desktop != oldDelegate.desktop ||
      desktopPeaks != oldDelegate.desktopPeaks ||
      color != oldDelegate.color ||
      scale != oldDelegate.scale;
}

/// Small inter-bar gaps with flush outer edges. On subpixel-sized compact
/// plots, cap the gap to retain positive bar widths; normal 1/12 plots get >=1 px.
Rect analyzerBarBounds(
  Rect area,
  AnalyzerBandResolution resolution,
  int index,
) {
  final cell = area.width / resolution.count;
  final gap = math.min(math.max(1.0, cell * 0.17), cell * 0.45);
  return Rect.fromLTRB(
    index == 0 ? area.left : area.left + cell * index + gap / 2,
    area.top,
    index == resolution.count - 1
        ? area.right
        : area.left + cell * (index + 1) - gap / 2,
    area.bottom,
  );
}

/// RMS fills the track; peak is a bright narrow marker, including at 0 dBFS.
/// With a controller, audio changes repaint the canvas without rebuilding this
/// widget. Compact rows also paint their values so text width cannot relayout it.
class AnalyzerLevelBar extends StatefulWidget {
  const AnalyzerLevelBar({
    super.key,
    double peak = -120,
    double rms = -120,
    bool clipped = false,
    required this.color,
    required this.height,
    this.controller,
    this.channel = 0,
    this.compactRow = false,
    this.showValues = true,
  }) : _initialLevels = (peak: peak, rms: rms, clipped: clipped);
  final ({double peak, double rms, bool clipped}) _initialLevels;
  final double height;
  final bool compactRow;
  final bool showValues;
  final Color color;
  final AnalyzerController? controller;
  final int channel;
  double get peak =>
      controller?.frame?.displayPeak[channel] ?? _initialLevels.peak;
  double get rms =>
      controller?.frame?.displayRms[channel] ?? _initialLevels.rms;
  bool get clipped => controller == null
      ? _initialLevels.clipped
      : controller!.clips.held(controller!.captureClipMeter, channel);
  @override
  State<AnalyzerLevelBar> createState() => _AnalyzerLevelBarState();
}

class _AnalyzerLevelBarState extends State<AnalyzerLevelBar> {
  final _values = _MeterText(textAlign: TextAlign.right);
  final _label = _MeterText();
  final _reserved = _MeterText();
  @override
  void initState() {
    super.initState();
    widget.controller?.sampleCaptureClips();
  }

  @override
  void didUpdateWidget(AnalyzerLevelBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    widget.controller?.sampleCaptureClips();
  }

  @override
  void dispose() {
    _values.dispose();
    _label.dispose();
    _reserved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style
        .merge((usesDesktopPopups ? dts : ts)(14, height: 1.2));
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    _values.configure(style, scaler, locale);
    _label.configure(style, scaler, locale);
    _reserved.configure(style, scaler, locale);
    final valueWidth = _reserved.layout('-199.9 / -199.9').width.ceilToDouble();
    final label = _label.layout(widget.channel == 0 ? 'L' : 'R');
    return GestureDetector(
      onTap: widget.controller == null
          ? null
          : () => widget.controller!.clips.reset(
              widget.controller!.captureClipMeter,
              widget.channel,
            ),
      child: Semantics(
        label:
            '${widget.channel == 0 ? 'L' : 'R'} · ${tr('Peak / RMS · dBFS')}',
        child: ExcludeSemantics(
          child: SizedBox(
            width: double.infinity,
            height: widget.compactRow
                ? math.max(widget.height, label.height)
                : widget.height,
            child: CustomPaint(
              key: widget.compactRow && widget.showValues
                  ? ValueKey('analyzer-compact-values-${widget.channel}')
                  : null,
              painter: _LevelPainter(
                widget,
                AppSettings.instance.analyzerRange,
                _values,
                _label,
                valueWidth,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Holds the native paragraph until its text/style actually changes. Each
/// moving value has one entry, so long-running meters cannot grow a text cache.
class _MeterText {
  _MeterText({this.textAlign = TextAlign.start});
  final TextAlign textAlign;
  TextStyle? _style;
  TextScaler? _scaler;
  Locale? _locale;
  String? _text;
  Color? _color;
  TextPainter? _painter;
  void configure(TextStyle style, TextScaler scaler, Locale? locale) {
    if (style == _style && scaler == _scaler && locale == _locale) return;
    dispose();
    _style = style;
    _scaler = scaler;
    _locale = locale;
  }

  TextPainter layout(String text, [Color? color, double? width]) {
    if (_painter == null || text != _text || color != _color) {
      _text = text;
      _color = color;
      final painter = _painter ??= TextPainter(
        textAlign: textAlign,
        textDirection: TextDirection.ltr,
        textScaler: _scaler!,
        locale: _locale,
      );
      painter.text = TextSpan(
        text: text,
        style: color == null ? _style : _style!.copyWith(color: color),
      );
    }
    // Align inside the reserved field, just like Text in a fixed SizedBox.
    // Moving an unconstrained paragraph by its width rounds glyphs differently.
    _painter!.layout(minWidth: width ?? 0, maxWidth: width ?? double.infinity);
    return _painter!;
  }

  void dispose() {
    _painter?.dispose();
    _painter = null;
  }
}

class _LevelPainter extends CustomPainter {
  _LevelPainter(this.bar, this.range, this.values, this.label, this.valueWidth)
    : super(
        repaint: bar.controller == null
            ? null
            : Listenable.merge([bar.controller!, bar.controller!.clips]),
      );
  final AnalyzerLevelBar bar;
  final int range;
  final _MeterText values, label;
  final double valueWidth;
  TextStyle get textStyle => values._style!;
  Rect trackRect(Size size) {
    if (!bar.compactRow) return Offset.zero & size;
    final reservedWidth = bar.showValues ? valueWidth : 0.0;
    return Rect.fromLTWH(
      20,
      (size.height - bar.height) / 2,
      math.max(0, size.width - 26 - reservedWidth),
      bar.height,
    );
  }

  double _fraction(double db) => ((db + range) / range).clamp(0, 1);
  Rect rmsRect(Size size) => _rmsRect(trackRect(size));
  Rect peakRect(Size size) => _peakRect(trackRect(size));
  Rect _rmsRect(Rect track) => Rect.fromLTWH(
    track.left,
    track.top,
    track.width * _fraction(bar.rms),
    track.height,
  );
  Rect _peakRect(Rect track) => Rect.fromLTWH(
    track.left + math.max(0, track.width - 2) * _fraction(bar.peak),
    track.top,
    2,
    track.height,
  );
  Color get peakColor =>
      bar.clipped ? Palette.red : Color.lerp(bar.color, Colors.white, 0.8)!;
  TextPainter _valueText() => values.layout(
    '${bar.peak.toStringAsFixed(1)} / ${bar.rms.toStringAsFixed(1)}',
    bar.clipped ? Palette.red : Palette.text,
    valueWidth,
  );
  @override
  void paint(Canvas canvas, Size size) {
    // Preserve Row paint order: large channel glyphs may extend into the track.
    if (bar.compactRow) {
      final channel = label.layout(bar.channel == 0 ? 'L' : 'R');
      channel.paint(canvas, Offset(0, (size.height - channel.height) / 2));
    }
    final track = trackRect(size);
    canvas.drawRect(track, Paint()..color = Palette.surf2);
    canvas.drawRect(_rmsRect(track), Paint()..color = bar.color);
    canvas.drawRect(_peakRect(track), Paint()..color = peakColor);
    if (bar.compactRow && bar.showValues) {
      final text = _valueText();
      text.paint(
        canvas,
        Offset(size.width - text.width, (size.height - text.height) / 2),
      );
    }
  }

  @override
  bool shouldRepaint(_LevelPainter oldDelegate) =>
      bar != oldDelegate.bar ||
      range != oldDelegate.range ||
      valueWidth != oldDelegate.valueWidth;
  @override
  bool shouldRebuildSemantics(_LevelPainter oldDelegate) => false;
}

class _AnalyzerNumber extends StatefulWidget {
  const _AnalyzerNumber({
    super.key,
    required this.controller,
    required this.channel,
    required this.metric,
  });
  final AnalyzerController controller;
  final int channel, metric;
  @override
  State<_AnalyzerNumber> createState() => _AnalyzerNumberState();
}

class _AnalyzerNumberState extends State<_AnalyzerNumber> {
  final _text = _MeterText(textAlign: TextAlign.right);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _text.configure(
      DefaultTextStyle.of(context).style
          .merge((usesDesktopPopups ? dts : ts)(18)),
      MediaQuery.textScalerOf(context),
      Localizations.maybeLocaleOf(context),
    );
    final sample = _text.layout('-199.9');
    final reservedSize = Size(sample.width, sample.height);
    return GestureDetector(
      onTap: () => widget.controller.clips.reset(
        widget.controller.captureClipMeter,
        widget.channel,
      ),
      child: ExcludeSemantics(
        child: SizedBox(
          height: reservedSize.height,
          child: CustomPaint(
            painter: _NumberPainter(widget, _text, reservedSize),
          ),
        ),
      ),
    );
  }
}

class _NumberPainter extends CustomPainter {
  _NumberPainter(this.number, this.text, this.reservedSize)
    : super(
        repaint: Listenable.merge([number.controller, number.controller.clips]),
      );
  final _AnalyzerNumber number;
  final _MeterText text;
  final Size reservedSize;
  @override
  void paint(Canvas canvas, Size size) {
    final frame = number.controller.frame;
    if (frame == null) return;
    final value = number.metric == 0
        ? frame.displayPeak[number.channel]
        : frame.displayRms[number.channel];
    final paragraph = text.layout(
      value.toStringAsFixed(1),
      number.controller.clips.held(
            number.controller.captureClipMeter,
            number.channel,
          )
          ? Palette.red
          : Palette.text,
      reservedSize.width,
    );
    final scale = math.min(
      1.0,
      math.min(
        size.width / reservedSize.width,
        size.height / reservedSize.height,
      ),
    );
    canvas.save();
    canvas.translate(
      size.width - paragraph.width * scale,
      (size.height - paragraph.height * scale) / 2,
    );
    canvas.scale(scale);
    paragraph.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_NumberPainter oldDelegate) =>
      number != oldDelegate.number || reservedSize != oldDelegate.reservedSize;
  @override
  bool shouldRebuildSemantics(_NumberPainter oldDelegate) => false;
}

/// Optional desktop styling; Compact keeps the default control sizes.
class _AnalyzerControlStyle extends InheritedWidget {
  const _AnalyzerControlStyle({required this.subtle, required super.child});
  final bool subtle;
  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_AnalyzerControlStyle>()
          ?.subtle ??
      false;
  @override
  bool updateShouldNotify(_AnalyzerControlStyle oldWidget) =>
      subtle != oldWidget.subtle;
}

/// Kleiner Symbolknopf für die Infozeile unter dem Graphen.
class _SmallIconButton extends StatelessWidget {
  const _SmallIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.leadingPadding = 6,
    this.color,
  });
  final String tooltip;
  final IconData icon;
  final double leadingPadding;
  final Color? color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final subtle = _AnalyzerControlStyle.of(context);
    final size = subtle ? const Size(28, 26) : const Size(44, 32);
    return Padding(
      padding: EdgeInsets.only(left: subtle ? 3 : leadingPadding),
      child: IconButton(
        tooltip: tooltip,
        constraints: BoxConstraints.tight(size),
        style: IconButton.styleFrom(
          fixedSize: size,
          minimumSize: size,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          side: subtle
              ? BorderSide.none
              : const BorderSide(color: Palette.line),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        padding: EdgeInsets.zero,
        iconSize: subtle ? 16 : 20,
        color: color ?? (subtle ? Palette.muted : null),
        icon: Icon(icon),
        onPressed: onPressed,
      ),
    );
  }
}

/// Kleiner Knopf mit Text für die Infozeile unter dem Graphen.
class _SmallTextButton extends StatelessWidget {
  const _SmallTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.size,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool selected;
  final Size? size;

  @override
  Widget build(BuildContext context) {
    final subtle = _AnalyzerControlStyle.of(context);
    final buttonSize = subtle
        ? Size.fromHeight(
            math.max(
              24.0,
              MediaQuery.textScalerOf(context).scale(10) * 1.2 + 6,
            ),
          )
        : size;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, buttonSize?.height ?? 28),
        fixedSize: buttonSize ?? const Size.fromHeight(28),
        padding: EdgeInsets.symmetric(horizontal: subtle ? 6 : 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        backgroundColor: selected && !subtle ? Palette.amber : null,
        foregroundColor: selected ? Palette.bg : Palette.text,
        side: subtle && !selected
            ? BorderSide.none
            : BorderSide(color: selected ? Palette.amber : Palette.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      child: Text(
        label,
        maxLines: 1,
        // Farbe aus dem Knopfzustand: dunkel auf Amber, wenn ausgewählt.
        style: (usesDesktopPopups ? dts : ts)(
          subtle ? 10 : 11,
          weight: subtle ? 500 : 600,
          color: onPressed == null
              ? Palette.muted
              : selected
              ? (subtle ? Palette.amber : Palette.bg)
              : (subtle ? Palette.muted : Palette.text),
        ),
      ),
    );
  }
}
