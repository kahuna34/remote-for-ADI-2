import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../app_info.dart';
import '../../l10n/l10n.dart';
import '../theme.dart';
import 'desktop_popup.dart';

Future<void> showAppLicenses(BuildContext context) async {
  if (usesDesktopPopups) {
    await showDesktopDialog<void>(
      context: context,
      builder: (_) => const DesktopLicenses(),
    );
  } else {
    showLicensePage(
      context: context,
      applicationName: 'Remote for ADI-2',
      applicationVersion: appVersion,
    );
  }
}

class DesktopLicenses extends StatefulWidget {
  const DesktopLicenses({super.key});
  @override
  State<DesktopLicenses> createState() => _DesktopLicensesState();
}

class _DesktopLicensesState extends State<DesktopLicenses> {
  late final _licenses = LicenseRegistry.licenses.toList();
  String? _selected;
  @override
  Widget build(BuildContext context) => DesktopDialogBody(
    title: Text(tr('Open-Source-Lizenzen')),
    child: FutureBuilder<List<LicenseEntry>>(
      future: _licenses,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('${snapshot.error}'));
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final entries = snapshot.data!;
        final packages = entries.expand((e) => e.packages).toSet().toList()
          ..sort();
        final selected = _selected ?? packages.firstOrNull;
        return Row(
          children: [
            SizedBox(
              width: 280,
              child: ListView(
                children: [
                  for (final package in packages)
                    ListTile(
                      selected: selected == package,
                      title: Text(package, style: dts(13)),
                      onTap: () => setState(() => _selected = package),
                    ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: ListView(
                key: ValueKey(selected),
                padding: const EdgeInsets.all(24),
                children: [
                  for (final entry in entries.where(
                    (e) => e.packages.contains(selected),
                  ))
                    for (final paragraph in entry.paragraphs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: SelectableText(
                          paragraph.text,
                          style: dts(13, height: 1.5),
                        ),
                      ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}
