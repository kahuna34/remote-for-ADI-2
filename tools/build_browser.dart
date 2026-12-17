// Build the same Flutter surface for the host's local, offline HTTPS origin.
import 'dart:convert';
import 'dart:io';

Future<void> bundleBrowser(Directory root) async {
  final web = Directory('${root.path}/build/web');
  final assets = <String, String>{};
  var total = 0;
  final entries = await web.list(recursive: true, followLinks: false).toList();
  entries.sort((a, b) => a.path.compareTo(b.path));
  for (final file in entries.whereType<File>()) {
    final name = file.path.substring(web.path.length + 1).replaceAll('\\', '/');
    // No persistent service worker: revoked/updated clients must reload from
    // this host. Do not distribute debug symbols or public source maps.
    if (name.endsWith('.map') || name == 'flutter_service_worker.js') continue;
    final bytes = await file.readAsBytes();
    total += bytes.length;
    assets[name] = base64Encode(bytes);
  }
  if (!assets.containsKey('index.html') ||
      !assets.containsKey('main.dart.js')) {
    throw StateError('Complete Flutter web build required');
  }
  final bundle = File('${root.path}/host/assets/browser/browser.bundle');
  await bundle.parent.create(recursive: true);
  final packed = gzip.encode(utf8.encode(jsonEncode(assets)));
  await bundle.writeAsBytes(packed, flush: true);
  stdout.writeln(
    'Browser surface: $total bytes; embedded bundle: ${packed.length} bytes',
  );
}

Future<void> buildBrowser(Directory root, String flutter) async {
  final args = [
    'build',
    'web',
    '--release',
    '--pwa-strategy=none',
    '--dart-define=FLUTTER_WEB_CANVASKIT_URL=canvaskit/',
  ];
  final process = await Process.start(
    flutter,
    args,
    workingDirectory: root.path,
    runInShell: Platform.isWindows,
    mode: ProcessStartMode.inheritStdio,
  );
  final status = await process.exitCode;
  if (status != 0) {
    throw ProcessException(flutter, args, 'Browser build failed', status);
  }
  await bundleBrowser(root);
}

Future<void> main(List<String> arguments) async {
  final root = File.fromUri(Platform.script).parent.parent;
  if (arguments.contains('--bundle-only')) {
    await bundleBrowser(root);
    return;
  }
  final index = arguments.indexOf('--flutter');
  final flutter = index >= 0
      ? arguments[index + 1]
      : Platform.environment['FLUTTER'] ?? 'flutter';
  await buildBrowser(root, flutter);
}
