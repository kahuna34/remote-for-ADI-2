import 'package:adi2_remote/protocol/adi2_status.dart';
import 'package:flutter_test/flutter_test.dart';

Adi2Status _status(int index) {
  final raw = List<int>.filled(13, 0);
  final io1 = index << 16;
  for (var byte = 0; byte < 4; byte++) {
    raw[1 + byte] = (io1 >> (7 * byte)) & 0x7f;
  }
  return Adi2Status(raw);
}

void main() {
  test('Interne Rate entspricht den am ADI-2 DAC gemessenen Werten', () {
    const measured = {
      1: '44.1k',
      2: '48k',
      5: '88.2k',
      6: '96k',
      9: '176.4k',
      10: '192k',
      13: '352.8k',
      14: '384k',
      17: '705.6k',
      18: '768k',
    };
    for (final entry in measured.entries) {
      expect(_status(entry.key).internalRate, entry.value);
    }
  });

  test('Nicht belegte Werte ergeben keine Rate', () {
    for (final index in [3, 7, 11, 12, 15, 16]) {
      expect(_status(index).internalRate, '–');
    }
    for (final index in [19, 31]) {
      expect(_status(index).internalRate, '?');
    }
  });

  test('Gemessene Statusmeldung bei 96 kHz', () {
    final status = Adi2Status(const [
      0x09, 0x32, 0x3E, 0x18, 0x09, 0x00, 0x00, //
      0x02, 0x00, 0x00, 0x02, 0x06, 0x00, 0x00,
    ]);
    expect(status.internalRateIndex, 6);
    expect(status.internalRate, '96k');
  });
}
