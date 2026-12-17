import 'package:flutter/foundation.dart';

import 'host_protocol.dart';

class HostDiscovery extends ChangeNotifier {
  final Map<String, HostEndpoint> hosts = {};
  Future<void> start() async {}
}
