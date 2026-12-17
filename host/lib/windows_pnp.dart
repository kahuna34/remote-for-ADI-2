import 'package:adi2_remote/device/adi2_name.dart';

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

// win32 does not yet expose SetupDiGetDevicePropertyW. Use its native structs
// and bind this Unicode-only API directly; loading stays lazy on macOS.
final _deviceProperty = DynamicLibrary.open('setupapi.dll')
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<SP_DEVINFO_DATA>,
        Pointer<DEVPROPKEY>,
        Pointer<Uint32>,
        Pointer<Uint8>,
        Uint32,
        Pointer<Uint32>,
        Uint32,
      ),
      int Function(
        int,
        Pointer<SP_DEVINFO_DATA>,
        Pointer<DEVPROPKEY>,
        Pointer<Uint32>,
        Pointer<Uint8>,
        int,
        Pointer<Uint32>,
        int,
      )
    >('SetupDiGetDevicePropertyW');

final _createInfo = DynamicLibrary.open('setupapi.dll')
    .lookupFunction<
      IntPtr Function(Pointer<GUID>, IntPtr),
      int Function(Pointer<GUID>, int)
    >('SetupDiCreateDeviceInfoList');
final _openInterface = DynamicLibrary.open('setupapi.dll')
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Utf16>,
        Uint32,
        Pointer<SP_DEVICE_INTERFACE_DATA>,
      ),
      int Function(int, Pointer<Utf16>, int, Pointer<SP_DEVICE_INTERFACE_DATA>)
    >('SetupDiOpenDeviceInterfaceW');

class WindowsPnp {
  /// Resolve the WinMM interface to its own PnP bus description. This also
  /// distinguishes two devices with identical truncated WinMM names.
  /// https://learn.microsoft.com/windows-hardware/drivers/audio/obtaining-a-device-interface-name
  static String? midiPortName(int id, {required bool input}) {
    if (!Platform.isWindows) return null;
    try {
      return using((arena) {
        int query(int message, int address, int bytes) => input
            ? midiInMessage(
                HMIDIIN(Pointer.fromAddress(id)),
                message,
                address,
                bytes,
              )
            : midiOutMessage(
                HMIDIOUT(Pointer.fromAddress(id)),
                message,
                address,
                bytes,
              );
        // mmddk.h: DRV_RESERVED + 13 (size), + 12 (interface).
        final bytes = arena<Uint32>();
        if (query(0x080d, bytes.address, 0) != MMSYSERR_NOERROR ||
            bytes.value < 2 ||
            bytes.value > 65536 ||
            bytes.value.isOdd) {
          return null;
        }
        final path = arena<Uint8>(bytes.value).cast<Utf16>();
        if (query(0x080c, path.address, bytes.value) != MMSYSERR_NOERROR) {
          return null;
        }
        final chars = path.cast<Uint16>().asTypedList(bytes.value ~/ 2);
        final end = chars.indexOf(0);
        if (end <= 0) return null;
        final handle = HDEVINFO(_createInfo(nullptr, 0));
        if (!handle.isValid) return null;
        try {
          final interface = arena<SP_DEVICE_INTERFACE_DATA>();
          interface.ref.cbSize = sizeOf<SP_DEVICE_INTERFACE_DATA>();
          if (_openInterface(handle, path, 0, interface) == 0) return null;
          final required = arena<Uint32>();
          SetupDiGetDeviceInterfaceDetail(
            handle,
            interface,
            null,
            0,
            required,
            null,
          );
          if (required.value < 8 || required.value > 65536) return null;
          final detail = arena<Uint8>(required.value)
              .cast<SP_DEVICE_INTERFACE_DETAIL_DATA>();
          detail.ref.cbSize = sizeOf<IntPtr>() == 8 ? 8 : 6;
          final info = arena<SP_DEVINFO_DATA>();
          info.ref.cbSize = sizeOf<SP_DEVINFO_DATA>();
          if (!SetupDiGetDeviceInterfaceDetail(
            handle,
            interface,
            detail,
            required.value,
            required,
            info,
          ).value) {
            return null;
          }
          final key = arena<DEVPROPKEY>();
          key.ref.fmtid.setGUID('540b947e-8b40-45bc-a8a2-6a0b894cbda2');
          key.ref.pid = 4; // DEVPKEY_Device_BusReportedDeviceDesc.
          final type = arena<Uint32>();
          final value = arena<Uint8>(4096);
          if (_deviceProperty(handle, info, key, type, value, 4096, bytes, 0) ==
                  0 ||
              type.value != 0x12 ||
              bytes.value < 2 ||
              bytes.value > 4096 ||
              bytes.value.isOdd) {
            return null;
          }
          final units = value.cast<Uint16>().asTypedList(bytes.value ~/ 2);
          final stop = units.indexOf(0);
          if (stop < 0) return null;
          final name = String.fromCharCodes(units.take(stop));
          return isAdi2(name) ? deviceName(name, name) : null;
        } finally {
          SetupDiDestroyDeviceInfoList(handle);
        }
      });
    } catch (_) {
      // Older drivers may not implement interface queries. Keep their ports
      // selectable with the existing name/occurrence fallback.
      return null;
    }
  }

