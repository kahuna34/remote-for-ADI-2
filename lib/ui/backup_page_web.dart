import 'package:flutter/widgets.dart';

import '../device/adi2_controller.dart';

class BackupPage extends StatelessWidget {
  const BackupPage({super.key, required this.ctrl, this.desktop = false});
  final Adi2Controller ctrl;
  final bool desktop;
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
