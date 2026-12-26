part of 'linux_audio_rate.dart';

class _DacNode {
  _DacNode(this.id, this.name, this.card, this.capture, this.state, this.rate);
  final int id, card, rate;
  final String name, state;
  final bool capture;
}

class _DeviceForce {
  _DeviceForce(
    this.cookie,
    this.names,
    this.rate, {
    this.pending = false,
    this.previousRate = 0,
  });
  final bool pending;
  final int previousRate;
  bool matches(int value) =>
      value == rate || (pending && (value == 0 || value == previousRate));
  final String cookie;
  final List<String> names;
  final int rate;
  String get mark => jsonEncode({
    'deviceRate': 1,
    'cookie': cookie,
    'nodes': names,
    'rate': rate,
    if (pending) 'pending': true,
    if (pending) 'previousRate': previousRate,
  });
  static _DeviceForce? parse(String? mark) {
    if (mark == null || !mark.startsWith('{')) return null;
    try {
      final value = jsonDecode(mark) as Map;
      if (value['deviceRate'] != 1) return null;
      final names = (value['nodes'] as List).cast<String>();
      final rate = value['rate'] as int;
      final cookie = value['cookie'] as String;
      if (names.length != 2 ||
          names.toSet().length != 2 ||
          cookie.isEmpty ||
          !linuxUsbRates.skip(1).contains(rate)) {
        return null;
      }
      final previous = value['previousRate'] ?? 0;
      if (previous is! int || !linuxUsbRates.contains(previous)) return null;
      return _DeviceForce(
        cookie,
        names,
        rate,
        pending: value['pending'] == true,
        previousRate: previous,
      );
    } catch (_) {
      return null;
    }
  }
}

extension _DeviceRateOperations on LinuxAudioRate {
  Future<List<Map>> _dump() async =>
      (jsonDecode(await _readCommand('pw-dump', [])) as List).cast<Map>();

  _DacNode? _node(Map row) {
    if (row['type'] != 'PipeWire:Interface:Node') return null;
    final info = row['info'] as Map? ?? {};
    final props = info['props'] as Map? ?? {};
    final name = '${props['node.name']}';
    final capture = name.startsWith('alsa_input.');
    if (!capture && !name.startsWith('alsa_output.')) return null;
    final card = int.tryParse(
      '${props['api.alsa.pcm.card'] ?? props['api.alsa.card'] ?? props['alsa.card']}',
    );
    int? rate;
    final params = (info['params'] as Map?)?['Props'];
    if (params is List) {
      for (final entry in params.whereType<Map>()) {
        final values = entry['params'];
        if (values is! List) continue;
        for (var i = 0; i + 1 < values.length; i += 2) {
          if (values[i] == 'audio.rate') {
            rate = int.tryParse('${values[i + 1]}');
          }
        }
      }
    }
    final id = int.tryParse('${row['id']}');
    if (id == null || card == null || rate == null) return null;
    return _DacNode(id, name, card, capture, '${info['state']}', rate);
  }

  Future<List<_DacNode>?> _dacNodes({
    List<Map>? dump,
    List<String>? names,
  }) async {
    final rows = dump ?? await _dump();
    final nodes = rows.map(_node).whereType<_DacNode>().toList();
    if (names != null) {
      final found = [
        for (final name in names) nodes.where((n) => n.name == name).toList(),
      ];
      return found.every((n) => n.length == 1)
          ? [for (final n in found) n.single]
          : null;
    }
    if (!_dac ||
        _device == null ||
        method != LinuxAudioMethod.runtime ||
        !await system.hasTool('pw-cli') ||
        !await system.hasTool('pw-dump')) {
      return null;
    }
    final cards = await _deviceCards();
    if (cards.length != 1) return null;
    final found = nodes.where((n) => n.card == cards.single.$1).toList();
    return found.length == 2 && found.where((n) => n.capture).length == 1
        ? found
        : null;
  }

