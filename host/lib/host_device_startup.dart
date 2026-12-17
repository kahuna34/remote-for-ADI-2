import 'host_preferences.dart';

/// Local window choice, independent of the primary MIDI route and of clients'
/// own choices. Discovery alone never opens a window.
class HostDeviceStartup {
  HostDeviceStartup(this.preferences)
    : remember = preferences.getBool(rememberKey) ?? false;

  static const rememberKey = 'remember_startup_device';
  static const deviceKey = 'startup_device';
  final HostPreferences preferences;
  bool remember;
  String? selectedDevice;
  Set<String> _connected = {};

  bool get needsChoice => selectedDevice == null && _connected.length > 1;

  void updateDevices(Iterable<String> connected) {
    _connected = connected.toSet();
    // Keep an explicit choice stable, including across USB removal/replug.
    if (selectedDevice != null) return;
    final saved = remember ? preferences.getString(deviceKey) : null;
    if (_connected.length == 1) {
      selectedDevice = _connected.single;
    } else if (saved != null && _connected.contains(saved)) {
      selectedDevice = saved;
    }
  }

  Future<void> setRemember(bool value) async {
    if (!await preferences.setBool(rememberKey, value)) {
      throw StateError('Startup device preference persistence failed');
    }
    remember = value;
    if (!value || selectedDevice == null) {
      if (!await preferences.remove(deviceKey)) {
        throw StateError('Startup device preference removal failed');
      }
    } else {
      await _saveDevice(selectedDevice!);
    }
  }

  Future<void> choose(String id) async {
    if (remember) await _saveDevice(id);
    selectedDevice = id;
  }

  Future<void> _saveDevice(String id) async {
    if (!await preferences.setString(deviceKey, id)) {
      throw StateError('Startup device persistence failed');
    }
  }

  Future<void> openSurface({
    required Future<void> Function(String) openDevice,
    required Future<void> Function() showChooser,
    required Future<void> Function() showDefault,
  }) async {
    if (needsChoice) {
      await showChooser();
    } else if (selectedDevice case final String id) {
      await openDevice(id);
    } else {
      await showDefault();
    }
  }
}
