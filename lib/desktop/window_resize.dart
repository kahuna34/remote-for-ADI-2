import 'dart:async';

import 'package:flutter/foundation.dart';

/// Meldet, ob das Desktop-Fenster gerade in der Größe gezogen wird. Der Host
/// ruft [step] bei jedem Größenschritt auf; 200 ms nach dem letzten Schritt
/// gilt das Ziehen als beendet.
///
/// Während des Ziehens pausieren Daueranimationen (Analyzer): Ein laufendes
/// Analyzer-Bild in der alten Größe ließ jeden Größenschritt zusätzlich warten
/// (gemessen 2026-11-29 unter Windows: ~370 Bilder auf ~200 Schritte).
class WindowResize extends ValueNotifier<bool> {
  WindowResize._() : super(false);
  static final instance = WindowResize._();
  static const settle = Duration(milliseconds: 200);
  Timer? _end;

  void step() {
    value = true;
    _end?.cancel();
    _end = Timer(settle, () => value = false);
  }
}
