import 'package:shared_preferences/shared_preferences.dart';

/// Routes the main window's view preferences to its physical device. Reads of
/// old settings remain valid until the device writes its own preference.
class DeviceViewPreferences implements SharedPreferences {
  DeviceViewPreferences(this.store, this.namespace);
  final SharedPreferences store;
  final String namespace;
  static const _sharedKeys = {
    'safety_notice_version',
    'eq_favorites',
    'eq_library_enabled',
    'update_check',
    'last_update_check',
    'skipped_update_version',
    'available_update_version',
    'available_update_url',
  };
  String _key(String key) =>
      _sharedKeys.contains(key) ? key : '$namespace.$key';
  String _read(String key) => store.containsKey(_key(key)) ? _key(key) : key;
  @override
  Object? get(String key) => store.get(_read(key));
  @override
  bool? getBool(String key) => store.getBool(_read(key));
  @override
  int? getInt(String key) => store.getInt(_read(key));
  @override
  double? getDouble(String key) => store.getDouble(_read(key));
  @override
  String? getString(String key) => store.getString(_read(key));
  @override
  List<String>? getStringList(String key) => store.getStringList(_read(key));
  @override
  bool containsKey(String key) => store.containsKey(_read(key));
  @override
  Set<String> getKeys() => store
      .getKeys()
      .where((k) => k.startsWith('$namespace.'))
      .map((k) => k.substring(namespace.length + 1))
      .toSet();
  @override
  Future<bool> setBool(String key, bool value) =>
      store.setBool(_key(key), value);
  @override
  Future<bool> setInt(String key, int value) => store.setInt(_key(key), value);
  @override
  Future<bool> setDouble(String key, double value) =>
      store.setDouble(_key(key), value);
  @override
  Future<bool> setString(String key, String value) =>
      store.setString(_key(key), value);
  @override
  Future<bool> setStringList(String key, List<String> value) =>
      store.setStringList(_key(key), value);
  @override
  Future<bool> remove(String key) => store.remove(_key(key));
  @override
  Future<void> reload() => store.reload();
  @override
  Future<bool> clear() async => false;
  @override
  Future<bool> commit() async => true;
}
