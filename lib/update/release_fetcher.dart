import 'dart:convert';
import 'dart:io';

Future<String> fetchLatestRelease() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    return await (() async {
      final request = await client.getUrl(
        Uri.https(
          'api.github.com',
          '/repos/kahuna34/remote-for-ADI-2/releases/latest',
        ),
      );
      request.headers.set('Accept', 'application/vnd.github+json');
      request.headers.set('User-Agent', 'Remote-for-ADI-2');
      final response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      return response.transform(utf8.decoder).join();
    })().timeout(const Duration(seconds: 10));
  } finally {
    client.close(force: true);
  }
}
