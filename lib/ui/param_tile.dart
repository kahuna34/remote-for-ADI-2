import 'desktop/desktop_popup.dart';
import '../desktop/host_interface.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../device/adi2_controller.dart';
import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';
import 'theme.dart';
import 'desktop/desktop_widgets.dart';
import 'signal_flow.dart';
import 'signal_flow_data.dart';
import 'source_option.dart';

/// Balance bleibt in Geräteschritten von −100 bis 100; nur die Anzeige
/// benennt die Richtung und die Mitte.
String formatBalance(int raw) =>
    raw == 0 ? tr('Mitte') : '${raw < 0 ? tr('L') : tr('R')} ${raw.abs()}';

/// Allgemeine Zeile für einen Parameter: Schalter, Auswahl oder Regler.
class ParamTile extends StatelessWidget {
  const ParamTile({
    super.key,
    required this.ctrl,
    required this.address,
    required this.def,
    this.formatOverride,
    this.desktop = false,
    this.desktopCompact = false,
    this.desktopHeader = false,
    this.choiceButtons = false,
  });

  final Adi2Controller ctrl;
  final int address;
  final ParamDef def;
  final String Function(int raw)? formatOverride;
  final bool desktop, desktopCompact, desktopHeader, choiceButtons;

  @override
  Widget build(BuildContext context) {
    final source =
        Adi2Controller.volumeAddresses.contains(address) &&
        this.def.index == OutIdx.source;
    final def = source ? ctrl.outputSourceDefinitionFor(address) : this.def;
    if (source && ctrl.outputSourceFollowsLine(address)) {
      if (address == Adi2Addr.ph12) {
        return ListTile(
          title: Text(tr(def.name), style: (desktop ? dts : ts)(12)),
          subtitle: Text(
            ctrl.formatOutputSource(address),
            style: (desktop ? dts : ts)(12),
          ),
        );
      }
      return SourceOption(
        reason: ctrl.sourceDisabledReason(address, 0),
        child: ListTile(
          title: Text(tr(def.name), style: (desktop ? dts : ts)(12)),
          subtitle: Text(
            ctrl.formatOutputSource(address),
            style: (desktop ? dts : ts)(
              12,
              color: Palette.text,
            ).copyWith(decoration: TextDecoration.lineThrough),
          ),
          enabled: false,
        ),
      );
    }
    // Parameter, die das Gerät nicht meldet (z. B. bei ADI-2 Pro mit Line
    // geteilte Phones-1/2-Einstellungen), werden nicht angezeigt.
    final daFilter =
        Adi2Controller.volumeAddresses.contains(address) &&
        def.index == OutIdx.daFilter;
    final followsFilter = daFilter && ctrl.outputDaFilterFollowsLine(address);
    final current = daFilter
        ? ctrl.outputDaFilterValue(address)
        : ctrl.value(address, def.index);
    if (current == null) return const SizedBox.shrink();
    final raw = current;
    final fmt =
        formatOverride ??
        (source
            ? (int raw) => ctrl.formatOutputSource(address, raw: raw)
            : def.format);
    if (desktop || usesDesktopPopups) {
      final locked =
          address == Adi2Addr.device &&
          def.index == 7 &&
          const {3, 4}.contains(ctrl.value(Adi2Addr.device, 6));
      final enabled = !ctrl.hostReconnecting && !locked && !followsFilter;
      Widget control;
      if (address == Adi2Addr.device && def.index == DevIdx.sampleRate) {
        control = Text(fmt(raw), style: dts(12));
      } else if (def.isSwitch) {
        control = DesktopToggle(
          label: raw != 0 ? tr('An') : tr('Aus'),
          value: raw != 0,
          onChanged: enabled
              ? (on) => ctrl.set(address, def.index, on ? 1 : 0)
              : null,
        );
      } else if (def.isChoice ||
          formatOverride != null && def.max - def.min < 16) {
        final items = [
          for (var i = def.min; i <= def.max; i++)
            DesktopChoiceItem(
              i,
              fmt(i),
              enabled: !ctrl.isParamValueDisabled(address, def.index, i),
              disabledReason: source
                  ? ctrl.sourceDisabledReason(address, i)
                  : null,
            ),
        ];
        control = choiceButtons && items.length <= 7
            ? DesktopSelection<int>(
                value: raw,
                items: items,
                onChanged: enabled
                    ? (value) => ctrl.set(address, def.index, value)
                    : null,
              )
            : DesktopDropdown<int>(
                compact: desktopCompact,
                value: raw >= def.min && raw <= def.max ? raw : null,
                valueLabel: source ? fmt(raw) : null,
                label: null,
                items: [
                  for (var i = def.min; i <= def.max; i++)
                    DesktopChoiceItem(
                      i,
                      fmt(i),
                      enabled: !ctrl.isParamValueDisabled(
                        address,
                        def.index,
                        i,
                      ),
                      disabledReason: source
                          ? ctrl.sourceDisabledReason(address, i)
                          : null,
                    ),
                ],
                onChanged: enabled
                    ? (value) => ctrl.set(address, def.index, value)
                    : null,
              );
      } else {
        // Keep numeric editing, limits and gestures on the existing slider tile.
        return SliderTheme(
          data: desktopFaderTheme(context),
          child: _SliderTile(
            desktop: true,
            ctrl: ctrl,
            address: address,
            def: def,
            raw: raw,
            format: fmt,
          ),
        );
      }
      if (source && choiceButtons && (raw < def.min || raw > def.max)) {
        control = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(fmt(raw), style: dts(12)),
            control,
          ],
        );
      }
      final basicMode =
          address == Adi2Addr.device &&
          def.index == 6 &&
          raw >= 0 &&
          raw < SignalFlowMode.values.length;
      void info() => showSignalFlow(context, SignalFlowMode.values[raw]);
      return GestureDetector(
        onSecondaryTap: basicMode ? info : null,
        onLongPress: basicMode ? info : null,
        child: Container(
          key: ValueKey('desktop-param-$address-${def.index}'),
          constraints: BoxConstraints(minHeight: desktopCompact ? 36 : 44),
          decoration: desktopHeader
              ? null
              : const BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: Palette.line, width: 0.5),
                  ),
                ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr(
                    desktopHeader && def.index == DevIdx.clockSource
                        ? 'Clock'
                        : def.name,
                  ),
                  style: dts(desktopCompact ? 11 : 12),
                  maxLines: 2,
                ),
              ),
              SizedBox(width: desktopCompact ? 6 : 12),
              Flexible(
                flex: desktopHeader ? 2 : 1,
                child: Align(alignment: Alignment.centerRight, child: control),
              ),
            ],
          ),
        ),
      );
    }
    if (def.isSwitch) {
      return designSwitchListTile(
        title: Text(tr(def.name)),
        value: raw != 0,
        onChanged: (v) => ctrl.set(address, def.index, v ? 1 : 0),
      );
    }
    if (def.isChoice || formatOverride != null && def.max - def.min < 16) {
      final basicMode = address == Adi2Addr.device && def.index == 6;
      // Wie am Gerät: In Preamp (3) und Dig Thru (4) ist die Quelle gesperrt.
      final digitalOutLocked =
          address == Adi2Addr.device &&
          def.index == 7 &&
          const {3, 4}.contains(ctrl.value(Adi2Addr.device, 6));
      // Lange Listen (z. B. Tastenbelegung): Eintrag mit scrollbarer Auswahl.
      if (def.max - def.min + 1 > 12) {
        return ListTile(
          title: Text(tr(def.name)),
          subtitle: Text(
            fmt(raw),
            style: (usesDesktopPopups ? dts : ts)(14, color: Palette.amber),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final picked = await showDesktopPopup<int>(
              context: context,
              isScrollControlled: true,
              builder: (c) => DraggableScrollableSheet(
                expand: false,
                initialChildSize: 0.7,
                builder: (c, sc) => ListView(
                  controller: sc,
                  children: [
                    for (var i = def.min; i <= def.max; i++)
                      ListTile(
                        title: Text(fmt(i)),
                        enabled: !ctrl.isParamValueDisabled(
                          address,
                          def.index,
                          i,
                        ),
                        trailing: i == raw
                            ? const Icon(Icons.check, color: Palette.amber)
                            : null,
                        onTap: () => Navigator.pop(c, i),
                      ),
                  ],
                ),
              ),
            );
            if (picked != null) ctrl.set(address, def.index, picked);
          },
        );
      }
      // Auswahl als Kacheln nebeneinander (statt Liste zum Aufklappen).
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (address == Adi2Addr.device && def.index == 9)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Divider(key: ValueKey('phones-mode-divider'), height: 1),
              ),
            InkWell(
              onTap: hostHasInterface && basicMode
                  ? () => showSignalFlow(context, SignalFlowMode.values[raw])
                  : null,
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    tr(def.name),
                    style: (usesDesktopPopups ? dts : ts)(15, weight: 500),
                  ),
                  if (basicMode)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.info_outline,
                          size: 14,
                          color: Palette.muted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          hostHasInterface
                              ? tr('Rechtsklick für Info')
                              : tr('Gedrückt halten für Info'),
                          style: (usesDesktopPopups ? dts : ts)(
                            12,
                            color: Palette.muted,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (source && (raw < def.min || raw > def.max))
              Text(fmt(raw), style: (usesDesktopPopups ? dts : ts)(14)),
            ParamChoices(
              labels: [for (var i = def.min; i <= def.max; i++) fmt(i)],
              disabledReasons: [
                for (var i = def.min; i <= def.max; i++)
                  source ? ctrl.sourceDisabledReason(address, i) : null,
              ],
              selected: raw - def.min,
              disabledIndices: {
                for (var i = def.min; i <= def.max; i++)
                  if (digitalOutLocked ||
                      ctrl.isParamValueDisabled(address, def.index, i))
                    i - def.min,
              },
              onSelected: (i) => ctrl.set(address, def.index, i + def.min),
              onLongPress: basicMode
                  ? (i) => showSignalFlow(
                      context,
                      SignalFlowMode.values[i + def.min],
                    )
                  : null,
            ),
            if (digitalOutLocked)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  tr('In Preamp und Dig Thru nicht wählbar.'),
                  style: (usesDesktopPopups ? dts : ts)(
                    12,
                    color: Palette.muted,
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return _SliderTile(
      ctrl: ctrl,
      address: address,
      def: def,
      raw: raw,
      format: def.name == 'Balance' ? formatBalance : fmt,
    );
  }
}

