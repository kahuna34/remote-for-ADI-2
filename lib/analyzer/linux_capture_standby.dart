import '../protocol/adi2_status.dart';

/// Readback values of the DAC source parameter (see [outputParams]).
const dacSourceAuto = 0, dacSourceUsb = 3;

/// Only a confirmed USB route, or Auto with an explicitly unlocked receiver,
/// makes an idle USB recording dispensable. Missing status is never evidence.
bool linuxCaptureStandbyAllowed({
  required bool isDac,
  required bool connected,
  required Adi2Status? status,
  required int? confirmedSource,
  required bool sourceWritePending,
}) =>
    isDac &&
    connected &&
    status != null &&
    status.raw.isNotEmpty &&
    status.activeOutput < 3 &&
    !sourceWritePending &&
    (confirmedSource == dacSourceUsb ||
        (confirmedSource == dacSourceAuto &&
            status.raw.length >= 5 &&
            !status.spdifLock));
