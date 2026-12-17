import 'dart:io';

import 'package:adi2_host/host_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unit tests always resolve a temporary host log', () {
    expect(Platform.environment['FLUTTER_TEST'], 'true');
    final file = HostLog.file!;
    addTearDown(() => file.parent.deleteSync(recursive: true));
    expect(
      file.parent.parent.resolveSymbolicLinksSync(),
      Directory.systemTemp.resolveSymbolicLinksSync(),
    );
    expect(file.path, contains('adi2_host_test_log_'));
    expect(file.path, isNot(contains('Library/Logs')));
    HostLog.write('Round 62 test log');
    expect(file.readAsStringSync(), contains('Round 62 test log'));
    expect(identical(HostLog.file, file), isTrue);
  });
}
