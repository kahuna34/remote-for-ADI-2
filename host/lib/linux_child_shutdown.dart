import 'dart:async';
import 'dart:io';

/// Snapshot before shutting services down: children that become orphaned while
/// an isolate or window exits must still receive the final kill. Start times
/// protect against PID reuse. This also covers a worker's pending Process.start.
class LinuxChildShutdown {
  LinuxChildShutdown({
    required this.children,
    required this.signal,
    required this.alive,
  });
  final List<int> children;
  final bool Function(int, ProcessSignal) signal;
  final Future<bool> Function(int) alive;

  static Future<LinuxChildShutdown> capture() async {
    final parents = <int, int>{};
    final identities = <int, String>{};
    for (final entry in await Directory('/proc').list().toList()) {
      final child = int.tryParse(entry.path.split('/').last);
      if (child == null) continue;
      try {
        final stat = await File('${entry.path}/stat').readAsString();
        final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
        parents[child] = int.parse(fields[1]);
        identities[child] = fields[19]; // starttime, field 22
      } catch (_) {
        /* Processes may exit while enumerating /proc. */
      }
    }
    final descendants = <int>{pid};
    var changed = true;
    while (changed) {
      changed = false;
      for (final entry in parents.entries) {
        if (descendants.contains(entry.value) && descendants.add(entry.key)) {
          changed = true;
        }
      }
    }
    descendants.remove(pid);
    return LinuxChildShutdown(
      children: descendants.toList().reversed.toList(),
      signal: Process.killPid,
      alive: (child) async {
        try {
          final stat = await File('/proc/$child/stat').readAsString();
          final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
          return fields[19] == identities[child] && fields[0] != 'Z';
        } catch (_) {
          return false;
        }
      },
    );
  }

  Future<void> terminate() async {
    for (final child in children) {
      if (await alive(child)) signal(child, ProcessSignal.sigterm);
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
    for (final child in children) {
      if (await alive(child)) signal(child, ProcessSignal.sigkill);
    }
  }
}
