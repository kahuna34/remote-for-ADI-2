/// Serializes window ownership changes, including requests from child processes.
/// Window IDs stay stable when their device changes.
class DeviceWindowRoutes {
  DeviceWindowRoutes({
    required this.present,
    required this.change,
    required this.create,
  });
  final Future<void> Function(String window) present;
  final Future<void> Function(String window, String device) change;
  final Future<String> Function(String device) create;
  final _devices = <String, String>{};
  Future<void> _pending = Future.value();

  String? deviceFor(String window) => _devices[window];
  void attach(String window, String device) => _devices[window] = device;
  void remove(String window) => _devices.remove(window);

  Future<T> _serialize<T>(Future<T> Function() work) {
    final result = _pending.then((_) => work());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Returns true only if the caller now owns the requested device.
  Future<bool> select(String window, String device) => _serialize(() async {
    final owner = _devices.entries
        .where((e) => e.value == device)
        .firstOrNull
        ?.key;
    if (owner != null) {
      await present(owner);
      return owner == window;
    }
    if (!_devices.containsKey(window)) {
      throw StateError('Unknown device window');
    }
    await change(window, device);
    _devices[window] = device;
    return true;
  });

  Future<void> open(String device) => _serialize(() async {
    final owner = _devices.entries
        .where((e) => e.value == device)
        .firstOrNull
        ?.key;
    if (owner != null) {
      await present(owner);
      return;
    }
    final window = await create(device);
    _devices[window] = device;
  });
}