  Future<void> _detectDeviceRate() async {
    if (_deviceForce != null) return;
    var available = false;
    if (_dac &&
        method == LinuxAudioMethod.runtime &&
        await system.hasTool('pw-cli') &&
        await system.hasTool('pw-dump')) {
      try {
        available = await _dacNodes() != null;
      } catch (_) {
        /* Keep the established system-rate path. */
      }
    }
    if (_deviceOnly != available) _revision++;
    _deviceOnly = available;
  }

  Future<bool> _deviceOwnership() async {
    final owned = _deviceForce;
    if (owned == null) return true;
    List<_DacNode>? nodes;
    try {
      nodes = await _dacNodes(names: owned.names);
    } catch (_) {
      deviceRate = null;
      rethrow;
    }
    final cookie = await _pipeWireCookie();
    if (cookie == null && nodes != null) {
      deviceRate = null;
      throw StateError('Unknown PipeWire instance');
    }
    if (cookie != owned.cookie || nodes == null) {
      // A missing node or a new server lost the volatile setting.
      _deviceForce = null;
      deviceRate = null;
      _applied = null;
      await _mark(null);
      return true;
    }
    if (nodes.any((n) => !owned.matches(n.rate))) {
      await _abandon();
      return false;
    }
    final hardware = await hardwareRate();
    deviceRate = !owned.pending && hardware == owned.rate ? owned.rate : null;
    return true;
  }

  Future<bool> _allowDac(List<String> names, {List<Map>? snapshot}) async {
    try {
      final dump = snapshot ?? await _dump();
      final nodes = await _dacNodes(dump: dump, names: names);
      if (nodes == null) throw StateError('DAC unavailable');
      final ids = nodes.map((n) => n.id).toSet();
      final connected = <int>{};
      for (final link in dump.where(
        (r) => r['type'] == 'PipeWire:Interface:Link',
      )) {
        final info = link['info'] as Map? ?? {};
        final props = info['props'] as Map? ?? {};
        final output = int.tryParse(
          '${info['output-node-id'] ?? props['link.output.node']}',
        );
        final input = int.tryParse(
          '${info['input-node-id'] ?? props['link.input.node']}',
        );
        if (output == null || input == null) throw StateError('Unknown link');
        if (ids.contains(output)) connected.add(input);
        if (ids.contains(input)) connected.add(output);
      }
      final present = dump
          .where((r) => r['type'] == 'PipeWire:Interface:Node')
          .map((r) => int.tryParse('${r['id']}'))
          .toSet();
      if (!present.containsAll(connected)) {
        throw StateError('Unknown linked node');
      }
      final users = <String>{};
      for (final row in dump) {
        if (row['type'] != 'PipeWire:Interface:Node' ||
            !connected.contains(int.tryParse('${row['id']}'))) {
          continue;
        }
        final info = row['info'] as Map? ?? {};
        if (!const [
          'running',
          'idle',
          'suspended',
          'creating',
          'error',
        ].contains(info['state'])) {
          throw StateError('Unknown node state');
        }
        if (info['state'] != 'running') continue;
        final props = info['props'] as Map? ?? {};
        final pid = int.tryParse('${props['application.process.id']}');
        if (pid != null && isOwnCapture(pid)) continue;
        users.add(
          '${props['application.name'] ?? props['node.description'] ?? props['application.process.binary'] ?? props['node.name'] ?? tr('Unbekannt')}',
        );
      }
      for (final node in nodes) {
        final text = (await system.read(
          '/proc/asound/card${node.card}/pcm0${node.capture ? 'c' : 'p'}/sub0/hw_params',
        )).trim();
        if (text != 'closed' &&
            !RegExp(r'^rate:\s*\d+', multiLine: true).hasMatch(text)) {
          throw StateError('Cannot inspect PCM');
        }
        if (node.state == 'suspended' && text != 'closed') {
          users.add(
            'ALSA (card${node.card}, ${node.capture ? 'capture' : 'playback'})',
          );
        }
      }
      if (users.isEmpty) return true;
      result = trf(
        'Andere Programme nutzen gerade den DAC ({namen}). Die App ändert die Rate nicht.',
        {'namen': users.join(', ')},
      );
    } catch (_) {
      result = tr(
        'Aktive Audioprogramme konnten nicht geprüft werden. Die App ändert die Rate nicht.',
      );
    }
    return false;
  }

