import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class FakeMdnsInterface implements NetworkInterface {
  FakeMdnsInterface(List<InternetAddress> addresses)
    : addresses = addresses.map(_Address.new).toList();
  @override
  final List<InterfaceAddress> addresses;
  @override
  String get name => 'en0';
  @override
  int get index => 1;
}

class _Address implements InterfaceAddress {
  _Address(this.value);
  final InternetAddress value;
  @override
  String get address => value.address;
  @override
  Uint8List get rawAddress => value.rawAddress;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeMdnsSocket extends Stream<RawSocketEvent>
    implements RawDatagramSocket {
  final events = StreamController<RawSocketEvent>();
  final sent = <Uint8List>[];
  final joined = <NetworkInterface>[];
  final incoming = <Datagram>[];
  bool closed = false;
  Object? joinError;
  @override
  int multicastHops = 1;

  @override
  void joinMulticast(InternetAddress group, [NetworkInterface? interface]) {
    if (joinError != null) throw joinError!;
    joined.add(interface!);
  }

  @override
  void setRawOption(RawSocketOption option) {}

  @override
  int send(List<int> buffer, InternetAddress address, int port) {
    if (closed) throw StateError('Socket closed');
    sent.add(Uint8List.fromList(buffer));
    return buffer.length;
  }

  @override
  Datagram? receive() => incoming.isEmpty ? null : incoming.removeAt(0);

  @override
  void close() {
    closed = true;
    unawaited(events.close());
  }

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => events.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
