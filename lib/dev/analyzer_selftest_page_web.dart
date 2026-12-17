import 'package:flutter/widgets.dart';

import '../device/adi2_controller.dart';

class AnalyzerSelfTestEntry extends StatelessWidget {
  const AnalyzerSelfTestEntry({super.key, required this.child, this.ctrl});
  final Widget child;
  final Adi2Controller? ctrl;
  @override
  Widget build(BuildContext context) => child;
}
