import 'package:flutter/foundation.dart';

/// Sound states only: slot selection and other preset metadata are excluded.
/// Device readbacks never add entries on their own.
class EqHistory extends ChangeNotifier {
  EqHistory({
    required this.read,
    required this.restore,
    required this.canWrite,
    bool initiallyDirty = false,
  }) : _saved = Map.of(read()),
       _unsavedInitial = initiallyDirty;

  final Map<int, int> Function() read;
  final void Function(Map<int, int>) restore;
  final bool Function() canWrite;
  final _undo = <Map<int, int>>[];
  final _redo = <Map<int, int>>[];
  Map<int, int> _saved;
  Map<int, int>? _start;
  int _depth = 0;
  bool _restoring = false;
  bool _unsavedInitial;
  int _loads = 0;
  bool get loading => _loads != 0;
  bool get busy => _depth != 0;
  bool get canUndo => canWrite() && !busy && _undo.isNotEmpty;
  bool get canRedo => canWrite() && !busy && _redo.isNotEmpty;
  bool get dirty {
    _seedBaseline();
    return _unsavedInitial || !mapEquals(_saved, read());
  }

  void _seedBaseline() {
    // Identification can arrive before the first EQ parameter response.
    if (_saved.isEmpty && _undo.isEmpty && _redo.isEmpty && !busy) {
      _saved = Map.of(read());
    }
  }

  void begin() {
    if (_restoring) return;
    _seedBaseline();
    if (_depth++ == 0) _start = Map.of(read());
  }

  void end() {
    if (_restoring || _depth == 0) return;
    if (--_depth != 0) return;
    final before = _start!;
    _start = null;
    if (canWrite() && !mapEquals(before, read())) {
      _undo.add(before);
      if (_undo.length > 100) _undo.removeAt(0);
      _redo.clear();
    }
    notifyListeners();
  }

  void change(VoidCallback action) {
    begin();
    try {
      action();
    } finally {
      end();
    }
  }

  Future<void> load(Future<void> Function() action) async {
    begin();
    _loads++;
    notifyListeners();
    try {
      await action();
      if (canWrite()) markSaved();
    } finally {
      _loads--;
      end();
    }
  }

  void markSaved([Map<int, int>? snapshot]) {
    _saved = Map.of(snapshot ?? read());
    _unsavedInitial = false;
    notifyListeners();
  }

  void undo() {
    if (canUndo) _move(_undo, _redo);
  }

  void redo() {
    if (canRedo) _move(_redo, _undo);
  }

  void _move(List<Map<int, int>> from, List<Map<int, int>> to) {
    final next = from.removeLast();
    to.add(Map.of(read()));
    _restoring = true;
    try {
      restore(next);
    } finally {
      _restoring = false;
      notifyListeners();
    }
  }
}
