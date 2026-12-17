import 'package:flutter/material.dart';

import '../../device/adi2_controller.dart';
import '../../protocol/adi2_codec.dart';
import '../../protocol/adi2_params.dart';
import '../theme.dart';

const desktopLockColor = Color(0xFFBD6B16);

/// Only a device readback can establish SRC mode; DACs have no SRC.
int? desktopSrcMode(Adi2Controller c) {
  if (c.variant?.hasInput != true) return null;
  final mode = c.confirmedValue(Adi2Addr.device, DevIdx.srcMode);
  return mode != null && mode >= 0 && mode <= 2 ? mode : null;
}

bool desktopSourceUsesSrc(Adi2Controller c, String source) =>
    switch (desktopSrcMode(c)) {
      1 => source == 'AES',
      2 => source == 'SPDIF',
      _ => false,
    };

/// The selected digital receiver's reported bits, never inferred from rate.
({String source, bool synced})? desktopOutputSync(
  Adi2Controller c,
  int output,
) {
  final s = c.status;
  if (s == null || s.raw.length < 5 || c.variant == null) return null;
  if (output == Adi2Addr.ph12 && c.variant!.hasInput) {
    if (c.confirmedValue(Adi2Addr.device, 8) != 1 ||
        c.value(Adi2Addr.device, 8) != 1) {
      return null;
    }
    output = Adi2Addr.line;
  }
  final sourceOutput = c.outputSourceFollowsLine(output)
      ? Adi2Addr.line
      : output;
  final raw = c.value(sourceOutput, OutIdx.source);
  if (raw == null || c.isParamValueDisabled(sourceOutput, OutIdx.source, raw)) {
    return null;
  }
  final source = c.resolvedOutputSource(output);
  if (source == 'AES') {
    return s.aesSync || s.aesLock ? (source: 'AES', synced: s.aesSync) : null;
  }
  final optical = source == 'Optical' || source == 'ADAT 3/4';
  if (source != 'SPDIF' && source != 'SPDIF coax' && !optical) return null;
  if (source == 'SPDIF coax' && s.spdifOptical || optical && !s.spdifOptical) {
    return null;
  }
  if (source == 'ADAT 3/4' && !s.adatDetected) return null;
  return s.spdifSync || s.spdifLock
      ? (
          source: s.spdifOptical && s.adatDetected ? 'ADAT' : 'SPDIF',
          synced: s.spdifSync,
        )
      : null;
}

List<String> desktopUsedDigitalLocks(Adi2Controller c) => {
  for (final output in [Adi2Addr.line, Adi2Addr.ph12, Adi2Addr.ph34])
    if (desktopOutputSync(c, output) case (source: final source, synced: false)
        when !desktopSourceUsesSrc(c, source))
      source,
}.toList();

/// Clock source and receiver sync are distinct; absent status stays neutral.
Color? desktopClockColor(Adi2Controller c) {
  final s = c.status;
  if (s == null || s.raw.length < 5) return null;
  return switch (s.clockSource) {
    0 || 3 => Palette.green,
    1 when s.aesSync => Palette.green,
    2 when s.spdifSync => Palette.green,
    1 when s.aesLock => desktopLockColor,
    2 when s.spdifLock => desktopLockColor,
    _ => null,
  };
}
