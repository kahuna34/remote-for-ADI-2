import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../eq/eq_history.dart';
import '../../l10n/l10n.dart';
import 'desktop_popup.dart';

KeyEventResult handleDesktopEqHistoryKey(EqHistory? history, KeyEvent event) {
  if (history == null || event is! KeyDownEvent) return KeyEventResult.ignored;
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext?.findAncestorStateOfType<EditableTextState>() != null &&
      focusContext
              ?.findAncestorStateOfType<_DesktopEqTextHistoryState>()
              ?.edited !=
          false) {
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

/// Numeric EQ fields defer to the device history until the user types.
/// Search/name fields are deliberately outside this scope.
class DesktopEqHistoryScope extends InheritedWidget {
  const DesktopEqHistoryScope({
    super.key,
    required this.history,
    required super.child,
  });
  final EqHistory history;
  static EqHistory? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<DesktopEqHistoryScope>()
      ?.history;
  @override
  bool updateShouldNotify(DesktopEqHistoryScope oldWidget) =>
      history != oldWidget.history;
}

class DesktopEqTextHistory extends StatefulWidget {
  const DesktopEqTextHistory({
    super.key,
    required this.history,
    required this.controller,
    required this.focusNode,
    required this.child,
    this.readHistoryText,
    this.onEscape,
  });
  final VoidCallback? onEscape;
  final String Function()? readHistoryText;
  final EqHistory? history;
  final TextEditingController controller;
  final FocusNode focusNode;
  final Widget child;
  @override
  State<DesktopEqTextHistory> createState() => _DesktopEqTextHistoryState();
}

class _DesktopEqTextHistoryState extends State<DesktopEqTextHistory> {
  bool edited = false;
  late String _text;
  void _focusChanged() {
    if (widget.focusNode.hasFocus) {
      edited = false;
      _text = widget.controller.text;
    }
  }

  void _textChanged() {
    if (widget.focusNode.hasFocus && widget.controller.text != _text) {
      edited = true;
    }
    _text = widget.controller.text;
  }

  @override
  void initState() {
    super.initState();
    _text = widget.controller.text;
    widget.controller.addListener(_textChanged);
    widget.focusNode.addListener(_focusChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_textChanged);
    widget.focusNode.removeListener(_focusChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        widget.focusNode.unfocus();
        widget.onEscape?.call();
        return KeyEventResult.handled;
      }
      if (edited) return KeyEventResult.ignored;
      final result = handleDesktopEqHistoryKey(widget.history, event);
      if (result == KeyEventResult.handled && widget.readHistoryText != null) {
        _text = widget.readHistoryText!();
        widget.controller.value = TextEditingValue(
          text: _text,
          selection: TextSelection(baseOffset: 0, extentOffset: _text.length),
        );
      }
      return result;
    },
    child: widget.child,
  );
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
