import 'package:web/web.dart' as web;

import 'host_client.dart';
import 'browser_endpoint.dart';

Uri? _location;
String? _token;
Object? _captureError;

/// Capture before Flutter's Navigator can replace the initial URL fragment.
/// The fragment never enters HTTP requests, referrers or route history.
void captureBrowserPairing() {
  if (_location != null) return;
  final location = _location = Uri.base;
  try {
    _token = Uri.splitQueryString(location.fragment)['pair'];
  } catch (error) {
    _captureError = error;
  }
  if (_token != null || location.fragment.startsWith('pair=')) {
    web.window.history.replaceState(
      null,
      '',
      location.replace(fragment: '').toString(),
    );
  }
}

/// SharedPreferences persists the result in this origin's localStorage.
/// Consume the in-memory token before asynchronous redemption, including errors.
Future<HostCredentials?> browserPairing() async {
  captureBrowserPairing();
  final location = _location!;
  final token = _token;
  _token = null;
  final error = _captureError;
  _captureError = null;
  if (error != null) {
    throw const FormatException('Invalid browser pairing link');
  }
  if (token == null) return null;
  return HostClient.pair(
    browserPairingEndpoint(location, token),
    token,
    'Browser',
  );
}
