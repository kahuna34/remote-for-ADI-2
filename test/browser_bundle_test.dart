import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tools/build_browser.dart';

void main() {
  test(
    'Browser bundle preserves nested binary assets and omits worker/maps',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'adi2-browser-bundle-',
      );
      addTearDown(() => root.delete(recursive: true));
      final files = <String, List<int>>{
        'index.html': utf8.encode('<html>ADI-2</html>'),
        'main.dart.js': utf8.encode('compiled surface'),
        'canvaskit/canvaskit.wasm': [0, 97, 115, 109, 255],
        'assets/fonts/Archivo.ttf': [0, 1, 2, 255],
        'main.dart.js.map': utf8.encode('private source map'),
        'flutter_service_worker.js': utf8.encode('worker'),
      };
      for (final entry in files.entries) {
        final file = File('${root.path}/build/web/${entry.key}');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(entry.value);
      }
      await bundleBrowser(root);
      final packed = await File(
        '${root.path}/host/assets/browser/browser.bundle',
      ).readAsBytes();
      final decoded =
          jsonDecode(utf8.decode(gzip.decode(packed))) as Map<String, dynamic>;
      expect(
        decoded.keys,
        containsAll([
          'index.html',
          'main.dart.js',
          'canvaskit/canvaskit.wasm',
          'assets/fonts/Archivo.ttf',
        ]),
      );
      expect(decoded, isNot(contains('main.dart.js.map')));
      expect(decoded, isNot(contains('flutter_service_worker.js')));
      for (final entry in decoded.entries) {
        expect(base64Decode(entry.value as String), files[entry.key]);
      }
    },
  );

  test(
    'Missing web application fails before producing a host payload',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'adi2-browser-incomplete-',
      );
      addTearDown(() => root.delete(recursive: true));
      final index = File('${root.path}/build/web/index.html');
      await index.parent.create(recursive: true);
      await index.writeAsString('<html></html>');
      await expectLater(bundleBrowser(root), throwsStateError);
      expect(
        await File('${root.path}/host/assets/browser/browser.bundle').exists(),
        isFalse,
      );
    },
  );
}
