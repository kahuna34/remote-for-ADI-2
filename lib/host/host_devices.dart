/// Public, opaque device identity. USB serials never travel as routing IDs.
class HostDevice {
  const HostDevice({
    required this.id,
    required this.label,
    this.connected = true,
  });
  final String id, label;
  final bool connected;

  static List<HostDevice> decode(Object? value) {
    if (value is! List) return const [];
    return [
      for (final row in value.whereType<Map>())
        if (row['id'] is String && row['label'] is String)
          HostDevice(
            id: row['id'] as String,
            label: row['label'] as String,
            connected: row['connected'] != false,
          ),
    ]..sort((a, b) => a.id.compareTo(b.id));
  }
}
