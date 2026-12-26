part of '../home_page.dart';

/// Reuses the existing capture and its meter-only lease. Never changes routing.
/// Only the confirmed, un-replaced Analog 1/2 pair is displayed.
/// Unknown routes and stale frames stay hidden.
class _DesktopInputLevels extends StatefulWidget {
  const _DesktopInputLevels({required this.ctrl, required this.controller});
  final Adi2Controller ctrl;
  final AnalyzerController controller;
  @override
  State<_DesktopInputLevels> createState() => _DesktopInputLevelsState();
}

class _DesktopInputLevelsState extends State<_DesktopInputLevels>
    with WidgetsBindingObserver {
  Object? _signature;
  int _barrier = 0;
  bool _eligible = false, _active = false, _current = true, _foreground = true;

  void _sync() {
    final c = widget.ctrl;
    final signature = (
      desktopMeterRouteSignature(c),
      widget.controller.captureChannels,
      widget.controller.hasCaptureLayout,
    );
    if (_signature != signature) {
      _signature = signature;
      _barrier = widget.controller.levelRevision;
    }
    _eligible = desktopAnalogCaptureRoute(c).analog;
    final active = _eligible && _foreground && _current;
    final analyzer = widget.controller;
    if (_active &&
        active &&
        analyzer.hasCaptureLayout &&
        const [2, 6, 8].contains(analyzer.captureChannels) &&
        analyzer.hasFreshLevels &&
        !analyzer.inputRejected &&
        !analyzer.phoneMicrophone &&
        analyzer.levelRevision > _barrier) {
      final frame = analyzer.clipFrame(0);
      final revision = analyzer.clipRevision(0);
      if (frame != null && revision != null) {
        analyzer.clips.sample(
          'analog-input',
          frame.clipped,
          revision: revision,
        );
      }
    }
    if (active == _active) return;
    _active = active;
    if (active) _barrier = widget.controller.levelRevision;
    widget.controller.setMeterOnlyFor(this, active);
    unawaited(widget.controller.setActiveFor(this, active));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = analyzerRunsIn(
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
    );
    widget.ctrl.addListener(_sync);
    widget.controller.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current =
        (ModalRoute.isCurrentOf(context) ?? true) &&
        (defaultTargetPlatform != TargetPlatform.linux ||
            TickerMode.valuesOf(context).enabled);
    _sync();
  }

  @override
  void didUpdateWidget(covariant _DesktopInputLevels oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ctrl != widget.ctrl ||
        oldWidget.controller != widget.controller) {
      oldWidget.ctrl.removeListener(_sync);
      oldWidget.controller.removeListener(_sync);
      oldWidget.controller.setMeterOnlyFor(this, false);
      unawaited(oldWidget.controller.setActiveFor(this, false));
      _active = false;
      _signature = null;
      widget.ctrl.addListener(_sync);
      widget.controller.addListener(_sync);
      _sync();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = analyzerRunsIn(state);
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.ctrl.removeListener(_sync);
    widget.controller.removeListener(_sync);
    widget.controller.setMeterOnlyFor(this, false);
    unawaited(widget.controller.setActiveFor(this, false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([widget.ctrl, widget.controller]),
    builder: (context, _) {
      final analyzer = widget.controller;
      final route = desktopAnalogCaptureRoute(widget.ctrl);
      final captureKnown =
          analyzer.hasCaptureLayout &&
          const [2, 6, 8].contains(analyzer.captureChannels);
      final fresh =
          _active &&
          captureKnown &&
          analyzer.hasFreshLevels &&
          !analyzer.inputRejected &&
          !analyzer.phoneMicrophone &&
          analyzer.levelRevision > _barrier;
      final frame = fresh && route.analog ? analyzer.pairFrame(0) : null;
      final hint = route.loopbacks.isNotEmpty
          ? trf('Aufnahme 1/2 durch Loopback von {Ausgang} belegt', {
              'Ausgang': outputsFor(widget.ctrl.variant!)
                  .where((o) => route.loopbacks.contains(o.address))
                  .map((o) => tr(o.name))
                  .join(', '),
            })
          : !route.analog || !captureKnown
          ? tr('Aufnahme 1/2 nicht als Analog-Eingang bestätigt')
          : tr(desktopEmptyUsbMeterHint(widget.ctrl));
      return DesktopCard(
        key: ValueKey(
          frame == null
              ? 'desktop-input-levels-unavailable'
              : 'desktop-input-levels',
        ),
        title: tr('Analog In'),
        compact: true,
        expand: true,
        child: frame == null
            ? Text(
                hint,
                key: ValueKey(
                  route.loopbacks.isNotEmpty
                      ? 'desktop-analog-loopback-active'
                      : 'desktop-input-levels-hint',
                ),
                style: dts(12, color: Palette.muted),
              )
            : _DesktopAnalogMeters(
                controller: analyzer,
                barrier: _barrier,
                frame: frame,
                revision: analyzer.levelRevision,
              ),
      );
    },
  );
}

/// The same segmented dBFS meter as the output strips, at a readable width.
/// Only fresh Analog 1/2 frames feed the peak and clip holds. Route changes
/// discard peak markers; clip indicators survive navigation until reset.
class _DesktopAnalogMeters extends StatefulWidget {
  const _DesktopAnalogMeters({
    required this.controller,
    required this.barrier,
    required this.frame,
    required this.revision,
  });
  final AnalyzerController controller;
  final AnalyzerFrame frame;
  final int barrier, revision;

  @override
  State<_DesktopAnalogMeters> createState() => _DesktopAnalogMetersState();
}

class _DesktopAnalogMetersState extends State<_DesktopAnalogMeters> {
  // Three-character negative ticks must fit at the desktop font size.
  static const _scaleWidth = 44.0;
  final _hold = AnalyzerEnvelope();
  int? _revision;

  void _sample() {
    if (_revision == widget.revision) return;
    _revision = widget.revision;
    final seconds = AppSettings.instance.analyzerPeakHoldSeconds;
    _hold.holdSeconds = seconds == 0 ? double.infinity : seconds.toDouble();
    _hold.update(widget.frame.displayPeak, widget.frame.seconds);
    widget.controller.clips.sample(
      'analog-input',
      (widget.controller.clipFrame(0) ?? widget.frame).clipped,
      revision: widget.controller.clipRevision(0) ?? widget.frame,
    );
  }

  @override
  void initState() {
    super.initState();
    _sample();
  }

  @override
  void didUpdateWidget(_DesktopAnalogMeters oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.barrier != widget.barrier ||
        oldWidget.controller != widget.controller) {
      _revision = null;
      _hold.reset();
    }
    _sample();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.controller.clips,
      AppSettings.instance,
    ]),
    builder: (context, _) => _buildMeters(),
  );

  Widget _buildMeters() => Column(
    children: [
      Row(
        children: [
          const SizedBox(width: _scaleWidth),
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                Row(
                  children: [
                    for (var ch = 0; ch < 2; ch++)
                      Expanded(
                        child: Center(
                          child: Text(
                            tr(ch == 0 ? 'L' : 'R'),
                            key: ValueKey('desktop-input-channel-$ch'),
                            style: dts(16, weight: 600),
                          ),
                        ),
                      ),
                  ],
                ),
                Text(
                  tr('RMS'),
                  key: const ValueKey('desktop-input-rms-label'),
                  style: dts(10, color: Palette.bands[3]),
                ),
              ],
            ),
          ),
        ],
      ),
      Row(
        children: [
          const SizedBox(width: _scaleWidth),
          Expanded(
            child: SizedBox(
              key: const ValueKey('desktop-input-clip-row'),
              height: 28,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Row(
                    children: [
                      for (var ch = 0; ch < 2; ch++)
                        Expanded(
                          // Keep the center free even with wider fonts.
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: ClipIndicator(
                                  clips: widget.controller.clips,
                                  meter: 'analog-input',
                                  channel: ch,
                                  indicatorKey: ValueKey(
                                    'desktop-input-clip-$ch',
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (AppSettings.instance.analyzerClipHoldSeconds == 0)
                    SizedBox.square(
                      dimension: 28,
                      child: IconButton(
                        key: const ValueKey('desktop-input-clip-reset'),
                        tooltip: tr('Clip zurücksetzen'),
                        onPressed: () =>
                            widget.controller.clips.reset('analog-input'),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        style: IconButton.styleFrom(
                          foregroundColor: Palette.muted,
                          shape: const RoundedRectangleBorder(),
                        ),
                        icon: const Icon(Icons.restart_alt, size: 16),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Expanded(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: _scaleWidth,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final db in [
                    0,
                    -10,
                    -20,
                    -30,
                    -40,
                    -50,
                    -60,
                    -70,
                    -80,
                    -90,
                  ])
                    Text(
                      '$db',
                      style: dts(10, color: Palette.muted, height: 1),
                    ),
                ],
              ),
            ),
            Expanded(
              child: CustomPaint(
                key: const ValueKey('desktop-input-meter'),
                painter: DesktopMeterPainter(
                  widget.controller,
                  true,
                  widget.barrier,
                  gainDb: 0,
                  muted: false,
                  wide: true,
                  held: List.of(_hold.held),
                ),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          const SizedBox(width: _scaleWidth),
          for (var ch = 0; ch < 2; ch++)
            Expanded(
              child: Column(
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: MeterValueField(
                      samples: const [
                        '-199,9 dBFS',
                        '−199,9 dBFS',
                        '-inf dBFS',
                        'CLIP dBFS',
                      ],
                      child: Text(
                        '${desktopMeterNumber(widget.frame.displayPeak[ch])} dBFS',
                        key: ValueKey('desktop-input-peak-value-$ch'),
                        style: dts(
                          17,
                          narrow: true,
                          color:
                              widget.controller.clips.held('analog-input', ch)
                              ? Palette.red
                              : Palette.text,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: MeterValueField(
                      samples: const [
                        '-199,9 dBFS',
                        '−199,9 dBFS',
                        '-inf dBFS',
                        'CLIP dBFS',
                      ],
                      child: Text(
                        '${desktopMeterNumber(widget.frame.displayRms[ch])} dBFS',
                        key: ValueKey('desktop-input-rms-value-$ch'),
                        style: dts(14, narrow: true, color: Palette.bands[3]),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    ],
  );
}
