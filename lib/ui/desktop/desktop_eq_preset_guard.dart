import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../eq/eq_history.dart';
import '../../l10n/l10n.dart';
import 'desktop_popup.dart';

KeyEventResult handleDesktopEqHistoryKey(EqHistory? history, KeyEvent event) {
  if (history == null ||
      event is! KeyDownEvent ||
      FocusManager.instance.primaryFocus?.context
              ?.findAncestorStateOfType<EditableTextState>() !=
          null) {
    return KeyEventResult.ignored;
  }
  final keyboard = HardwareKeyboard.instance;
  final mac = defaultTargetPlatform == TargetPlatform.macOS;
  final modifier = mac ? keyboard.isMetaPressed : keyboard.isControlPressed;
  if (!modifier || keyboard.isAltPressed) return KeyEventResult.ignored;
  final z = event.logicalKey == LogicalKeyboardKey.keyZ;
  final y = !mac && event.logicalKey == LogicalKeyboardKey.keyY;
  if (!z && !y) return KeyEventResult.ignored;
  if (y || keyboard.isShiftPressed) {
    history.redo();
  } else {
    history.undo();
  }
  return KeyEventResult.handled;
}

Future<bool> confirmDesktopEqPresetLoad(
  BuildContext context,
  EqHistory history,
) async {
  if (!history.dirty) return true;
  return await showDesktopDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          key: const ValueKey('desktop-eq-discard-dialog'),
          title: Text(tr('Ungespeicherte EQ-Änderungen verwerfen?')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('Abbrechen')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('Laden')),
            ),
          ],
        ),
      ) ==
      true;
}
