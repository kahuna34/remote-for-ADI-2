import 'dart:async';
import 'dart:io';

/// The Linux runner handles this switch before GTK/Flutter initialization. It
/// sets PR_SET_PDEATHSIG, checks the parent race, then execs the recorder. No
/// shell, Python interpreter, setsid utility or additional package is needed.
Future<Process> startLinuxAudioProcess(
  String command,
  List<String> args,
) async {
  String? executable;
  for (final directory
      in (Platform.environment['PATH'] ?? '/usr/bin:/bin').split(':')) {
    final candidate = '${directory.isEmpty ? '.' : directory}/$command';
    if (await File(candidate).exists()) {
      executable = candidate;
      break;
    }
  }
  if (executable == null) throw ProcessException(command, args, 'Not found', 2);
  return startLinuxGuardedProcess(executable, args);
}

/// Shared with auxiliary windows, including AppImage launches. The exec keeps
/// the same PID and parent-death guard; no shell remains behind.
Future<Process> startLinuxGuardedProcess(String executable, List<String> args) {
  return Process.start(Platform.resolvedExecutable, [
    '--linux-audio-child',
    '$pid',
    executable,
    ...args,
  ]);
}

Future<void> terminateLinuxProcess(Process process) async {
  process.kill(ProcessSignal.sigterm);
  try {
    await process.exitCode.timeout(const Duration(milliseconds: 500));
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    // Never let an unresponsive exit notification hold shutdown indefinitely.
    try {
      await process.exitCode.timeout(const Duration(milliseconds: 500));
    } on TimeoutException {
      /* SIGKILL has been sent. */
    }
  }
}