/// Gemeinsame Auswahlkacheln für Parameter und zusammengesetzte Bedienfelder.
class ParamChoices extends StatelessWidget {
  const ParamChoices({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.onLongPress,
    this.disabledIndices = const {},
    this.markedIndices = const {},
    this.subtitles = const [],
    this.disabledReasons = const [],
  });

  final List<String> labels;
  final List<String?> subtitles;
  final List<String?> disabledReasons;
  final int selected;
  final ValueChanged<int> onSelected;
  final ValueChanged<int>? onLongPress;
  final Set<int> disabledIndices;
  final Set<int> markedIndices;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final short =
          disabledReasons.every((reason) => reason == null) &&
          subtitles.every((s) => s == null) &&
          labels.length <= 6 &&
          labels.every((s) => s.length <= 8);
      if (!short) {
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (var i = 0; i < labels.length; i++)
              _ChoiceTile(
                label: labels[i],
                subtitle: i < subtitles.length ? subtitles[i] : null,
                disabledReason: i < disabledReasons.length
                    ? disabledReasons[i]
                    : null,
                selected: i == selected,
                enabled: !disabledIndices.contains(i),
                marked: markedIndices.contains(i),
                onTap: () => onSelected(i),
                onLongPress: onLongPress == null ? null : () => onLongPress!(i),
              ),
          ],
        );
      }
      final cellWidth =
          (constraints.maxWidth - 6 * (labels.length - 1)) / labels.length;
      final fits = labels.every((label) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: buttonLabelStyle(context)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final fits =
            painter.width + 4 + (markedIndices.isEmpty ? 0 : 12) <= cellWidth;
        painter.dispose();
        return fits;
      });
      final columns = fits ? labels.length : (labels.length == 6 ? 3 : 2);
      final width = (constraints.maxWidth - 6 * (columns - 1)) / columns;
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var i = 0; i < labels.length; i++)
            SizedBox(
              width: width,
              child: _ChoiceTile(
                label: labels[i],
                subtitle: i < subtitles.length ? subtitles[i] : null,
                disabledReason: i < disabledReasons.length
                    ? disabledReasons[i]
                    : null,
                selected: i == selected,
                compact: true,
                enabled: !disabledIndices.contains(i),
                marked: markedIndices.contains(i),
                onTap: () => onSelected(i),
                onLongPress: onLongPress == null ? null : () => onLongPress!(i),
              ),
            ),
        ],
      );
    },
  );
}

