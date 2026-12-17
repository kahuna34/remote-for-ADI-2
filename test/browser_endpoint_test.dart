import 'package:adi2_remote/host/browser_endpoint.dart';
import 'package:adi2_remote/host/host_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final secure in [false, true]) {
    test(
      'Round 38 browser endpoint persists ${secure ? 'HTTPS' : 'HTTP'} and enforces its origin',
      () {
        final page = Uri.parse(
          '${secure ? 'https' : 'http'}://adi2-host.local:47322/#pair=x',
        );
        final endpoint = browserPairingEndpoint(page, randomToken());
        final restored = HostEndpoint.fromJson(endpoint.toJson());
        expect(restored.secure, secure);
        expect(browserSocketMatchesOrigin(page, restored.uri), isTrue);
        for (final foreign in [
          restored.uri.replace(host: 'attacker.local'),
          restored.uri.replace(port: 47321),
          restored.uri.replace(scheme: secure ? 'ws' : 'wss'),
          restored.uri.replace(userInfo: 'user:password'),
        ]) {
          expect(browserSocketMatchesOrigin(page, foreign), isFalse);
        }
      },
    );
  }
  test('Round 38 default HTTP port and invalid browser links', () {
    final page = Uri.parse('http://adi2-host.local/');
    final endpoint = browserPairingEndpoint(page, randomToken());
    expect(endpoint.port, 80);
    expect(endpoint.uri.toString(), 'ws://adi2-host.local:80/adi2');
    for (final location in [
      'file:///tmp/index.html',
      'ftp://adi2-host.local',
      'http://user:password@adi2-host.local',
    ]) {
      expect(
        () => browserPairingEndpoint(Uri.parse(location), randomToken()),
        throwsFormatException,
      );
    }
    expect(() => browserPairingEndpoint(page, '123456'), throwsFormatException);
  });
}
