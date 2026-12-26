import 'clip_indicator.dart';
import 'meter_value_field.dart';
import 'desktop/desktop_sync_data.dart';
import 'desktop/desktop_popup.dart';
import 'desktop/desktop_loopback_flow.dart';
import '../device/loopback_routing.dart';
import '../analyzer/analyzer_controller.dart';
import '../analyzer/analyzer_multichannel.dart';
import '../analyzer/analyzer_routing.dart';
import '../desktop/desktop_windows.dart';
import '../media/now_playing.dart';
import '../media/player_source.dart';
import 'analyzer_panel.dart';
import 'loopback_feedback.dart';
import 'device_setup_section.dart';
import 'desktop/desktop_widgets.dart';
import 'desktop/desktop_meter.dart';
import 'desktop/desktop_level_data.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;

import '../l10n/l10n.dart';
import '../app_settings.dart';
import '../main_view_colors.dart';
import 'main_view_control_surface.dart';
import '../device/adi2_controller.dart';
import '../device/volume_options.dart';
import '../eq/eq_model.dart';
import '../eq/eq_library.dart';
import '../eq/eq_editor_buffer.dart';
import '../easy/easy_layout.dart';
import '../easy/easy_long_press.dart';
import 'easy_tile_grid.dart';
import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';
import '../protocol/usb_record_channels.dart';
import 'eq_page.dart';
import 'param_tile.dart';
import 'source_option.dart';
import 'protection_page.dart';
import 'signal_flow.dart';
import 'signal_flow_data.dart';
import 'theme.dart';
import '../desktop/host_interface.dart';
import 'volume_ring.dart';
import 'responsive_layout.dart';

part 'easy_mode_panel.dart';
part 'desktop/desktop_overview.dart';
part 'desktop/desktop_channel_strip.dart';

class OutputInfo {
  const OutputInfo(this.address, this.name, this.phones);
  final int address;
  final String name;
  final bool phones;
}

String _sourceHint(String source) => trf(
  'Quelle ist {quelle}, nicht USB. Wiedergabe vom Computer ist an diesem Ausgang nicht zu hören.',
  {'quelle': source},
);

List<OutputInfo> outputsFor(Adi2Variant v) => [
  OutputInfo(Adi2Addr.line, tr('Line Out'), false),
  OutputInfo(Adi2Addr.ph12, v.isDac ? tr('Phones') : tr('Phones 1/2'), true),
  if (v.hasPhones34)
    OutputInfo(Adi2Addr.ph34, v.isDac ? tr('IEM') : tr('Phones 3/4'), true),
];

/// Hauptansicht: ein Ausgang zur Zeit, Lautstärke-Ring, Tasten.
class OutputsPage extends StatefulWidget {
  const OutputsPage({
    super.key,
    required this.ctrl,
    this.easyLayout,
    this.useFreedSpace = false,
    this.onOutputSelected,
    this.onEditTile,
    this.onPinTile,
    this.onMoveTile,
    this.editorOutput,
    this.previewTile,
    this.previewColor = EasyTileColor.graphite,
    this.desktopAnalyzer,
    this.desktopOutputsOnly = false,
    this.desktopNowPlaying,
    this.onManageSetups,
  });
  final Adi2Controller ctrl;
  final AnalyzerController? desktopAnalyzer;
  final bool desktopOutputsOnly;
  final NowPlaying? desktopNowPlaying;
  final VoidCallback? onManageSetups;
  final VoidCallback? onOutputSelected;
  final EasyLayout? easyLayout;

  /// Renders one operating tile without panel padding or editor overlays.
  /// Preview surfaces are always decorative and ignore all pointer input.
  final EasyTile? previewTile;
  final EasyTileColor previewColor;

  /// Local editor selection; does not change the connected device selection.
  final int? editorOutput;

  /// Player/Status belegen keinen Platz oberhalb der Hauptansicht.
  final bool useFreedSpace;
  final ValueChanged<int>? onEditTile;
  final ValueChanged<int>? onPinTile;
  final void Function(int, int, int)? onMoveTile;

  @override
  State<OutputsPage> createState() => _OutputsPageState();
}

class _OutputsPageState extends State<OutputsPage> {
  final Map<int, int> _lastCrossfeed = {}; // letzte aktive Stufe je Ausgang
  bool _recallFlash = false; // kurzes Aufleuchten beim Abrufen
  Timer? _repeat; // Gemeinsame Wiederholung für die Schrittregler
  bool _holdingUp = false;
  bool _refPending = false;
  bool _inputsBlocked = false;
  int _inputGeneration = 0;