class _SliderTile extends StatefulWidget {
  const _SliderTile({
    required this.ctrl,
    required this.address,
    required this.def,
    required this.raw,
    required this.format,
    this.desktop = false,
  });
  final Adi2Controller ctrl;
  final int address;
  final ParamDef def;
  final int raw;
  final String Function(int) format;
  final bool desktop;

  @override
  State<_SliderTile> createState() => _SliderTileState();
}

class _SliderTileState extends State<_SliderTile> {
  int? _drag;
  Timer? _t;
  bool _wheelEdit = false;

  void _change(double value, {bool wheel = false}) {
    if (widget.ctrl.hostReconnecting) return;
    final raw = value.round().clamp(widget.def.min, widget.def.max);
    _wheelEdit = wheel;
    setState(() => _drag = raw);
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 40), () {
      _t = null;
      if (!widget.ctrl.hostReconnecting) {
        widget.ctrl.set(widget.address, widget.def.index, raw);
      }
      if (mounted && _wheelEdit) setState(() => _drag = null);
    });
  }

  @override
  void didUpdateWidget(_SliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ctrl.hostReconnecting) {
      _t?.cancel();
      _t = null;
      _drag = null;
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.def;
    final v = (_drag ?? widget.raw).clamp(d.min, d.max);
    final enabled = !widget.ctrl.hostReconnecting;
    Widget slider = Slider(
      min: d.min.toDouble(),
      max: d.max.toDouble(),
      divisions: d.max - d.min,
      value: v.toDouble(),
      onChanged: enabled ? _change : null,
      onChangeEnd: enabled
          ? (x) {
              _t?.cancel();
              widget.ctrl.set(widget.address, d.index, x.round());
              setState(() => _drag = null);
            }
          : null,
    );
    if (widget.desktop) {
      slider = DesktopScrollStepper(
        onStep: enabled
            ? (direction) {
                final current = _drag ?? widget.raw;
                final next = (current + direction).clamp(d.min, d.max);
                if (next != current) _change(next.toDouble(), wheel: true);
              }
            : null,
        child: slider,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(tr(d.name))),
              IconButton(
                icon: const Icon(Icons.remove),
                onPressed: v > d.min
                    ? () => widget.ctrl.set(widget.address, d.index, v - 1)
                    : null,
              ),
              SizedBox(
                width: 80,
                child: Text(
                  widget.format(v),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add),
                onPressed: v < d.max
                    ? () => widget.ctrl.set(widget.address, d.index, v + 1)
                    : null,
              ),
            ],
          ),
          slider,
        ],
      ),
    );
  }
}

