part of '../outputs_page.dart';

/// Shares OutputsPage's state/actions rather than duplicating device logic.
class DesktopOverview extends StatelessWidget {
  const DesktopOverview({
    super.key,
    required this.ctrl,
    required this.np,
    required this.analyzer,
    required this.onManageSetups,
  });
  final Adi2Controller ctrl;
  final NowPlaying np;
  final AnalyzerController analyzer;
  final VoidCallback onManageSetups;

  @override
  Widget build(BuildContext context) => OutputsPage(
    ctrl: ctrl,
    desktopAnalyzer: analyzer,
    desktopNowPlaying: np,
    onManageSetups: onManageSetups,
  );
}

extension _DesktopOverviewLayout on _OutputsPageState {
  Widget _buildDesktopOverview(BuildContext context) {
    final outs = outputsFor(c.variant!);
    if (!c.variant!.isDac &&
        c.valueOr(Adi2Addr.device, 8, 0) == 0 &&
        _sel == Adi2Addr.ph12) {
      _sel = outs.last.address;
    }
    final selected = _current(outs);
    return LayoutBuilder(
      builder: (context, box) {
        // Derive BOTH canvas dimensions from one scale: the painted canvas
        // always fills the viewport, including ultrawide windows.
        final scale = math.min(
          1.0,
          math.min(box.maxWidth / 1320, box.maxHeight / 820),
        );
        final width = box.maxWidth / scale;
        final height = box.maxHeight / scale;
        if (widget.desktopOutputsOnly) {
          return FittedBox(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: height,
              child: _desktopOutputs(context, outs, selected),
            ),
          );
        }
        // Both columns share row constraints. The lower controls determine
        // the height of the analyzer without estimating text or card heights.
        return FittedBox(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: DesktopTextScale(
              scale: scale,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 4, 22, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 656,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _desktopOutputsHeader(),
                                const SizedBox(height: 10),
                                Expanded(
                                  child: Row(
                                    key: const ValueKey(
                                      'desktop-output-strips',
                                    ),
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (var i = 0; i < outs.length; i++) ...[
                                        if (i > 0) const SizedBox(width: 10),
                                        Expanded(
                                          child: _desktopChannel(
                                            outs[i],
                                            selected.address,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 696,
                            child: EqPage(
                              key: ValueKey((
                                'desktop-overview-eq',
                                selected.address,
                              )),
                              ctrl: c,
                              channelAddr: selected.address,
                              title: selected.name,
                              embedded: true,
                              desktop: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Keep the lower cards close to the taller channel/EQ
                    // row; reserve the space for usable fader travel.
                    const SizedBox(height: 4),
                    Stack(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              flex: 656,
                              child: Column(
                                key: const ValueKey(
                                  'desktop-overview-lower-left',
                                ),
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // Content height closes the panel directly
                                  // below Link/Crossfeed. The analyzer follows
                                  // this row, returning space to channels/EQ.
                                  _desktopOptions(selected, outs),
                                  const SizedBox(height: 4),
                                  DeviceSetupSection(
                                    ctrl: c,
                                    compact: true,
                                    onManage: widget.onManageSetups,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(flex: 696, child: SizedBox()),
                          ],
                        ),
                        Positioned.fill(
                          child: Row(
                            children: [
                              const Expanded(flex: 656, child: SizedBox()),
                              const SizedBox(width: 12),
                              Expanded(
                                flex: 696,
                                child: Column(
                                  key: const ValueKey(
                                    'desktop-overview-lower-right',
                                  ),
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child:
                                          DesktopWindowScope.maybeOf(context)
                                                  ?.isOpen(
                                                    AuxiliaryWindow.analyzer,
                                                  ) ==
                                              true
                                          ? const AnalyzerWindowPlaceholder(
                                              expanded: true,
                                            )
                                          : AnalyzerPanel(
                                              controller:
                                                  widget.desktopAnalyzer,
                                              deviceController: c,
                                              np: widget.desktopNowPlaying,
                                              expanded: true,
                                              desktopOverview: true,
                                              compactDisplay: true,
                                              subtleControls: true,
                                              showLevelValues: false,
                                              padding: EdgeInsets.zero,
                                              allowFullscreen: true,
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _desktopOutputsHeader() => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 36),
    child: Row(
      children: [
        Text(
          tr('Ausgänge'),
          style: dts(16, weight: 600),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (c.outputToggleConfigured) ...[
          const SizedBox(width: 12),
          Tooltip(
            message: tr('Ausgänge umschalten'),
            child: OutlinedButton.icon(
              key: const ValueKey('desktop-toggle-outputs'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Palette.amber,
                side: const BorderSide(color: Palette.amber),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 30),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: c.isConnected && !c.hostReconnecting
                  ? c.toggleOutputs
                  : null,
              icon: const Icon(Icons.swap_horiz, size: 18),
              label: Text(tr('Toggle'), style: dts(12, color: Palette.amber)),
            ),
          ),
        ],
        if (!c.variant!.isDac) ...[
          const SizedBox(width: 12),
          // Fit the complete controls into the space beside the title. The
          // overview compensates text size when its canvas is scaled down.
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DesktopToggle(
                    key: const ValueKey('desktop-dual-phones'),
                    label: tr('Dual Phones'),
                    value: c.valueOr(Adi2Addr.device, 8, 0) != 0,
                    // Same write path as ParamTile in the Phones sheet:
                    // the controller mutes Phones 1/2 before activation.
                    onChanged:
                        c.hostReconnecting ||
                            c.value(Adi2Addr.device, 8) == null
                        ? null
                        : (on) => c.set(Adi2Addr.device, 8, on ? 1 : 0),
                  ),
                  const SizedBox(width: 20),
                  Container(
                    key: const ValueKey('desktop-phones-divider'),
                    width: 1,
                    height: 24,
                    color: Palette.line,
                  ),
                  const SizedBox(width: 20),
                  Row(
                    key: const ValueKey('desktop-bal-phones-row'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(tr('Bal. Phones'), style: dts(11, height: 1)),
                      const SizedBox(width: 6),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final def in deviceParams(
                            c.variant!,
                          ).where((d) => d.index == 9))
                            for (var value = def.min; value <= def.max; value++)
                              TextButton(
                                key: ValueKey('desktop-bal-phones-$value'),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(36, 22),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  shape: const RoundedRectangleBorder(),
                                  side: BorderSide(
                                    color: c.value(Adi2Addr.device, 9) == value
                                        ? Palette.amber
                                        : Colors.transparent,
                                  ),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  backgroundColor:
                                      c.value(Adi2Addr.device, 9) == value
                                      ? Palette.amber.withValues(alpha: 0.14)
                                      : Colors.transparent,
                                  foregroundColor:
                                      c.value(Adi2Addr.device, 9) == value
                                      ? Palette.amber
                                      : Palette.muted,
                                ),
                                onPressed:
                                    c.hostReconnecting ||
                                        c.value(Adi2Addr.device, 9) == null ||
                                        c.isParamValueDisabled(
                                          Adi2Addr.device,
                                          9,
                                          value,
                                        )
                                    ? null
                                    : () => c.set(Adi2Addr.device, 9, value),
                                child: Text(
                                  def.format(value),
                                  style: dts(10, height: 1),
                                ),
                              ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _desktopOutputs(
    BuildContext context,
    List<OutputInfo> outs,
    OutputInfo selected,
  ) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      child: SizedBox(
        height: math.max(570, box.maxHeight),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _desktopOutputsHeader(),
              const SizedBox(height: 10),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Row(
                        key: const ValueKey('desktop-output-strips'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < outs.length; i++) ...[
                            if (i > 0) const SizedBox(width: 12),
                            Expanded(
                              child: _desktopChannel(outs[i], selected.address),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 420,
                      child: LayoutBuilder(
                        builder: (context, sidebar) => FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topLeft,
                          // Keep all three sections in the same scale and
                          // anchor the window buttons to the channel base.
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: sidebar.maxHeight,
                            ),
                            child: SizedBox(
                              width: 420,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _desktopOptions(
                                        selected,
                                        outs,
                                        vertical: true,
                                      ),
                                      if (!kIsWeb) ...[
                                        const SizedBox(height: 10),
                                        _DesktopOutputsPlayer(
                                          np: widget.desktopNowPlaying,
                                          ctrl: c,
                                        ),
                                      ],
                                    ],
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.only(top: 10),
                                    child: _desktopAuxiliaryWindows(context),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _desktopOptions(
    OutputInfo o,
    List<OutputInfo> outs, {
    bool vertical = false,
  }) {
    Widget tile({required Widget child}) =>
        vertical ? child : Expanded(child: child);
    final a = o.address;
    final defs = outputParams(
      c.variant!,
      phones: o.phones,
      ess: c.hasEss,
      ph34: a == Adi2Addr.ph34,
      basicMode: c.reportedBasicMode,
    );
    final locked = c.valueOr(a, OutIdx.lockVolume, 0) != 0;
    final crossfeed = c.value(a, OutIdx.crossfeed);
    final recall = c.opts.of(a).recallRaw;
    return _desktopPanel(
      key: ValueKey('desktop-options-panel-$a'),
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: vertical ? 10 : 7,
      ),
      child: Column(
        key: ValueKey('desktop-options-$a'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            key: ValueKey('desktop-options-heading-$a'),
            children: [
              if (vertical)
                Expanded(
                  child: Text(
                    o.name,
                    key: ValueKey('desktop-options-title-$a'),
                    style: dts(14, weight: 600),
                  ),
                )
              else ...[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      o.name,
                      key: ValueKey('desktop-options-title-$a'),
                      style: dts(14, weight: 600, height: 1),
                    ),
                    Text(
                      tr('Klang & Optionen'),
                      style: dts(11, color: Palette.muted, height: 1),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                if (c.outputDaFilterValue(a) != null)
                  Expanded(child: _desktopFilterRow(o)),
              ],
              if (vertical)
                Text(
                  tr('Klang & Optionen'),
                  style: dts(11, color: Palette.muted),
                ),
            ],
          ),
          if (vertical) ...[
            const SizedBox(height: 6),
            _desktopFilterBank(
              c.variant!.isDac ? [o] : outs,
              spacious: vertical,
            ),
          ],
          SizedBox(height: vertical ? 8 : 10),
          IntrinsicHeight(
            key: ValueKey('desktop-options-controls-$a'),
            child: Flex(
              direction: vertical ? Axis.vertical : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                tile(
                  child: _desktopButton(
                    tr('Lock'),
                    locked,
                    c.hostReconnecting || c.value(a, OutIdx.lockVolume) == null
                        ? null
                        : () => c.set(a, OutIdx.lockVolume, locked ? 0 : 1),
                    tile: true,
                    inlineTile: true,
                    compactTile: !vertical,
                    icon: Icons.lock_outline,
                  ),
                ),
                if (c.value(a, OutIdx.loudness) != null) ...[
                  SizedBox(width: vertical ? 0 : 6, height: vertical ? 6 : 0),
                  tile(
                    child: _desktopButton(
                      tr('Loudness'),
                      c.valueOr(a, OutIdx.loudness, 0) != 0,
                      () => c.set(
                        a,
                        OutIdx.loudness,
                        c.valueOr(a, OutIdx.loudness, 0) == 0 ? 1 : 0,
                      ),
                      tile: true,
                      inlineTile: true,
                      compactTile: !vertical,
                      settings: () => _paramSheet(
                        tr('Loudness'),
                        a,
                        defs
                            .where(
                              (d) =>
                                  d.index >= OutIdx.loudness &&
                                  d.index <= OutIdx.loudLowVolRef,
                            )
                            .toList(),
                      ),
                    ),
                  ),
                ],
                SizedBox(width: vertical ? 0 : 6, height: vertical ? 6 : 0),
                tile(
                  child: _desktopButton(
                    tr('Recall'),
                    _recallFlash,
                    locked
                        ? null
                        : () {
                            if (recall == null) {
                              _storeRecall(
                                a,
                                c.valueOr(a, OutIdx.volume, -300),
                              );
                            } else {
                              c.recall(a);
                              _flashRecall();
                            }
                          },
                    settings: () => _recallSheet(a, o.name),
                    tile: true,
                    inlineTile: true,
                    compactTile: !vertical,
                    icon: Icons.save_outlined,
                    status: recall == null
                        ? tr('Speichern')
                        : fmtDb(recall / 10),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: vertical ? 6 : 10),
          // Keep the direct choices below the filters without taking a third
          // row from the overview's volume, tone and meter tracks.
          Flex(
            direction: vertical ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              tile(child: _desktopLinkSegments(outs, a, vertical: vertical)),
              if (crossfeed != null) ...[
                SizedBox(width: vertical ? 0 : 12, height: vertical ? 6 : 0),
                tile(
                  child: _desktopCrossfeedSegments(
                    o,
                    defs.firstWhere((d) => d.index == OutIdx.crossfeed),
                    crossfeed,
                    vertical: vertical,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _desktopOptionSegments(
    String label,
    Widget choices, {
    required bool vertical,
    required Key key,
  }) => vertical
      ? Column(
          key: key,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: dts(12, weight: 600)),
            const SizedBox(height: 8),
            choices,
          ],
        )
      : Row(
          key: key,
          children: [
            Text(label, style: dts(12, weight: 600)),
            const SizedBox(width: 6),
            Expanded(child: choices),
          ],
        );

  Widget _desktopOptionChoice({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback? onPressed,
    required bool vertical,
  }) => Semantics(
    selected: selected,
    child: OutlinedButton(
      key: key,
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, vertical ? 36 : 24),
        visualDensity: VisualDensity.standard,
        padding: const EdgeInsets.symmetric(horizontal: 2),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: selected ? Palette.amber : Palette.text,
        backgroundColor: selected
            ? Palette.amber.withValues(alpha: 0.12)
            : Palette.bg,
        side: BorderSide(color: selected ? Palette.amber : Palette.line),
        shape: const RoundedRectangleBorder(),
      ),
      onPressed: onPressed,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label, style: dts(12)),
      ),
    ),
  );

  Widget _desktopLinkSegments(
    List<OutputInfo> outs,
    int current, {
    required bool vertical,
  }) {
    final dualOff = !c.variant!.isDac && c.valueOr(Adi2Addr.device, 8, 0) == 0;
    final available = outs
        .where((o) => !(dualOff && o.address == Adi2Addr.ph12))
        .toList();
    return _desktopOptionSegments(
      tr('Link'),
      Row(
        children: [
          for (var i = 0; i < available.length; i++) ...[
            if (i > 0) const SizedBox(width: 4),
            Expanded(
              child: _desktopOptionChoice(
                key: ValueKey('desktop-link-$current-${available[i].address}'),
                label: available[i].name,
                selected: c.opts.linked.contains(available[i].address),
                onPressed: c.hostReconnecting
                    ? null
                    : () => c.setLinked(
                        available[i].address,
                        !c.opts.linked.contains(available[i].address),
                      ),
                vertical: vertical,
              ),
            ),
          ],
        ],
      ),
      vertical: vertical,
      key: ValueKey('desktop-link-$current'),
    );
  }

  Widget _desktopCrossfeedSegments(
    OutputInfo o,
    ParamDef def,
    int raw, {
    required bool vertical,
  }) => _desktopOptionSegments(
    tr('Crossfeed'),
    Row(
      children: [
        for (var level = def.min; level <= def.max; level++) ...[
          if (level > def.min) SizedBox(width: level == def.min + 1 ? 11 : 4),
          Expanded(
            child: _desktopOptionChoice(
              key: ValueKey('desktop-crossfeed-${o.address}-$level'),
              label: def.format(level),
              selected: raw == level,
              onPressed:
                  c.hostReconnecting ||
                      c.isParamValueDisabled(o.address, def.index, level)
                  ? null
                  : () => c.set(o.address, def.index, level),
              vertical: vertical,
            ),
          ),
        ],
      ],
    ),
    vertical: vertical,
    key: ValueKey('desktop-crossfeed-${o.address}'),
  );

  Widget _desktopFilterBank(List<OutputInfo> outs, {bool spacious = false}) =>
      Column(
        key: const ValueKey('desktop-filter-bank'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final output in outs)
            if (c.outputDaFilterValue(output.address) != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: spacious
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!c.variant!.isDac)
                            Text(
                              '${tr('DA-Filter')} · ${output.name}',
                              style: dts(10),
                            ),
                          const SizedBox(height: 4),
                          _desktopFilterRow(output, spacious: true),
                        ],
                      )
                    : SizedBox(
                        height: 32,
                        child: Row(
                          children: [
                            if (!c.variant!.isDac)
                              SizedBox(
                                width: 90,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    '${output.name}\n${tr('DA-Filter')}',
                                    style: dts(9, height: 1.05),
                                  ),
                                ),
                              ),
                            Expanded(child: _desktopFilterRow(output)),
                          ],
                        ),
                      ),
              ),
        ],
      );

  Widget _desktopFilterRow(OutputInfo o, {bool spacious = false}) =>
      _desktopFilterChoices(
        o,
        outputParams(
          c.variant!,
          phones: o.phones,
          ess: c.hasEss,
          ph34: o.address == Adi2Addr.ph34,
          basicMode: c.reportedBasicMode,
        ).firstWhere((d) => d.index == OutIdx.daFilter),
        spacious: spacious,
      );

  Widget _desktopFilterChoices(
    OutputInfo o,
    ParamDef def, {
    bool spacious = false,
  }) => Row(
    key: ValueKey('desktop-filters-${o.address}'),
    children: [
      for (var value = def.min; value <= def.max; value++)
        if (!c.isParamValueDisabled(
          c.outputDaFilterFollowsLine(o.address) ? Adi2Addr.line : o.address,
          def.index,
          value,
        )) ...[
          if (value > def.min) const SizedBox(width: 3),
          Expanded(
            child: Tooltip(
              message: '${tr(def.name)} · ${def.format(value)}',
              child: Semantics(
                selected: c.outputDaFilterValue(o.address) == value,
                child: OutlinedButton(
                  key: ValueKey('desktop-filter-${o.address}-$value'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: Size(0, spacious ? 40 : 32),
                    visualDensity: VisualDensity.standard,
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: c.outputDaFilterValue(o.address) == value
                        ? Palette.amber
                        : Palette.text,
                    backgroundColor: c.outputDaFilterValue(o.address) == value
                        ? Palette.amber.withValues(alpha: 0.12)
                        : Palette.bg,
                    side: BorderSide(
                      color: c.outputDaFilterValue(o.address) == value
                          ? Palette.amber
                          : Palette.line,
                    ),
                  ),
                  onPressed:
                      c.hostReconnecting ||
                          c.outputDaFilterFollowsLine(o.address)
                      ? null
                      : () => c.set(o.address, def.index, value),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      def.format(value).replaceAll(' ', '\n'),
                      textAlign: TextAlign.center,
                      style: dts(
                        spacious ? 12 : 10,
                        height: 1.1,
                        color: c.outputDaFilterFollowsLine(o.address)
                            ? Palette.muted
                            : Palette.text,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
    ],
  );

  /// Source and loopback remain independent device parameters in one menu.
  /// Reuse Device's controls, including occupied/stereo targets and DAC sharing.
  Future<void> _desktopPickSource(OutputInfo output, ParamDef def) async {
    await showDesktopPopup<void>(
      context: context,
      width: 780,
      builder: (context) => ListenableBuilder(
        listenable: Listenable.merge([
          c,
          ?widget.desktopAnalyzer?.presentation,
        ]),
        builder: (context, _) {
          // Re-read the definition if the hardware changes Basic Mode mid-menu.
          final def = c.outputSourceDefinitionFor(output.address);
          final followsLine = c.outputSourceFollowsLine(output.address);
          final selected = c.value(
            followsLine ? Adi2Addr.line : output.address,
            def.index,
          );
          final loopbackAddress = c.variant!.isDac
              ? dacLoopbackAddress(c)
              : loopbackOutputs(c).contains(output.address)
              ? output.address
              : null;
          return Column(
            key: ValueKey('desktop-source-menu-${output.address}'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr(def.name), style: dts(16, weight: 600)),
              if (!followsLine && selected != null && selected > def.max)
                Text(c.formatOutputSource(output.address), style: dts(12)),
              if (followsLine)
                Text(
                  c.formatOutputSource(output.address),
                  style: dts(12, color: Palette.muted),
                ),
              const SizedBox(height: 8),
              // All sources stay on one line; unavailable ones are greyed
              // out and struck through.
              if (!(followsLine && output.address == Adi2Addr.ph12))
                Row(
                  children: [
                    for (var value = def.min; value <= def.max; value++) ...[
                      if (value > def.min) const SizedBox(width: 6),
                      Expanded(
                        child: Builder(
                          builder: (context) {
                            final reason = c.sourceDisabledReason(
                              output.address,
                              value,
                            );
                            final disabled =
                                c.hostReconnecting ||
                                c.isParamValueDisabled(
                                  output.address,
                                  def.index,
                                  value,
                                );
                            return SourceOption(
                              reason: reason,
                              child: OutlinedButton(
                                key: ValueKey(
                                  'desktop-source-option-${output.address}-$value',
                                ),
                                style: OutlinedButton.styleFrom(
                                  shape: const RoundedRectangleBorder(),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  minimumSize: const Size(0, 36),
                                  foregroundColor: selected == value
                                      ? Palette.amber
                                      : Palette.text,
                                  disabledForegroundColor: reason != null
                                      ? Palette.text
                                      : Palette.muted.withValues(alpha: 0.33),
                                  backgroundColor: reason != null
                                      ? Palette.bg
                                      : selected == value
                                      ? Palette.amber.withValues(alpha: 0.14)
                                      : null,
                                  side: BorderSide(
                                    color: !disabled && selected == value
                                        ? Palette.amber
                                        : Palette.line,
                                  ),
                                ),
                                onPressed: disabled
                                    ? null
                                    : () => c.set(
                                        output.address,
                                        def.index,
                                        value,
                                      ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    followsLine
                                        ? def.format(value)
                                        : c.formatOutputSource(
                                            output.address,
                                            raw: value,
                                          ),
                                    maxLines: 1,
                                    style: dts(12).copyWith(
                                      decoration: disabled
                                          ? TextDecoration.lineThrough
                                          : null,
                                      decorationColor: Palette.muted,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              if (loopbackAddress != null) ...[
                const SizedBox(height: 16),
                Text(tr('Loopback zu USB'), style: dts(16, weight: 600)),
                const SizedBox(height: 8),
                DesktopLoopbackFlow(
                  ctrl: c,
                  outputs: [
                    OutputInfo(loopbackAddress, output.name, output.phones),
                  ],
                  captureChannels:
                      widget.desktopAnalyzer?.hasCaptureLayout == true
                      ? widget.desktopAnalyzer!.captureChannels
                      : null,
                  showRecordingPairs: false,
                ),
                Text(
                  tr(
                    'Pre FX: vor Effekten · Post FX: nach Effekten, vor Volume · −6 dB: mit Pegelreserve',
                  ),
                  style: dts(10, color: Palette.muted),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _desktopChoice(OutputInfo o, ParamDef def) {
    final sourceWarning =
        def.index == OutIdx.source && c.nonUsbOutputSource(o.address) != null;
    if (def.index == OutIdx.source &&
        o.address == Adi2Addr.ph12 &&
        c.outputSourceFollowsLine(o.address)) {
      final hasLoopback = c.variant!.isDac
          ? dacLoopbackAddress(c) != null
          : loopbackOutputs(c).contains(o.address);
      return SizedBox(
        key: ValueKey('desktop-follow-source-${o.address}'),
        height: _desktopChannelSourceHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                c.formatOutputSource(o.address),
                key: ValueKey('desktop-channel-source-${o.address}'),
                style: dts(
                  11,
                  height: 1,
                  color: sourceWarning ? Palette.amber : Palette.text,
                ),
              ),
            ),
            if (hasLoopback)
              TextButton(
                key: ValueKey('desktop-loopback-choice-${o.address}'),
                style: TextButton.styleFrom(
                  minimumSize: Size.zero,
                  padding: EdgeInsets.zero,
                  alignment: Alignment.centerLeft,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: c.hostReconnecting
                    ? null
                    : () => _desktopPickSource(o, def),
                child: _desktopLoopbackLabel(o.address),
              )
            else
              _desktopLoopbackLabel(o.address),
          ],
        ),
      );
    }
    return Tooltip(
      message: sourceWarning
          ? _sourceHint(c.nonUsbOutputSource(o.address)!)
          : '${tr(def.name)} · ${def.index == OutIdx.source ? c.formatOutputSource(o.address) : def.format(c.valueOr(o.address, def.index, def.def))}',
      child: TextButton(
        key: ValueKey('desktop-choice-${o.address}-${def.index}'),
        style: TextButton.styleFrom(
          minimumSize: Size(
            0,
            def.index == OutIdx.source ? _desktopChannelSourceHeight : 34,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          side: const BorderSide(color: Palette.line),
          shape: const RoundedRectangleBorder(),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        // The combined menu keeps explicit loopback controls available even when
        // Phones source follows Line. Its source options are all disabled there.
        onPressed: c.hostReconnecting
            ? null
            : () => def.index == OutIdx.source
                  ? _desktopPickSource(o, def)
                  : _pickChoice(o.address, def),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${tr(def.name)} · ${def.index == OutIdx.source ? c.formatOutputSource(o.address) : def.format(c.valueOr(o.address, def.index, def.def))}',
                      key: def.index == OutIdx.source
                          ? ValueKey('desktop-channel-source-${o.address}')
                          : null,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: dts(
                        11,
                        height: 1,
                        color: sourceWarning ? Palette.amber : Palette.text,
                      ),
                    ),
                  ),
                  if (def.index == OutIdx.source)
                    _desktopLoopbackLabel(o.address),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.expand_more, size: 14, color: Palette.muted),
          ],
        ),
      ),
    );
  }
}

Widget _desktopAuxiliaryWindows(BuildContext context) {
  if (kIsWeb) return const SizedBox.shrink();
  final windows = DesktopWindowScope.maybeOf(context);
  Widget tile(AuxiliaryWindow kind) {
    final open = windows?.isOpen(kind) == true;
    final label = open
        ? (kind == AuxiliaryWindow.eq
              ? tr('EQ · Fenster schließen')
              : tr('Analyzer · Fenster schließen'))
        : (kind == AuxiliaryWindow.eq
              ? tr('EQ in eigenem Fenster öffnen')
              : tr('Analyzer in eigenem Fenster öffnen'));
    return Expanded(
      child: Tooltip(
        message: label,
        child: OutlinedButton(
          key: ValueKey('desktop-window-${kind.name}'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 72),
            padding: const EdgeInsets.all(8),
            side: BorderSide(color: open ? Palette.amber : Palette.line),
            backgroundColor: open
                ? Palette.amber.withValues(alpha: 0.10)
                : Palette.surf2,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: windows == null
              ? null
              : () async {
                  try {
                    if (windows.isOpen(kind)) {
                      await windows.close(kind);
                    } else {
                      await windows.open(kind);
                    }
                  } catch (_) {
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(tr('Fensteraktion fehlgeschlagen.')),
                      ),
                    );
                  }
                },
          child: Semantics(
            label: label,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        kind == AuxiliaryWindow.eq
                            ? Icons.equalizer
                            : Icons.bar_chart,
                        size: 18,
                        color: open ? Palette.amber : Palette.muted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        kind == AuxiliaryWindow.eq ? tr('EQ') : tr('Analyzer'),
                        style: dts(14, weight: 600),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        open ? tr('Offen') : tr('Geschlossen'),
                        style: dts(11, color: Palette.muted),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        open ? tr('Schließen') : tr('Öffnen'),
                        style: dts(12, color: Palette.amber),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  return Column(
    key: const ValueKey('desktop-auxiliary-windows'),
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(tr('Zusatzfenster'), style: dts(14, weight: 600)),
      const SizedBox(height: 6),
      Row(
        children: [
          tile(AuxiliaryWindow.eq),
          const SizedBox(width: 8),
          tile(AuxiliaryWindow.analyzer),
        ],
      ),
    ],
  );
}

Widget _desktopPanel({
  Key? key,
  required Widget child,
  Color border = Palette.line,
  EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 10,
  ),
}) => Container(
  key: key,
  decoration: BoxDecoration(
    color: Palette.surf,
    gradient: border == Palette.amber
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                Palette.amber.withValues(alpha: 0.025),
                Palette.surf,
              ),
              Palette.surf,
            ],
            stops: const [0, 0.4],
          )
        : null,
    border: Border.all(
      color: border == Palette.amber ? border.withValues(alpha: 0.65) : border,
    ),
    boxShadow: border == Palette.amber
        ? [const BoxShadow(color: Palette.amber, offset: Offset(0, -1))]
        : null,
    borderRadius: BorderRadius.circular(12),
  ),
  padding: padding,
  child: child,
);

Widget _desktopButton(
  String label,
  bool on,
  VoidCallback? tap, {
  VoidCallback? settings,
  Color color = Palette.amber,
  bool tile = false,
  bool framed = true,
  bool inlineTile = false,
  bool compactTile = false,
  String? status,
  IconData? icon,
  Key? toggleKey,
  Size? toggleSize,
  bool large = false,
}) {
  final toggle = DesktopToggle(
    key: toggleKey,
    label: label,
    value: on,
    color: color,
    onChanged: tap == null ? null : (_) => tap(),
    tile: tile,
    inlineTile: inlineTile,
    compactTile: compactTile,
    compact: !tile && !large,
    large: large,
    framed: false,
    icon: icon,
    status: status,
  );
  return GestureDetector(
    // Fixed-size channel toggles keep the rest of their row clickable too.
    behavior: toggleSize == null ? null : HitTestBehavior.opaque,
    onTap: toggleSize == null ? null : tap,
    onSecondaryTap: settings,
    onLongPress: settings,
    child: Container(
      key: ValueKey('desktop-option-$label'),
      constraints: framed
          ? null
          : BoxConstraints.tightFor(height: toggleSize?.height ?? 28),
      decoration: framed
          ? BoxDecoration(
              color: on
                  ? color.withValues(alpha: 0.10)
                  : (tile ? Palette.surf2 : Palette.bg),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: on ? color.withValues(alpha: 0.6) : Palette.line,
              ),
            )
          : null,
      child: Stack(
        children: [
          Row(
            children: [
              if (toggleSize == null)
                Expanded(child: toggle)
              else
                SizedBox.fromSize(size: toggleSize, child: toggle),
              if (!tile && settings != null) const SizedBox(width: 18),
            ],
          ),
          if (settings != null)
            Positioned(
              top: tile ? 2 : 0,
              right: tile ? 2 : 0,
              bottom: tile ? null : 0,
              child: IconButton(
                tooltip: tr('Einstellungen'),
                padding: EdgeInsets.zero,
                constraints: BoxConstraints.tightFor(
                  width: tile ? 22 : 18,
                  height: tile ? 24 : (framed ? 36 : toggleSize?.height ?? 28),
                ),
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(
                  tile ? Icons.settings_outlined : Icons.more_vert,
                  size: tile ? 13 : 12,
                  color: Palette.muted,
                ),
                onPressed: settings,
              ),
            ),
        ],
      ),
    ),
  );
}

/// Player unter „Klang & Optionen“ auf der Seite „Ausgänge“.
class _DesktopOutputsPlayer extends StatelessWidget {
  const _DesktopOutputsPlayer({required this.np, required this.ctrl});
  final NowPlaying? np;
  final Adi2Controller ctrl;

  @override
  Widget build(BuildContext context) => PlayerSourceView(
    np: np,
    deviceController: ctrl,
    builder: (context, source) {
      final info = source.info;
      final hasContent = info?.hasContent == true;
      final enabled = source.controlsEnabled && hasContent;
      return _desktopPanel(
        key: const ValueKey('desktop-outputs-player'),
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('Player'), style: dts(14, weight: 600)),
            const SizedBox(height: 4),
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox.square(
                    dimension: 40,
                    child: info?.art == null
                        ? const ColoredBox(
                            color: Palette.surf2,
                            child: Icon(Icons.album, color: Palette.muted),
                          )
                        : Image.memory(
                            info!.art!,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.album, color: Palette.muted),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasContent
                            ? (info!.title ?? '')
                            : tr('Kein Player aktiv'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dts(
                          13,
                          weight: 600,
                          color: hasContent ? Palette.text : Palette.muted,
                        ),
                      ),
                      if (hasContent && info!.artist?.isNotEmpty == true)
                        Text(
                          info.artist!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: dts(12, color: Palette.muted),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      key: const ValueKey('desktop-outputs-player-previous'),
                      tooltip: tr('Zurück'),
                      onPressed: enabled
                          ? () => source.command('previous')
                          : null,
                      icon: const Icon(Icons.skip_previous),
                    ),
                    const SizedBox(width: 4),
                    IconButton.filled(
                      key: const ValueKey('desktop-outputs-player-play'),
                      tooltip: info?.playing == true
                          ? tr('Pause')
                          : tr('Abspielen'),
                      onPressed: enabled
                          ? () =>
                                source.command(info!.playing ? 'pause' : 'play')
                          : null,
                      icon: Icon(
                        info?.playing == true ? Icons.pause : Icons.play_arrow,
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      key: const ValueKey('desktop-outputs-player-next'),
                      tooltip: tr('Weiter'),
                      onPressed: enabled ? () => source.command('next') : null,
                      icon: const Icon(Icons.skip_next),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
