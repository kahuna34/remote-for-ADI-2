import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'setup_file_model.dart';

class SetupFileStore {
  static const _dirKey = 'setup_files_dir';
  static bool get _desktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// Nur für Tests: fester Ordner statt Dokumente/Einstellung.
  static Directory? debugDirectory;

  /// Standardordner. Am Desktop sichtbar unter Dokumente, auf Smartphone und
  /// Tablet wie bisher im App-Ordner.
  static Future<Directory> defaultDirectory() async {
    final base = await getApplicationDocumentsDirectory();
    return Directory(
      _desktop
          ? '${base.path}${Platform.pathSeparator}Remote for ADI-2'
                '${Platform.pathSeparator}Setups'
          : '${base.path}/setup_files',
    );
  }

  /// Aktueller Ablageort (vom Nutzer gewählt oder Standard).
  static Future<Directory> directory() async {
    if (debugDirectory case final dir?) return dir.create(recursive: true);
    String? chosen;
    if (_desktop) {
      try {
        chosen = (await SharedPreferences.getInstance()).getString(_dirKey);
      } catch (_) {
        chosen = null; // Ohne Einstellungsspeicher: Standardordner.
      }
    }
    final dir = chosen != null && chosen.isNotEmpty
        ? Directory(chosen)
        : await defaultDirectory();
    await dir.create(recursive: true);
    if (_desktop && chosen == null) await _migrateLegacy(dir);
    return dir;
  }

  /// Ablageort ändern; vorhandene Setup-Dateien werden dorthin kopiert
  /// (die alten bleiben liegen). null = zurück zum Standard.
  static Future<Directory> setDirectory(String? path) async {
    final old = await directory();
    final prefs = await SharedPreferences.getInstance();
    if (path == null || path.isEmpty) {
      await prefs.remove(_dirKey);
    } else {
      await prefs.setString(_dirKey, path);
    }
    final next = await directory();
    if (old.absolute.path != next.absolute.path) await _copyAll(old, next);
    return next;
  }

  static Future<void> _copyAll(Directory from, Directory to) async {
    if (!await from.exists()) return;
    await for (final file in from.list()) {
      if (file is! File || !file.path.endsWith('.adi2setup.json')) continue;
      final name = file.uri.pathSegments.last;
      final target = File('${to.path}${Platform.pathSeparator}$name');
      if (!await target.exists()) await file.copy(target.path);
    }
  }

  /// Frühere Desktop-Versionen speicherten unter Dokumente/setup_files.
  static Future<void> _migrateLegacy(Directory dir) async {
    final base = await getApplicationDocumentsDirectory();
    final legacy = Directory(
      '${base.path}${Platform.pathSeparator}setup_files',
    );
    if (!await legacy.exists()) return;
    await _copyAll(legacy, dir);
    await for (final file in legacy.list()) {
      if (file is File && file.path.endsWith('.adi2setup.json')) {
        final name = file.uri.pathSegments.last;
        if (await File('${dir.path}${Platform.pathSeparator}$name').exists()) {
          await file.delete();
        }
      }
    }
    if (await legacy.list().isEmpty) await legacy.delete();
  }

  static Future<Directory> _directory() => directory();

  static Future<File> save(Adi2SetupFile setup) async {
    final directory = await _directory();
    // Imported files never silently overwrite an existing snapshot.
    var file = File('${directory.path}/${setup.fileName}');
    var suffix = 1;
    while (await file.exists()) {
      file = File('${directory.path}/${suffix++}_${setup.fileName}');
    }
    return file.writeAsString(setup.encode());
  }

  static Future<List<(File, Adi2SetupFile)>> list(String variant) async {
    final directory = await _directory();
    final result = <(File, Adi2SetupFile)>[];
    await for (final file in directory.list()) {
      if (file is! File || !file.path.endsWith('.json')) continue;
      try {
        final setup = Adi2SetupFile.decode(await file.readAsString());
        if (setup.variant == variant) result.add((file, setup));
      } on FormatException {
        // Leave unrecognized files on disk for recovery.
      }
    }
    result.sort((a, b) => b.$2.created.compareTo(a.$2.created));
    return result;
  }
}
