/// Physical inputs in USB record order (independent of USB playback).
enum UsbRecordInput {
  analog('analog', 'Analog In'),
  aes('aes', 'AES In'),
  spdif('spdif', 'SPDIF In');

  const UsbRecordInput(this.id, this.label);
  final String id;
  final String label;
}

/// Hardware-confirmed on 2026-11-30: 1/2 Analog, 3/4 AES, 5/6 SPDIF (ADAT).
/// This agrees with the table in Pro FS R v3.8 §17.4.2 (p. 42); the drawing
/// on p. 43 is incorrect. MIDI values identify numeric targets, not input names.
/// Also checked against Pro EX v4.0 section 17.4.2 (p. 42) and 2/4 Pro SE
/// v1.3 / 2/4 Pro EX v2.0 section 17.4.2 (p. 43): same record order.
const usbRecordInputs = [
  UsbRecordInput.analog,
  UsbRecordInput.aes,
  UsbRecordInput.spdif,
];

String usbRecordPair(int pair) {
  // Numeric capture pair 7/8 is valid without claiming its physical source.
  RangeError.checkValueInInterval(pair, 0, 3, 'pair');
  return '${pair * 2 + 1}/${pair * 2 + 2}';
}

int usbRecordPairFor(UsbRecordInput input) => usbRecordInputs.indexOf(input);
