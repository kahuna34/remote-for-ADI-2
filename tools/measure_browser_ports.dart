// Run without elevated privileges to compare macOS wildcard/interface binding.
import 'dart:io';

Future<void> main() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  for (final address in [
    InternetAddress.anyIPv4,
    InternetAddress.loopbackIPv4,
    for (final interface in interfaces) ...interface.addresses,
  ]) {
    for (final port in [80, 47322]) {
      try {
        final server = await HttpServer.bind(address, port);
        stdout.writeln('${address.address}:$port OK');
        await server.close(force: true);
      } on SocketException catch (error) {
        stdout.writeln('${address.address}:$port ${error.osError}');
      }
    }
  }
}
