import 'host_protocol.dart';

/// Shared validation has no browser APIs or Secure Context dependency.
HostEndpoint browserPairingEndpoint(Uri location, String token) {
  if (!RegExp(r'^[A-Za-z0-9_=-]{40,100}$').hasMatch(token)) {
    throw const FormatException('Invalid browser pairing link');
  }
  return browserHostEndpoint(location);
}

HostEndpoint browserHostEndpoint(Uri location) {
  if (!const {'http', 'https'}.contains(location.scheme) ||
      location.host.isEmpty ||
      location.userInfo.isNotEmpty) {
    throw const FormatException('Invalid browser pairing link');
  }
  return HostEndpoint(
    id: '',
    name: location.host,
    address: location.host,
    port: location.port,
    secure: location.scheme == 'https',
  );
}

bool browserSocketMatchesOrigin(Uri location, Uri socket) =>
    const {'http', 'https'}.contains(location.scheme) &&
    socket.scheme == (location.scheme == 'https' ? 'wss' : 'ws') &&
    socket.userInfo.isEmpty &&
    socket.host == location.host &&
    socket.port == location.port;
