import 'dart:math' as math;

import 'package:adi2_remote/host/host_client.dart';
import 'package:adi2_remote/l10n/l10n.dart';
import 'package:adi2_remote/ui/theme.dart';
import 'package:flutter/material.dart';

const _cardHeight = 108.0;

/// The chooser uses its own compact window geometry, independent of the shell.
Size desktopDeviceChooserSize(int count) => Size(
  count > 1 ? 760 : 460,
  (196 + ((count + 1) ~/ 2) * (_cardHeight + 12)).clamp(360, 680).toDouble(),
);

class DesktopDeviceStartPage extends StatelessWidget {
  const DesktopDeviceStartPage({
    super.key,
    required this.devices,
    required this.remember,
    required this.onRemember,
    required this.onSelect,
    this.busy = false,
  });

  final List<HostDevice> devices;
  final bool remember, busy;
  final ValueChanged<bool> onRemember;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Palette.bg,
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Gerät wählen'), style: dts(22, weight: 600)),
                const SizedBox(height: 4),
                Text(
                  tr('Welches ADI-2 soll gesteuert werden?'),
                  style: dts(13, color: Palette.muted),
                ),
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, box) {
                    final columns = box.maxWidth >= 560 ? 2 : 1;
                    final width = math.max(
                      0.0,
                      (box.maxWidth - (columns - 1) * 12) / columns,
                    );
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final device in devices)
                          SizedBox(
                            width: width,
                            height: _cardHeight,
                            child: _DeviceCard(
                              device: device,
                              busy: busy,
                              onSelect: onSelect,
                            ),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),
                Theme(
                  data: Theme.of(context)
                      .copyWith(visualDensity: VisualDensity.compact),
                  child: CheckboxListTile(
                    value: remember,
                    onChanged: busy
                        ? null
                        : (value) => onRemember(value ?? false),
                    title: Text(
                      tr('Auswahl merken'),
                      style: dts(12, color: Palette.muted),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeColor: Palette.amber,
                    side: const BorderSide(color: Palette.muted, width: 1.5),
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

class _DeviceCard extends StatefulWidget {
  const _DeviceCard({
    required this.device,
    required this.busy,
    required this.onSelect,
  });
  final HostDevice device;
  final bool busy;
  final ValueChanged<String> onSelect;

  @override
  State<_DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<_DeviceCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    // Only the native chooser receives the full name; menus keep public labels.
    final match = RegExp(r'^(.*?)\s+\((\d+)\)(?:\s.*)?$')
        .firstMatch(device.label);
    final model = match?.group(1) ?? device.label;
    final serial = match?.group(2)?.trim();
    final enabled = !widget.busy && device.connected;
    final active = enabled && _hover;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      decoration: BoxDecoration(
        color: active ? Palette.surf2 : Palette.surf,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active ? Palette.amber : Palette.line,
          width: 1,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('host-device-card-${device.id}'),
          onTap: enabled ? () => widget.onSelect(device.id) : null,
          onHover: (value) => setState(() => _hover = value),
          hoverColor: Colors.transparent,
          focusColor: Palette.amber.withValues(alpha: 0.14),
          splashColor: Palette.amber.withValues(alpha: 0.12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
            child: Row(
              children: [
                SizedBox(
                  width: 64,
                  height: 40,
                  child: CustomPaint(
                    painter: _FrontPanelPainter(connected: device.connected),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        model,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: dts(
                          17,
                          weight: 600,
                          color: device.connected
                              ? Palette.text
                              : Palette.muted,
                        ),
                      ),
                      if (serial != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          serial,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: dts(11, color: Palette.muted),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: device.connected
                                  ? Palette.green
                                  : Palette.line,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            device.connected ? tr('Verbunden') : tr('Getrennt'),
                            style: dts(
                              11,
                              color: device.connected
                                  ? Palette.green
                                  : Palette.muted,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (device.connected)
                  Icon(
                    Icons.chevron_right,
                    size: 22,
                    color: active ? Palette.amber : Palette.muted,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Schlichte Front des ADI-2: Gehäuse, Display, zwei Regler.
class _FrontPanelPainter extends CustomPainter {
  const _FrontPanelPainter({required this.connected});
  final bool connected;

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(5),
    );
    canvas.drawRRect(body, Paint()..color = Palette.bg);
    canvas.drawRRect(
      body.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Palette.line,
    );
    final h = size.height;
    final display = RRect.fromRectAndRadius(
      Rect.fromLTWH(size.width * 0.12, h * 0.28, size.width * 0.34, h * 0.44),
      const Radius.circular(2),
    );
    canvas.drawRRect(
      display,
      Paint()
        ..color = connected
            ? Palette.amber.withValues(alpha: 0.85)
            : Palette.surf2,
    );
    final knob = Paint()..color = connected ? Palette.muted : Palette.surf2;
    canvas.drawCircle(Offset(size.width * 0.62, h / 2), h * 0.16, knob);
    canvas.drawCircle(Offset(size.width * 0.82, h / 2), h * 0.2, knob);
  }

  @override
  bool shouldRepaint(_FrontPanelPainter old) => old.connected != connected;
}
