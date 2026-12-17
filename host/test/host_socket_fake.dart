import 'dart:async';
import 'dart:io';

/// Duplex WebSocket messages and close handling without a TCP listener.
class FakeHostSocket extends Stream<dynamic> implements WebSocket {
  final _input = StreamController<dynamic>();
  late FakeHostSocket peer;
  bool _closed = false, rejectWrites = false;
  dynamic Function(dynamic)? transformFrame;
  @override
  Duration? pingInterval;
  @override
  void add(dynamic data) {
    if (_closed || rejectWrites) throw StateError('closed');
    peer._input.add(transformFrame?.call(data) ?? data);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (_closed) return;
    _closed = true;
    peer._closed = true;
    unawaited(_input.close());
    unawaited(peer._input.close());
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _input.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
