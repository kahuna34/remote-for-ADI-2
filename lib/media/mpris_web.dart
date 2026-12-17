import 'dart:typed_data';

class MprisMetadata {
  const MprisMetadata({
    this.title,
    this.artist,
    this.album,
    this.artUrl,
    this.app,
    this.playing = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.art,
    this.artLarge,
  });
  final String? title, artist, album, app;
  final Uri? artUrl;
  final bool playing;
  final Duration position, duration;
  final Uint8List? art;

  /// Cover in voller Größe für die eigene Oberfläche am selben Rechner.
  final Uint8List? artLarge;
}

class MprisPlayer {
  Future<MprisMetadata> read() async => const MprisMetadata();
  Future<void> command(String command) async {}
  Future<void> openPlayer() async {}
  Future<void> dispose() async {}
}