  Future<void> _paused(Future<void> Function() action) async {
    if (withCapturesPaused != null) {
      await withCapturesPaused!(action);
    } else {
      await action();
    }
  }

  Future<void> _nodeCommand(
    String name,
    List<String> Function(int) args, {
    Map<String, int>? expected,
    bool inspectClients = false,
  }) async {
    // Resolve every command from one fresh snapshot, including ownership and
    // connected clients immediately before writing.
    final dump = await _dump();
    final nodes = dump.map(_node).whereType<_DacNode>().toList();
    if (expected != null) {
      for (final entry in expected.entries) {
        final found = nodes.where((n) => n.name == entry.key).toList();
        if (found.length != 1) throw StateError('DAC unavailable');
        if (found.single.rate != entry.value) {
          await _abandon();
          throw StateError('Foreign device rate');
        }
      }
      if (inspectClients &&
          expected.length == 2 &&
          !await _allowDac(expected.keys.toList(), snapshot: dump)) {
        throw StateError('DAC busy');
      }
    }
    final found = nodes.where((n) => n.name == name).toList();
    if (found.length != 1) throw StateError('DAC unavailable');
    await _command('pw-cli', args(found.single.id));
  }

  Future<void> _setNode(String name, int rate, {Map<String, int>? expected}) =>
      _nodeCommand(
        name,
        (id) => ['s', '$id', 'Props', '{ params = [ "audio.rate" $rate ] }'],
        expected: expected,
        inspectClients: true,
      );

