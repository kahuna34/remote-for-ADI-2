part of '../eq_page.dart';

// Device band indices stay intact: Bass, bands 1–5, Treble.
const desktopEqBandOrder = [5, 0, 1, 2, 3, 4, 6];

extension _DesktopEq on _EqPageState {
  Future<void> _openDesktopFullscreen() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        settings: const RouteSettings(name: 'desktop-eq-fullscreen'),
        builder: (_) => Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: EqPage(
                ctrl: c,
                channelAddr: widget.channelAddr,
                title: widget.title,
                embedded: true,
                desktop: true,
                desktopFullscreen: true,
                initialBand: _band,
                initialRight: _right,
              ),
            ),
          ),
        ),
      ),
    );
  }

  EqHistory get _history => c.eqHistory(widget.channelAddr);

  void _desktopWrite(int address, int index, int raw) =>
      _history.change(() => c.setEq(address, index, raw));

  Future<void> _desktopLoadPreset(int select) async {
    final history = _history;
    final left = _left;
    if (history.busy || !await confirmDesktopEqPresetLoad(context, history)) {
      return;
    }
    if (!mounted || c.hostReconnecting || history != _history) return;
    try {
      await history.load(() => c.loadEqPreset(left, select));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Widget _buildDesktopEq(BuildContext context) => ListenableBuilder(
    listenable: _history,
    builder: (context, _) => Focus(
      autofocus: true,
      onKeyEvent: (_, event) => handleDesktopEqHistoryKey(_history, event),
      child: AbsorbPointer(
        absorbing: _history.loading,
        child: DesktopEqHistoryScope(
          history: _history,
          child: _buildDesktopEqPanel(context),
        ),
      ),
    ),
  );

  Widget _buildDesktopEqPanel(BuildContext context) {
    final enabled = _v(_left, EqIdx2.enable, 0) != 0;
    final bt = _v(_left, EqIdx2.btEnable, 1) != 0;
    final preset = _v(_left, EqIdx2.presetSelect, 0);
    if (_desktopLastPreset != preset) {
      _desktopLastPreset = preset;
      if (preset >= 2 && preset <= 21) _desktopPresetBank = (preset - 2) ~/ 10;
    }
    return Container(
      key: const ValueKey('desktop-eq-panel'),
      decoration: BoxDecoration(
        color: Palette.surf,
        border: Border.all(color: Palette.line),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            key: const ValueKey('desktop-eq-header'),
            height: 60,
            child: Table(
              columnWidths: const {
                0: FlexColumnWidth(),
                1: IntrinsicColumnWidth(),
              },
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                TableRow(
                  children: [
                    SizedBox(
                      height: 28,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Flexible(
                              child: Text(
                                tr('Parametric EQ'),
                                key: const ValueKey('desktop-eq-title'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: dts(16, weight: 600),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Text(
                                widget.title,
                                key: const ValueKey('desktop-eq-output-title'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: dts(11, color: Palette.muted),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 28,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          key: const ValueKey('desktop-eq-controls-primary'),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final redo in [false, true])
                              IconButton(
                                key: ValueKey(
                                  redo ? 'desktop-eq-redo' : 'desktop-eq-undo',
                                ),
                                tooltip: redo
                                    ? tr('Wiederholen')
                                    : tr('Rückgängig'),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 28,
                                  height: 28,
                                ),
                                style: IconButton.styleFrom(
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed:
                                    (redo ? _history.canRedo : _history.canUndo)
                                    ? (redo ? _history.redo : _history.undo)
                                    : null,
                                icon: Icon(
                                  redo
                                      ? Icons.redo_rounded
                                      : Icons.undo_rounded,
                                  size: 18,
                                  color:
                                      (redo
                                          ? _history.canRedo
                                          : _history.canUndo)
                                      ? Palette.text
                                      : Palette.muted,
                                ),
                              ),
                            DesktopToggle(
                              key: const ValueKey('desktop-eq-enable'),
                              label: tr('EQ'),
                              value: enabled,
                              onChanged: c.hostReconnecting
                                  ? null
                                  : (on) => _history.change(
                                      () => c.set(
                                        _left,
                                        EqIdx2.enable,
                                        on ? 1 : 0,
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 12),
                            TextButton(
                              key: const ValueKey('desktop-eq-clear'),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 28),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: c.hostReconnecting
                                  ? null
                                  : _confirmReset,
                              child: Text(tr('Clear'), style: dts(11)),
                            ),
                            if (widget.desktopFullscreen)
                              IconButton(
                                key: const ValueKey('desktop-eq-close'),
                                tooltip: tr('Vollbild schließen'),
                                constraints: const BoxConstraints.tightFor(
                                  width: 28,
                                  height: 28,
                                ),
                                padding: EdgeInsets.zero,
                                style: IconButton.styleFrom(
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () => Navigator.pop(context),
                                icon: const Icon(Icons.close, size: 20),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const TableRow(
                  children: [SizedBox(height: 4), SizedBox(height: 4)],
                ),
                TableRow(
                  children: [
                    SizedBox(
                      height: 28,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Text(
                            '${eqBands.where((b) => !b.isBassTreble).length} ${tr('Bänder')} + B/T · ${tr('Kanal')} ${_dual ? (_right ? tr('R') : tr('L')) : tr('Stereo')} · '
                            '${preset >= 2 && preset <= 21 ? '${(preset - 1).toString().padLeft(2, '0')} ${c.presetName(preset - 2)}' : _presetLabel(preset)}',
                            key: const ValueKey('desktop-eq-subtitle'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: dts(10, color: Palette.muted),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 28,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          key: const ValueKey('desktop-eq-controls-secondary'),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            DesktopToggle(
                              key: const ValueKey('desktop-dual-eq-toggle'),
                              label: tr('Dual EQ'),
                              value: _dual,
                              onChanged: (on) => _history.change(
                                () => c.set(
                                  widget.channelAddr,
                                  widget.channelAddr == Adi2Addr.input
                                      ? 8
                                      : OutIdx.dualEq,
                                  on ? 1 : 0,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              clipBehavior: Clip.antiAlias,
                              decoration: BoxDecoration(
                                border: Border.all(color: Palette.line),
                                borderRadius: BorderRadius.zero,
                              ),
                              child: Row(
                                children: [
                                  for (final right in [false, true])
                                    SizedBox(
                                      width: 30,
                                      height: 28,
                                      child: TextButton(
                                        key: ValueKey(
                                          right
                                              ? 'desktop-eq-right'
                                              : 'desktop-eq-left',
                                        ),
                                        style: TextButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          minimumSize: const Size(30, 28),
                                          shape: const RoundedRectangleBorder(),
                                          backgroundColor:
                                              _dual && _right == right
                                              ? Palette.surf2
                                              : Colors.transparent,
                                        ),
                                        onPressed: _dual
                                            ? () => _desktopRefresh(
                                                () => _right = right,
                                              )
                                            : null,
                                        child: Text(
                                          right ? tr('R') : tr('L'),
                                          style: dts(
                                            12,
                                            color: _dual && _right == right
                                                ? Palette.amber
                                                : Palette.muted,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            DesktopToggle(
                              key: const ValueKey('desktop-bt-toggle'),
                              label: tr('B/T'),
                              value: bt,
                              onChanged: (on) => _history.change(
                                () => c.set(_left, EqIdx2.btEnable, on ? 1 : 0),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) => IconButtonTheme(
                data: IconButtonThemeData(
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    foregroundColor: Palette.muted,
                    minimumSize: const Size.square(24),
                    maximumSize: const Size.square(24),
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                child: EqPlot(
                  height: box.maxHeight,
                  fullscreen: widget.desktopFullscreen,
                  onFullscreen: widget.desktopFullscreen
                      ? null
                      : _openDesktopFullscreen,
                  bandCurves: true,
                  read: c.eqValue,
                  write: _desktopWrite,
                  onEditStart: _history.begin,
                  onEditEnd: _history.end,
                  eqAddr: _eqAddr,
                  btAddr: _left,
                  selected: _band,
                  enabled: enabled,
                  includeBassTreble: bt,
                  glide: c.viaHost
                      ? const Duration(milliseconds: 700)
                      : const Duration(milliseconds: 120),
                  onSelect: (band) => _desktopRefresh(() => _band = band),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: widget.desktopFullscreen ? 194 : 170,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 38,
                  child: Column(
                    children: [
                      SizedBox(
                        height: 24,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            tr('Band'),
                            style: dts(10, color: Palette.muted),
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 50,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '${tr('Filter')}\n${tr('type')}',
                            style: dts(9, color: Palette.muted),
                          ),
                        ),
                      ),
                      for (final label in [
                        '${tr('Freq')}\n${tr('Hz')}',
                        '${tr('Gain')}\n${tr('dB')}',
                        tr('Q'),
                      ])
                        SizedBox(
                          height: widget.desktopFullscreen ? 40 : 32,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              label,
                              style: dts(9, color: Palette.muted),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                for (final i in desktopEqBandOrder)
                  Expanded(child: _desktopBandColumn(i, bt)),
              ],
            ),
          ),
          if (widget.desktopPresets)
            SizedBox(
              key: const ValueKey('desktop-preset-bar'),
              height: 36,
              child: LayoutBuilder(
                builder: (context, box) {
                  final cell = (box.maxWidth - 9 * 4) / 10;
                  return Row(
                    children: [
                      SizedBox(
                        width: 2 * cell + 8,
                        child: Text(
                          tr('Geräte-Presets 1–20'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: dts(10, color: Palette.muted),
                        ),
                      ),
                      SizedBox(
                        key: const ValueKey('desktop-preset-banks'),
                        height: 32,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 4,
                          children: [
                            for (var bank = 0; bank < 2; bank++)
                              SizedBox(
                                width: cell,
                                child: Semantics(
                                  selected: _desktopPresetBank == bank,
                                  child: TextButton(
                                    key: ValueKey('desktop-preset-bank-$bank'),
                                    style: TextButton.styleFrom(
                                      minimumSize: const Size(52, 30),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 2,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      side: BorderSide(
                                        color: _desktopPresetBank == bank
                                            ? Palette.amber
                                            : Colors.transparent,
                                      ),
                                      backgroundColor:
                                          _desktopPresetBank == bank
                                          ? Palette.amber.withValues(
                                              alpha: 0.20,
                                            )
                                          : Colors.transparent,
                                      foregroundColor:
                                          _desktopPresetBank == bank
                                          ? Palette.amber
                                          : Palette.muted,
                                    ),
                                    onPressed: () => _desktopRefresh(
                                      () => _desktopPresetBank = bank,
                                    ),
                                    child: Text(
                                      bank == 0 ? tr('1–10') : tr('11–20'),
                                      style: dts(12),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        key: const ValueKey('desktop-preset-save'),
                        icon: const Icon(Icons.save_outlined, size: 14),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 32),
                          maximumSize: const Size(double.infinity, 32),
                          visualDensity: VisualDensity.standard,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        onPressed: c.hostReconnecting
                            ? null
                            : () => _storePreset(preset),
                        label: Text(tr('Speichern'), style: dts(10)),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: DesktopLoadBtToggle(ctrl: c, leftAddr: _left),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          if (widget.desktopPresets)
            SizedBox(
              height: 54,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var col = 0; col < 10; col++) ...[
                    if (col > 0) const SizedBox(width: 4),
                    Expanded(
                      child: _desktopPreset(
                        _desktopPresetBank * 10 + col,
                        preset,
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _desktopBandColumn(int i, bool bt) {
    final band = eqBands[i];
    final address = band.isBassTreble ? _left : _eqAddr;
    final color = Palette.bands[i];
    final active = !c.hostReconnecting && (!band.isBassTreble || bt);
    final type = band.typeIdx == null ? 0 : _v(address, band.typeIdx!, 0);
    final kind = band.kindFor(type);
    final hasGain = kind != FilterKind.highPass && kind != FilterKind.lowPass;
    Widget cell(
      String key,
      int index,
      int fallback,
      int min,
      int max,
      String Function(int) format,
      int Function(int, int) step, {
      double scale = 1,
      bool enabled = true,
      int Function(double)? snap,
      int Function(int, int)? fineStep,
    }) => SizedBox(
      height: widget.desktopFullscreen ? 40 : 32,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: _DesktopEqCell(
          key: ValueKey('desktop-eq-$i-$key'),
          label: '${tr(band.label)} · ${tr(key)}',
          controls: true,
          onEditStart: _history.begin,
          onEditEnd: _history.end,
          read: () => _v(address, index, fallback),
          write: (raw) {
            if (active && enabled) _desktopWrite(address, index, raw);
          },
          min: min,
          max: max,
          scale: scale,
          color: color,
          format: format,
          step: step,
          fineStep: fineStep,
          enabled: active && enabled,
          snap: snap,
        ),
      ),
    );
    return Column(
      key: ValueKey('desktop-eq-band-${band.label}'),
      children: [
        SizedBox(
          height: 24,
          child: InkWell(
            onTap: () => _desktopRefresh(() => _band = i),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      key: ValueKey('desktop-eq-band-badge-$i'),
                      width: 18,
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: color.withValues(alpha: 0.55),
                        ),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        i < 5
                            ? '${i + 1}'
                            : i == 5
                            ? 'B'
                            : 'T',
                        style: dts(9, color: color, height: 1).copyWith(
                          leadingDistribution: TextLeadingDistribution.even,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      i < 5 ? '${tr('Band')} ${i + 1}' : tr(band.label),
                      key: ValueKey('desktop-eq-band-title-$i'),
                      style: dts(10, color: color, height: 1).copyWith(
                        leadingDistribution: TextLeadingDistribution.even,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height: 30,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
            child: band.types.length <= 1
                ? Container(
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      border: Border.all(color: Palette.line),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: SizedBox.expand(
                      child: CustomPaint(
                        painter: _DesktopFilterSymbol(kind, color),
                      ),
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var k = 0; k < band.types.length; k++)
                        Expanded(
                          child: Tooltip(
                            message: tr(band.types[k].$1),
                            child: Semantics(
                              selected: k == type,
                              button: true,
                              label: tr(band.types[k].$1),
                              child: InkWell(
                                key: ValueKey('desktop-eq-type-$i-$k'),
                                onTap: active
                                    ? () => _desktopWrite(
                                        address,
                                        band.typeIdx!,
                                        k,
                                      )
                                    : null,
                                child: Container(
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: k == type
                                        ? color.withValues(alpha: 0.15)
                                        : const Color(0xFF20272E),
                                    border: Border.all(color: Palette.line),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: SizedBox.expand(
                                    child: CustomPaint(
                                      painter: _DesktopFilterSymbol(
                                        band.types[k].$2,
                                        k == type ? color : Palette.muted,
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
        ),
        SizedBox(
          height: 20,
          child: Center(
            child: Text(
              band.types.isEmpty
                  ? (i == 5 ? tr('Low-Shelf') : tr('High-Shelf'))
                  : tr(band.types[type].$1),
              key: band.types.length <= 1
                  ? ValueKey('desktop-eq-fixed-type-$i')
                  : null,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: dts(
                9,
                color: color,
                height: 1,
              ).copyWith(leadingDistribution: TextLeadingDistribution.even),
            ),
          ),
        ),
        cell(
          'Freq',
          band.freqIdx,
          band.defF,
          band.minF,
          band.maxF,
          (raw) => raw.toString().replaceAllMapped(
            RegExp(r'\B(?=(\d{3})+(?!\d))'),
            (_) => '.',
          ),
          (raw, dir) => stepFreq(band, raw, dir),
          fineStep: (raw, dir) => stepFreqFine(band, raw, dir),
          snap: (v) => snapFreq(band, v),
        ),
        cell(
          'Gain',
          band.gainIdx,
          0,
          eqGainMinRaw,
          eqGainMaxRaw,
          (raw) => fmtGain(raw).replaceAll(' dB', ''),
          (raw, dir) => raw + dir,
          scale: 0.5,
          enabled: hasGain,
        ),
        cell(
          'Q',
          band.qIdx,
          (band.defQ * 10).round(),
          (band.minQ * 10).round(),
          (band.maxQ * 10).round(),
          fmtQ,
          (raw, dir) => raw + dir,
          scale: 0.1,
        ),
      ],
    );
  }

  Widget _desktopPreset(int slot, int preset) => Tooltip(
    message: c.presetName(slot),
    child: OutlinedButton(
      key: ValueKey('desktop-preset-${slot + 1}'),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide(
          color: preset == slot + 2 ? Palette.amber : Palette.line,
        ),
        backgroundColor: preset == slot + 2
            ? Palette.amber.withValues(alpha: 0.10)
            : null,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      onPressed: c.hostReconnecting
          ? null
          : () => unawaited(_desktopLoadPreset(slot + 2)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${slot + 1}'.padLeft(2, '0'),
            textAlign: TextAlign.center,
            style: dts(
              9,
              color: preset == slot + 2 ? Palette.amber : Palette.muted,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            c.presetName(slot),
            key: ValueKey('desktop-preset-name-${slot + 1}'),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: dts(
              9,
              narrow: true,
              color: preset == slot + 2 ? Palette.amber : Palette.text,
            ),
          ),
        ],
      ),
    ),
  );
}

/// Numeric table editing only translates gestures into existing setEq calls.
/// Bounds, device frequency steps and gain ramps remain shared with EqPage.
class _DesktopEqCell extends StatefulWidget {
  const _DesktopEqCell({
    super.key,
    required this.label,
    required this.read,
    required this.write,
    required this.min,
    required this.max,
    required this.scale,
    required this.color,
    required this.format,
    required this.step,
    required this.enabled,
    this.snap,
    this.controls = false,
    this.fineStep,
    this.onEditStart,
    this.onEditEnd,
  });
  final String label;
  final int Function() read;
  final ValueChanged<int> write;
  final int min, max;
  final double scale;
  final Color color;
  final String Function(int) format;
  final int Function(int, int) step;
  final int Function(int, int)? fineStep;
  final int Function(double)? snap;
  final bool enabled;
  final bool controls;
  final VoidCallback? onEditStart, onEditEnd;
  @override
  State<_DesktopEqCell> createState() => _DesktopEqCellState();
}

class _DesktopEqCellState extends State<_DesktopEqCell> {
  final _focus = FocusNode(debugLabel: 'Desktop EQ cell');
  bool _focused = false;
  double _travel = 0;
  int? _target;
  VoidCallback? _endEdit;

  void _finishEdit() {
    _target = null;
    _endEdit?.call();
    _endEdit = null;
  }

  @override
  void dispose() {
    _finishEdit();
    _focus.dispose();
    super.dispose();
  }

  void _step(int direction) {
    if (!widget.enabled) return;
    final raw = widget
        .step(_target ?? widget.read(), direction)
        .clamp(widget.min, widget.max);
    _target = raw;
    widget.write(raw);
  }

  Future<void> _edit() async {
    if (!widget.enabled) return;
    final text = (widget.read() * widget.scale).toStringAsFixed(
      widget.scale == 1 ? 0 : 1,
    );
    int? parse(String? value) {
      final number = double.tryParse((value ?? '').replaceAll(',', '.'));
      if (number == null || !number.isFinite) return null;
      final raw = number / widget.scale;
      if (raw < widget.min || raw > widget.max) return null;
      return widget.snap?.call(raw) ?? raw.round();
    }

    final raw = await showDesktopDialog<int>(
      context: context,
      builder: (_) => _DesktopEqValueDialog(
        label: widget.label,
        initialText: text,
        parse: parse,
        history: DesktopEqHistoryScope.maybeOf(context),
        readHistoryText: () => (widget.read() * widget.scale).toStringAsFixed(
          widget.scale == 1 ? 0 : 1,
        ),
      ),
    );
    if (raw != null && mounted && widget.enabled) widget.write(raw);
  }

  @override
  void didUpdateWidget(_DesktopEqCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      // Disabling Focus otherwise restores the previously focused cell. An
      // arrow key held across a filter change would then edit that parameter.
      if (_focus.hasFocus) {
        _focus.unfocus(disposition: UnfocusDisposition.scope);
      }
      _finishEdit();
      _travel = 0;
    }
  }

  void _singleStep(int direction) {
    _target = null;
    _step(direction);
    _target = null;
  }

  @override
  Widget build(BuildContext context) => TapRegion(
    onTapOutside: (_) {
      if (_focus.hasFocus) _focus.unfocus();
    },
    child: Focus(
      focusNode: _focus,
      canRequestFocus: widget.enabled,
      skipTraversal: !widget.enabled,
      includeSemantics: false,
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: (_, event) {
        if (!widget.enabled || event is KeyUpEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          _focus.unfocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp ||
            event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _singleStep(1);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
            event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _singleStep(-1);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Semantics(
        label: widget.label,
        enabled: widget.enabled,
        focusable: widget.enabled,
        focused: _focused,
        onFocus: widget.enabled ? _focus.requestFocus : null,
        child: DesktopScrollStepper(
          onStep: widget.enabled
              ? (direction) {
                  final current = widget.read();
                  final next = (widget.fineStep ?? widget.step)(
                    current,
                    direction,
                  ).clamp(widget.min, widget.max);
                  if (next != current) widget.write(next);
                }
              : null,
          child: Listener(
            // Pointer edits and +/- keep keyboard control on this cell. Without
            // this, button focus can leave arrow events on the preceding cell.
            onPointerDown: widget.enabled
                ? (event) {
                    final width = context.size?.width ?? 0;
                    if (!widget.controls ||
                        (event.localPosition.dx >= 28 &&
                            event.localPosition.dx <= width - 28)) {
                      _focus.requestFocus();
                    }
                  }
                : null,
            child: GestureDetector(
              onTap: widget.enabled ? _edit : null,
              onVerticalDragStart: widget.enabled
                  ? (_) {
                      widget.onEditStart?.call();
                      _endEdit = widget.onEditEnd;
                      _target = widget.read();
                      _travel = 0;
                    }
                  : null,
              onVerticalDragUpdate: widget.enabled
                  ? (event) {
                      _travel -= event.delta.dy;
                      while (_travel.abs() >= 6) {
                        final dir = _travel > 0 ? 1 : -1;
                        _step(dir);
                        _travel -= dir * 6;
                      }
                    }
                  : null,
              onVerticalDragEnd: (_) => _finishEdit(),
              onVerticalDragCancel: _finishEdit,
              // DecoratedBox keeps the border from insetting the hit targets.
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Palette.surf2.withValues(
                    alpha: widget.enabled ? 0.8 : 0.3,
                  ),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: _focused ? widget.color : Colors.transparent,
                  ),
                ),
                child: LayoutBuilder(
                  builder: (context, box) {
                    final value = Text(
                      widget.enabled ? widget.format(widget.read()) : '—',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      style: dts(
                        box.maxWidth >= 110 ? 12 : 10,
                        height: 1,
                        color: widget.enabled ? Palette.text : Palette.muted,
                      ),
                    );
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.controls) _stepButton(-1),
                        Expanded(
                          child: FittedBox(fit: BoxFit.scaleDown, child: value),
                        ),
                        if (widget.controls) _stepButton(1),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _stepButton(int direction) => SizedBox(
    width: 28,
    child: ExcludeFocus(
      child: _DesktopEqRepeatButton(
        key: ValueKey('${widget.label}-${direction > 0 ? 'plus' : 'minus'}'),
        direction: direction,
        color: widget.color,
        enabled: widget.enabled,
        onStep: () {
          widget.write(
            (widget.fineStep ?? widget.step)(
              widget.read(),
              direction,
            ).clamp(widget.min, widget.max),
          );
        },
      ),
    ),
  );
}

class _DesktopEqValueDialog extends StatefulWidget {
  const _DesktopEqValueDialog({
    required this.label,
    required this.initialText,
    required this.parse,
    this.history,
    this.readHistoryText,
  });
  final String Function()? readHistoryText;
  final String label, initialText;
  final EqHistory? history;
  final int? Function(String?) parse;

  @override
  State<_DesktopEqValueDialog> createState() => _DesktopEqValueDialogState();
}

class _DesktopEqValueDialogState extends State<_DesktopEqValueDialog> {
  final _form = GlobalKey<FormState>();
  final _textFocus = FocusNode();
  // Flutter treats autofocus as internal focus and skips selectAllOnFocus.
  // Seed the selection so the first keystroke also replaces an autofocused value.
  late final _text = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.initialText,
      selection: TextSelection(
        baseOffset: 0,
        extentOffset: widget.initialText.length,
      ),
    ),
  );

  void _selectAll() {
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, widget.parse(_text.text));
    }
  }

  @override
  void dispose() {
    _textFocus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.label),
    content: Form(
      key: _form,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(context),
          const SingleActivator(LogicalKeyboardKey.enter): _submit,
          const SingleActivator(LogicalKeyboardKey.numpadEnter): _submit,
        },
        child: DesktopEqTextHistory(
          history: widget.history,
          readHistoryText: widget.readHistoryText,
          onEscape: () => Navigator.pop(context),
          controller: _text,
          focusNode: _textFocus,
          child: TextFormField(
            focusNode: _textFocus,
            onTapOutside: (_) => _textFocus.unfocus(),
            controller: _text,
            autofocus: true,
            selectAllOnFocus: true,
            onTap: _selectAll,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            textInputAction: TextInputAction.done,
            validator: (value) => widget.parse(value) == null
                ? tr('Wert außerhalb des gültigen Bereichs')
                : null,
            onFieldSubmitted: (_) => _submit(),
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Abbrechen')),
      ),
      FilledButton(onPressed: _submit, child: Text(tr('Übernehmen'))),
    ],
  );
}

class _DesktopFilterSymbol extends CustomPainter {
  const _DesktopFilterSymbol(this.kind, this.color);
  final FilterKind kind;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    switch (kind) {
      case FilterKind.peak:
        path.moveTo(0.12, 0.7);
        path.cubicTo(0.65, 0.7, 0.22, 0.12, 0.5, 0.22);
        path.cubicTo(0.78, 0.12, 0.35, 0.7, 0.88, 0.7);
      case FilterKind.lowShelf:
        path.moveTo(0.12, 0.3);
        path.lineTo(0.35, 0.3);
        path.cubicTo(0.6, 0.3, 0.4, 0.7, 0.65, 0.7);
        path.lineTo(0.88, 0.7);
      case FilterKind.highShelf:
        path.moveTo(0.12, 0.7);
        path.lineTo(0.35, 0.7);
        path.cubicTo(0.6, 0.7, 0.4, 0.3, 0.65, 0.3);
        path.lineTo(0.88, 0.3);
      case FilterKind.highPass:
        path.moveTo(0.12, 0.85);
        path.lineTo(0.5, 0.3);
        path.lineTo(0.88, 0.3);
      case FilterKind.lowPass:
        path.moveTo(0.12, 0.3);
        path.lineTo(0.5, 0.3);
        path.lineTo(0.88, 0.85);
    }
    // Scale the path, not the line width.
    final scaled = path.transform(
      Matrix4.diagonal3Values(size.width, size.height, 1).storage,
    );
    final transformed = scaled.shift(
      Offset(size.width / 2, size.height / 2) - scaled.getBounds().center,
    );
    canvas.drawPath(
      transformed,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3,
    );
  }

  @override
  bool shouldRepaint(_DesktopFilterSymbol oldDelegate) =>
      kind != oldDelegate.kind || color != oldDelegate.color;
}

/// Pointer hold repeats without the tap on release producing an extra step.
class _DesktopEqRepeatButton extends StatefulWidget {
  const _DesktopEqRepeatButton({
    super.key,
    required this.direction,
    required this.color,
    required this.enabled,
    required this.onStep,
  });
  final int direction;
  final Color color;
  final bool enabled;
  final VoidCallback onStep;
  @override
  State<_DesktopEqRepeatButton> createState() => _DesktopEqRepeatButtonState();
}

class _DesktopEqRepeatButtonState extends State<_DesktopEqRepeatButton> {
  Timer? _delay, _repeat;
  bool _held = false;
  void _stop() {
    _delay?.cancel();
    _repeat?.cancel();
  }

  void _start() {
    if (!widget.enabled) return;
    _stop();
    _held = false;
    _delay = Timer(const Duration(milliseconds: 350), () {
      _held = true;
      widget.onStep();
      _repeat = Timer.periodic(const Duration(milliseconds: 80), (_) {
        if (widget.enabled) {
          widget.onStep();
        } else {
          _stop();
        }
      });
    });
  }

  @override
  void didUpdateWidget(_DesktopEqRepeatButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _stop();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      if (event.buttons == kPrimaryButton) _start();
    },
    onPointerUp: (_) => _stop(),
    onPointerCancel: (_) {
      _stop();
      _held = false;
    },
    child: IconButton(
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.expand(),
      style: IconButton.styleFrom(
        minimumSize: Size.zero,
        maximumSize: Size.infinite,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
      ),
      tooltip: widget.direction > 0 ? tr('Erhöhen') : tr('Verringern'),
      onPressed: widget.enabled
          ? () {
              if (!_held) widget.onStep();
              _held = false;
            }
          : null,
      icon: Icon(
        widget.direction > 0 ? Icons.add : Icons.remove,
        size: 12,
        color: widget.color,
      ),
    ),
  );
}
