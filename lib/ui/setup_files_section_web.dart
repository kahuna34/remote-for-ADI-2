import 'package:flutter/widgets.dart';

import '../device/adi2_controller.dart';

class SetupFilesSection extends StatelessWidget {
  const SetupFilesSection({
    super.key,
    required this.ctrl,
    required this.suggestedName,
    this.desktop = false,
  });
  final Adi2Controller ctrl;
  final String suggestedName;
  final bool desktop;
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