  Future<void> _suspendNodes(
    List<String> names, {
    Map<String, int>? expected,
  }) async {
    for (final name in names) {
      await _nodeCommand(
        name,
        (id) => ['c', '$id', 'Suspend', '{}'],
        expected: expected,
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  Future<bool> _changeDevice(int target, {bool onlyIfUsb = false}) async {
    final owned = _deviceForce;
    final nodes = await _dacNodes(names: owned?.names);
    if (nodes == null) return false;
    final names = nodes.map((n) => n.name).toList();
    if (!await _allowDac(names) || !await _deviceOwnership()) return false;
    if (owned != null && _deviceForce != owned) return false;
    if (owned == null && nodes.any((n) => n.rate != 0)) {
      await _abandon();
      return false;
    }
    final cookie = await _pipeWireCookie();
    if (cookie == null) throw StateError('Unknown PipeWire instance');
    final previous = {for (final n in nodes) n.name: n.rate};
    final changed = <String>[];
    var applied = false;
    Future<void> rollback() async {
      final before = await _dacNodes(names: names);
      if (before == null) {
        _deviceForce = null;
        deviceRate = null;
        await _mark(null);
        return;
      }
      if (before.any(
        (n) =>
            changed.contains(n.name) &&
            n.rate != target &&
            n.rate != previous[n.name],
      )) {
        await _abandon();
        return;
      }
      for (final name in changed) {
        final current = await _dacNodes(names: names);
        final value = current?.where((n) => n.name == name).single.rate;
        if (value == target) {
          await _setNode(name, previous[name]!, expected: {name: target});
        } else if (value != null && value != previous[name]) {
          await _abandon();
          return;
        }
      }
      await _suspendNodes(names);
      _deviceForce = owned;
      _applied = owned?.rate;
      deviceRate = null;
      await _mark(owned?.mark);
    }

    try {
      await _paused(() async {
        if (!await _allowDac(names) || !await _deviceOwnership()) return;
        final fresh = await _dacNodes(names: names);
        if (fresh == null || fresh.any((n) => n.rate != previous[n.name])) {
          await _abandon();
          return;
        }
        if (onlyIfUsb && (!followSpdif || !const [0, 3].contains(_source))) {
          return;
        }
        // Persist before the first write, including a possible partial failure.
        final pending = _DeviceForce(
          cookie,
          names,
          target == 0 ? owned!.rate : target,
          pending: true,
          previousRate: owned?.rate ?? 0,
        );
        await _mark(pending.mark);
        _deviceForce = pending;
        if (onlyIfUsb && (!followSpdif || !const [0, 3].contains(_source))) {
          _deviceForce = owned;
          await _mark(owned?.mark);
          return;
        }
        try {
          final expected = Map<String, int>.of(previous);
          for (final name in names) {
            changed.add(name);
            await _setNode(name, target, expected: expected);
            expected[name] = target;
          }
          await _suspendNodes(names, expected: expected);
          final check = await _dacNodes(names: names);
          if (check == null || check.any((n) => n.rate != target)) {
            throw StateError('Rate not applied');
          }
          _deviceForce = target == 0
              ? null
              : _DeviceForce(cookie, names, target);
          _applied = target;
          // Ownership selects the capture's system rate. Publish deviceRate
          // only after hardware readback has confirmed the new clock.
          deviceRate = null;
          applied = true;
        } catch (_) {
          if (!abandoned) await rollback();
          rethrow;
        }
      });
      if (!applied) return false;
      // A suspended PCM can stay closed until our recording reopens it.
      // Verify after the hook has resumed recording, never inside its barrier.
      actualRate = await hardwareRate();
      for (
        var attempt = 0;
        target != 0 && actualRate != target && attempt < 10;
        attempt++
      ) {
        if (_stopped) break;
        await Future<void>.delayed(const Duration(milliseconds: 150));
        actualRate = await hardwareRate();
      }
      if (target != 0 && actualRate != null && actualRate != target) {
        await _paused(rollback);
        applied = false;
        throw StateError('Rate not effective');
      }
      await _mark(_deviceForce?.mark);
      deviceRate = target != 0 && actualRate == target ? target : null;
      result = target == 0
          ? tr('Der DAC folgt wieder der Samplingrate des PCs.')
          : actualRate == null
          ? tr('Eingestellt. Gilt, sobald Audio läuft.')
          : trf('USB läuft mit {rate} kHz', {'rate': formatLinuxRate(target)});
      return true;
    } catch (_) {
      deviceRate = null;
      // If resuming capture itself failed after successful writes, rollback
      // still needs its own stop/settle/resume barrier.
      if (applied && _deviceForce?.rate == target) {
        try {
          await _paused(rollback);
        } catch (_) {}
      }
      if (!abandoned) result = tr('Umstellen hat nicht gewirkt');
      return false;
    }
  }

  Future<void> _releaseDevice() async {
    if (_deviceForce != null &&
        await _deviceOwnership() &&
        _deviceForce != null) {
      await _changeDevice(0);
    }
  }

  Future<void> _autoReleaseDevice() async {
    if (_deviceForce != null && followSpdif && const [0, 3].contains(_source)) {
      if (await _changeDevice(0, onlyIfUsb: true)) {
        selectedRate = 0;
        pendingRate = null;
        await save?.call(0, true);
      }
    }
  }

  Future<bool> _releaseDeviceLeftover(_DeviceForce mark) async {
    final cookie = await _pipeWireCookie();
    if (cookie == null) return false;
    if (mark.cookie != cookie) {
      await _mark(null);
      return false;
    }
    final nodes = await _dacNodes(names: mark.names);
    if (nodes == null || nodes.any((n) => !mark.matches(n.rate))) {
      await _mark(null);
      return false;
    }
    final shown = result;
    _deviceForce = mark;
    try {
      final released = await _changeDevice(0);
      return released;
    } finally {
      _deviceForce = null;
      deviceRate = null;
      result = shown;
    }
  }
}
