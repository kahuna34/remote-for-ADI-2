import '../protocol/adi2_codec.dart';
import 'host_protocol.dart';

/// Transport acknowledgement, deliberately distinct from a device readback.
/// Older hosts do not send this optional message.
class HostMidiResult {
  const HostMidiResult(this.requested, this.sent);
  final List<Adi2Param> requested, sent;

  factory HostMidiResult.decode(Map<String, dynamic> data) {
    List<Adi2Param> params(Object? encoded) {
      if (encoded == null) return const [];
      if (encoded is! String) throw const FormatException('MIDI result');
      final bytes = decodeMidi(encoded);
      final message = parseSysex(bytes);
      if (message is! Adi2ParamsMessage || bytes[5] != Adi2Cmd.paramsToDevice) {
        throw const FormatException('MIDI result parameters');
      }
      return message.params;
    }

    return HostMidiResult(params(data['requested']), params(data['sent']));
  }
}
