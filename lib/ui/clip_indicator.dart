import 'package:flutter/material.dart';

import '../analyzer/clip_hold.dart';
import '../l10n/l10n.dart';
import 'theme.dart';

class ClipIndicator extends StatelessWidget {
  const ClipIndicator({
    super.key,
    required this.clips,
    required this.meter,
    required this.channel,
    this.indicatorKey,
    this.compact = false,
    this.segment = false,
  });
  final ClipHold clips;
  final Object meter;
  final int channel;
  final Key? indicatorKey;
  final bool compact, segment;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: clips,
    builder: (context, _) {
      final held = clips.held(meter, channel);
      return Tooltip(
        message: tr('Clip zurücksetzen'),
        child: Semantics(
          button: true,
          label: '${tr('CLIP')} ${tr(channel == 0 ? 'L' : 'R')}',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => clips.reset(meter, channel),
            child: Container(
              key: indicatorKey,
              width: segment ? 12 : null,
              height: segment ? 6 : null,
              padding: segment
                  ? EdgeInsets.zero
                  : EdgeInsets.symmetric(
                      horizontal: compact ? 3 : 6,
                      vertical: compact ? 1 : 3,
                    ),
              color: held ? Palette.red : Palette.surf2,
              child: segment
                  ? null
                  : Text(
                      tr('CLIP'),
                      style: dts(
                        compact ? 8 : 10,
                        color: held ? Colors.white : Palette.muted,
                        height: 1,
                      ),
                    ),
            ),
          ),
        ),
      );
    },
  );
}
