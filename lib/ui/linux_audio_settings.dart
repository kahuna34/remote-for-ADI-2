import 'dart:async';

import 'package:flutter/material.dart';

import '../host/host_client.dart';
import '../l10n/l10n.dart';
import 'desktop/desktop_popup.dart';

String usbRateLabel(int rate) {
  final value = (rate / 1000).toString().replaceFirst(RegExp(r'\.0$'), '');
  return AppLang.instance.language == AppLanguage.de
      ? value.replaceAll('.', ',')
      : value;
}

Future<void> setLinuxAudio(
  BuildContext context,
  HostClient host, {
  int? rate,
  bool? follow,
  bool reset = false,
}) => changeLinuxAudio(
  context,
  host.linuxAudio,
  (payload) {
    if (!host.connected) return;
    host.send('linux_audio_set', payload);
    // The analyzer has no status line, so report success or refusal here.
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) unawaited(_reportLinuxAudio(host, messenger));
  },
  rate: rate,
  follow: follow,
  reset: reset,
);

Future<void> _reportLinuxAudio(
  HostClient host,
  ScaffoldMessengerState messenger,
) async {
  final before = host.linuxAudio?['result'];
  final done = Completer<void>();
  void changed() {
    final audio = host.linuxAudio;
    if (!done.isCompleted &&
        audio?['busy'] != true &&
        audio?['result'] != before) {
      done.complete();
    }
  }

  host.addListener(changed);
  await done.future.timeout(const Duration(seconds: 8), onTimeout: () {});
  host.removeListener(changed);
  final result = host.linuxAudio?['result'];
  if (messenger.mounted && result is String && result.isNotEmpty) {
    final width = MediaQuery.sizeOf(messenger.context).width - 32;
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: width < 360 ? width : 360,
        content: Text(result),
      ),
    );
  }
}

Future<void> changeLinuxAudio(
  BuildContext context,
  Map<String, dynamic>? audio,
  void Function(Map<String, dynamic>) send, {
  int? rate,
  bool? follow,
  bool reset = false,
}) async {
  // Busy is no reason to drop a click: the host runs requests in order.
  if (audio == null || audio['enabled'] != true) return;
  final revision = audio['revision'];
  final target = reset || rate == 0
      ? 0
      : rate ??
            (follow == true
                ? (audio['pendingRate'] ?? audio['spdifRate']) as int?
                : audio['selectedRate'] as int?);
  // Turning tracking off only stops offering changes; it never restores a rate.
  if (follow == false && rate == null && !reset) {
    send({'follow': false, 'confirmed': true, 'revision': revision});
    return;
  }
  if (target == null) return;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('USB-Samplingrate')),
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 380),
      content: Text(
        [
          if (audio['deviceOnly'] == true)
            target == 0
                ? tr('Der DAC folgt wieder der Samplingrate des PCs.')
                : trf(
                    'Der DAC läuft dann über USB mit {rate} kHz. Die Samplingrate des PCs bleibt gleich. Musik vom PC wird für den DAC umgerechnet.',
                    {'rate': usbRateLabel(target)},
                  )
          else
            target == 0
                ? tr(
                    'Die USB-Samplingrate wird für den ganzen PC auf Automatisch gestellt. Andere Programme können dadurch unterbrochen werden oder müssen umrechnen. Die SPDIF-Samplingrate passt nicht unbedingt zu ihnen.',
                  )
                : trf(
                    'Die USB-Samplingrate wird für den ganzen PC auf {rate} kHz gestellt. Andere Programme können dadurch unterbrochen werden oder müssen umrechnen. Die SPDIF-Samplingrate passt nicht unbedingt zu ihnen.',
                    {'rate': usbRateLabel(target)},
                  ),
          if (audio['restart'] == true)
            tr(
              'Die Benutzerkonfiguration wird angepasst und der Audiodienst neu gestartet.',
            ),
        ].join('\n\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(tr('Abbrechen')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(tr('Umstellen')),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  send({
    'rate': target,
    'follow': follow ?? (rate != null ? false : audio['followSpdif'] == true),
    'reset': reset,
    'confirmed': true,
    'revision': revision,
  });
}

