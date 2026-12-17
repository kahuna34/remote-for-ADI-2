import 'dart:async';

import 'package:flutter/foundation.dart';

/// Shared by every view of a meter. Timeouts use wall time, so a stopped
/// capture cannot leave a finite hold stuck on screen. Repainting an old frame
/// after a reset must not count as a new overload.
class ClipHold extends ChangeNotifier {
  ClipHold({this.seconds = 0, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  int seconds;
  final _lastRevision = <Object, Object>{};
  final _clips = <Object, Map<int, DateTime>>{};
  Timer? _timer;
  bool _queued = false, _disposed = false;

  bool held(Object meter, int channel) =>
      _clips[meter]?.containsKey(channel) ?? false;

  void sample(Object meter, List<bool> clipped, {required Object revision}) {
    if (_lastRevision[meter] == revision) return;
    _lastRevision[meter] = revision;
    var changed = false;
    for (var ch = 0; ch < clipped.length; ch++) {
      if (!clipped[ch]) continue;
      final channels = _clips.putIfAbsent(meter, () => {});
      changed |= !channels.containsKey(ch);
      channels[ch] = _clock();
    }
    _schedule();
    if (changed) _notifyLater();
  }

  void setSeconds(int value) {
    if (seconds == value) return;
    seconds = value;
    _expire();
  }

  void reset([Object? meter, int? channel]) {
    if (meter == null) {
      _clips.clear();
    } else if (channel == null) {
      _clips.remove(meter);
    } else {
      _clips[meter]?.remove(channel);
    }
    // Keep revisions: reset must also work while the last frame still clips.
    _schedule();
    _notifyLater();
  }

  void _expire() {
    var changed = false;
    if (seconds > 0) {
      final cutoff = _clock().subtract(Duration(seconds: seconds));
      for (final channels in _clips.values) {
        channels.removeWhere((_, at) {
          final expired = !at.isAfter(cutoff);
          changed |= expired;
          return expired;
        });
      }
    }
    _schedule();
    if (changed) _notifyLater();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (seconds == 0) return;
    final times = _clips.values.expand((channels) => channels.values);
    if (times.isEmpty) return;
    final first = times.reduce((a, b) => a.isBefore(b) ? a : b);
    final delay = first.add(Duration(seconds: seconds)).difference(_clock());
    _timer = Timer(delay.isNegative ? Duration.zero : delay, _expire);
  }

  // Sampling may happen while a second view of this meter is being built.
  void _notifyLater() {
    if (_queued) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
