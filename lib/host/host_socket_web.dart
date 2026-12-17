import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'browser_endpoint.dart';

class CompressionOptions {
  const CompressionOptions();
  static const compressionOff = CompressionOptions();
}

/// Browser transport only; protocol, HMAC and replay protection are shared.
class WebSocket extends Stream<dynamic> {
  WebSocket._(this._socket) {
    _socket.addEventListener(
      'message',
      ((web.MessageEvent event) {
        _frames.add(event.data.dartify());
      }).toJS,
    );
    _socket.addEventListener(
      'close',
      ((web.CloseEvent event) {
        closeCode = event.code;
        closeReason = event.reason;
        _frames.close();
      }).toJS,
    );
    _socket.addEventListener(
      'error',
      ((web.Event event) {
        _frames.addError(StateError('WebSocket connection failed'));
      }).toJS,
    );
  }
  final web.WebSocket _socket;
  final _frames = StreamController<dynamic>();
  int? closeCode;
  String? closeReason;
  static Future<WebSocket> connect(
    String url, {
    CompressionOptions? compression,
  }) async {
    final uri = Uri.parse(url);
    // Credentials stay on the page origin, including its transport scheme.
    if (!browserSocketMatchesOrigin(Uri.base, uri)) {
      throw StateError('Browser host must use same-origin WebSocket');
    }
    final socket = web.WebSocket(url);
    final result = WebSocket._(socket);
    // Frames can arrive immediately after open; buffer them until listen().
    return result;
  }

  void add(dynamic data) {
    if (_socket.readyState != web.WebSocket.OPEN) {
      throw StateError('WebSocket closed');
    }
    _socket.send((data as String).toJS);
  }

  Future<void> close([int? code, String? reason]) async {
    if (code == null) {
      _socket.close();
    } else {
      _socket.close(code, reason ?? '');
    }
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _frames.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}
