import 'package:flutter/material.dart';

/// Keep disabled source labels and borders equally faint across all designs.
class SourceOption extends StatelessWidget {
  const SourceOption({super.key, required this.reason, required this.child});

  final String? reason;
  final Widget child;

  @override
  Widget build(BuildContext context) => reason == null
      ? child
      : Tooltip(
          message: reason!,
          child: Opacity(opacity: 0.33, child: child),
        );
}
