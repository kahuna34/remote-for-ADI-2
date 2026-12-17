import 'dart:convert';
import 'dart:io';

import 'package:adi2_remote/device/setup_file.dart';
import 'package:adi2_remote/protocol/adi2_codec.dart';
import 'package:adi2_remote/protocol/adi2_params.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final setup = Adi2SetupFile(
    name: 'Evening',
    variant: 'pro',
    created: DateTime(2026, 12, 10),
    values: {
      Adi2Addr.line << 8 | OutIdx.volume: -405,
      Adi2Addr.line << 8 | OutIdx.refLevel: 1,
    },
  );

  test(
    'setup file round trip keeps device values without stored EQ or slot names',
    () {
      final decoded = Adi2SetupFile.decode(
        setup.encode(),
        expectedVariant: 'pro',
      );
      expect(decoded.name, setup.name);
      expect(decoded.variant, 'pro');
      expect(decoded.created, setup.created);
      expect(decoded.values, setup.values);
      expect(decoded.toJson()['format'], 'adi2-setup');
      expect(decoded.toJson()['version'], 1);
      expect(decoded.toJson().containsKey('presets'), isFalse);
      expect(decoded.toBackup().presets, isEmpty);
      expect(decoded.toBackup().setupNames, isEmpty);
    },
  );

  test(
    'setup import rejects incompatible variants, formats and invalid values',
    () {
      expect(
        () => Adi2SetupFile.decode(setup.encode(), expectedVariant: 'dac'),
        throwsFormatException,
      );
      for (final fields in [
        {'format': 'adi2-eq-preset'},
        {'version': 2},
        {'variant': 'unknown'},
        {'created': 'invalid'},
        {
          'values': {'bad-key': 1},
        },
        {
          'values': {'1': 'bad-value'},
        },
        {
          'values': {'${Adi2Addr.presetEqL << 8 | 3}': 1},
        },
      ]) {
        expect(
          () =>
              Adi2SetupFile.decode(jsonEncode({...setup.toJson(), ...fields})),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'setup storage reads per variant and never overwrites an imported file',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'adi2_setup_files_',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => directory.path,
      );
      try {
        final first = await SetupFileStore.save(setup);
        final second = await SetupFileStore.save(
          Adi2SetupFile.decode(
            await first.readAsString(),
            expectedVariant: 'pro',
          ),
        );
        expect(first.path, isNot(second.path));
        expect(
          Adi2SetupFile.decode(await second.readAsString()).values,
          setup.values,
        );
        expect(await SetupFileStore.list('pro'), hasLength(2));
        expect(await SetupFileStore.list('dac'), isEmpty);
        await first.delete();
        expect(await SetupFileStore.list('pro'), hasLength(1));
      } finally {
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        await directory.delete(recursive: true);
      }
    },
  );
}