/// Wählbare Kachel; die gewählte ist bernsteinfarben umrandet.
class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
    this.onLongPress,
    this.enabled = true,
    this.marked = false,
    this.subtitle,
    this.disabledReason,
  });
  final String label;
  final String? subtitle;
  final String? disabledReason;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;
  final VoidCallback? onLongPress;
  final bool enabled;
  final bool marked;

  @override
  Widget build(BuildContext context) {
    final labelText = Text(
      label,
      textAlign: TextAlign.center,
      style: buttonLabelStyle(context).copyWith(
        decoration: disabledReason != null ? TextDecoration.lineThrough : null,
      ),
    );
    final detail = disabledReason ?? subtitle;
    final text = detail == null
        ? labelText
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              labelText,
              Text(
                detail,
                textAlign: TextAlign.center,
                style: (usesDesktopPopups ? dts : ts)(12, color: Palette.muted),
              ),
            ],
          );
    return SourceOption(
      reason: disabledReason,
      child: Material(
        color: selected && enabled ? Palette.surf2 : Palette.bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: selected && enabled ? Palette.amber : Palette.line,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: !enabled
              ? null
              : selected
              ? (hostHasInterface ? onLongPress : null)
              : onTap,
          onLongPress: enabled ? onLongPress : null,
          onSecondaryTap: enabled && hostHasInterface ? onLongPress : null,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 2 : 12,
              vertical: 9,
            ),
            child: Opacity(
              opacity: enabled || disabledReason != null ? 1 : 0.45,
              child: marked
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(child: text),
                        Text(
                          ' *',
                          style: (usesDesktopPopups ? dts : ts)(
                            10,
                            color: Palette.muted,
                          ),
                        ),
                      ],
                    )
                  : text,
            ),
          ),
        ),
      ),
    );
  }
}