class LinuxAudioSettings extends StatelessWidget {
  const LinuxAudioSettings({
    super.key,
    required this.host,
    this.statusOnly = false,
  });
  final HostClient host;
  final bool statusOnly;
  @override
  Widget build(BuildContext context) => LinuxAudioControls(
    listenable: host,
    read: () => host.linuxAudio,
    send: (payload) {
      if (host.connected) host.send('linux_audio_set', payload);
    },
    statusOnly: statusOnly,
  );
}

/// Shared controls for the local management window and authenticated UI.
class LinuxAudioControls extends StatelessWidget {
  const LinuxAudioControls({
    super.key,
    required this.listenable,
    required this.read,
    required this.send,
    this.statusOnly = false,
  });
  final Listenable listenable;
  final Map<String, dynamic>? Function() read;
  final void Function(Map<String, dynamic>) send;
  final bool statusOnly;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: listenable,
    builder: (context, _) {
      final audio = read();
      if (audio == null) return const SizedBox.shrink();
      final enabled = audio['enabled'] == true && audio['busy'] != true;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            dense: true,
            title: Text(
              trf('Audiosystem: {system}', {'system': audio['system']}),
            ),
            subtitle: audio['result'] is String
                ? Text(audio['result'] as String)
                : null,
          ),
          if (!statusOnly) ...[
            if (audio['hint'] is String && (audio['hint'] as String).isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(audio['hint'] as String),
              ),
            ListTile(
              dense: true,
              title: Text(tr('USB-Samplingrate')),
              subtitle: usesDesktopPopups
                  ? DesktopDropdown<int>(
                      value: audio['selectedRate'] as int? ?? 0,
                      items: [
                        for (final rate in [
                          0,
                          44100,
                          48000,
                          88200,
                          96000,
                          176400,
                          192000,
                        ])
                          DesktopChoiceItem(
                            rate,
                            rate == 0
                                ? tr('Automatisch')
                                : '${usbRateLabel(rate)} kHz',
                          ),
                      ],
                      onChanged: enabled
                          ? (rate) => changeLinuxAudio(
                              context,
                              audio,
                              send,
                              rate: rate,
                            )
                          : null,
                    )
                  : DropdownButton<int>(
                      isExpanded: true,
                      value: audio['selectedRate'] as int? ?? 0,
                      items: [
                        for (final rate in [
                          0,
                          44100,
                          48000,
                          88200,
                          96000,
                          176400,
                          192000,
                        ])
                          DropdownMenuItem(
                            value: rate,
                            child: Text(
                              rate == 0
                                  ? tr('Automatisch')
                                  : '${usbRateLabel(rate)} kHz',
                            ),
                          ),
                      ],
                      onChanged: enabled
                          ? (rate) => changeLinuxAudio(
                              context,
                              audio,
                              send,
                              rate: rate,
                            )
                          : null,
                    ),
            ),
            SwitchListTile(
              dense: true,
              title: Text(tr('An SPDIF-Samplingrate anpassen')),
              value: audio['followSpdif'] == true,
              onChanged:
                  enabled &&
                      (audio['followSpdif'] == true ||
                          audio['spdifRate'] != null)
                  ? (follow) =>
                        changeLinuxAudio(context, audio, send, follow: follow)
                  : null,
            ),
            if (audio['pendingRate'] case final int pending)
              TextButton(
                key: const ValueKey('linux-audio-pending-rate'),
                onPressed: enabled
                    ? () => changeLinuxAudio(
                        context,
                        audio,
                        send,
                        rate: pending,
                        follow: true,
                      )
                    : null,
                child: Text(
                  trf('USB-Samplingrate auf {spdif} kHz stellen', {
                    'spdif': usbRateLabel(pending),
                  }),
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: enabled
                    ? () => changeLinuxAudio(context, audio, send, reset: true)
                    : null,
                child: Text(tr('Zurücksetzen')),
              ),
            ),
          ],
        ],
      );
    },
  );
}

class LinuxAudioRateButton extends StatelessWidget {
  const LinuxAudioRateButton({
    super.key,
    required this.host,
    required this.rate,
  });
  final HostClient host;
  final int rate;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) {
      final audio = host.linuxAudio;
      if (audio == null) return const SizedBox.shrink();
      return TextButton(
        onPressed: audio['enabled'] == true && audio['busy'] != true
            ? () => setLinuxAudio(context, host, rate: rate, follow: true)
            : null,
        child: Text(
          trf('USB-Samplingrate auf {spdif} kHz stellen', {
            'spdif': usbRateLabel(rate),
          }),
        ),
      );
    },
  );
}
