/// Match a model name, never the substring in another device such as MADI2.
/// Shared by MIDI discovery and audio capture discovery.
final _adi2Name = RegExp(
  r'(^|[^a-z0-9])adi[- ]?2($|[^a-z0-9])',
  caseSensitive: false,
);

bool isAdi2Name(String name) => _adi2Name.hasMatch(name);
