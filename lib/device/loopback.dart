import '../protocol/adi2_codec.dart';
import '../protocol/adi2_params.dart';

export '../protocol/loopback_codec.dart';

/// Confirmed by the user on the device: Pro/2-4 Phones 1/2 cannot be a
/// loopback source, including Dual Phones. The DAC keeps its shared value.
bool hasOwnLoopback(Adi2Variant v, int address) =>
    v.isDac || address != Adi2Addr.ph12;
