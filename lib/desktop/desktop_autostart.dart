import 'package:flutter/foundation.dart';

/// OS registration belongs to the host. Standalone apps leave this unset.
class DesktopAutostart extends ChangeNotifier {
  DesktopAutostart({required this.read, required this.write});

  static final registration = ValueNotifier<DesktopAutostart?>(null);
  final Future<bool> Function() read;
  final Future<void> Function(bool) write;
  bool? _value;
  bool _busy = false;
  bool _disposed = false;
  bool? get value => _value;
  bool get busy => _busy;

  Future<void> refresh() async {
    if (_disposed) return;
    try {
      _value = await read();
    } catch (_) {
      _value = null;
      rethrow;
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (_busy || _disposed) return;
    _busy = true;
    notifyListeners();
    try {
      await write(enabled);
    } finally {
      try {
        await refresh();
      } finally {
        _busy = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
