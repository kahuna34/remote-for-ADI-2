import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../app_settings.dart';
import '../ui/theme.dart';
import 'host_interface.dart';
import 'window_resize.dart';
import 'browser_interface.dart';

/// Grundgröße der Kompakt-Ansicht im Desktop-Programm (Inhalt eines
/// 640 × 800-Fensters unter Windows, vom Nutzer als passend gewählt).
const Size desktopCompactSize = Size(624, 761);

/// Grundgröße der Desktop-Oberfläche (für 1440 × 900 gestaltet und getestet).
/// Sie wird immer in dieser Größe aufgebaut und gleichmäßig skaliert: kein
/// Umschalten auf Kompakt in kleinen Fenstern, keine zweite Kopfzeile,
/// beim Ziehen ändert sich nur der Maßstab.
const Size desktopShellSize = Size(1440, 900);

/// Kompakt-Ansicht am Desktop: Die ganze Oberfläche wird in einer festen
/// Grundgröße aufgebaut und als Ganzes gleichmäßig auf das Fenster skaliert –
/// Kopfbereich, Ring, Tasten, Schrift und Leiste im selben Verhältnis. Beim
/// Ziehen der Fenstergröße ändert sich nur der Maßstab, nicht die Anordnung.
class DesktopCompactScale extends StatefulWidget {
  const DesktopCompactScale({
    super.key,
    required this.child,
    this.preferDesktop = false,
  });
  final Widget child;
  final bool preferDesktop;

  @override
  State<DesktopCompactScale> createState() => _DesktopCompactScaleState();
}

class _DesktopCompactScaleState extends State<DesktopCompactScale> {
  /// Während des Ziehens der Fenstergröße zeigt die skalierte Oberfläche ein
  /// einmal gerastertes Bild von sich (sieht bei gleichmäßiger Skalierung
  /// gleich aus) statt in jedem Schritt alle Elemente neu zu zeichnen; 200 ms
  /// nach dem letzten Schritt wieder die echte Oberfläche.
  final _snapshot = SnapshotController();

  void _resize() => _snapshot.allowSnapshotting = WindowResize.instance.value;

  @override
  void initState() {
    super.initState();
    WindowResize.instance.addListener(_resize);
  }

  @override
  void dispose() {
    WindowResize.instance.removeListener(_resize);
    _snapshot.dispose();
    super.dispose();
  }

  Widget get child => widget.child;
  bool get preferDesktop => widget.preferDesktop;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: AppSettings.instance,
    builder: (context, _) {
      final media = MediaQuery.of(context);
      if (!kIsWeb && !hostHasInterface) return child;
      final desktop = kIsWeb
          ? browserUsesDesktopInterface
          : preferDesktop && AppSettings.instance.desktopDesign;
      if (!desktop && !kIsWeb && !AppSettings.instance.linuxCompact) {
        return child;
      }
      // Keep Navigator/HomePage mounted when switching browser modes.
      // Remounting SafetyGate would start the host session again. Phone mode
      // uses the real viewport with an identity transform.
      final base = desktop
          ? desktopShellSize
          : kIsWeb
          ? media.size
          : desktopCompactSize;
      // Ganze Fensterfläche füllen; der Inhalt steht mittig.
      return SizedBox.expand(
        child: ColoredBox(
          color: Palette.bg,
          child: FittedBox(
            key: ValueKey(
              kIsWeb
                  ? 'browser-interface-scale'
                  : desktop
                  ? 'desktop-shell-scale'
                  : 'desktop-compact-scale',
            ),
            child: SizedBox.fromSize(
              size: base,
              child: SnapshotWidget(
                controller: _snapshot,
                mode: SnapshotMode.permissive,
                child: MediaQuery(
                  data: kIsWeb && !desktop
                      ? media
                      : media.copyWith(
                          size: base,
                          padding: EdgeInsets.zero,
                          viewPadding: EdgeInsets.zero,
                          viewInsets: EdgeInsets.zero,
                        ),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
