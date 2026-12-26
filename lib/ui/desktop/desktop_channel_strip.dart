part of '../outputs_page.dart';

// Shared geometry for B/T, Mute and Dim, including the clickable toggle area.
const _desktopChannelToggleSize = Size(56, 28);
const _desktopChannelSourceHeight = 40.0;

/// Visible output meters own their capture demand independently of the analyzer
/// card. Routing uses the same confirmed readbacks and transition policy.
class _DesktopOutputCapture extends StatefulWidget {
  const _DesktopOutputCapture({
    required this.ctrl,
    required this.analyzer,
    required this.child,
  });
  final Adi2Controller ctrl;
  final AnalyzerController analyzer;
  final Widget child;
  @override
  State<_DesktopOutputCapture> createState() => _DesktopOutputCaptureState();
}

class _DesktopOutputCaptureState extends State<_DesktopOutputCapture>
    with WidgetsBindingObserver {
  late AnalyzerRouting _routing;
  bool _current = true, _foreground = true, _active = false;
  Object? _readbackSession;

  void _attach() {
    _routing = AnalyzerRouting(
      widget.ctrl,
      onDisplaced: (a, p) {
        if (mounted) showLoopbackDisplaced(context, widget.ctrl, a, p);
      },
    );
    widget.ctrl.addListener(_sync);
  }

  void _sync() {
    final c = widget.ctrl;
    unawaited(widget.analyzer.setDeviceSource(c));
    final active = _current && _foreground;
    _routing.setActive(active);
    if (_active != active) {
      _active = active;
      widget.analyzer.setMeterOnlyFor(this, active);
      unawaited(widget.analyzer.setActiveFor(this, active));
    }
    final session = (active, c.offline, c.hostReconnecting, c.state, c.variant);
    if (_readbackSession == session) return;
    _readbackSession = session;
    if (active &&
        !c.offline &&
        !c.hostReconnecting &&
        c.state == ConnState.connected) {
      final keys = desktopOutputMeterReadbackKeys(c);
      if (keys.any((key) => c.confirmedValue(key >> 8, key & 255) == null)) {
        unawaited(c.refreshConfirmedValues(requiredKeys: keys));
      }
    }
  }

  void _detach(_DesktopOutputCapture old) {
    old.ctrl.removeListener(_sync);
    _routing.dispose();
    old.analyzer.setMeterOnlyFor(this, false);
    unawaited(old.analyzer.setActiveFor(this, false));
    _active = false;
    _readbackSession = null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = analyzerRunsIn(
      WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
    );
    _attach();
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
  void didUpdateWidget(_DesktopOutputCapture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ctrl != widget.ctrl ||
        oldWidget.analyzer != widget.analyzer) {
      _detach(oldWidget);
      _attach();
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
    _detach(widget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

extension _DesktopChannels on _OutputsPageState {
  void _muteHint(MuteNote? note) {
    if (note == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(muteNoteText(note))));
  }

  Widget _desktopChannel(OutputInfo o, int selected) {
    final a = o.address;
    final meterWidth = widget.desktopOutputsOnly ? 76.0 : 64.0;
    final meterToToneGap = widget.desktopOutputsOnly ? 2.0 : 0.0;
    final inactive =
        !c.variant!.isDac &&
        a == Adi2Addr.ph12 &&
        c.valueOr(Adi2Addr.device, 8, 0) == 0;
    // Block the selection gesture at hit testing; meters retain hover tooltips.
    Widget editable(Widget child, {bool volume = false}) => IgnorePointer(
      ignoring: inactive || (!volume && a != selected),
      child: child,
    );
    final raw = c.value(a, OutIdx.volume);
    final volumeText = inactive || raw == null
        ? '—'
        : fmtDb(raw / 10).replaceAll(' dB', '');
    // Zahl in der Farbe des Faders (gewählt: Amber).
    final volumeColor = inactive || raw == null
        ? Palette.muted
        : desktopFaderTheme(context, selected: a == selected).activeTrackColor!;
    final locked = c.valueOr(a, OutIdx.lockVolume, 0) != 0;
    final enabled = !inactive && !locked && raw != null && !c.hostReconnecting;
    final defs = outputParams(
      c.variant!,
      phones: o.phones,
      ess: c.hasEss,
      ph34: a == Adi2Addr.ph34,
      basicMode: c.reportedBasicMode,
    );
    final source = defs.where((d) => d.index == OutIdx.source).firstOrNull;
    final rawSource = c.value(a, OutIdx.source);
    final nonUsbSource = c.nonUsbOutputSource(a);
    final balance = defs.firstWhere((d) => d.index == OutIdx.balance);
    final muted = c.valueOr(a, OutIdx.mute, 0) != 0;
    final dbu = raw == null ? null : _levelText(c.variant!, a, raw);
    final autoRef = !_fixedRef(o) && c.value(a, OutIdx.autoRef) == 1;
    final refLabel = _fixedRef(o)
        ? _fixedRefLabel(o)
        : defs
              .firstWhere((d) => d.index == OutIdx.refLevel)
              .format(c.valueOr(a, OutIdx.refLevel, 0));
    // Jeder Klick in den Zug wählt den Ausgang, auch auf Fader und Knöpfen.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: inactive || a == selected
          ? null
          : (_) => _selectEasyOutput(a),
      onPointerSignal: inactive || a == selected
          ? null
          : (event) {
              if (event is PointerScrollEvent) {
                // Selection observes the event; the fader owns its edit.
                _selectEasyOutput(a);
              }
            },
      child: GestureDetector(
        key: ValueKey('desktop-channel-$a'),
        onTap: () {
          if (inactive) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(
                    tr(
                      'Phones 1/2 ist aus, weil Dual Phones nicht aktiv ist. Mit dem Schalter Dual Phones einschalten.',
                    ),
                  ),
                ),
              );
          } else {
            _selectEasyOutput(a);
          }
        },
        child: _desktopPanel(
          border: a == selected ? Palette.amber : Palette.line,
          // Leave enough track gain for the desktop shell's uniform scaling.
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Opacity(
            opacity: inactive ? 0.4 : 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Reserve two lines in every strip. Measure the inactive
                // Phones status wrapped so it leaves room for the name.
                Row(
                  key: ValueKey('desktop-channel-header-$a'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (c.linePhonesCoupled(a))
                      Tooltip(
                        message: linePhonesCoupledText(a),
                        child: Icon(
                          Icons.link,
                          key: ValueKey('desktop-coupled-$a'),
                          size: 17,
                          color: Palette.amber,
                        ),
                      )
                    else
                      Icon(
                        o.phones ? Icons.headphones : Icons.speaker_outlined,
                        size: 17,
                        color: a == selected ? Palette.amber : Palette.muted,
                      ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        o.name,
                        maxLines: 1,
                        style: dts(
                          widget.desktopOutputsOnly ? 16 : 14,
                          weight: 600,
                          narrow: !widget.desktopOutputsOnly,
                          height: 1.05,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    MeterValueField(
                      textAlign: TextAlign.right,
                      samples: c.variant!.isDac
                          ? const [
                              'RCA -199,9 dBu\nXLR -199,9 dBu',
                              'RCA +199,9 dBu\nXLR +199,9 dBu',
                            ]
                          : [
                              '-199,9 dBu',
                              '+199,9 dBu',
                              tr('Dual Phones aus').replaceFirst(' ', '\n'),
                            ],
                      child: Text(
                        inactive ? tr('Dual Phones aus') : dbu ?? '– dBu',
                        key: ValueKey('desktop-dbu-$a'),
                        maxLines: 2,
                        softWrap: true,
                        textAlign: TextAlign.right,
                        style: dts(
                          11,
                          narrow: true,
                          color: a == selected ? Palette.amber : Palette.muted,
                          height: 1.05,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                // A source button, a following source and an empty/readback
                // placeholder must consume the same height in every strip.
                Tooltip(
                  message: nonUsbSource == null
                      ? ''
                      : _sourceHint(nonUsbSource),
                  child: SizedBox(
                    key: ValueKey('desktop-channel-source-row-$a'),
                    height: _desktopChannelSourceHeight,
                    child:
                        source != null &&
                            (rawSource != null || c.outputSourceFollowsLine(a))
                        ? editable(_desktopChoice(o, source))
                        : Align(
                            alignment: Alignment.centerLeft,
                            child: _desktopLoopbackLabel(a),
                          ),
                  ),
                ),
                const SizedBox(height: 2),
                // Compact value/switch rows give their height back to the tracks.
                SizedBox(
                  height: widget.desktopOutputsOnly ? 43 : 29,
                  child: LayoutBuilder(
                    builder: (context, box) {
                      // Match the fader row: volume, 4 px gap, meter, tone gap.
                      // Outputs divides the remaining width 5:3 between faders.
                      final volumeWidth = widget.desktopOutputsOnly
                          ? (box.maxWidth - 4 - meterWidth - meterToToneGap) *
                                (5 / 8)
                          : 52.0;
                      final meterLeft = volumeWidth + 4;
                      final toneLeft = meterLeft + meterWidth + meterToToneGap;
                      final sync = desktopOutputSync(c, a);
                      final src =
                          sync != null && desktopSourceUsesSrc(c, sync.source);
                      // Keep the volume's fitting width unchanged when a
                      // channel has no Sync/Lock status (e.g. inactive Phones).
                      const syncWidth = 30.0;
                      final syncLeft = meterLeft + (meterWidth - syncWidth) / 2;
                      // Reserve the status independently of B/T so its center
                      // stays over the meter, with or without the SRC line.
                      final syncGap = toneLeft - syncLeft - syncWidth;
                      return Row(
                        children: [
                          SizedBox(
                            width: math.max(
                              0,
                              math.min(syncLeft, box.maxWidth),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (c.limitHit(a))
                                        FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                            tr('Obergrenze erreicht'),
                                            key: ValueKey(
                                              'desktop-limit-hit-$a',
                                            ),
                                            maxLines: 1,
                                            style: dts(
                                              8,
                                              color: Palette.amber,
                                              height: 1,
                                            ),
                                          ),
                                        ),
                                      Flexible(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment: Alignment.centerLeft,
                                          child: _DesktopVolumeReadout(
                                            output: a,
                                            value: volumeText,
                                            color: volumeColor,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (locked)
                                  const Padding(
                                    padding: EdgeInsets.only(right: 4),
                                    child: Icon(Icons.lock_outline, size: 14),
                                  ),
                              ],
                            ),
                          ),
                          if (sync != null)
                            SizedBox(
                              key: ValueKey('desktop-output-status-$a'),
                              width: syncWidth,
                              // Keep status labels on one line each, even with
                              // wider font metrics, within the compact row.
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      tr(sync.synced ? 'Sync' : 'Lock'),
                                      textAlign: TextAlign.center,
                                      key: ValueKey('desktop-output-sync-$a'),
                                      style: dts(
                                        9,
                                        weight: 600,
                                        height: src ? 1 : null,
                                        color: sync.synced || src
                                            ? Palette.green
                                            : desktopLockColor,
                                      ),
                                    ),
                                    if (src)
                                      Text(
                                        tr('SRC'),
                                        key: ValueKey('desktop-output-src-$a'),
                                        style: dts(
                                          9,
                                          weight: 600,
                                          height: 1,
                                          color: Palette.green,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            )
                          else
                            const SizedBox(width: syncWidth),
                          SizedBox(width: syncGap),
                          // Schalter und Beschriftung als Gruppe genau
                          // mittig über den Fadern B und T.
                          Expanded(
                            child: OverflowBox(
                              // Ausgänge: darf etwas breiter als B+T sein.
                              minWidth: 0,
                              maxWidth: widget.desktopOutputsOnly
                                  ? 80
                                  : _desktopChannelToggleSize.width,
                              child: SizedBox.fromSize(
                                // Ausgänge: so hoch wie Mute/Dim, Breite
                                // passend über B und T.
                                size: widget.desktopOutputsOnly
                                    ? const Size(80, 40)
                                    : _desktopChannelToggleSize,
                                child: editable(
                                  DesktopToggle(
                                    key: ValueKey('desktop-strip-bt-$a'),
                                    label: tr('B/T'),
                                    value:
                                        c.eqValue(a + 1, EqIdx2.btEnable) == 1,
                                    compact: !widget.desktopOutputsOnly,
                                    large: widget.desktopOutputsOnly,
                                    onChanged: inactive || c.hostReconnecting
                                        ? null
                                        : (on) => c.set(
                                            a + 1,
                                            EqIdx2.btEnable,
                                            on ? 1 : 0,
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.desktopOutputsOnly)
                        Expanded(
                          flex: 5,
                          child: editable(
                            volume: true,
                            _DesktopVolumeFader(
                              key: ValueKey('desktop-volume-$a'),
                              ctrl: c,
                              output: a,
                              selected: a == selected,
                              raw: raw ?? -900,
                              enabled: enabled,
                              spacious: true,
                              footer: _desktopLimit(o),
                            ),
                          ),
                        )
                      else
                        SizedBox(
                          // Compact B/T labels free room for volume and meter values.
                          width: 52,
                          child: editable(
                            volume: true,
                            _DesktopVolumeFader(
                              key: ValueKey('desktop-volume-$a'),
                              ctrl: c,
                              output: a,
                              selected: a == selected,
                              raw: raw ?? -900,
                              enabled: enabled,
                              footer: _desktopLimit(o),
                            ),
                          ),
                        ),
                      const SizedBox(width: 4),
                      SizedBox(
                        // Wider than the bars so the L/R numbers stay legible.
                        width: meterWidth,
                        child: _DesktopOutputMeter(
                          controller: widget.desktopAnalyzer!,
                          ctrl: c,
                          output: a,
                          enabled: !inactive,
                          spacious: widget.desktopOutputsOnly,
                        ),
                      ),
                      if (meterToToneGap > 0) SizedBox(width: meterToToneGap),
                      Expanded(
                        flex: 3,
                        child: Row(
                          children: [
                            for (final i in [5, 6])
                              Expanded(
                                child: editable(
                                  _HostControlSlider(
                                    key: ValueKey(('desktop-tone', a, i)),
                                    raw:
                                        c.eqValue(a + 1, eqBands[i].gainIdx) ??
                                        0,
                                    min: eqGainMinRaw,
                                    max: eqGainMaxRaw,
                                    enabled:
                                        !inactive &&
                                        !c.hostReconnecting &&
                                        c.valueOr(a + 1, EqIdx2.btEnable, 1) !=
                                            0,
                                    label: tr(i == 5 ? 'B' : 'T'),
                                    name: 'desktop-${eqBands[i].label}-$a',
                                    format: fmtGain,
                                    vertical: true,
                                    desktop: true,
                                    desktopSelected: a == selected,
                                    desktopSpacious: widget.desktopOutputsOnly,
                                    onSettings: () => _toneSheet(o, eqBands[i]),
                                    onEditStart: c.eqHistory(a).begin,
                                    onEditEnd: c.eqHistory(a).end,
                                    onWrite: (value) {
                                      if (!c.hostReconnecting &&
                                          c.valueOr(
                                                a + 1,
                                                EqIdx2.btEnable,
                                                1,
                                              ) !=
                                              0) {
                                        c.setEq(
                                          a + 1,
                                          eqBands[i].gainIdx,
                                          value,
                                        );
                                      }
                                    },
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: widget.desktopOutputsOnly ? 3 : 1),
                IgnorePointer(
                  ignoring: inactive || a != selected,
                  child: Row(
                    children: [
                      Expanded(
                        child: _desktopButton(
                          tr('Mute'),
                          muted || c.autoMuted(a),
                          c.value(a, OutIdx.mute) == null
                              ? null
                              : () => _muteHint(c.toggleMute(a)),
                          settings: _muteSheet,
                          framed: false,
                          // Seite Ausgänge: mehr Platz, größere Knöpfe.
                          large: widget.desktopOutputsOnly,
                          toggleSize: widget.desktopOutputsOnly
                              ? const Size(96, 40)
                              : _desktopChannelToggleSize,
                          color: Palette.red,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _desktopButton(
                          tr('Dim'),
                          c.valueOr(a, OutIdx.dim, 0) != 0,
                          c.value(a, OutIdx.dim) == null
                              ? null
                              : () => c.set(
                                  a,
                                  OutIdx.dim,
                                  c.valueOr(a, OutIdx.dim, 0) == 0 ? 1 : 0,
                                ),
                          settings: _dimInfo,
                          framed: false,
                          // Seite Ausgänge: mehr Platz, größere Knöpfe.
                          large: widget.desktopOutputsOnly,
                          toggleSize: widget.desktopOutputsOnly
                              ? const Size(96, 40)
                              : _desktopChannelToggleSize,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: widget.desktopOutputsOnly ? 3 : 1),
                editable(_desktopReference(o, refLabel, autoRef)),
                SizedBox(height: widget.desktopOutputsOnly ? 3 : 1),
                SizedBox(
                  height: widget.desktopOutputsOnly ? 44 : 36,
                  child: editable(
                    HostBalanceControl(
                      raw: c.valueOr(a, balance.index, 0),
                      enabled:
                          !inactive &&
                          !c.hostReconnecting &&
                          c.value(a, balance.index) != null,
                      desktop: true,
                      desktopSelected: a == selected,
                      name: 'desktop-balance-$a',
                      onWrite: (raw) => c.set(a, balance.index, raw),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopLoopbackLabel(int address) {
    final route = desktopOutputLoopback(c, address);
    final label = c.variant?.hasInput == true && address == Adi2Addr.ph12
        ? ''
        : route == null
        ? tr('Loopback unbekannt')
        : route.tap == 0
        ? tr('kein Loopback')
        : trf('Loopback → USB {Paar}', {'Paar': usbRecordPair(route.pair)});
    return SizedBox(
      // Empty Phones labels retain the same line as real loopback captions.
      height: MediaQuery.textScalerOf(context).scale(desktopFontSize(10)),
      child: Text(
        label,
        key: ValueKey('desktop-loopback-route-$address'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: dts(10, color: Palette.muted, height: 1),
      ),
    );
  }

  Widget _desktopLimit(OutputInfo o) {
    final a = o.address;
    final limit = c.opts.of(a).limitDbu;
    final active = limit != null;
    return Builder(
      builder: (anchorContext) => OutlinedButton(
        key: ValueKey('desktop-limit-$a'),
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.standard,
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          side: BorderSide(color: active ? Palette.amber : Palette.line),
          backgroundColor: active
              ? Palette.amber.withValues(alpha: 0.12)
              : Colors.transparent,
        ),
        onPressed: () => showDesktopPopup<void>(
          context: context,
          width: 960,
          anchor: desktopPopupAnchor(anchorContext),
          builder: (_) => Column(
            key: ValueKey('desktop-limit-popover-$a'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${tr('Volume Limit')} · ${o.name}',
                style: dts(16, weight: 600),
              ),
              const SizedBox(height: 12),
              ProtectionContent(ctrl: c, out: o),
            ],
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('Limit'), maxLines: 1, style: dts(9, height: 1)),
              const SizedBox(height: 3),
              Text(
                limit == null ? tr('Aus') : '${limit.toStringAsFixed(1)} dBu',
                maxLines: 1,
                style: dts(10, color: Palette.amber, height: 1),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _desktopReference(OutputInfo o, String refLabel, bool autoRef) {
    final a = o.address;
    final selector = OutlinedButton(
      key: ValueKey('desktop-ref-level-$a'),
      style: OutlinedButton.styleFrom(
        // The inline AUTO badge leaves the available height to the faders.
        minimumSize: Size(0, widget.desktopOutputsOnly ? 32 : 28),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        side: const BorderSide(color: Palette.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () => _pickRef(o),
      child: Row(
        children: [
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (autoRef) ...[
                    Container(
                      key: ValueKey('desktop-ref-auto-$a'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Palette.amber.withValues(alpha: 0.15),
                        border: Border.all(color: Palette.amber),
                      ),
                      child: Text(
                        tr('AUTO'),
                        maxLines: 1,
                        style: dts(
                          8,
                          weight: 600,
                          color: Palette.amber,
                          height: 1,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    refLabel,
                    key: ValueKey('desktop-ref-value-$a'),
                    maxLines: 1,
                    style: dts(
                      widget.desktopOutputsOnly ? 17 : 12,
                      weight: 600,
                      height: 1.05,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Icon(Icons.expand_more, size: 13, color: Palette.muted),
        ],
      ),
    );
    final label = Column(
      key: ValueKey('desktop-ref-label-$a'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Ref'), style: dts(10, color: Palette.muted, height: 1.05)),
        Text(tr('Level'), style: dts(10, color: Palette.muted, height: 1.05)),
      ],
    );
    if (widget.desktopOutputsOnly) {
      return Column(
        key: ValueKey('desktop-ref-row-$a'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Ref Level'),
            key: ValueKey('desktop-ref-label-$a'),
            style: dts(11, color: Palette.muted),
          ),
          const SizedBox(height: 4),
          selector,
        ],
      );
    }
    return Row(
      key: ValueKey('desktop-ref-row-$a'),
      children: [
        label,
        const SizedBox(width: 8),
        Expanded(child: selector),
      ],
    );
  }
}

class _DesktopVolumeFader extends StatefulWidget {
  const _DesktopVolumeFader({
    super.key,
    required this.ctrl,
    required this.output,
    required this.raw,
    required this.selected,
    required this.enabled,
    required this.footer,
    this.spacious = false,
  });
  final Adi2Controller ctrl;
  final int output, raw;
  final bool enabled, selected, spacious;
  final Widget footer;
  @override
  State<_DesktopVolumeFader> createState() => _DesktopVolumeFaderState();
}

class _DesktopVolumeFaderState extends State<_DesktopVolumeFader> {
  int? _drag;
  ParamDef get _definition => outputParams(
    widget.ctrl.variant!,
    phones: widget.output != Adi2Addr.line,
    ph34: widget.output == Adi2Addr.ph34,
  ).firstWhere((d) => d.index == OutIdx.volume);
  int get _minimum => math.max(-900, _definition.min);
  int get _maximum => _definition.max;
  int get _ceiling =>
      math.min(_maximum, widget.ctrl.volumeLimit(widget.output));
  int get _wheelTarget =>
      widget.ctrl.volumeTarget(widget.output) ??
      widget.ctrl.value(widget.output, OutIdx.volume) ??
      widget.raw;
  void _stop({bool deferred = false}) {
    final ctrl = widget.ctrl, output = widget.output;
    void stop() {
      if (ctrl.volumeWritePending(output)) ctrl.stopVolumeRamp(output);
    }

    // didUpdateWidget/dispose may run inside a device-triggered build.
    if (deferred) {
      scheduleMicrotask(stop);
    } else {
      stop();
    }
    _drag = null;
  }

  @override
  void didUpdateWidget(_DesktopVolumeFader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _stop(deferred: true);
  }

  @override
  void dispose() {
    _stop(deferred: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerCancel: (_) {
      _stop();
      if (mounted) setState(() {});
    },
    child: Column(
      children: [
        SizedBox(
          height: desktopFaderLabelHeight,
          child: OverflowBox(
            alignment: Alignment.bottomLeft,
            minHeight: 0,
            maxHeight: 14,
            maxWidth: 80,
            child: SizedBox(
              height: 14,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  tr('Lautstärke'),
                  key: ValueKey('desktop-volume-label-${widget.output}'),
                  maxLines: 1,
                  style: dts(
                    widget.spacious ? 11 : 9,
                    color: Palette.muted,
                    height: 1,
                  ),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 30,
                child: CustomPaint(
                  key: ValueKey('desktop-volume-scale-${widget.output}'),
                  painter: _DesktopFaderScale(
                    MediaQuery.textScalerOf(context),
                    spacious: widget.spacious,
                  ),
                ),
              ),
              Expanded(
                child: DesktopScrollStepper(
                  // Je nach Startlautstärke höchstens 20/12/6/3 dB pro Bewegung.
                  maxUpStepsAtStart: () => desktopWheelRaiseLimit(_wheelTarget),
                  onStep: widget.enabled
                      ? (direction) {
                          final current = _wheelTarget;
                          final next = (current + direction).clamp(
                            _minimum,
                            _ceiling,
                          );
                          if (next != current) {
                            widget.ctrl.setVolume(widget.output, next.toInt());
                          }
                        }
                      : null,
                  child: SliderTheme(
                    data:
                        desktopFaderTheme(
                          context,
                          selected: widget.selected,
                          vertical: true,
                          volume: true,
                          spacious: widget.spacious,
                        ).copyWith(
                          inactiveTrackColor:
                              widget.ctrl.opts.of(widget.output).limitDbu ==
                                  null
                              ? const Color(0xFF171D23)
                              : Colors.transparent,
                          disabledInactiveTrackColor:
                              widget.ctrl.opts.of(widget.output).limitDbu ==
                                  null
                              ? const Color(0xFF20262D)
                              : Colors.transparent,
                        ),
                    child: CustomPaint(
                      key: ValueKey('desktop-limit-zone-${widget.output}'),
                      painter:
                          widget.ctrl.opts.of(widget.output).limitDbu == null
                          ? null
                          : _DesktopLimitZone(
                              widget.ctrl.volumeLimit(widget.output) / 10,
                              desktopFaderTheme(
                                context,
                                volume: true,
                                spacious: widget.spacious,
                              ).trackHeight!,
                            ),
                      child: Semantics(
                        label:
                            widget.ctrl.opts.of(widget.output).limitDbu == null
                            ? null
                            : '${tr('Limit')} ${fmtDb(widget.ctrl.volumeLimit(widget.output) / 10)}',
                        child: RotatedBox(
                          quarterTurns: 3,
                          // A first pointer gesture still only selects a strip.
                          // The enclosing scroll stepper receives wheel events
                          // immediately, including on an unselected fader.
                          child: IgnorePointer(
                            ignoring: !widget.selected,
                            child: Slider(
                              key: ValueKey(
                                'desktop-volume-slider-${widget.output}',
                              ),
                              min: _minimum.toDouble(),
                              max: _maximum.toDouble(),
                              divisions: _maximum - _minimum,
                              // Mit Schutz steigt das Gerät langsam: nach dem
                              // Loslassen zeigt der Fader den echten Wert, nicht
                              // das Ziel.
                              value: (_drag ?? widget.raw)
                                  .clamp(_minimum, _ceiling)
                                  .toDouble(),
                              onChanged: widget.enabled
                                  ? (value) {
                                      final raw = math
                                          .min(value.round(), _ceiling)
                                          .clamp(_minimum, _ceiling);
                                      setState(() => _drag = raw);
                                      widget.ctrl.setVolume(widget.output, raw);
                                    }
                                  : null,
                              onChangeEnd: widget.enabled
                                  ? (_) {
                                      setState(() => _drag = null);
                                      // Commit the bounded drag target. The
                                      // controller and host finish their protected
                                      // ramp; release must not cancel it below max.
                                    }
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: desktopFaderFooterHeight,
          child: Center(
            child: SizedBox(
              height: 32,
              width: double.infinity,
              child: widget.footer,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Gesperrter Bereich über dem Limit, rot auf der Fader-Bahn.
class _DesktopLimitZone extends CustomPainter {
  const _DesktopLimitZone(this.limitDb, this.trackHeight);
  final double limitDb, trackHeight;
  @override
  void paint(Canvas canvas, Size size) {
    final height = math.max(0.0, size.height - 2 * desktopFaderInset);
    final y =
        desktopFaderInset + height * (1 - ((limitDb + 90) / 96).clamp(0, 1));
    final left = (size.width - trackHeight) / 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(
          left,
          desktopFaderInset,
          (size.width + trackHeight) / 2,
          size.height - desktopFaderInset,
        ),
        Radius.circular(trackHeight / 2),
      ),
      Paint()..color = const Color(0xFF171D23),
    );
    if (y <= desktopFaderInset) return;
    canvas.drawRect(
      Rect.fromLTRB(left, desktopFaderInset, (size.width + trackHeight) / 2, y),
      Paint()..color = Palette.red.withValues(alpha: 0.30),
    );
  }

  @override
  bool shouldRepaint(_DesktopLimitZone oldDelegate) =>
      limitDb != oldDelegate.limitDb || trackHeight != oldDelegate.trackHeight;
}

/// Scale ticks share the Slider track's endpoint inset.
class _DesktopFaderScale extends CustomPainter {
  const _DesktopFaderScale(this.textScaler, {this.spacious = false});
  final TextScaler textScaler;
  final bool spacious;
  String get zeroLabel => '0 ${tr('dB')}';
  double _trackHeight(Size size) =>
      math.max(0.0, size.height - 2 * desktopFaderInset);

  // Leave the tick grid intact when a short track needs fewer labels.
  Iterable<({int db, TextPainter painter, Offset offset})> layoutLabels(
    Size size,
  ) sync* {
    final height = _trackHeight(size);
    final step = height / 9 < 14 ? 20 : 10;
    for (var db = 0; db <= 90; db += step) {
      final y = desktopFaderInset + height * (db + 6) / 96;
      final label = TextPainter(
        text: TextSpan(
          text: db == 0 ? zeroLabel : '−$db',
          style: dts(
            db == 0 ? (spacious ? 10 : 8) : (spacious ? 11 : 9),
            color: Palette.muted,
          ),
        ),
        textScaler: textScaler,
        textDirection: TextDirection.ltr,
      )..layout();
      // Kompakt: Platz für den Griff, der über die Spalte hinausragt.
      final edge = spacious ? 0.0 : 6.0;
      yield (
        db: db,
        painter: label,
        offset: Offset(
          size.width - edge - 7 - label.width,
          y - label.height / 2,
        ),
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final height = _trackHeight(size);
    final edge = spacious ? 0.0 : 6.0;
    final tickPaint = Paint()
      ..color = Palette.muted
      ..strokeWidth = 1;
    for (var db = 0; db <= 90; db += 5) {
      final y = desktopFaderInset + height * (db + 6) / 96;
      canvas.drawLine(
        Offset(size.width - edge - (db % 10 == 0 ? 5 : 3), y),
        Offset(size.width - edge - 1, y),
        tickPaint,
      );
    }
    for (final label in layoutLabels(size)) {
      label.painter.paint(canvas, label.offset);
      label.painter.dispose();
    }
  }

  @override
  bool shouldRepaint(_DesktopFaderScale oldDelegate) =>
      textScaler != oldDelegate.textScaler || spacious != oldDelegate.spacious;
}

/// Each strip consumes its confirmed USB capture pair. Pre-FX taps in multi
/// mode are labelled because they do not contain the analog output effects.
class _DesktopOutputMeter extends StatefulWidget {
  const _DesktopOutputMeter({
    required this.controller,
    required this.ctrl,
    required this.output,
    required this.enabled,
    this.spacious = false,
  });
  final AnalyzerController controller;
  final Adi2Controller ctrl;
  final int output;
  final bool enabled, spacious;
  @override
  State<_DesktopOutputMeter> createState() => _DesktopOutputMeterState();
}

class _DesktopOutputMeterState extends State<_DesktopOutputMeter> {
  Object? _route;
  int _barrier = 0;
  @override
  void didUpdateWidget(_DesktopOutputMeter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ctrl != widget.ctrl ||
        oldWidget.controller != widget.controller) {
      _route = null;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.controller.presentation,
      AppSettings.instance,
    ]),
    builder: (context, _) => _buildMeter(context),
  );

  Widget _buildMeter(BuildContext context) {
    final c = widget.ctrl;
    final signature = (
      desktopMeterRouteSignature(c),
      widget.controller.captureChannels,
    );
    if (_route != signature) {
      _route = signature;
      _barrier = widget.controller.levelRevision;
    }
    var tap = desktopOutputMeterTap(
      c,
      widget.output,
      channels: widget.controller.captureChannels,
    );
    var pair = desktopOutputMeterPair(
      c,
      widget.output,
      channels: widget.controller.captureChannels,
    );
    final phonesViaLine =
        widget.output == Adi2Addr.ph12 && c.variant?.hasInput == true;
    final lineRoute = phonesViaLine
        ? desktopPhones12MeterRoute(
            c,
            channels: widget.controller.captureChannels,
          )
        : null;
    final fromLine = lineRoute != null;
    final derivedRoute =
        fromLine || desktopOutputMeterDerived(c, widget.output);
    if (fromLine) {
      pair = lineRoute.pair;
      tap = lineRoute.tap;
    } else if (derivedRoute) {
      pair = 0;
    }
    final derived =
        widget.enabled &&
        (!phonesViaLine || desktopDualPhonesActive(c)) &&
        derivedRoute &&
        widget.controller.hasFreshLevels &&
        !widget.controller.inputRejected &&
        !widget.controller.phoneMicrophone &&
        widget.controller.pairFrame(pair ?? 0) != null;
    final input = desktopOutputMeterInput(c, widget.output);
    final inputWarning = (input || tap != null)
        ? widget.controller.spdifInputWarning(c)
        : null;
    final routed =
        widget.enabled &&
        (phonesViaLine ? derived : tap != null || derived) &&
        c.value(widget.output, OutIdx.volume) != null &&
        c.value(widget.output, OutIdx.dim) != null &&
        c.value(widget.output, OutIdx.mute) != null;
    final clockSilence =
        !input &&
        (!derived || fromLine && tap != 0) &&
        c.usbClockWarning &&
        (widget.controller
                .pairFrame(pair ?? 0)
                ?.displayPeak
                .every((db) => db <= -90) ??
            true);
    final hint = clockSilence
        ? desktopEmptyUsbMeterHint(c)
        : desktopOutputMeterHint(
                c,
                widget.output,
                channels: widget.controller.captureChannels,
              ) ??
              (!widget.controller.hasFreshLevels ||
                      derivedRoute &&
                          widget.controller.pairFrame(pair ?? 0) == null ||
                      phonesViaLine && !derived ||
                      widget.controller.inputRejected ||
                      widget.controller.phoneMicrophone
                  ? desktopEmptyUsbMeterHint(c)
                  : null);
    final String reason;
    if (hint == 'Loopback unbekannt') {
      reason = desktopLoopbackUncertainty(c);
    } else if (hint != null && hint != 'Kein USB-Pegel') {
      reason = hint;
    } else if (widget.controller.inputRejected) {
      reason = 'USB-Aufnahmequelle abgelehnt';
    } else if (widget.controller.phoneMicrophone) {
      reason = 'Mikrofon statt USB-Aufnahme';
    } else if (!widget.controller.hasFreshLevels) {
      reason = 'Keine aktuellen USB-Pegeldaten';
    } else if (widget.controller.pairFrame(pair ?? 0) == null) {
      reason = 'Keine Pegeldaten fuer das USB-Paar';
    } else if (inputWarning != null) {
      reason = inputWarning;
    } else if (c.value(widget.output, OutIdx.volume) == null) {
      reason = 'Lautstaerke unbekannt';
    } else if (c.value(widget.output, OutIdx.dim) == null) {
      reason = 'Dim unbekannt';
    } else if (c.value(widget.output, OutIdx.mute) == null) {
      reason = 'Mute unbekannt';
    } else if (c.value(widget.output, OutIdx.mute) != 0 ||
        c.autoMuted(widget.output)) {
      reason = 'Ausgang stumm';
    } else if (widget.controller.levelRevision <= _barrier) {
      reason = 'Warte auf Pegeldaten nach Routingwechsel';
    } else {
      reason = hint ?? 'Pegel vorhanden';
    }
    final loopbackRequired = hint == 'Pegel nur mit Loopback';
    final painter = DesktopMeterPainter(
      widget.controller,
      routed,
      _barrier,
      pair: pair ?? 0,
      derived: derived,
      gainDb: captureOutputGain(
        (c.value(widget.output, OutIdx.volume) ?? -900) / 10,
        tap ?? 0,
        dim: c.valueOr(widget.output, OutIdx.dim, 0) != 0,
      ),
      muted:
          c.valueOr(widget.output, OutIdx.mute, 0) != 0 ||
          c.autoMuted(widget.output),
    );
    return Column(
      children: [
        SizedBox(
          height: desktopFaderLabelHeight,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                height: 14,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!loopbackRequired)
                        ListenableBuilder(
                          listenable: widget.controller,
                          builder: (context, _) => painter.inputOverloaded
                              ? Text(
                                  tr('Eingang übersteuert'),
                                  key: ValueKey(
                                    'desktop-input-overload-${widget.output}',
                                  ),
                                  style: dts(
                                    7,
                                    color: Palette.amber,
                                    height: 1,
                                  ),
                                )
                              : Text(
                                  hint != null
                                      ? tr(hint)
                                      : input
                                      ? tr('Eingang')
                                      : derived
                                      ? tr('abgeleitet')
                                      : tr(
                                          [
                                            '',
                                            'Pre FX',
                                            'Post FX',
                                            'Post FX −6 dB',
                                          ][tap ?? 0],
                                        ),
                                  key: ValueKey(
                                    hint == null
                                        ? 'desktop-loopback-source-${widget.output}'
                                        : 'desktop-meter-hint-${widget.output}',
                                  ),
                                  maxLines: 1,
                                  style: dts(
                                    7,
                                    color: Palette.muted,
                                    height: 1,
                                  ),
                                ),
                        ),
                      if (inputWarning != null)
                        Tooltip(
                          key: ValueKey(
                            'desktop-meter-spdif-warning-${widget.output}',
                          ),
                          message: inputWarning,
                          triggerMode: TooltipTriggerMode.tap,
                          child: const Icon(
                            Icons.warning_amber,
                            size: 12,
                            color: Palette.amber,
                          ),
                        ),
                      if (derived)
                        Tooltip(
                          key: ValueKey(
                            'desktop-meter-derived-${widget.output}',
                          ),
                          message: tr(
                            fromLine
                                ? 'Aus Line Out berechnet (Volume eingerechnet, EQ nicht)'
                                : 'Aus dem Analog-Eingang berechnet (Volume eingerechnet, EQ nicht)',
                          ),
                          child: const Padding(
                            padding: EdgeInsets.only(left: 3),
                            child: Icon(
                              Icons.info_outline,
                              size: 10,
                              color: Palette.muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                height: 14,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: '${tr('L')} · '),
                          TextSpan(
                            text: tr('RMS'),
                            style: dts(
                              widget.spacious ? 11 : 9,
                              color: Palette.bands[3],
                              height: 1,
                            ),
                          ),
                          TextSpan(text: ' · ${tr('R')}'),
                        ],
                      ),
                      key: ValueKey('desktop-meter-label-${widget.output}'),
                      maxLines: 1,
                      style: dts(
                        widget.spacious ? 11 : 9,
                        color: Palette.muted,
                        height: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: desktopFaderInset),
            child: Center(
              child: SizedBox(
                // Match the readout column so L/R bars, clips and values
                // share their centers, including the wider Outputs layout.
                width: double.infinity,
                height: double.infinity,
                child: Opacity(
                  key: ValueKey('desktop-meter-opacity-${widget.output}'),
                  opacity: 1,
                  child: Column(
                    children: [
                      SizedBox(
                        key: ValueKey(
                          'desktop-output-clip-row-${widget.output}',
                        ),
                        height: desktopFaderInset,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Row(
                              children: [
                                for (var ch = 0; ch < 2; ch++)
                                  Expanded(
                                    child: Center(
                                      child: ClipIndicator(
                                        clips: widget.controller.clips,
                                        meter: ('output', widget.output),
                                        channel: ch,
                                        segment: true,
                                        indicatorKey: ValueKey(
                                          'desktop-output-clip-${widget.output}-$ch',
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            if (AppSettings.instance.analyzerClipHoldSeconds ==
                                0)
                              SizedBox(
                                width: 12,
                                height: 14,
                                child: IconButton(
                                  key: ValueKey(
                                    'desktop-output-clip-reset-${widget.output}',
                                  ),
                                  tooltip: tr('Clip zurücksetzen'),
                                  onPressed: () => widget.controller.clips
                                      .reset(('output', widget.output)),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 12,
                                    height: 14,
                                  ),
                                  style: IconButton.styleFrom(
                                    visualDensity: VisualDensity.standard,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    foregroundColor: Palette.muted,
                                    shape: const RoundedRectangleBorder(),
                                  ),
                                  icon: const Icon(Icons.restart_alt, size: 12),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Opacity(
                              opacity: loopbackRequired ? 0 : 1,
                              child: Tooltip(
                                key: ValueKey(
                                  'desktop-meter-reason-${widget.output}',
                                ),
                                message: tr(reason),
                                child: CustomPaint(
                                  key: ValueKey(
                                    'desktop-meter-${widget.output}',
                                  ),
                                  painter: painter,
                                ),
                              ),
                            ),
                            if (loopbackRequired)
                              _DesktopLoopbackMeterHint(
                                output: widget.output,
                                fromLine: phonesViaLine,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height: desktopFaderFooterHeight,
          child: _DesktopMeterValues(
            painter: painter,
            output: widget.output,
            spacious: widget.spacious,
            input: input,
            referenceDbu: input ? c.currentRefDbu(widget.output) : null,
          ),
        ),
      ],
    );
  }
}

class _DesktopLoopbackMeterHint extends StatelessWidget {
  const _DesktopLoopbackMeterHint({
    required this.output,
    this.fromLine = false,
  });
  final int output;
  final bool fromLine;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            key: ValueKey('desktop-meter-loopback-info-$output'),
            message: fromLine
                ? tr(
                    'Dual Phones: Line Out hat keinen messbaren oder ableitbaren Pegel. Im Source-Menü von Line Out einen Loopback wählen.',
                  )
                : tr('Im Source-Menü einen Loopback für diesen Ausgang wählen'),
            child: const Icon(
              Icons.info_outline,
              size: 14,
              color: Palette.muted,
            ),
          ),
          const SizedBox(height: 6),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: RotatedBox(
                quarterTurns: 3,
                child: Text(
                  tr('Pegel nur mit Loopback'),
                  key: ValueKey('desktop-meter-hint-$output'),
                  style: dts(11, color: Palette.muted, height: 1.2),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Collect peaks per 200 ms bucket without rebuilding on analyzer frames.
/// Two completed buckets plus the display cadence hold peaks for 400–600 ms.
class _DesktopMeterValues extends StatefulWidget {
  const _DesktopMeterValues({
    required this.painter,
    required this.output,
    this.spacious = false,
    this.input = false,
    this.referenceDbu,
  });
  final bool input;
  final double? referenceDbu;
  final DesktopMeterPainter painter;
  final Object output;
  final bool spacious;
  @override
  State<_DesktopMeterValues> createState() => _DesktopMeterValuesState();
}

class _DesktopMeterValuesState extends State<_DesktopMeterValues> {
  late final Timer _timer;
  final _history = <List<double>>[];
  List<double>? _pending, _shown, _shownRms;

  @override
  void initState() {
    super.initState();
    widget.painter.controller.addListener(_sample);
    _sample();
    _timer = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => _publish(),
    );
  }

  @override
  void didUpdateWidget(_DesktopMeterValues oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.painter;
    final next = widget.painter;
    if (old.controller != next.controller) {
      old.controller.removeListener(_sample);
      next.controller.addListener(_sample);
    }
    final reset =
        old.controller != next.controller ||
        old.routed != next.routed ||
        old.pair != next.pair ||
        old.barrier != next.barrier ||
        old.muted != next.muted;
    if (reset || old.gainDb != next.gainDb) {
      _history.clear();
      _pending = null;
      // Volume/Dim writes may arrive faster than the display cadence. Keep the
      // last number until the next tick; route/mute changes invalidate it now.
      if (reset) {
        _shown = null;
        _shownRms = null;
      }
      _sample();
    }
  }

  List<double>? get _levels {
    final levels = widget.painter.outputLevels;
    return levels != null &&
            levels.length >= 2 &&
            levels.take(2).every((v) => v.isFinite)
        ? levels.take(2).toList()
        : null;
  }

  List<double>? get _rms {
    final levels = widget.painter.outputRms;
    return levels != null &&
            levels.length >= 2 &&
            levels.take(2).every((v) => v.isFinite)
        ? levels.take(2).toList()
        : null;
  }

  void _sample() {
    final painter = widget.painter;
    final clipped = painter.outputClipped;
    final revision =
        painter.controller.clipRevision(painter.pair) ??
        painter.controller.pairFrame(painter.pair);
    if (clipped != null && revision != null) {
      painter.controller.clips.sample(
        ('output', widget.output),
        clipped,
        revision: (revision, painter.gainDb, clipped[0], clipped[1]),
      );
    }
    final levels = _levels;
    if (levels == null) {
      _pending = null;
      _history.clear();
    } else {
      _pending = [
        for (var i = 0; i < 2; i++)
          math.max(levels[i], _pending?[i] ?? double.negativeInfinity),
      ];
    }
  }

  void _publish() {
    final current = _levels;
    List<double>? next;
    if (current == null) {
      _history.clear();
    } else {
      _history.add([
        for (var i = 0; i < 2; i++)
          math.max(current[i], _pending?[i] ?? double.negativeInfinity),
      ]);
      if (_history.length > 2) _history.removeAt(0);
      next = [
        for (var i = 0; i < 2; i++) _history.map((v) => v[i]).reduce(math.max),
      ];
    }
    _pending = null;
    // RMS follows the current frame at the same cadence, without peak hold.
    final rms = current == null ? null : _rms;
    if (next?[0] != _shown?[0] ||
        next?[1] != _shown?[1] ||
        rms?[0] != _shownRms?[0] ||
        rms?[1] != _shownRms?[1]) {
      setState(() {
        _shown = next;
        _shownRms = rms;
      });
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    widget.painter.controller.removeListener(_sample);
    super.dispose();
  }

  bool get spacious => widget.spacious;

  Widget _valueRow({required bool rms}) => Expanded(
    child: Row(
      children: [
        for (var i = 0; i < 2; i++)
          Expanded(
            child: Tooltip(
              message:
                  '${tr(rms ? 'RMS' : 'Peak')} · ${tr(i == 0 ? 'L' : 'R')}',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: MeterValueField(
                    child: Text(
                      (rms ? _shownRms : _shown) == null ||
                              widget.input && widget.referenceDbu == null
                          ? '—'
                          : desktopMeterNumber(
                              (rms ? _shownRms : _shown)![i] +
                                  (widget.referenceDbu ?? 0),
                            ),
                      key: ValueKey(
                        'desktop-meter-${rms ? 'rms' : 'value'}-${widget.output}-$i',
                      ),
                      style: dts(
                        spacious ? 16 : 14,
                        color: rms ? Palette.bands[3] : Palette.text,
                        height: 1,
                        spacing: -0.3,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    key: ValueKey('desktop-meter-values-${widget.output}'),
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      _valueRow(rms: false),
      const SizedBox(height: 1),
      _valueRow(rms: true),
      const SizedBox(height: 1),
      SizedBox(
        height: 10,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            widget.input
                ? widget.output == Adi2Addr.line
                      ? 'dBu (RCA)'
                      : 'dBu'
                : 'dBFS',
            maxLines: 1,
            style: dts(spacious ? 10 : 9, color: Palette.muted, height: 1),
          ),
        ),
      ),
    ],
  );
}

/// Desktop presentation only; gestures retain the shared slider's throttling,
/// release, reset and parameter callbacks.
extension _DesktopSliderPresentation on _HostControlSliderState {
  Widget _desktopBuild(BuildContext context) {
    final value = (_drag ?? widget.raw).clamp(widget.min, widget.max);
    final slider = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTap: widget.onReset == null ? null : _reset,
      onDoubleTap: widget.onReset == null ? null : _reset,
      onLongPress: widget.onReset == null ? null : _reset,
      child: DesktopScrollStepper(
        onStep: widget.enabled ? _wheelStep : null,
        child: SliderTheme(
          data:
              desktopFaderTheme(
                context,
                selected: widget.desktopSelected,
                vertical: widget.vertical,
                spacious: widget.desktopSpacious,
              ).copyWith(
                trackShape: widget.centerFill
                    ? DesktopCenterFaderTrack(
                        center: (0 - widget.min) / (widget.max - widget.min),
                      )
                    : null,
              ),
          child: Slider(
            key: ValueKey('${widget.name}-slider'),
            min: widget.min.toDouble(),
            max: widget.max.toDouble(),
            divisions: widget.max - widget.min,
            value: value.toDouble(),
            onChangeStart: widget.enabled ? _startDesktopEdit : null,
            onChanged: widget.enabled ? _change : null,
            onChangeEnd: widget.enabled ? _end : null,
          ),
        ),
      ),
    );
    final label = InkWell(
      key: ValueKey('${widget.name}-settings'),
      onTap: widget.onReset == null ? widget.onSettings : _reset,
      onLongPress: widget.onReset == null ? widget.onSettings : _reset,
      child: Text(
        widget.label,
        maxLines: 1,
        style: dts(
          widget.desktopSpacious ? 11 : 9,
          color: Palette.muted,
          height: 1,
        ),
      ),
    );
    final formatted = MeterValueField(
      samples: [
        for (final raw in [widget.min, widget.max, 0])
          widget.vertical
              ? widget.format(raw).replaceAll(' dB', '')
              : widget.format(raw),
      ],
      child: Text(
        widget.enabled
            ? (widget.vertical
                  ? widget.format(value).replaceAll(' dB', '')
                  : widget.format(value))
            : '—',
        key: ValueKey('${widget.name}-value'),
        maxLines: 1,
        style: dts(
          widget.desktopSpacious ? 12 : 10,
          height: widget.vertical ? 1 : null,
        ),
      ),
    );
    if (widget.vertical) {
      return Column(
        children: [
          SizedBox(
            height: desktopFaderLabelHeight,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(height: 14, child: Center(child: label)),
            ),
          ),
          Expanded(child: RotatedBox(quarterTurns: 3, child: slider)),
          SizedBox(
            height: desktopFaderFooterHeight,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FittedBox(fit: BoxFit.scaleDown, child: formatted),
                    const SizedBox(height: 3),
                    Text(
                      'dB',
                      key: ValueKey('${widget.name}-unit'),
                      style: dts(9, color: Palette.muted, height: 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            label,
            const SizedBox(width: 4),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(fit: BoxFit.scaleDown, child: formatted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Expanded(
          child: Row(
            children: [
              _balanceEnd(false, dts(9, color: Palette.muted)),
              const SizedBox(width: 2),
              Expanded(child: slider),
              const SizedBox(width: 2),
              _balanceEnd(true, dts(9, color: Palette.muted)),
            ],
          ),
        ),
      ],
    );
  }
}

/// Keep the outer field and fitting scale fixed while the glyphs hug the value.
class _DesktopVolumeReadout extends StatefulWidget {
  const _DesktopVolumeReadout({
    required this.output,
    required this.value,
    required this.color,
  });
  final int output;
  final String value;
  final Color color;

  @override
  State<_DesktopVolumeReadout> createState() => _DesktopVolumeReadoutState();
}

class _DesktopVolumeReadoutState extends State<_DesktopVolumeReadout> {
  Object? _signature;
  Size _size = Size.zero;

  @override
  Widget build(BuildContext context) {
    final inherited = DefaultTextStyle.of(context).style;
    final numberStyle = inherited.merge(
      dts(40, spacing: -1.8, color: widget.color),
    );
    final signStyle = inherited.merge(
      dts(22, weight: 400, color: widget.color),
    );
    final unitStyle = inherited.merge(dts(12, color: Palette.muted));
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final signature = (
      numberStyle.copyWith(color: Palette.text),
      signStyle.copyWith(color: Palette.text),
      unitStyle,
      scaler,
      direction,
      locale,
    );
    if (_signature != signature) {
      _signature = signature;
      final painter = TextPainter(
        textDirection: direction,
        textScaler: scaler,
        locale: locale,
      );
      Size measure(String text, TextStyle style) {
        painter.text = TextSpan(text: text, style: style);
        painter.layout();
        return painter.size;
      }

      final number = measure('199,9', numberStyle);
      final signWidth = math.max(
        measure('-', signStyle).width,
        measure('+', signStyle).width,
      );
      final unit = measure('dB', unitStyle);
      _size = Size(
        (signWidth + 3 + number.width + 4 + unit.width).ceilToDouble(),
        number.height.ceilToDouble(),
      );
      painter.dispose();
    }
    final value = widget.value;
    final signed = value.startsWith('−') || value.startsWith('+');
    return SizedBox(
      key: ValueKey('desktop-volume-readout-${widget.output}'),
      width: _size.width,
      height: _size.height,
      child: Center(
        child: Row(
          key: ValueKey('desktop-volume-group-${widget.output}'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            if (signed) ...[
              Text(
                value.startsWith('−') ? '-' : '+',
                key: ValueKey('desktop-volume-sign-${widget.output}'),
                style: signStyle,
              ),
              const SizedBox(width: 3),
            ],
            Text(
              signed ? value.substring(1) : value,
              key: ValueKey('desktop-volume-number-${widget.output}'),
              style: numberStyle,
            ),
            const SizedBox(width: 4),
            Text(
              'dB',
              key: ValueKey('desktop-volume-unit-${widget.output}'),
              style: unitStyle,
            ),
          ],
        ),
      ),
    );
  }
}