  @override
  void initState() {
    super.initState();
    _inputsBlocked = c.hostReconnecting;
    c.addListener(_connectionChanged);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_globalPointer);
  }

  /// Finger, die gerade irgendwo auf dem Bildschirm liegen. Eine
  /// Wiederholung (Gedrückthalten) läuft nur, solange mindestens einer
  /// aufliegt – auch wenn das Loslassen die Taste selbst nie erreicht
  /// (z. B. weil sich das Layout währenddessen neu aufbaut).
  final Set<int> _pointersDown = {};

  void _globalPointer(PointerEvent e) {
    if (e is PointerDownEvent) {
      _pointersDown.add(e.pointer);
    } else if (e is PointerUpEvent || e is PointerCancelEvent) {
      _pointersDown.remove(e.pointer);
      if (_pointersDown.isEmpty && _repeat != null) _stopRepeat(_repeatAddress);
    }
  }

  @override
  void didUpdateWidget(OutputsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ctrl != c) {
      oldWidget.ctrl.removeListener(_connectionChanged);
      c.addListener(_connectionChanged);
      _inputGeneration++;
      _repeat?.cancel();
      _holdingUp = false;
      _inputsBlocked = c.hostReconnecting;
    }
  }

  void _connectionChanged() {
    final blocked = c.hostReconnecting;
    if (blocked && !_inputsBlocked) {
      _inputGeneration++;
      _repeat?.cancel();
      _repeat = null;
      if (_holdingUp) setState(() => _holdingUp = false);
    }
    _inputsBlocked = blocked;
  }

  /// Gedrückthalten: leiser alle 150 ms (≈3,3 dB/s), lauter alle 250 ms
  /// (≈2 dB/s, zusätzlich vom Lautstärkeschutz gebremst). Jeder Schritt
  /// geht vom Ist-Wert am Gerät aus, damit sich nichts aufstaut.
  int _repeatAddress = 0;

  /// Höchstdauer einer Wiederholung; danach muss neu gedrückt werden.
  static const _maxRepeat = Duration(seconds: 8);

  void _startRepeat(int a, int step, {VoidCallback? onStep}) {
    if (c.hostReconnecting) return;
    _repeat?.cancel();
    _repeatAddress = a;
    final period = step > 0 ? 250 : 150;
    var ticks = 0;
    if (onStep == null && step > 0) setState(() => _holdingUp = true);
    _repeat = Timer.periodic(Duration(milliseconds: period), (_) {
      if (!mounted) return;
      // Sicherheit: ohne aufliegenden Finger oder nach der Höchstdauer endet
      // jede Wiederholung sofort, eine laufende Anhebung wird gestoppt.
      ticks++;
      if (_pointersDown.isEmpty || ticks * period > _maxRepeat.inMilliseconds) {
        _stopRepeat(a);
        c.stopVolumeRamp(a);
        return;
      }
      if (onStep != null) {
        onStep();
      } else {
        final now = c.valueOr(a, OutIdx.volume, -1145);
        c.setVolume(a, now + step);
      }
    });
  }

  void _stopRepeat(int a) {
    _repeat?.cancel();
    _repeat = null;
    if (_holdingUp) {
      c.stopVolumeRamp(a);
      setState(() => _holdingUp = false);
    }
  }

  Timer? _flashTimer;

  /// Ref-Level erst nach Bestätigung umschalten; Lautstärke-Ausgleich
  /// ist vorausgewählt.
  Future<void> _confirmRef(OutputInfo o, int index) async {
    if (c.hostReconnecting) return;
    final generation = _inputGeneration;
    final v = c.variant!;
    final defRef = outputParams(
      v,
      phones: o.phones,
      ess: c.hasEss,
      basicMode: c.reportedBasicMode,
    ).firstWhere((d) => d.index == OutIdx.refLevel);
    final cur = c.valueOr(o.address, OutIdx.refLevel, 0);
    final table = refTable(v, o.address);
    final delta = (index < table.length && cur < table.length)
        ? table[index] - table[cur]
        : 0.0;
    var compensate = true;
    final ok = await showDesktopDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(
            trf('Ref Level auf {neu} umschalten?', {
              'neu': defRef.format(index),
            }),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                delta > 0
                    ? trf('{ausgang} wird dadurch {db} dB lauter.', {
                        'ausgang': o.name,
                        'db': delta.toStringAsFixed(0),
                      })
                    : trf('{ausgang} wird dadurch {db} dB leiser.', {
                        'ausgang': o.name,
                        'db': (-delta).toStringAsFixed(0),
                      }),
                style: ts(15, color: Palette.muted, height: 1.4),
              ),
              if (delta != 0)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: compensate,
                  onChanged: (x) => setD(() => compensate = x ?? true),
                  title: Text(
                    tr('Lautstärke ausgleichen (gleich laut bleiben)'),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Abbrechen')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Umschalten')),
            ),
          ],
        ),
      ),
    );
    if (ok == true &&
        mounted &&
        generation == _inputGeneration &&
        !c.hostReconnecting) {
      if (c.value(o.address, OutIdx.autoRef) == 1) {
        c.set(o.address, OutIdx.autoRef, 0);
      }
      c.setRefLevel(o.address, index, compensate: compensate);
    }
  }

  /// Bedingung der automatischen Stummschaltung für die Mute-Taste,
  /// z. B. "(Phones)". Nur bei Line Out.
  String? _muteCondition(int a) {
    final v = c.variant;
    if (v == null || a != Adi2Addr.line) return null;
    if (v.isDac) {
      final m = c.valueOr(Adi2Addr.device, 1, 0);
      if (m == 0) return null;
      final d = deviceParams(v).firstWhere((x) => x.index == 1);
      return '(${d.format(m)})';
    }
    final p12 =
        c.valueOr(Adi2Addr.device, 11, 0) != 0 &&
        c.valueOr(Adi2Addr.device, 8, 0) != 0; // Ph 1/2 nur mit Dual Phones
    final p34 = c.valueOr(Adi2Addr.device, 12, 0) != 0;
    if (p12 && p34) return '(Ph 1/2+3/4)';
    if (p12) return '(Ph 1/2)';
    if (p34) return '(Ph 3/4)';
    return null;
  }

  bool _fixedRef(OutputInfo o) => refTable(c.variant!, o.address).length == 1;

  String _fixedRefLabel(OutputInfo o) => trf('{wert} dBu', {
    'wert': refDbu(
      c.variant!,
      o.address,
      c.value(o.address, OutIdx.refLevel),
    )!.toStringAsFixed(0).replaceAll('-', '−'),
  });

  void _showFixedRef() => ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(tr('Fester Pegel beim IEM-Ausgang')),
      duration: const Duration(seconds: 2),
    ),
  );

  /// Ref-Level wählen (Kacheln), danach Bestätigung.
  Future<void> _pickRef(OutputInfo o) async {
    if (c.hostReconnecting) return;
    final generation = _inputGeneration;
    if (_fixedRef(o)) {
      _showFixedRef();
      return;
    }
    final v = c.variant!;
    final d = outputParams(
      v,
      phones: o.phones,
      ess: c.hasEss,
      basicMode: c.reportedBasicMode,
    ).firstWhere((x) => x.index == OutIdx.refLevel);
    final cur = c.valueOr(o.address, OutIdx.refLevel, 0);
    final autoRef = c.value(o.address, OutIdx.autoRef);
    // DAC: Line-Pegel gelten für RCA, XLR liegt 6 dB höher.
    final rca = v.isDac && o.address == Adi2Addr.line;

    final picked = usesDesktopPopups
        ? await showDesktopChoice<int>(
            context: context,
            title: trf('Ref Level, {ausgang}', {'ausgang': o.name}),
            value: autoRef == 1 ? -1 : cur,
            items: [
              if (autoRef != null) DesktopChoiceItem(-1, tr('Auto Ref Level')),
              for (var i = d.min; i <= d.max; i++)
                DesktopChoiceItem(
                  i,
                  rca ? '${d.format(i)} ${_refXlr(o, i)}' : d.format(i),
                ),
            ],
          )
        : await showDesktopPopup<int>(
            context: context,
            builder: (ctx) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      trf('Ref Level, {ausgang}', {
                        'ausgang': rca ? '${o.name} RCA' : o.name,
                      }),
                      style: ts(18, weight: 600),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (autoRef != null)
                          designChoiceChip(
                            label: Text(tr('Auto')),
                            selected: autoRef == 1,
                            onSelected: (_) => Navigator.pop(ctx, -1),
                            selectedColor: Palette.amber,
                            backgroundColor: Palette.bg,
                            labelStyle: ts(
                              14,
                              weight: 600,
                              color: autoRef == 1 ? Palette.bg : Palette.text,
                            ),
                            showCheckmark: false,
                          ),
                        for (var i = d.min; i <= d.max; i++)
                          designChoiceChip(
                            label: rca
                                ? Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(d.format(i)),
                                      Text(
                                        _refXlr(o, i),
                                        style: ts(
                                          11,
                                          color: Palette.muted,
                                          narrow: true,
                                        ),
                                      ),
                                    ],
                                  )
                                : Text(d.format(i)),
                            selected: i == cur && autoRef != 1,
                            onSelected: i == cur && autoRef != 1
                                ? null
                                : (_) => Navigator.pop(ctx, i),
                            selectedColor: Palette.surf2,
                            backgroundColor: Palette.bg,
                            side: BorderSide(
                              color: i == cur ? Palette.amber : Palette.line,
                            ),
                            labelStyle: ts(14, weight: i == cur ? 600 : 500),
                            showCheckmark: false,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
    if (picked == null ||
        !mounted ||
        generation != _inputGeneration ||
        c.hostReconnecting) {
      return;
    }
    await _selectRef(o, picked);
  }

  String _refXlr(OutputInfo o, int index) {
    final r = refDbu(c.variant!, o.address, index);
    if (r == null) return '';
    final x = r + 6;
    final t =
        (x == x.roundToDouble() ? x.toStringAsFixed(0) : x.toStringAsFixed(1))
            .replaceAll('.', ',');
    return '(XLR ${x > 0 ? '+' : ''}$t dBu)';
  }

  /// Gemeinsamer Auswahlweg für Sheet und Custom-Segmente.
  Future<void> _selectRef(OutputInfo o, int picked) async {
    if (_refPending || c.hostReconnecting) return;
    if (picked == -1) {
      c.set(o.address, OutIdx.autoRef, 1);
      return;
    }
    if (picked == c.value(o.address, OutIdx.refLevel) &&
        c.value(o.address, OutIdx.autoRef) != 1) {
      return;
    }
    _refPending = true;
    try {
      await _confirmRef(o, picked);
    } finally {
      _refPending = false;
    }
  }

  /// Aktueller Ausgangspegel in dBu; DAC-Line mit RCA und XLR (+6 dB).
  String? _levelText(Adi2Variant v, int a, int volRaw) {
    final ref = refDbu(v, a, c.value(a, OutIdx.refLevel));
    if (ref == null) return null;
    String f(double x) =>
        '${x > 0 ? '+' : ''}${x.toStringAsFixed(1).replaceAll('.', ',')} dBu';
    final dbu = volRaw / 10 + ref;
    if (v.isDac && a == Adi2Addr.line) {
      return 'RCA ${f(dbu)}\nXLR ${f(dbu + 6)}';
    }
    return f(dbu);
  }

  void _flashRecall() {
    _flashTimer?.cancel();
    setState(() => _recallFlash = true);
    _flashTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _recallFlash = false);
    });
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_globalPointer);
    c.removeListener(_connectionChanged);
    if (_repeat != null) c.stopVolumeRamp(_repeatAddress);
    _repeat?.cancel();
    _flashTimer?.cancel();
    super.dispose();
  }

  // Gewählter Ausgang liegt im Controller, damit er beim Neuaufbau der
  // Ansicht (z. B. beim Einstecken eines Kopfhörers) erhalten bleibt.
  int get _sel => c.selectedOutput ?? -1;
  set _sel(int v) => c.selectedOutput = v;

  void _selectEasyOutput(int address) {
    c.stopVolumeRamp(_sel);
    setState(() => _sel = address);
    widget.onOutputSelected?.call();
  }

  Adi2Controller get c => widget.ctrl;

  OutputInfo _current(List<OutputInfo> outs) {
    final hit = outs.where((o) => o.address == _sel);
    if (hit.isNotEmpty) return hit.first;
    // Standard: Kopfhörer – beim DAC "Phones", sonst "Phones 3/4"
    final def = c.variant!.isDac
        ? outs.firstWhere((o) => o.address == Adi2Addr.ph12)
        : outs.last;
    _sel = def.address;
    return def;
  }

  void _storeRecall(int a, int raw) {
    c.setRecall(a, raw);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            hostHasInterface
                ? trf(
                    'Recall gespeichert: {wert}. Klicken stellt ihn wieder ein, Rechtsklick öffnet die Einstellungen zum Überschreiben.',
                    {'wert': fmtDb(raw / 10)},
                  )
                : trf(
                    'Recall gespeichert: {wert}. Tippen stellt ihn wieder ein, lang drücken überschreibt.',
                    {'wert': fmtDb(raw / 10)},
                  ),
          ),
        ),
      );
  }

  /// Einstellungen zu einer Kurzwahltaste als Blatt von unten.
  Future<void> _paramSheet(
    String title,
    int address,
    List<ParamDef> defs, {
    String? note,
  }) {
    if (usesDesktopPopups) {
      return showDesktopPopup<void>(
        context: context,
        builder: (ctx) => ListenableBuilder(
          listenable: c,
          builder: (ctx, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: (usesDesktopPopups ? dts : ts)(18, weight: 600),
              ),
              if (note != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    note,
                    style: (usesDesktopPopups ? dts : ts)(
                      13,
                      color: Palette.muted,
                    ),
                  ),
                ),
              for (final d in defs)
                ParamTile(
                  ctrl: c,
                  address: address,
                  def: d,
                  desktop: true,
                  choiceButtons: true,
                ),
            ],
          ),
        ),
      );
    }
    return showDesktopPopup<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (ctx, sc) => ListenableBuilder(
          listenable: c,
          builder: (ctx, _) => ListView(
            controller: sc,
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewPaddingOf(ctx).bottom + 12,
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  title,
                  style: (usesDesktopPopups ? dts : ts)(18, weight: 600),
                ),
              ),
              if (note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    note,
                    style: (usesDesktopPopups ? dts : ts)(
                      13,
                      color: Palette.muted,
                      height: 1.4,
                    ),
                  ),
                ),
              for (final d in defs)
                ParamTile(ctrl: c, address: address, def: d),
            ],
          ),
        ),
      ),
    );
  }

  void _linkSheet(List<OutputInfo> outs, int current) {
    final dualOff = !c.variant!.isDac && c.valueOr(Adi2Addr.device, 8, 0) == 0;
    // Aktuellen Ausgang direkt vormerken, wenn noch nichts gekoppelt ist.
    if (c.opts.linked.isEmpty) c.setLinked(current, true);
    showDesktopPopup<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListenableBuilder(
          listenable: c,
          builder: (ctx, _) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('Link Volume'),
                  style: (usesDesktopPopups ? dts : ts)(18, weight: 600),
                ),
                const SizedBox(height: 4),
                Text(
                  tr(
                    'Gekoppelte Ausgänge ändern ihre Lautstärke gemeinsam um denselben Betrag. Jedes Volume Limit gilt weiter.',
                  ),
                  style: (usesDesktopPopups ? dts : ts)(
                    13,
                    color: Palette.muted,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final x in outs)
                      if (!(dualOff && x.address == Adi2Addr.ph12))
                        designFilterChip(
                          label: Text(x.name),
                          selected: c.opts.linked.contains(x.address),
                          onSelected: (on) => c.setLinked(x.address, on),
                          checkmarkColor: Palette.amber,
                          selectedColor: Palette.surf2,
                          backgroundColor: Palette.bg,
                          side: BorderSide(
                            color: c.opts.linked.contains(x.address)
                                ? Palette.amber
                                : Palette.line,
                          ),
                          labelStyle: (usesDesktopPopups ? dts : ts)(
                            14,
                            weight: 500,
                          ),
                        ),
                  ],
                ),
                const SizedBox(height: 8),
                if (c.opts.linked.length < 2)
                  Text(
                    tr('Mindestens zwei Ausgänge wählen.'),
                    style: (usesDesktopPopups ? dts : ts)(
                      13,
                      color: Palette.amber,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _phonesSheet() {
    final v = c.variant!;
    _paramSheet(
      tr('Kopfhörer-Ausgänge'),
      Adi2Addr.device,
      deviceParams(v).where((d) => d.index == 8 || d.index == 9).toList(),
      note: tr(
        'Mit Dual Phones ist zusätzlich Phones 1/2 aktiv, z. B. für zwei Kopfhörer. Bal. TRS Phones nutzt beide Buchsen für einen symmetrischen Kopfhörer.',
      ),
    );
  }

  void _dimInfo() {
    if (usesDesktopPopups) {
      showDesktopPopup<void>(
        context: context,
        builder: (_) => DesktopSettingsGroup(
          title: tr('Dim'),
          children: [
            Text(
              tr(
                'Dim senkt die Lautstärke um 20 dB. Am Gerät gibt es dafür keine Einstellungen.',
              ),
            ),
          ],
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            tr(
              'Dim senkt die Lautstärke um 20 dB. Am Gerät gibt es dafür keine Einstellungen.',
            ),
          ),
        ),
      );
  }

  void _muteSheet() {
    final v = c.variant!;
    final keep = v.isDac ? {1} : {10, 11, 12};
    _paramSheet(
      tr('Mute und Umschalten'),
      Adi2Addr.device,
      deviceParams(v).where((d) => keep.contains(d.index)).toList(),
      note: tr(
        'Legt fest, wann Line Out stumm geschaltet wird, wenn Kopfhörer eingesteckt sind, und wie das Umschalten Phones/Line arbeitet.',
      ),
    );
  }

  void _recallSheet(int a, String name) {
    showDesktopPopup<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListenableBuilder(
          listenable: c,
          builder: (ctx, _) {
            final r = c.opts.of(a).recallRaw;
            final cur = c.valueOr(a, OutIdx.volume, -300);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text(
                    trf('Recall, {name}', {'name': name}),
                    style: (usesDesktopPopups ? dts : ts)(18, weight: 600),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    tr(
                      'Tippen auf „Recall“ stellt diesen Wert ein, beim Anheben langsam.',
                    ),
                    style: (usesDesktopPopups ? dts : ts)(
                      13,
                      color: Palette.muted,
                      height: 1.4,
                    ),
                  ),
                ),
                ListTile(
                  title: Text(tr('Gespeicherter Wert')),
                  trailing: Text(
                    r == null ? tr('keiner') : fmtDb(r / 10),
                    style: (usesDesktopPopups ? dts : ts)(
                      15,
                      weight: 500,
                      color: Palette.amber,
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.save_outlined),
                  title: Text(
                    trf('Aktuelle Lautstärke speichern ({wert})', {
                      'wert': fmtDb(cur / 10),
                    }),
                  ),
                  onTap: () {
                    c.setRecall(a, cur);
                    Navigator.pop(ctx);
                  },
                ),
                if (r != null)
                  ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: Text(tr('Löschen')),
                    onTap: () {
                      c.setRecall(a, null);
                      Navigator.pop(ctx);
                    },
                  ),
                const SizedBox(height: 8),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _pickChoice(int a, ParamDef d) async {
    if (d.index == OutIdx.source && c.outputSourceFollowsLine(a)) return;
    if (d.index == OutIdx.daFilter && c.outputDaFilterFollowsLine(a)) return;
    if (d.index == OutIdx.source) d = c.outputSourceDefinitionFor(a);
    final cur = d.index == OutIdx.daFilter
        ? c.outputDaFilterValue(a) ?? d.def
        : c.valueOr(a, d.index, d.def);
    final picked = usesDesktopPopups
        ? await showDesktopChoice<int>(
            context: context,
            title: d.index == OutIdx.source && cur > d.max
                ? '${tr(d.name)} · ${c.formatOutputSource(a)}'
                : tr(d.name),
            value: cur,
            items: [
              for (var i = d.min; i <= d.max; i++)
                DesktopChoiceItem(
                  i,
                  d.index == OutIdx.source
                      ? c.formatOutputSource(a, raw: i)
                      : d.format(i),
                  enabled: !c.isParamValueDisabled(a, d.index, i),
                  disabledReason: d.index == OutIdx.source
                      ? c.sourceDisabledReason(a, i)
                      : null,
                ),
            ],
          )
        : await showDesktopPopup<int>(
            context: context,
            isScrollControlled: d.index == OutIdx.source,
            builder: (ctx) => ListenableBuilder(
              listenable: c,
              builder: (ctx, _) => SafeArea(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(d.name),
                          style: (usesDesktopPopups ? dts : ts)(
                            18,
                            weight: 600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (d.index == OutIdx.source && cur > d.max)
                          Text(
                            c.formatOutputSource(a),
                            style: (usesDesktopPopups ? dts : ts)(14),
                          ),
                        if (d.index == OutIdx.source)
                          ParamChoices(
                            labels: [
                              for (var i = d.min; i <= d.max; i++)
                                c.formatOutputSource(a, raw: i),
                            ],
                            selected: cur - d.min,
                            disabledIndices: {
                              for (var i = d.min; i <= d.max; i++)
                                if (c.isParamValueDisabled(a, d.index, i))
                                  i - d.min,
                            },
                            disabledReasons: [
                              for (var i = d.min; i <= d.max; i++)
                                c.sourceDisabledReason(a, i),
                            ],
                            onSelected: (i) => Navigator.pop(ctx, i + d.min),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (var i = d.min; i <= d.max; i++)
                                designChoiceChip(
                                  label: Text(d.format(i)),
                                  selected: i == cur,
                                  onSelected:
                                      i == cur ||
                                          c.isParamValueDisabled(a, d.index, i)
                                      ? null
                                      : (_) => Navigator.pop(ctx, i),
                                  selectedColor: Palette.surf2,
                                  backgroundColor: Palette.bg,
                                  side: BorderSide(
                                    color:
                                        i == cur &&
                                            !c.isParamValueDisabled(
                                              a,
                                              d.index,
                                              i,
                                            )
                                        ? Palette.amber
                                        : Palette.line,
                                  ),
                                  labelStyle: (usesDesktopPopups ? dts : ts)(
                                    14,
                                    weight: i == cur ? 600 : 500,
                                    color: c.isParamValueDisabled(a, d.index, i)
                                        ? Palette.muted.withValues(alpha: 0.45)
                                        : Palette.text,
                                  ),
                                  showCheckmark: false,
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
    if (picked != null && mounted) {
      if (d.index == OutIdx.crossfeed && picked > 0) {
        _lastCrossfeed[a] = picked;
      }
      c.set(a, d.index, picked);
    }
  }

  void _stepTone(int address, EqBandDef band, int step) {
    if (c.valueOr(address, EqIdx2.btEnable, 1) == 0) return;
    final raw = c.eqValue(address, band.gainIdx) ?? 0;
    c.setEq(
      address,
      band.gainIdx,
      (raw + step).clamp(eqGainMinRaw, eqGainMaxRaw),
    );
  }

  void _toneSheet(OutputInfo output, EqBandDef band) {
    final address = output.address + 1;
    showDesktopPopup<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          child: ListenableBuilder(
            listenable: c,
            builder: (_, _) => EqBandControls(
              band: eqBands.indexOf(band),
              address: address,
              read: c.eqValue,
              write: c.setEq,
              bassTrebleEnabled: c.valueOr(address, EqIdx2.btEnable, 1) != 0,
              onBassTrebleEnabled: (on) =>
                  c.set(address, EqIdx2.btEnable, on ? 1 : 0),
            ),
          ),
        ),
      ),
    );
  }

  Widget _toneControl(
    OutputInfo output,
    EqBandDef band,
    bool compact, {
    double growth = 0,
  }) {
    final address = output.address + 1;
    final enabled = c.valueOr(address, EqIdx2.btEnable, 1) != 0;
    if (hostHasInterface) {
      return MainViewControlSurface(
        id: band == eqBands.last
            ? MainViewControl.treble
            : MainViewControl.bass,
        materialKey: ValueKey('${band.label}-tile'),
        color: Palette.surf,
        shape: _controlShape,
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: double.infinity,
          child: Opacity(
            opacity: enabled ? 1 : 0.45,
            child: _HostControlSlider(
              key: ValueKey((c, address, band.gainIdx)),
              // Ziel statt Gerätewert: die Schutzrampe (+0,5 dB je Takt)
              // ließe den Fader sonst zurückspringen und nachkriechen.
              raw: c.eqValue(address, band.gainIdx) ?? 0,
              min: eqGainMinRaw,
              max: eqGainMaxRaw,
              enabled: enabled && !c.hostReconnecting,
              label: tr(band.label),
              name: band.label,
              format: fmtGain,
              vertical: true,
              onSettings: () => _toneSheet(output, band),
              onWrite: (raw) {
                if (!c.hostReconnecting &&
                    c.valueOr(address, EqIdx2.btEnable, 1) != 0) {
                  c.setEq(address, band.gainIdx, raw);
                }
              },
            ),
          ),
        ),
      );
    }
    void step(int direction) => _stepTone(address, band, direction);
    // Desktop: immer die kompakte Form (Wert oben bei der Bezeichnung). Beim
    // Ziehen der Fenstergröße wechselte sonst der Aufbau von Bass/Treble.
    final topValue = isTablet(context) && (compact || hostHasInterface);
    final label = Text(
      tr(band.label),
      maxLines: 1,
      style: buttonLabelStyle(context),
    );
    final control = MainViewControlSurface(
      id: band == eqBands.last ? MainViewControl.treble : MainViewControl.bass,
      materialKey: ValueKey('${band.label}-tile'),
      color: Palette.surf,
      shape: _controlShape,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: isTablet(context) ? 64 : (compact ? 56 : 64),
        child: Opacity(
          opacity: c.valueOr(address, EqIdx2.btEnable, 1) == 0 ? 0.45 : 1,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                key: ValueKey('${band.label}-settings'),
                onLongPress: () => _toneSheet(output, band),
                child: SizedBox(
                  height: isTablet(context)
                      ? 48 * MediaQuery.textScalerOf(context).scale(1)
                      : (compact ? 20 : _controlHeight) + 10 * growth,
                  child: topValue
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            label,
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: MeterValueField(
                                samples: const ['−19,9 dB', '+19,9 dB'],
                                child: Text(
                                  fmtGain(
                                    c.eqValue(address, band.gainIdx) ?? 0,
                                  ),
                                  key: ValueKey('${band.label}-value'),
                                  maxLines: 1,
                                  style: buttonStatusStyle(
                                    context,
                                    active: true,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )
                      : Center(child: label),
                ),
              ),
              const Divider(height: 1),
              _stepButton(
                output.address,
                band.label,
                1,
                () => step(1),
                enabled: enabled,
                width: isTablet(context) ? 64 : (compact ? 56 : 64),
                height: 48 + 6 * growth,
              ),
              if (!topValue) ...[
                const Divider(height: 1),
                SizedBox(
                  height: (compact ? 20 : _controlHeight) + 10 * growth,
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: MeterValueField(
                          samples: const ['−19,9 dB', '+19,9 dB'],
                          child: Text(
                            fmtGain(c.eqValue(address, band.gainIdx) ?? 0),
                            key: ValueKey('${band.label}-value'),
                            style: buttonStatusStyle(context, active: true),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              const Divider(height: 1),
              _stepButton(
                output.address,
                band.label,
                -1,
                () => step(-1),
                enabled: enabled,
                width: isTablet(context) ? 64 : (compact ? 56 : 64),
                height: 48 + 6 * growth,
              ),
            ],
          ),
        ),
      ),
    );
    return isTablet(context)
        ? Center(child: control)
        : FittedBox(fit: BoxFit.scaleDown, child: control);
  }

  Widget _stepButton(
    int address,
    String name,
    int step,
    VoidCallback onStep, {
    double width = 44,
    double height = _controlHeight,
    bool enabled = true,
  }) {
    return SizedBox(
      width: isTablet(context) ? math.max(48, width) : width,
      height: height,
      child: GestureDetector(
        onLongPressStart: enabled
            ? (_) => _startRepeat(address, step, onStep: onStep)
            : null,
        onLongPressEnd: (_) => _stopRepeat(address),
        onLongPressCancel: () => _stopRepeat(address),
        child: InkWell(
          key: ValueKey('$name-${step > 0 ? 'plus' : 'minus'}'),
          onTap: enabled ? onStep : null,
          child: Center(
            child: Text(
              step > 0 ? '+' : '−',
              style: buttonLabelStyle(context).copyWith(color: Palette.muted),
            ),
          ),
        ),
      ),
    );
  }

  /// Host-Hauptansicht: Balance über die ganze Breite, darunter links Bass mit
  /// Ref Level, rechts Treble mit DA-Filter; die Fader enden mit dem Ring.
  Widget _hostRingArea(
    OutputInfo o,
    int a,
    BoxConstraints area,
    double rowHeight,
    double topSide,
    ParamDef Function(int) def,
    String hint,
    Color hintColor,
    Widget ring,
    bool colorPreview,
    bool compact,
    double growth,
  ) {
    // Schmale Fader lassen dem Ring Breite; Luft über/unter dem Ring geht an
    // die obere Knopfzeile und Balance, statt leer zu bleiben.
    const side = 60.0;
    final buttonsShown =
        _fixedRef(o) ||
        c.value(a, OutIdx.refLevel) != null ||
        c.outputDaFilterValue(a) != null;
    final ringWidth = math.max(0.0, area.maxWidth - 40 - 2 * side - 16);
    final ringHeight =
        math.min(ringWidth, isTablet(context) ? 420.0 : 300.0) *
        volumeRingHeightRatio;
    final fixed = (buttonsShown ? rowHeight + 8 : 0) + rowHeight + 8 + 8;
    final spare = math.max(0.0, area.maxHeight - fixed - ringHeight);
    final topHeight = math.min(rowHeight, 38.0);
    final balanceHeight = rowHeight + math.min(spare, 32.0);
    final ref = _fixedRef(o) || c.value(a, OutIdx.refLevel) != null
        ? _SideButton(
            key: const ValueKey('output-ref-level'),
            controlId: MainViewControl.refLevel,
            height: topHeight,
            caption: tr('Ref Level'),
            icon: _fixedRef(o) ? Icons.lock_outline : Icons.tune,
            label: _fixedRef(o)
                ? _fixedRefLabel(o)
                : '${c.value(a, OutIdx.autoRef) == 1 ? '${tr('Auto')} ' : ''}'
                      '${def(OutIdx.refLevel).format(c.valueOr(a, OutIdx.refLevel, 0))}',
            on: !_fixedRef(o) && c.value(a, OutIdx.autoRef) == 1,
            onTap: () => _pickRef(o),
          )
        : null;
    final filter = c.outputDaFilterValue(a) != null
        ? _SideButton(
            key: const ValueKey('output-da-filter'),
            controlId: MainViewControl.daFilter,
            height: topHeight,
            caption: tr('DA-Filter'),
            icon: Icons.filter_alt_outlined,
            label: c.formatOutputDaFilter(a),
            on: false,
            onTap: c.outputDaFilterFollowsLine(a)
                ? null
                : () => _pickChoice(a, def(OutIdx.daFilter)),
          )
        : null;
    Widget fader(EqBandDef band) => SizedBox(
      width: side,
      child: _toneControl(o, band, compact, growth: growth),
    );
    final buttons = [?ref, ?filter];
    return Padding(
      key: const ValueKey('output-ring-area'),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Oben: Ref Level und DA-Filter nebeneinander.
          if (buttons.isNotEmpty) ...[
            Row(
              children: [
                for (final (i, button) in buttons.indexed) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(child: button),
                ],
              ],
            ),
            const SizedBox(height: 8),
          ],
          // Mitte: Bass | Ring | Treble, Fader so hoch wie der Ring.
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                fader(eqBands.firstWhere((b) => b.isBassTreble)),
                const SizedBox(width: 8),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: LayoutBuilder(
                          builder: (context, box) => Center(
                            child: SizedBox(
                              height: box.maxHeight,
                              child: IgnorePointer(
                                ignoring: colorPreview,
                                child: ring,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (hint.isNotEmpty)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          child: IgnorePointer(
                            child: Text(
                              hint,
                              key: const ValueKey('output-hint-overlay'),
                              maxLines: 1,
                              textAlign: TextAlign.center,
                              overflow: TextOverflow.ellipsis,
                              style: (usesDesktopPopups ? dts : ts)(
                                13,
                                weight: 500,
                                color: hintColor,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                fader(eqBands.last),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Unten: Balance über die volle Breite.
          _balanceControl(a, def(OutIdx.balance), balanceHeight),
        ],
      ),
    );
  }

  Widget _balanceControl(int address, ParamDef def, double height) {
    final raw = c.valueOr(address, def.index, def.def);
    if (hostHasInterface) {
      return MainViewControlSurface(
        id: MainViewControl.balance,
        materialKey: const ValueKey('Balance-tile'),
        color: Palette.surf,
        shape: _controlShape,
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: height,
          child: HostBalanceControl(
            key: ValueKey((c, address, def.index)),
            raw: raw,
            enabled: !c.hostReconnecting,
            onWrite: (raw) => c.set(address, def.index, raw),
          ),
        ),
      );
    }
    void step(int direction) {
      final current = c.valueOr(address, def.index, def.def);
      c.set(address, def.index, (current + direction).clamp(def.min, def.max));
    }

    final value = formatBalance(raw);
    return MainViewControlSurface(
      id: MainViewControl.balance,
      materialKey: const ValueKey('Balance-tile'),
      color: Palette.surf,
      shape: _controlShape,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            _stepButton(
              address,
              'Balance',
              -1,
              () => step(-1),
              width: isTablet(context) ? 64 : 52,
              height: height,
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: InkWell(
                key: const ValueKey('Balance-center'),
                onLongPress: () => c.set(address, def.index, 0),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(tr('Balance'), style: buttonLabelStyle(context)),
                          Text(
                            value,
                            style: buttonStatusStyle(context, active: true),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            _stepButton(
              address,
              'Balance',
              1,
              () => step(1),
              width: isTablet(context) ? 64 : 52,
              height: height,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.desktopAnalyzer != null) {
      return ListenableBuilder(
        listenable: Listenable.merge([c, c.selectedOutputChanges]),
        builder: (context, _) {
          if (c.variant == null) return const SizedBox.shrink();
          final content = _buildDesktopOverview(context);
          return _DesktopOutputCapture(
            ctrl: c,
            analyzer: widget.desktopAnalyzer!,
            child: content,
          );
        },
      );
    }
    if (widget.previewTile case final tile?) {
      return ExcludeSemantics(
        child: IgnorePointer(
          child: ListenableBuilder(
            listenable: c,
            builder: (context, _) {
              if (c.variant == null) return const SizedBox.shrink();
              final outs = outputsFor(c.variant!);
              final selected =
                  outs
                      .where((o) => o.address == widget.editorOutput)
                      .firstOrNull ??
                  outs.first;
              return _easyTile(
                tile,
                0,
                selected,
                outs,
                widget.previewColor,
                {},
              );
            },
          ),
        ),
      );
    }
    if (widget.easyLayout != null) return _buildEasyPanel(widget.easyLayout!);
    return LayoutBuilder(
      builder: (context, constraints) => ListenableBuilder(
        listenable: Listenable.merge([c, AppSettings.instance]),
        builder: (context, _) {
          if (isTablet(context)) {
            // The parent has already removed the header, app navigation and
            // system insets. Only the ring receives the remaining flex space.
            // Stufenlos statt Sprung bei 720 px: Zwischen 600 und 720 px
            // wachsen Tastenreihen und Abstände gleichmäßig, der Ring gibt
            // entsprechend ab (vorher sprangen beim Ziehen am Desktop Ring
            // und Tasten).
            final fill = ((constraints.maxHeight - 600) / 120).clamp(0.0, 1.0);
            final output = _buildOutput(context, fill <= 0, fill, fill: fill);
            final scale = MediaQuery.textScalerOf(context).scale(1);
            // Short tablet columns (large type, or the desktop's compact view
            // beneath the analyzer) scroll instead of overflowing; this keeps
            // status text and the tone controls' touch targets usable.
            final minHeight = scale > 1 ? 520 * scale : 440.0;
            return TabletContent(
              child: constraints.maxHeight < minHeight
                  ? SingleChildScrollView(
                      child: SizedBox(height: minHeight, child: output),
                    )
                  : output,
            );
          }
          // Preserve the previous compact layout when the 120 px header is
          // removed. Only distribute space that fits above the base controls.
          final baselineHeight =
              constraints.maxHeight - (widget.useFreedSpace ? 120 : 0);
          final growth = widget.useFreedSpace && constraints.hasBoundedHeight
              ? ((constraints.maxHeight - 440) / 120).clamp(0.0, 1.0)
              : 0.0;
          final textScale = MediaQuery.textScalerOf(context).scale(1);
          final output = _buildOutput(
            context,
            baselineHeight < 500 * textScale,
            growth,
          );
          // Rotation can lay out this page briefly beneath the analyzer's
          // fullscreen route. Keep controls usable on short viewports too.
          final largeText = textScale > 1;
          if (constraints.maxHeight < (largeText ? 440 : 360)) {
            return SingleChildScrollView(
              child: SizedBox(height: 440, child: output),
            );
          }
          return output;
        },
      ),
    );
  }

  Widget _buildOutput(
    BuildContext context,
    bool compact,
    double growth, {
    double fill = 1,
  }) {
    final controlHeight = isTablet(context)
        ? 48.0
        : _controlHeight + 12 * growth;
    final rowHeight = math.max(
      // Die Kopfzeile braucht kompakt nur mindestens 48 px. Bis zu 16 px
      // bleiben im kurzen Tablet-Querformat für Bass/Treble mit 48-px-Tasten.
      controlHeight + (isTablet(context) ? 16 * fill : 16),
      MediaQuery.textScalerOf(context).scale(isTablet(context) ? 28 : 26) *
              1.2 +
          6,
    );
    // Smartphone: Lock · −/+ · Link-Zeile höher, der Ring gibt oben Platz ab.
    // Bei vergrößerter Schrift bleibt sie niedrig, damit Bass/Treble passen.
    final phoneLockRowHeight =
        (MediaQuery.textScalerOf(context).scale(1) > 1
            ? 36.0
            : (compact ? 44.0 : 56.0)) +
        12 * growth;
    // Tablet hochkant: Funktionstasten und Kacheln exakt gleich hoch.
    final tabletRowHeight = 46 + 42 * MediaQuery.textScalerOf(context).scale(1);
    Widget tabletKeyRow({required Widget child}) {
      if (!isTablet(context)) return IntrinsicHeight(child: child);
      if (fill >= 1) return SizedBox(height: tabletRowHeight, child: child);
      // Mindestens die natürliche Höhe, darüber anteilig bis zur vollen.
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: tabletRowHeight * fill),
        child: IntrinsicHeight(child: child),
      );
    }

    // Lock/Link und Bass/Treble gleich breit.
    final sideWidth = hostHasInterface
        ? 84.0
        : isTablet(context)
        ? 64.0
        : (compact ? 56.0 : 64.0);
    final double? tabletFill = isTablet(context) ? fill : null;
    final v = c.variant!;
    final outs = outputsFor(v);
    final colorPreview = MainViewColorScope.maybeOf(context) != null;
    if (!colorPreview &&
        !v.isDac &&
        c.valueOr(Adi2Addr.device, 8, 0) == 0 &&
        _sel == Adi2Addr.ph12) {
      _sel = outs.last.address;
    }
    final o = colorPreview
        ? outs.where((o) => o.address == widget.editorOutput).firstOrNull ??
              outs.first
        : _current(outs);
    final a = o.address;
    final nonUsbSource = c.nonUsbOutputSource(a);

    final volRaw = c.valueOr(a, OutIdx.volume, -100);
    final target = c.volumeTarget(a);
    final limitRaw = c.volumeLimit(a);
    final muted = c.valueOr(a, OutIdx.mute, 0) != 0;
    final autoMute = c.autoMuted(a);
    final locked = c.valueOr(a, OutIdx.lockVolume, 0) != 0;
    final recall = c.opts.of(a).recallRaw;
    final linked = c.opts.linked.contains(a) && c.opts.linked.length > 1;
    final crossfeed = c.value(a, OutIdx.crossfeed);
    if (crossfeed != null && crossfeed > 0) {
      _lastCrossfeed[a] = crossfeed;
    }

    String hint = '';
    Color hintColor = Palette.amber;
    if (autoMute && !muted) {
      hint = a == Adi2Addr.line
          ? tr('Stumm: Kopfhörer eingesteckt')
          : tr('Stumm mit Line Out');
      hintColor = Palette.red;
    } else if (_holdingUp) {
      hint = tr('Wird langsam lauter …');
    } else if (target != null && target > volRaw + 5) {
      hint = trf('Ziel {ziel}, wird langsam angehoben', {
        'ziel': fmtDb(target / 10),
      });
    } else if (c.limitHit(a)) {
      hint = trf('Obergrenze erreicht: {wert}', {'wert': fmtDb(limitRaw / 10)});
      hintColor = Palette.red;
    } else if (locked) {
      hint = tr('Lautstärke am Gerät gesperrt');
      hintColor = Palette.muted;
    } else if (linked) {
      hint = trf('Gekoppelt mit {ausgaenge}', {
        'ausgaenge': c.opts.linked
            .where((x) => x != a)
            .map(
              (x) =>
                  outs.firstWhere((y) => y.address == x, orElse: () => o).name,
            )
            .join(', '),
      });
      hintColor = Palette.muted;
    }

    final defs = outputParams(
      v,
      phones: o.phones,
      ph34: a == Adi2Addr.ph34,
      ess: c.hasEss,
      basicMode: c.reportedBasicMode,
    );
    ParamDef def(int i) => defs.firstWhere((d) => d.index == i);
    // Phones 1/2 ist bei Pro/2-4 nur mit Dual Phones aktiv (Geräte-Index 8).
    final dualOff = !v.isDac && c.valueOr(Adi2Addr.device, 8, 0) == 0;

    final volumeButtons = Row(
      key: const ValueKey('output-volume-buttons'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _SoftButton(
            controlId: MainViewControl.volumeDown,
            icon: Icons.remove,
            label: '0,5 dB',
            compact: compact,
            growth: growth,
            onTap: locked ? null : () => c.setVolume(a, volRaw - 5),
            onHoldStart: locked ? null : () => _startRepeat(a, -5),
            onHoldEnd: () => _stopRepeat(a),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _SoftButton(
            controlId: MainViewControl.volumeUp,
            icon: Icons.add,
            label: '0,5 dB',
            compact: compact,
            growth: growth,
            onTap: locked ? null : () => c.setVolume(a, volRaw + 5),
            onHoldStart: locked ? null : () => _startRepeat(a, 5),
            onHoldEnd: () => _stopRepeat(a),
          ),
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        0,
        4,
        0,
        compact ? (isTablet(context) ? 8 : 4) : 10,
      ),
      child: Column(
        children:
            [
              OutputSwitch(
                compact: compact,
                growth: growth,
                outs: outs,
                selected: a,
                active: c.status?.activeOutput,
                disabled: dualOff ? {Adi2Addr.ph12} : const {},
                onSelect: (x) {
                  if (colorPreview) {
                    MainViewColorScope.maybeOf(context)!.onOutputSelected(x);
                    return;
                  }
                  if (dualOff && x == Adi2Addr.ph12) {
                    if (hostHasInterface) {
                      _phonesSheet();
                      return;
                    }
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(
                            tr(
                              'Phones 1/2 ist aus, weil Dual Phones nicht aktiv ist. Gedrückt halten zum Einschalten.',
                            ),
                          ),
                        ),
                      );
                    return;
                  }
                  _stopRepeat(a);
                  c.stopVolumeRamp(a);
                  setState(() => _sel = x);
                  widget.onOutputSelected?.call();
                },
                onLongPress: v.isDac || colorPreview ? null : _phonesSheet,
              ),
              SizedBox(height: compact ? 4 : 8),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, area) {
                    // Ref Level und DA-Filter so breit wie die Mute-Taste.
                    final keyCount = [
                      c.value(a, OutIdx.mute) != null,
                      c.value(a, OutIdx.dim) != null,
                      a == Adi2Addr.line && c.value(a, OutIdx.loudness) != null,
                      crossfeed != null,
                      true,
                    ].where((x) => x).length;
                    // Balance behält Platz für −, Wert und +.
                    final balanceMin = isTablet(context) ? 220.0 : 180.0;
                    final topSide = math.min(
                      (area.maxWidth - 40 - 8 * (keyCount - 1)) / keyCount,
                      (area.maxWidth - 56 - balanceMin) / 2,
                    );
                    if (hostHasInterface) {
                      return _hostRingArea(
                        o,
                        a,
                        area,
                        rowHeight,
                        topSide,
                        def,
                        hint,
                        hintColor,
                        VolumeRing(
                          actualDb: volRaw / 10,
                          targetDb: target == null ? null : target / 10,
                          limitDb: limitRaw / 10,
                          muted: muted || autoMute,
                          enabled: !locked,
                          onChanged: (db) => c.setVolume(a, (db * 10).round()),
                          onCancel: () => c.stopVolumeRamp(a),
                          levelText: _levelText(v, a, volRaw),
                        ),
                        colorPreview,
                        compact,
                        growth,
                      );
                    }
                    return Stack(
                      key: const ValueKey('output-ring-area'),
                      children: [
                        Positioned.fill(
                          left: 20,
                          right: 20,
                          top:
                              rowHeight +
                              (isTablet(context) && compact ? 0 : 8),
                          bottom: isTablet(context) && compact ? 0 : 8,
                          child: Row(
                            children: [
                              SizedBox(
                                width: isTablet(context) || hostHasInterface
                                    ? 64
                                    : (compact ? 56 : 64),
                                child: _toneControl(
                                  o,
                                  eqBands.firstWhere((b) => b.isBassTreble),
                                  compact,
                                  growth: growth,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: LayoutBuilder(
                                  builder: (context, ringBox) => Center(
                                    child: SizedBox(
                                      height:
                                          !isTablet(context) &&
                                              (widget.useFreedSpace ||
                                                  MediaQuery.orientationOf(
                                                        context,
                                                      ) ==
                                                      Orientation.portrait)
                                          ? math.min(
                                              math.min(ringBox.maxWidth, 300) *
                                                  (MediaQuery.orientationOf(
                                                            context,
                                                          ) ==
                                                          Orientation.portrait
                                                      ? 0.85
                                                      : 1.0) *
                                                  0.83,
                                              ringBox.maxHeight,
                                            )
                                          // Tablet: etwas kleiner, damit die
                                          // Meldung darüber Luft hat.
                                          : ringBox.maxHeight *
                                                (isTablet(context) ? 0.8 : 1),
                                      child: IgnorePointer(
                                        ignoring: colorPreview,
                                        child: VolumeRing(
                                          actualDb: volRaw / 10,
                                          targetDb: target == null
                                              ? null
                                              : target / 10,
                                          limitDb: limitRaw / 10,
                                          muted: muted || autoMute,
                                          enabled: !locked,
                                          onChanged: (db) =>
                                              c.setVolume(a, (db * 10).round()),
                                          onCancel: () => c.stopVolumeRamp(a),
                                          levelText: _levelText(v, a, volRaw),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              SizedBox(
                                width: isTablet(context) || hostHasInterface
                                    ? 64
                                    : (compact ? 56 : 64),
                                child: _toneControl(
                                  o,
                                  eqBands.last,
                                  compact,
                                  growth: growth,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          top: 0,
                          left: 20 + topSide + 8,
                          right: 20 + topSide + 8,
                          child: _balanceControl(
                            a,
                            def(OutIdx.balance),
                            rowHeight,
                          ),
                        ),
                        // Ref-Level oben links, spiegelbildlich zum DA-Filter.
                        if (_fixedRef(o) || c.value(a, OutIdx.refLevel) != null)
                          Positioned(
                            top: 0,
                            left: 20,
                            width: topSide,
                            child: _SideButton(
                              key: const ValueKey('output-ref-level'),
                              controlId: MainViewControl.refLevel,
                              height: rowHeight,
                              caption: tr('Ref Level'),
                              icon: _fixedRef(o)
                                  ? Icons.lock_outline
                                  : Icons.tune,
                              label: _fixedRef(o)
                                  ? _fixedRefLabel(o)
                                  : '${c.value(a, OutIdx.autoRef) == 1 ? '${tr('Auto')} ' : ''}'
                                        '${def(OutIdx.refLevel).format(c.valueOr(a, OutIdx.refLevel, 0))}',
                              on:
                                  !_fixedRef(o) &&
                                  c.value(a, OutIdx.autoRef) == 1,
                              onTap: () => _pickRef(o),
                            ),
                          ),
                        // DA-Filter oben rechts (Ecke neben dem Bogen ist frei)
                        if (c.outputDaFilterValue(a) != null)
                          Positioned(
                            top: 0,
                            right: 20,
                            width: topSide,
                            child: _SideButton(
                              key: const ValueKey('output-da-filter'),
                              controlId: MainViewControl.daFilter,
                              height: rowHeight,
                              caption: tr('DA-Filter'),
                              icon: Icons.filter_alt_outlined,
                              label: c.formatOutputDaFilter(a),
                              on: false,
                              onTap: c.outputDaFilterFollowsLine(a)
                                  ? null
                                  : () => _pickChoice(a, def(OutIdx.daFilter)),
                            ),
                          ),
                        // Use the ring's upper margin for tablet hints without taking
                        // flex space or covering its volume and dBu labels.
                        if (hint.isNotEmpty)
                          Positioned(
                            left: 92,
                            right: 92,
                            // Smartphone: direkt unter der Balance-Zeile, über dem Ring.
                            top:
                                rowHeight +
                                (isTablet(context) ? (compact ? 22 : 34) : 6),
                            child: IgnorePointer(
                              child: ColoredBox(
                                color: Palette.bg,
                                child: Text(
                                  hint,
                                  key: const ValueKey('output-hint-overlay'),
                                  maxLines: 1,
                                  textAlign: TextAlign.center,
                                  overflow: TextOverflow.ellipsis,
                                  style: ts(13, weight: 500, color: hintColor),
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              // Zeile unter dem Ring: Lock | Hinweis | Link
              SizedBox(
                // Smartphone: größere Zeile, die Mitte hat genug Platz.
                height: hostHasInterface
                    ? 56
                    : isTablet(context)
                    ? 48
                    : phoneLockRowHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: sideWidth,
                      child: c.value(a, OutIdx.lockVolume) == null
                          ? null
                          : _SideButton(
                              key: const ValueKey('output-lock'),
                              controlId: MainViewControl.lock,
                              height: hostHasInterface
                                  ? 56
                                  : isTablet(context)
                                  ? controlHeight
                                  : phoneLockRowHeight,
                              icon: locked ? Icons.lock : Icons.lock_open,
                              label: tr('Lock'),
                              on: locked,
                              onTap: () =>
                                  c.set(a, OutIdx.lockVolume, locked ? 0 : 1),
                            ),
                    ),
                    const SizedBox(width: 8),
                    // Lock · −0,5 dB · +0,5 dB · Link in einer Zeile: spart
                    // eine ganze Zeile Höhe.
                    Expanded(child: volumeButtons),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: sideWidth,
                      child: _SideButton(
                        key: const ValueKey('output-link'),
                        controlId: MainViewControl.link,
                        height: hostHasInterface
                            ? 56
                            : isTablet(context)
                            ? controlHeight
                            : phoneLockRowHeight,
                        icon: Icons.link,
                        label: linked ? '${c.opts.linked.length}' : tr('Link'),
                        on: linked,
                        onTap: () {
                          if (linked) {
                            for (final x in c.opts.linked.toList()) {
                              c.setLinked(x, false);
                            }
                          } else {
                            _linkSheet(outs, a);
                          }
                        },
                        onLongPress: () => _linkSheet(outs, a),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              tabletKeyRow(
                child: Row(
                  key: const ValueKey('output-function-keys'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children:
                      [
                            if (c.value(a, OutIdx.mute) != null)
                              _Key(
                                controlId: MainViewControl.mute,
                                compact: compact,
                                fill: tabletFill,
                                icon: Icons.volume_off_outlined,
                                label: tr('Mute'),
                                tooltip: _muteCondition(a),
                                on: muted || autoMute,
                                color: Palette.red,
                                hasMenu: true,
                                onLongPress: () => _muteSheet(),
                                onTap: () => _muteHint(c.toggleMute(a)),
                              ),
                            if (c.value(a, OutIdx.dim) != null)
                              _Key(
                                controlId: MainViewControl.dim,
                                compact: compact,
                                fill: tabletFill,
                                icon: Icons.brightness_low_outlined,
                                label: tr('Dim'),
                                on: c.valueOr(a, OutIdx.dim, 0) != 0,
                                onLongPress: _dimInfo,
                                onTap: () => c.set(
                                  a,
                                  OutIdx.dim,
                                  c.valueOr(a, OutIdx.dim, 0) != 0 ? 0 : 1,
                                ),
                              ),
                            // Kopfhörer brauchen keine Loudness-Taste; wie beim
                            // IEM bleibt sie dort nur in den Einstellungen.
                            if (a == Adi2Addr.line &&
                                c.value(a, OutIdx.loudness) != null)
                              _Key(
                                controlId: MainViewControl.loudness,
                                compact: compact,
                                fill: tabletFill,
                                icon: Icons.graphic_eq,
                                label: tr('Loudness'),
                                on: c.valueOr(a, OutIdx.loudness, 0) != 0,
                                hasMenu: true,
                                onLongPress: () => _paramSheet(
                                  trf('Loudness, {name}', {'name': o.name}),
                                  a,
                                  defs
                                      .where(
                                        (d) =>
                                            d.index >= OutIdx.loudness &&
                                            d.index <= OutIdx.loudLowVolRef,
                                      )
                                      .toList(),
                                  note: tr(
                                    'Hebt Bass und Höhen bei leiser Lautstärke an. Unterhalb von „Low Vol Ref“ wirkt die volle Anhebung, 20 dB darüber keine mehr.',
                                  ),
                                ),
                                onTap: () => c.set(
                                  a,
                                  OutIdx.loudness,
                                  c.valueOr(a, OutIdx.loudness, 0) != 0 ? 0 : 1,
                                ),
                              ),
                            if (crossfeed != null)
                              _Key(
                                controlId: MainViewControl.crossfeed,
                                compact: compact,
                                fill: tabletFill,
                                icon: Icons.spatial_audio_off,
                                label: tr('Crossfeed'),
                                caption: def(OutIdx.crossfeed)
                                    .format(crossfeed),
                                on: crossfeed != 0,
                                hasMenu: true,
                                onTap: () {
                                  if (crossfeed > 0) {
                                    _lastCrossfeed[a] = crossfeed;
                                  }
                                  c.set(
                                    a,
                                    OutIdx.crossfeed,
                                    crossfeed == 0
                                        ? (_lastCrossfeed[a] ?? 1)
                                        : 0,
                                  );
                                },
                                onLongPress: () =>
                                    _pickChoice(a, def(OutIdx.crossfeed)),
                              ),
                            _Key(
                              controlId: MainViewControl.recall,
                              compact: compact,
                              fill: tabletFill,
                              icon: Icons.bookmark_outline,
                              label: tr('Recall'),
                              caption: recall == null
                                  ? tr('speichern')
                                  : '${_short(recall / 10)} dB',
                              on: _recallFlash,
                              onTap: locked
                                  ? null
                                  : () {
                                      if (recall == null) {
                                        _storeRecall(a, volRaw);
                                      } else {
                                        c.recall(a);
                                        _flashRecall();
                                      }
                                    },
                              hasMenu: true,
                              onLongPress: () => _recallSheet(a, o.name),
                            ),
                          ]
                          .expand(
                            (w) => [
                              Expanded(child: w),
                              const SizedBox(width: 8),
                            ],
                          )
                          .toList()
                        ..removeLast(),
                ),
              ),
              const SizedBox(height: 8),
              tabletKeyRow(
                child: Row(
                  key: const ValueKey('output-tiles'),
                  crossAxisAlignment: isTablet(context) && !compact
                      ? CrossAxisAlignment.stretch
                      : CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: _Tile(
                        controlId: MainViewControl.source,
                        highlight: nonUsbSource != null,
                        tooltip: hostHasInterface && nonUsbSource != null
                            ? _sourceHint(nonUsbSource)
                            : null,
                        compact: compact,
                        fill: tabletFill,
                        icon: Icons.input,
                        label: tr('Quelle'),
                        // Keep the compact app tile's source-only caption;
                        // only Pro Phones 1/2 resolves it from Line.
                        value: c.formatOutputSource(
                          a == Adi2Addr.ph12 && c.outputSourceFollowsLine(a)
                              ? Adi2Addr.line
                              : a,
                        ),
                        disabledReason:
                            c.outputSourceFollowsLine(a) && a != Adi2Addr.ph12
                            ? c.sourceDisabledReason(a, 0)
                            : null,
                        onTap:
                            c.outputSourceFollowsLine(a) ||
                                c.value(a, OutIdx.source) == null
                            ? null
                            : () => _pickChoice(a, def(OutIdx.source)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Tile(
                        controlId: MainViewControl.eq,
                        compact: compact,
                        fill: tabletFill,
                        icon: Icons.tune,
                        label: tr('EQ'),
                        value: c.valueOr(a + 1, 2, 0) != 0
                            ? tr('An')
                            : tr('Aus'),
                        highlight: c.valueOr(a + 1, 2, 0) != 0,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                EqPage(ctrl: c, channelAddr: a, title: o.name),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Tile(
                        controlId: MainViewControl.limit,
                        compact: compact,
                        fill: tabletFill,
                        icon: Icons.shield_outlined,
                        label: tr('Limit'),
                        value: c.opts.of(a).limitDbu == null
                            ? tr('Aus')
                            : _dbu(c.opts.of(a).limitDbu!),
                        highlight: c.opts.of(a).limitDbu != null,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ProtectionPage(ctrl: c, out: o),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Tile(
                        controlId: MainViewControl.settings,
                        compact: compact,
                        fill: tabletFill,
                        icon: Icons.settings_outlined,
                        label: tr('Settings'),
                        value: o.name,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => OutputSettingsPage(ctrl: c, out: o),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!hostHasInterface && nonUsbSource != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _sourceHint(nonUsbSource),
                    key: const ValueKey('output-source-hint'),
                    style: ts(11, color: Palette.amber),
                  ),
                ),
            ].map((child) {
              if (child is Expanded) return child;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: child,
              );
            }).toList(),
      ),
    );
  }
}

/// Shared by the compact and desktop host surfaces on every host platform.
class HostBalanceControl extends StatelessWidget {
  const HostBalanceControl({
    super.key,
    required this.raw,
    required this.enabled,
    required this.onWrite,
    this.desktop = false,
    this.desktopSelected = false,
    this.name = 'Balance',
  });
  final int raw;
  final bool enabled, desktop, desktopSelected;
  final String name;
  final ValueChanged<int> onWrite;

  @override
  Widget build(BuildContext context) => _HostControlSlider(
    raw: raw,
    min: -100,
    max: 100,
    enabled: enabled,
    label: tr('Balance'),
    name: name,
    desktop: desktop,
    desktopSelected: desktopSelected,
    fullWidth: desktop,
    centerFill: true,
    format: formatBalance,
    onSettings: () => onWrite(0),
    onReset: () => onWrite(0),
    onWrite: onWrite,
  );
}

/// Uses the existing slider pattern: local drag value, a coalescing timer and
/// an unconditional final write. EQ writes still pass through setEq's ramp.
class _HostControlSlider extends StatefulWidget {
  const _HostControlSlider({
    super.key,
    required this.raw,
    required this.min,
    required this.max,
    required this.enabled,
    required this.label,
    required this.name,
    required this.format,
    required this.onWrite,
    required this.onSettings,
    this.onReset,
    this.onEditStart,
    this.onEditEnd,
    this.vertical = false,
    this.fullWidth = false,
    this.desktop = false,
    this.desktopSelected = false,
    this.desktopSpacious = false,
    this.centerFill = false,
  });

  final int raw, min, max;

  /// Balance: Füllung von der Mitte aus statt von links.
  final bool centerFill;
  final bool enabled,
      vertical,
      fullWidth,
      desktop,
      desktopSelected,
      desktopSpacious;
  final String label, name;
  final String Function(int) format;
  final ValueChanged<int> onWrite;
  final VoidCallback onSettings;
  final VoidCallback? onReset, onEditStart, onEditEnd;

  @override
  State<_HostControlSlider> createState() => _HostControlSliderState();
}

class _HostControlSliderState extends State<_HostControlSlider> {
  void _desktopRefresh(VoidCallback action) => setState(action);
  int? _drag;
  Timer? _sendTimer;
  bool _wheelEdit = false;
  VoidCallback? _endEdit;

  void _startDesktopEdit(double raw) {
    widget.onEditStart?.call();
    _endEdit = widget.onEditEnd;
    _desktopRefresh(() => _drag = raw.round());
  }

  void _finishEdit() {
    final end = _endEdit;
    _endEdit = null;
    end?.call();
  }

  void _change(double value, {bool wheel = false}) {
    if (!widget.enabled) return;
    _wheelEdit = wheel;
    setState(() => _drag = value.round().clamp(widget.min, widget.max));
    // Do not restart this timer: continuous dragging must send updates too.
    _sendTimer ??= Timer(const Duration(milliseconds: 60), () {
      _sendTimer = null;
      final value = _drag;
      if (mounted && widget.enabled && value != null) widget.onWrite(value);
      if (mounted && _wheelEdit) setState(() => _drag = null);
    });
  }

  void _wheelStep(int direction) {
    final current = _drag ?? widget.raw;
    final next = (current + direction).clamp(widget.min, widget.max);
    if (next != current) _change(next.toDouble(), wheel: true);
  }

  void _end(double value) {
    if (_drag == null) return;
    _sendTimer?.cancel();
    _sendTimer = null;
    if (widget.enabled) {
      widget.onWrite(value.round().clamp(widget.min, widget.max));
    }
    if (mounted) setState(() => _drag = null);
    _finishEdit();
  }

  Widget _balanceEnd(bool right, TextStyle style) {
    final label = tr(right ? 'R' : 'L');
    final text = Text(label, textAlign: TextAlign.center, style: style);
    if (!widget.centerFill) {
      return text;
    }
    return GestureDetector(
      key: ValueKey('${widget.name}-${right ? 'R' : 'L'}'),
      behavior: HitTestBehavior.opaque,
      onDoubleTap: !widget.enabled
          ? null
          : () {
              _sendTimer?.cancel();
              _sendTimer = null;
              setState(() => _drag = null);
              widget.onWrite(right ? widget.max : widget.min);
              _finishEdit();
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: text,
      ),
    );
  }

  void _reset() {
    _sendTimer?.cancel();
    _sendTimer = null;
    setState(() => _drag = null);
    if (widget.enabled) widget.onReset?.call();
    _finishEdit();
  }

  @override
  void didUpdateWidget(_HostControlSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _sendTimer?.cancel();
      _sendTimer = null;
      _drag = null;
      _finishEdit();
    }
  }

  @override
  void dispose() {
    _sendTimer?.cancel();
    _finishEdit();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.desktop) return _desktopBuild(context);
    final value = (_drag ?? widget.raw).clamp(widget.min, widget.max);
    final label = InkWell(
      key: ValueKey('${widget.name}-settings'),
      onTap: widget.onReset == null ? widget.onSettings : _reset,
      onLongPress: widget.onReset == null ? widget.onSettings : _reset,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.label, style: buttonLabelStyle(context)),
              MeterValueField(
                samples: [
                  widget.format(widget.min),
                  widget.format(widget.max),
                  widget.format(0),
                ],
                child: Text(
                  widget.format(value),
                  key: ValueKey('${widget.name}-value'),
                  style: buttonStatusStyle(context, active: widget.enabled),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final slider = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTap: widget.onReset == null ? null : _reset,
      onDoubleTap: widget.onReset == null ? null : _reset,
      onLongPress: widget.onReset == null ? null : _reset,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 4,
          trackShape: widget.centerFill
              ? DesktopCenterFaderTrack(
                  center: (0 - widget.min) / (widget.max - widget.min),
                )
              : null,
          activeTrackColor: Palette.amber,
          inactiveTrackColor: Palette.line,
          disabledActiveTrackColor: Palette.line,
          disabledInactiveTrackColor: Palette.line,
          thumbColor: Palette.amber,
          disabledThumbColor: Palette.muted,
          overlayColor: Palette.amber.withValues(alpha: 0.12),
          thumbShape: usesDesktopPopups
              ? const DesktopFaderThumb(selected: true)
              : RoundSliderThumbShape(
                  enabledThumbRadius: widget.fullWidth ? 7 : 10,
                ),
          overlayShape: RoundSliderOverlayShape(
            overlayRadius: widget.fullWidth ? 10 : 18,
          ),
        ),
        child: Slider(
          key: ValueKey('${widget.name}-slider'),
          min: widget.min.toDouble(),
          max: widget.max.toDouble(),
          divisions: widget.max - widget.min,
          value: value.toDouble(),
          onChangeStart: widget.enabled
              ? (raw) => setState(() => _drag = raw.round())
              : null,
          onChanged: widget.enabled ? _change : null,
          onChangeEnd: widget.enabled ? _end : null,
        ),
      ),
    );
    if (widget.vertical) {
      return LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: math.min(
                52 * MediaQuery.textScalerOf(context).scale(1),
                box.maxHeight * 0.4,
              ),
              child: label,
            ),
            Expanded(child: RotatedBox(quarterTurns: 3, child: slider)),
          ],
        ),
      );
    }
    // Waagerecht (Balance): Titel und Wert mittig über dem Slider, die Spur
    // symmetrisch zwischen L und R.
    final side = ts(12, weight: 600, color: Palette.muted);
    final stacked = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        InkWell(
          key: ValueKey('${widget.name}-center'),
          borderRadius: BorderRadius.circular(8),
          onTap: widget.onReset == null ? widget.onSettings : _reset,
          onLongPress: widget.onReset == null ? widget.onSettings : _reset,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              // Wert in eigener Zeile: der Titel springt nicht mit.
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(widget.label, style: buttonLabelStyle(context)),
                  MeterValueField(
                    samples: [
                      widget.format(widget.min),
                      widget.format(widget.max),
                      widget.format(0),
                    ],
                    child: Text(
                      widget.format(value),
                      key: ValueKey('${widget.name}-value'),
                      style: buttonStatusStyle(context, active: widget.enabled),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Flexible(
          child: Row(
            children: [
              // L/R nur bei Balance; Bass/Treble waagerecht ohne Enden.
              SizedBox(
                width: widget.fullWidth ? 12 : 24,
                child: widget.onReset == null ? null : _balanceEnd(false, side),
              ),
              Expanded(child: slider),
              SizedBox(
                width: widget.fullWidth ? 12 : 24,
                child: widget.onReset == null ? null : _balanceEnd(true, side),
              ),
            ],
          ),
        ),
      ],
    );
    // Flache Kacheln (Custom Mode ½ Höhe): eine Zeile, Name und Wert links in
    // fester Breite, damit nichts springt und der Knopf nichts verdeckt.
    final flat = Row(
      children: [
        InkWell(
          key: ValueKey('${widget.name}-center'),
          borderRadius: BorderRadius.circular(8),
          onTap: widget.onReset == null ? widget.onSettings : _reset,
          onLongPress: widget.onReset == null ? widget.onSettings : _reset,
          child: SizedBox(
            width: 84,
            child: Padding(
              padding: const EdgeInsets.only(left: 10),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.label, style: buttonLabelStyle(context)),
                    MeterValueField(
                      samples: [
                        widget.format(widget.min),
                        widget.format(widget.max),
                        widget.format(0),
                      ],
                      child: Text(
                        widget.format(value),
                        key: ValueKey('${widget.name}-value'),
                        style: buttonStatusStyle(
                          context,
                          active: widget.enabled,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.centerFill) _balanceEnd(false, side),
        Expanded(child: slider),
        if (widget.centerFill) _balanceEnd(true, side),
        const SizedBox(width: 6),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) =>
          !widget.fullWidth && box.maxHeight < 72 ? flat : stacked,
    );
  }
}

String _dbu(double v) =>
    '${v < 0 ? '−' : '+'}${v.abs().toStringAsFixed(1).replaceAll('.', ',')} dBu';

/// Shared output selection for the main view and the Custom Mode editor.
class OutputSwitch extends StatelessWidget {
  const OutputSwitch({
    super.key,
    required this.outs,
    required this.selected,
    required this.onSelect,
    this.active,
    this.compact = false,
    this.growth = 0,
    this.disabled = const {},
    this.onLongPress,
  });
  final List<OutputInfo> outs;
  final int selected;
  final int? active;
  final bool compact;
  final double growth;
  final Set<int> disabled;
  final ValueChanged<int> onSelect;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Palette.surf,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          for (final o in outs)
            Expanded(
              child: GestureDetector(
                onTap: () => onSelect(o.address),
                onLongPress: onLongPress,
                onSecondaryTap: hostHasInterface ? onLongPress : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  alignment: Alignment.center,
                  constraints: isTablet(context)
                      ? const BoxConstraints(minHeight: 48)
                      : null,
                  padding: EdgeInsets.symmetric(
                    vertical: (compact ? 6 : 10) + 6 * growth,
                  ),
                  decoration: BoxDecoration(
                    color: o.address == selected
                        ? Palette.surf2
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: o.address == selected
                        ? const Border(
                            bottom: BorderSide(color: Palette.amber, width: 2),
                          )
                        : null,
                  ),
                  child: disabled.contains(o.address)
                      ? Text(
                          o.name,
                          textAlign: TextAlign.center,
                          style: ts(
                            isTablet(context) ? 17 : 15,
                            weight: 500,
                            color: Palette.muted.withValues(alpha: 0.45),
                          ),
                        )
                      : Text(
                          o.name,
                          textAlign: TextAlign.center,
                          style: ts(
                            isTablet(context) ? 17 : 15,
                            weight: o.address == selected ? 600 : 500,
                            color: o.address == selected
                                ? Palette.text
                                : Palette.muted,
                          ),
                        ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SoftButton extends StatelessWidget {
  const _SoftButton({
    this.controlId,
    required this.label,
    this.compact = false,
    this.growth = 0,
    this.icon,
    this.onTap,
    this.onHoldStart,
    this.onHoldEnd,
  });
  final MainViewControl? controlId;
  final String label;
  final bool compact;
  final double growth;
  final IconData? icon;
  final VoidCallback? onTap;
  final VoidCallback? onHoldStart;
  final VoidCallback? onHoldEnd;

  @override
  Widget build(BuildContext context) {
    if (MainViewColorScope.maybeOf(context) != null) return _material(context);
    return GestureDetector(
      onLongPressStart: onHoldStart == null ? null : (_) => onHoldStart!(),
      onLongPressEnd: onHoldStart == null ? null : (_) => onHoldEnd?.call(),
      onLongPressCancel: onHoldStart == null ? null : () => onHoldEnd?.call(),
      child: _material(context),
    );
  }

  Widget _material(BuildContext context) {
    if (hostHasInterface) {
      // Host: eine mittige, gut lesbare Beschriftung „−0,5 dB“ / „+0,5 dB“.
      final sign = icon == Icons.remove
          ? '−'
          : icon == Icons.add
          ? '+'
          : '';
      return MainViewControlSurface(
        id: controlId,
        color: Palette.surf,
        shape: _controlShape,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  '$sign$label',
                  maxLines: 1,
                  style: ts(
                    16,
                    weight: 600,
                    color: onTap == null ? Palette.muted : Palette.text,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return MainViewControlSurface(
      id: controlId,
      color: Palette.surf,
      shape: _controlShape,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          constraints: isTablet(context)
              ? const BoxConstraints(minHeight: 48)
              : null,
          padding: EdgeInsets.symmetric(
            vertical: (compact ? 5 : 11) + 6 * growth,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: Palette.muted),
                SizedBox(width: isTablet(context) ? 8 : 4),
              ],
              // Nie abschneiden: bei knapper Breite etwas kleiner.
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: buttonLabelStyle(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Kurzform für die Recall-Taste, z. B. "−30,0".
String _short(double db) =>
    '${db < 0 ? '−' : (db > 0 ? '+' : '')}${db.abs().toStringAsFixed(1).replaceAll('.', ',')}';

/// Taste mit Leuchtstreifen wie am Gerät; aktiv leuchtet sie in [color].
class _Key extends StatelessWidget {
  const _Key({
    this.controlId,
    this.compact = false,
    this.fill,
    required this.icon,
    required this.label,
    required this.on,
    this.onTap,
    this.onLongPress,
    this.color = Palette.amber,
    this.hasMenu = false,
    this.caption,
    this.tooltip,
  });
  final MainViewControl? controlId;
  final IconData icon;
  final String label;
  final bool on;
  final bool compact;
  final Color color;
  final String? caption;
  final String? tooltip;
  final bool hasMenu; // gedrückt halten öffnet Einstellungen
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Tablet/Desktop: stufenlos zwischen kompakt (0) und voll (1).
  final double? fill;
  double get _f => fill ?? (compact ? 0 : 1);
  double _l(double a, double b) => a + (b - a) * _f;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip ?? '',
      child: MainViewControlSurface(
        id: controlId,
        color: on
            ? Color.alphaBlend(color.withValues(alpha: 0.14), Palette.surf)
            : Palette.surf,
        shape: _controlShape.copyWith(
          side: BorderSide(color: on ? color : Palette.line),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap ?? (hostHasInterface ? onLongPress : null),
          onLongPress: onLongPress,
          onSecondaryTap: hostHasInterface ? onLongPress : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: isTablet(context) ? 48 : 0),
            child: Stack(
              children: [
                if (hasMenu)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Icon(
                      Icons.more_horiz,
                      size: 14,
                      color: Palette.muted,
                    ),
                  ),
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(6, _l(1, 7), 6, _l(1, 8)),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Kein LED-Strich mehr: Zustand zeigen Symbol und
                        // Statuszeile.
                        Icon(
                          icon,
                          size: _l(16, 20),
                          color: on ? color : Palette.muted,
                        ),
                        SizedBox(height: _l(0, 5)),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            maxLines: 1,
                            style: buttonLabelStyle(context),
                          ),
                        ),
                        Text(
                          caption ?? tr(on ? 'An' : 'Aus'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: buttonStatusStyle(context, active: on),
                        ),
                      ],
                    ),
                  ),
                ),
                // Unsichtbarer Platzhalter gibt der Taste ihre Höhe.
                Opacity(
                  opacity: 0,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(6, _l(1, 7), 6, _l(1, 8)),
                    child: Column(
                      children: [
                        SizedBox(height: _l(3 + 16, 3 + 7 + 20 + 5)),
                        Text('Ag', style: buttonLabelStyle(context)),
                        Text('Ag', style: buttonStatusStyle(context)),
                      ],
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
}

/// Kompakte Kachel: Symbol, Bezeichnung, aktueller Wert.
class _Tile extends StatelessWidget {
  const _Tile({
    this.controlId,
    this.compact = false,
    this.fill,
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
    this.highlight = false,
    this.disabledReason,
    this.tooltip,
  });
  final MainViewControl? controlId;
  final IconData icon;
  final String label, value;
  final VoidCallback? onTap;
  final bool highlight;
  final bool compact;
  final String? disabledReason, tooltip;

  /// Tablet/Desktop: stufenlos statt Umschalten (Symbol bleibt oben).
  final double? fill;

  @override
  Widget build(BuildContext context) {
    // Bei kleinster Höhe (Füllung 0) die bisherige Kompakt-Form.
    final f = fill != null && fill! > 0 ? fill : null;
    final details = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Tablet/Desktop: Symbol wächst mit der Füllung.
        if (f != null || !compact) ...[
          Icon(
            icon,
            size: f != null ? 18 * f : 18,
            color: highlight ? Palette.amber : Palette.muted,
          ),
          SizedBox(height: f != null ? 3 * f : 3),
        ],
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            style: buttonLabelStyle(context).copyWith(
              decoration: disabledReason != null
                  ? TextDecoration.lineThrough
                  : null,
            ),
          ),
        ),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: buttonStatusStyle(context, active: highlight).copyWith(
            decoration: disabledReason != null
                ? TextDecoration.lineThrough
                : null,
          ),
        ),
      ],
    );
    return SourceOption(
      reason: disabledReason,
      child: Tooltip(
        message: tooltip ?? '',
        child: MainViewControlSurface(
          id: controlId,
          color: disabledReason != null ? Palette.bg : Palette.surf,
          shape: _controlShape,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Container(
              constraints: isTablet(context)
                  ? BoxConstraints(minHeight: 48)
                  : null,
              padding: EdgeInsets.symmetric(
                horizontal: 4,
                vertical: f != null ? 2 + 6 * f : (compact ? 2 : 8),
              ),
              child: Center(
                child: f == null && compact
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon,
                            size: 16,
                            color: highlight ? Palette.amber : Palette.muted,
                          ),
                          const SizedBox(width: 4),
                          Flexible(child: details),
                        ],
                      )
                    : details,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Alle Einstellungen eines Ausgangs.
class OutputSettingsPage extends StatelessWidget {
  const OutputSettingsPage({super.key, required this.ctrl, required this.out});
  final Adi2Controller ctrl;
  final OutputInfo out;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final v = ctrl.variant;
        return Scaffold(
          appBar: AppBar(title: Text(out.name)),
          body: v == null
              ? Center(child: Text(tr('Nicht verbunden')))
              : SafeArea(
                  top: false,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Panel(
                        child: Material(
                          type: MaterialType.transparency,
                          child: Column(
                            children: [
                              designSwitchListTile(
                                key: const ValueKey('output-bass-treble'),
                                title: Text(tr('Bass/Treble')),
                                value:
                                    ctrl.valueOr(
                                      out.address + 1,
                                      EqIdx2.btEnable,
                                      1,
                                    ) !=
                                    0,
                                onChanged: (on) => ctrl.set(
                                  out.address + 1,
                                  EqIdx2.btEnable,
                                  on ? 1 : 0,
                                ),
                              ),
                              for (final d in outputParams(
                                v,
                                phones: out.phones,
                                ph34: out.address == Adi2Addr.ph34,
                                ess: ctrl.hasEss,
                                basicMode: ctrl.reportedBasicMode,
                              ))
                                if (d.index != OutIdx.volume &&
                                    d.index != OutIdx.loopback)
                                  ParamTile(
                                    ctrl: ctrl,
                                    address: ctrl.outputParamAddress(
                                      out.address,
                                      d.index,
                                    ),
                                    def: d,
                                  ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}

const double _controlHeight = 32;
const _controlShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(10)),
  side: BorderSide(color: Palette.line),
);

/// Kleiner Knopf in der Seitenspalte (z. B. Lock).
class _SideButton extends StatelessWidget {
  const _SideButton({
    this.controlId,
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.onTap,
    this.onLongPress,
    this.caption,
    this.height = _controlHeight,
  });
  final MainViewControl? controlId;
  final double height;
  final IconData icon;
  final String label;
  final String? caption;
  final bool on;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => MainViewControlSurface(
    id: controlId,
    color: on
        ? Color.alphaBlend(Palette.amber.withValues(alpha: 0.14), Palette.surf)
        : Palette.surf,
    shape: on
        ? _controlShape.copyWith(side: const BorderSide(color: Palette.amber))
        : _controlShape,
    child: Opacity(
      opacity: onTap == null ? .45 : 1,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: hostHasInterface ? onLongPress : null,
        child: SizedBox(
          height: height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: caption != null && hostHasInterface
                // Host: flache Zeile „Symbol Bezeichnung Wert“.
                ? Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon,
                            size: 15,
                            color: on ? Palette.amber : Palette.muted,
                          ),
                          const SizedBox(width: 6),
                          Text(caption!, style: buttonLabelStyle(context)),
                          const SizedBox(width: 8),
                          Text(
                            label,
                            style: buttonStatusStyle(context, active: on),
                          ),
                        ],
                      ),
                    ),
                  )
                : caption != null
                // Nie überlaufen: bei knappem Platz verkleinert sich der Inhalt.
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              icon,
                              size: 15,
                              color: on ? Palette.amber : Palette.muted,
                            ),
                            const SizedBox(width: 4),
                            Text(caption!, style: buttonLabelStyle(context)),
                          ],
                        ),
                        Text(
                          label,
                          style: buttonStatusStyle(context, active: on),
                        ),
                      ],
                    ),
                  )
                : !isTablet(context)
                // Smartphone: Symbol über Text, damit der Knopf schmal bleibt
                // und ±0,5 dB in derselben Zeile Platz hat.
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          icon,
                          size: 16,
                          color: on ? Palette.amber : Palette.muted,
                        ),
                        Text(
                          label,
                          maxLines: 1,
                          style: buttonLabelStyle(context),
                        ),
                      ],
                    ),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        icon,
                        size: 15,
                        color: on ? Palette.amber : Palette.muted,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            maxLines: 1,
                            style: buttonLabelStyle(context),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    ),
  );
}

/// Text zu einem Mute-Hinweis des Controllers.
String muteNoteText(MuteNote note) => switch (note) {
  MuteNote.phonesPlugged => tr(
    'Line Out ist stumm, weil am Gerät „Line stumm bei“ aktiv ist und ein Kopfhörer steckt.',
  ),
  MuteNote.mutedWithLine => tr(
    'Stumm, weil Line Out stumm ist: Ist „Line stumm bei“ aus, schaltet der ADI-2 DAC alle Ausgänge gemeinsam stumm.',
  ),
  MuteNote.mutesAll => tr(
    'Ist „Line stumm bei“ aus, schaltet der ADI-2 DAC mit Line Out auch Phones und IEM stumm.',
  ),
};

/// Hinweis zur Kopplung Line Out / Phones am ADI-2 DAC.
String linePhonesCoupledText(int address) => address == Adi2Addr.line
    ? tr(
        'Gekoppelt mit Phones: Ist „Line stumm bei“ aus, teilen sich Line Out und Phones am ADI-2 DAC Lautstärke und Mute.',
      )
    : tr(
        'Gekoppelt mit Line Out: Ist „Line stumm bei“ aus, teilen sich Line Out und Phones am ADI-2 DAC Lautstärke und Mute.',
      );