  /// A new PRESENT-only MEDIA snapshot on every call, independent of WinMM.
  /// Never opens a MIDI port, spawns a process or requests elevated access.
  static List<String> productNames() {
    if (!Platform.isWindows) return const [];
    return using((arena) {
      final media = GUID_DEVCLASS_MEDIA.toNative(allocator: arena);
      final info = arena<SP_DEVINFO_DATA>();
      info.ref.cbSize = sizeOf<SP_DEVINFO_DATA>();
      final busKey = arena<DEVPROPKEY>();
      // DEVPKEY_Device_BusReportedDeviceDesc, devpkey.h.
      busKey.ref.fmtid.setGUID('540b947e-8b40-45bc-a8a2-6a0b894cbda2');
      busKey.ref.pid = 4;
      final type = arena<Uint32>();
      final bytes = arena<Uint32>();
      const capacity = 4096;
      final buffer = arena<Uint8>(capacity);
      final snapshot = SetupDiGetClassDevs(media, null, null, DIGCF_PRESENT);
      final handle = snapshot.value;
      if (!handle.isValid) {
        throw StateError('SetupDiGetClassDevs: ${snapshot.error}');
      }
      String? readString(
        bool bus, [
        SETUP_DI_REGISTRY_PROPERTY property = SPDRP_FRIENDLYNAME,
      ]) {
        type.value = 0;
        bytes.value = 0;
        final ok = bus
            ? _deviceProperty(
                    handle,
                    info,
                    busKey,
                    type,
                    buffer,
                    capacity,
                    bytes,
                    0,
                  ) !=
                  0
            : SetupDiGetDeviceRegistryProperty(
                handle,
                info,
                property,
                type,
                buffer,
                capacity,
                bytes,
              ).value;
        // DEVPROP_TYPE_STRING / REG_SZ; count includes the UTF-16 terminator.
        if (!ok || type.value != (bus ? 0x12 : REG_SZ)) return null;
        final length = bytes.value;
        if (length < 2 || length > capacity || length.isOdd) return null;
        final chars = buffer.cast<Uint16>().asTypedList(length ~/ 2);
        final end = chars.indexOf(0);
        return String.fromCharCodes(end < 0 ? chars : chars.sublist(0, end));
      }

      try {
        final names = <String>[];
        for (var index = 0; ; index++) {
          final next = SetupDiEnumDeviceInfo(handle, index, info);
          if (!next.value) {
            if (next.error == ERROR_NO_MORE_ITEMS) break;
            throw StateError('SetupDiEnumDeviceInfo: ${next.error}');
          }
          // Viele Treiber setzen keinen FriendlyName; Get-PnpDevice zeigt
          // dann die Gerätebeschreibung. Beides prüfen, dazu die Busangabe.
          final friendly =
              readString(false) ?? readString(false, SPDRP_DEVICEDESC);
          final bus = readString(true);
          if (!isAdi2(friendly) && !isAdi2(bus)) continue;
          names.add(deviceName(friendly ?? bus!, bus));
        }
        return names;
      } finally {
        SetupDiDestroyDeviceInfoList(handle);
      }
    });
  }

  static bool isAdi2(String? name) => name != null && isAdi2Name(name);

  /// The bus description supplies the real serial, never the USB instance ID.
  /// A temporarily missing description must not hide a present device.
  static String deviceName(String friendly, String? bus) =>
      (isAdi2(bus) ? bus! : friendly).trim().replaceFirst(
        RegExp(r'^RME\s+', caseSensitive: false),
        '',
      );
}
