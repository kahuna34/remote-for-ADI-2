#include <regex>
#include "analyzer_capture.h"
#include "analyzer_device_match.h"
#include "analyzer_pcm.h"

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <initguid.h>
#include <functiondiscoverykeys_devpkey.h>
#include <cfgmgr32.h>
#include <devpkey.h>
#include <ks.h>
#include <ksmedia.h>
#include <wrl/client.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <cwctype>
#include <stdexcept>

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;
void Check(HRESULT hr) { if (FAILED(hr)) throw hr; }
std::string Utf8(const std::wstring& text) {
  if (text.empty()) return {};
  const int count = WideCharToMultiByte(CP_UTF8, 0, text.data(),
      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  std::string result(count, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
      result.data(), count, nullptr, nullptr);
  return result;
}
// The RME Windows driver uses a hexadecimal instance id. The real serial is
// then only part of the bus-reported name, e.g. "ADI-2 DAC (99000001)".
std::string DevNodeSerial(DEVINST node, const std::wstring& path) {
  const auto slash = path.find_last_of(L'\\');
  const auto serial = slash == std::wstring::npos ? L"" : path.substr(slash + 1);
  if (!serial.empty() && std::all_of(serial.begin(), serial.end(),
      [](wchar_t c) { return c >= L'0' && c <= L'9'; })) return Utf8(serial);
  wchar_t description[256] = {};
  DEVPROPTYPE type = 0; ULONG size = sizeof(description) - sizeof(wchar_t);
  if (CM_Get_DevNode_PropertyW(node, &DEVPKEY_Device_BusReportedDeviceDesc, &type,
      reinterpret_cast<PBYTE>(description), &size, 0) != CR_SUCCESS ||
      type != DEVPROP_TYPE_STRING) return {};
  return adi_capture::SerialInBusName(Utf8(description));
}
// MMDevice endpoint names may omit serials. Match their physical USB
// container to a present USB devnode, never to endpoint enumeration order.
std::string UsbSerial(IPropertyStore* properties) {
  const PROPERTYKEY container_key = {DEVPKEY_Device_ContainerId.fmtid, DEVPKEY_Device_ContainerId.pid};
  PROPVARIANT value; PropVariantInit(&value);
  GUID container{};
  const HRESULT hr = properties->GetValue(container_key, &value);
  const bool valid = SUCCEEDED(hr) && value.vt == VT_CLSID && value.puuid;
  if (valid) container = *value.puuid;
  PropVariantClear(&value);
  if (!valid || IsEqualGUID(container, GUID_NULL)) {
    // Some RME drivers expose the container only on the endpoint devnode or
    // its USB parent, rather than in the MMDevice property store.
    PROPVARIANT instance; PropVariantInit(&instance);
    const HRESULT instance_hr = properties->GetValue(PKEY_Device_InstanceId, &instance);
    DEVINST node = 0;
    const bool located = SUCCEEDED(instance_hr) && instance.vt == VT_LPWSTR &&
        instance.pwszVal && CM_Locate_DevNodeW(&node, instance.pwszVal,
            CM_LOCATE_DEVNODE_NORMAL) == CR_SUCCESS;
    PropVariantClear(&instance);
    if (!located) return {};
    for (int depth = 0; depth < 16; ++depth) {
      wchar_t path[MAX_DEVICE_ID_LEN] = {};
      if (CM_Get_Device_IDW(node, path, MAX_DEVICE_ID_LEN, 0) == CR_SUCCESS &&
          _wcsnicmp(path, L"USB\\", 4) == 0) {
        const auto serial = DevNodeSerial(node, path);
        if (!serial.empty()) return serial;
      }
      if (IsEqualGUID(container, GUID_NULL)) {
        GUID candidate{}; DEVPROPTYPE type = 0; ULONG size = sizeof(candidate);
        if (CM_Get_DevNode_PropertyW(node, &DEVPKEY_Device_ContainerId, &type,
            reinterpret_cast<PBYTE>(&candidate), &size, 0) == CR_SUCCESS &&
            type == DEVPROP_TYPE_GUID) container = candidate;
      }
      DEVINST parent = 0;
      if (CM_Get_Parent(&parent, node, 0) != CR_SUCCESS) break;
      node = parent;
    }
    if (IsEqualGUID(container, GUID_NULL)) return {};
  }
  ULONG length = 0;
  if (CM_Get_Device_ID_List_SizeW(&length, nullptr, CM_GETIDLIST_FILTER_PRESENT) != CR_SUCCESS || !length) return {};
  std::vector<wchar_t> ids(length);
  if (CM_Get_Device_ID_ListW(nullptr, ids.data(), length, CM_GETIDLIST_FILTER_PRESENT) != CR_SUCCESS) return {};
  for (const wchar_t* id = ids.data(); *id; id += wcslen(id) + 1) {
    if (_wcsnicmp(id, L"USB\\", 4) != 0) continue;
    DEVINST node = 0;
    if (CM_Locate_DevNodeW(&node, const_cast<wchar_t*>(id), CM_LOCATE_DEVNODE_NORMAL) != CR_SUCCESS) continue;
    GUID candidate{}; DEVPROPTYPE type = 0; ULONG size = sizeof(candidate);
    if (CM_Get_DevNode_PropertyW(node, &DEVPKEY_Device_ContainerId, &type,
        reinterpret_cast<PBYTE>(&candidate), &size, 0) != CR_SUCCESS ||
        type != DEVPROP_TYPE_GUID || !IsEqualGUID(candidate, container)) continue;
    const auto serial = DevNodeSerial(node, id);
    if (!serial.empty()) return serial;
  }
  return {};
}
// Transient gap in a working stream: the host restarts the capture itself.
constexpr char kInterrupted[] = "analyzer_interrupted";
// The endpoint changed or stalled, e.g. a new USB sample rate. It may be gone
// for a moment, so the host keeps retrying for a few seconds.
constexpr char kDeviceChanged[] = "analyzer_device_changed";
// The default shared-mode buffer holds only about 20 ms. 200 ms (in 100 ns
// units) survive a short scheduling stall without losing samples.
constexpr REFERENCE_TIME kBufferDuration = 2000000;
struct ComScope {
  ComScope() { Check(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED)); }
  ~ComScope() { CoUninitialize(); }
};
struct AudioStop {
  IAudioClient* audio;
  ~AudioStop() { audio->Stop(); }
};
struct Handle {
  HANDLE value = CreateEvent(nullptr, FALSE, FALSE, nullptr);
  ~Handle() { if (value) CloseHandle(value); }
};
std::string ErrorCode(HRESULT hr) {
  return hr == E_ACCESSDENIED || hr == HRESULT_FROM_WIN32(ERROR_ACCESS_DISABLED_BY_POLICY)
      ? "analyzer_permission"
      : hr == HRESULT_FROM_WIN32(ERROR_DUP_NAME) ? "analyzer_capture_ambiguous"
      : hr == AUDCLNT_E_DEVICE_INVALIDATED || hr == AUDCLNT_E_RESOURCES_INVALIDATED ||
        hr == HRESULT_FROM_WIN32(ERROR_TIMEOUT) ? kDeviceChanged
      : "analyzer_no_input";
}
}  // namespace

AnalyzerCapture::AnalyzerCapture(flutter::BinaryMessenger* messenger, HWND window, const std::string& device_id)
    : messenger_(messenger), window_(window), stop_(CreateEvent(nullptr, TRUE, FALSE, nullptr)) {
  const auto* codec = &flutter::StandardMethodCodec::GetInstance();
  method_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "adi2/analyzer" + (device_id.empty() ? "" : "/" + device_id), codec);
  events_ = std::make_unique<flutter::EventChannel<EncodableValue>>(
      messenger, "adi2/analyzer" + (device_id.empty() ? "" : "/" + device_id) + "/events", codec);
  events_->SetStreamHandler(std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
      [this](const EncodableValue*, std::unique_ptr<flutter::EventSink<EncodableValue>>&& sink)
          -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
        sink_ = std::move(sink); return nullptr;
      },
      [this](const EncodableValue*) -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
        Stop(); sink_.reset(); return nullptr;
      }));
  method_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& name = call.method_name();
    if (name == "create") {
      const auto* id = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!id || !std::regex_match(*id, std::regex("[a-f0-9]{64}"))) {
        result->Error("invalid_device", "Invalid device"); return;
      }
      if (children_.find(*id) == children_.end()) {
        children_.emplace(*id, std::make_unique<AnalyzerCapture>(messenger_, window_, *id));
      }
      result->Success();
    } else if (name == "permission" || name == "requestPermission") {
      // Windows grants/denies access when IAudioClient activates/initializes.
      result->Success(EncodableValue(true));
    } else if (name == "start") {
      try {
        Stop(); target_name_.clear();
        if (const auto* args = call.arguments() ? std::get_if<EncodableMap>(call.arguments()) : nullptr) {
          const auto it = args->find(EncodableValue("deviceName"));
          if (it != args->end()) {
            if (const auto* value = std::get_if<std::string>(&it->second)) target_name_ = *value;
          }
        }
        Start(); result->Success();
      }
      catch (...) { result->Error("analyzer_no_input", "Capture unavailable"); }
    } else if (name == "stop") {
      Stop(); result->Success();
    } else if (name == "setBandResolution") {
      result->Success();
    } else { result->NotImplemented(); }
  });
}

AnalyzerCapture::~AnalyzerCapture() {
  Stop();
  method_->SetMethodCallHandler(nullptr);
  events_->SetStreamHandler(nullptr);
  if (stop_) CloseHandle(stop_);
}

void AnalyzerCapture::Start() {
  Stop();
  if (!stop_) throw std::runtime_error("Capture stop event unavailable");
  ResetEvent(stop_);
  stopping_ = false;
  worker_ = std::thread([this] { Run(); });
}

void AnalyzerCapture::Stop() {
  stopping_ = true;
  if (stop_) SetEvent(stop_);
  if (worker_.joinable()) worker_.join();
  std::lock_guard<std::mutex> lock(mutex_);
  packets_.clear(); queued_samples_ = 0;
}

void AnalyzerCapture::Queue(Packet packet) {
  if (stopping_) return;
  std::lock_guard<std::mutex> lock(mutex_);
  if (stopping_) return;
  // Bound the bridge to 250 ms. A stall restarts the capture instead of leaking
  // memory or silently joining discontinuous audio. There is only one posted UI
  // wakeup.
  if (packet.rate && queued_samples_ + packet.pcm.size() >
      static_cast<size_t>(packet.rate / 4 * packet.channels)) {
    packet = Packet{}; packet.error = kInterrupted;
    packets_.clear(); queued_samples_ = 0;
    stopping_ = true; SetEvent(stop_);
  }
  const bool wake = packets_.empty();
  queued_samples_ += packet.pcm.size();
  packets_.push_back(std::move(packet));
  if (wake) PostMessage(window_, kMessage, 0, 0);
}

void AnalyzerCapture::Drain() {
  for (auto& child : children_) child.second->Drain();
  std::deque<Packet> packets;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    packets.swap(packets_); queued_samples_ = 0;
  }
  for (auto& p : packets) {
    if (!sink_) return;
    if (!p.error.empty()) {
      sink_->Success(EncodableValue(EncodableMap{
        {EncodableValue("status"), EncodableValue(p.error)}}));
      return;
    }
    sink_->Success(EncodableValue(EncodableMap{
      {EncodableValue("pcm"), EncodableValue(std::move(p.pcm))},
      {EncodableValue("sampleRate"), EncodableValue(p.rate)},
      {EncodableValue("channels"), EncodableValue(p.channels)},
      {EncodableValue("device"), EncodableValue(p.device)},
      {EncodableValue("routeVerified"), EncodableValue(true)},
      {EncodableValue("calibrationIdentity"), EncodableValue(EncodableMap{
        {EncodableValue("hostManufacturer"), EncodableValue("Windows")},
        {EncodableValue("hostModel"), EncodableValue(p.computer)},
        {EncodableValue("usbName"), EncodableValue(p.device)},
        {EncodableValue("usbSerial"), EncodableValue(p.serial)}})}}));
  }
}

void AnalyzerCapture::Run() {
  try {
    ComScope com;
    ComPtr<IMMDeviceEnumerator> enumerator;
    Check(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
        IID_PPV_ARGS(&enumerator)));
    ComPtr<IMMDeviceCollection> collection;
    Check(enumerator->EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE, &collection));
    UINT count = 0; Check(collection->GetCount(&count));
    ComPtr<IMMDevice> device;
    std::string name, usb_serial;
    std::vector<ComPtr<IMMDevice>> endpoints;
    std::vector<adi_capture::Device> descriptors;
    for (UINT i = 0; i < count; i++) {
      ComPtr<IMMDevice> candidate; Check(collection->Item(i, &candidate));
      ComPtr<IPropertyStore> properties; Check(candidate->OpenPropertyStore(STGM_READ, &properties));
      PROPVARIANT value; PropVariantInit(&value);
      const HRESULT hr = properties->GetValue(PKEY_Device_FriendlyName, &value);
      std::wstring friendly = SUCCEEDED(hr) && value.vt == VT_LPWSTR && value.pwszVal
          ? value.pwszVal : L"";
      PropVariantClear(&value);
      // Same word-boundary rule as lib/device/adi2_name.dart.
      static const std::wregex adi_name(
          LR"((^|[^a-z0-9])adi[- ]?2($|[^a-z0-9]))", std::regex::icase);
      const bool named_adi = std::regex_search(friendly, adi_name);
      const auto wanted_serial = adi_capture::SerialInName(target_name_);
      if (!named_adi && wanted_serial.empty()) continue;
      const auto candidate_serial = UsbSerial(properties.Get());
      // A Windows endpoint may have been renamed by the user. USB identity
      // still binds it to the selected MIDI device.
      if (!named_adi && candidate_serial != wanted_serial) continue;
      const std::string candidate_name = Utf8(friendly);
      LPWSTR endpoint_id = nullptr;
      Check(candidate->GetId(&endpoint_id));
      const std::wstring id(endpoint_id);
      CoTaskMemFree(endpoint_id);
      endpoints.push_back(candidate);
      descriptors.push_back({candidate_name, candidate_serial, Utf8(id)});
    }
    const auto selected = adi_capture::Select(descriptors, target_name_);
    if (selected.size() > 1) throw HRESULT_FROM_WIN32(ERROR_DUP_NAME);
    if (!selected.empty()) {
      const auto index = selected.front();
      device = endpoints[index]; name = descriptors[index].name;
      usb_serial = descriptors[index].serial.empty()
          ? adi_capture::SerialInName(name) : descriptors[index].serial;
    }
    if (!device) throw HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
    wchar_t computer[MAX_COMPUTERNAME_LENGTH + 1] = {};
    DWORD length = MAX_COMPUTERNAME_LENGTH + 1;
    GetComputerNameW(computer, &length);
    const std::string computer_name = Utf8(computer);
    ComPtr<IAudioClient> audio;
    Check(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
        reinterpret_cast<void**>(audio.GetAddressOf())));
    WAVEFORMATEX* raw = nullptr; Check(audio->GetMixFormat(&raw));
    const std::unique_ptr<WAVEFORMATEX, decltype(&CoTaskMemFree)> format(raw, CoTaskMemFree);
    bool floating = raw->wFormatTag == WAVE_FORMAT_IEEE_FLOAT;
    bool pcm = raw->wFormatTag == WAVE_FORMAT_PCM;
    if (raw->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
        raw->cbSize >= static_cast<WORD>(sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX))) {
      const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(raw);
      floating = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT);
      pcm = IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_PCM);
    }
    const WORD bits = raw->wBitsPerSample;
    if ((raw->nChannels != 2 && raw->nChannels != 6 && raw->nChannels != 8) || raw->nSamplesPerSec < 40000 || raw->nSamplesPerSec > 1536000 ||
        !((floating && bits == 32) || (pcm && (bits == 16 || bits == 24 || bits == 32))) ||
        raw->nBlockAlign != raw->nChannels * (bits / 8)) throw E_FAIL;
    Handle ready;
    if (!ready.value) throw E_FAIL;
    Check(audio->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
        kBufferDuration, 0, raw, nullptr));
    Check(audio->SetEventHandle(ready.value));
    ComPtr<IAudioCaptureClient> capture;
    Check(audio->GetService(IID_PPV_ARGS(&capture)));
    Check(audio->Start());
    AudioStop stop_audio{audio.Get()};
    const HANDLE waits[] = {stop_, ready.value};
    HRESULT failure = S_OK;
    bool have_packet = false;
    while (!stopping_) {
      const DWORD wait = WaitForMultipleObjects(2, waits, FALSE, 2000);
      if (wait == WAIT_OBJECT_0) break;
      if (wait == WAIT_TIMEOUT) { failure = HRESULT_FROM_WIN32(ERROR_TIMEOUT); break; }
      if (wait != WAIT_OBJECT_0 + 1) { failure = E_FAIL; break; }
      UINT32 available = 0;
      failure = capture->GetNextPacketSize(&available);
      if (FAILED(failure)) break;
      while (available && !stopping_) {
        BYTE* data = nullptr; UINT32 frames = 0; DWORD flags = 0;
        failure = capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr);
        if (FAILED(failure)) break;
        const bool discontinuity = have_packet && (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY);
        Packet packet; packet.rate = static_cast<int>(raw->nSamplesPerSec);
        packet.channels = static_cast<int>(raw->nChannels);
        packet.device = name; packet.computer = computer_name; packet.serial = usb_serial;
        try {
          packet.pcm.resize(static_cast<size_t>(frames) * packet.channels);
          if (!(flags & AUDCLNT_BUFFERFLAGS_SILENT) && data) {
            for (UINT32 frame = 0; frame < frames; frame++) {
              const BYTE* p = data + static_cast<size_t>(frame) * raw->nBlockAlign;
              for (int ch = 0; ch < packet.channels; ch++) {
                packet.pcm[frame * packet.channels + ch] =
                    adi2::AnalyzerPcmSample(p + ch * bits / 8, bits, floating);
              }
            }
          }
        } catch (...) { capture->ReleaseBuffer(frames); throw; }
        failure = capture->ReleaseBuffer(frames);
        if (FAILED(failure)) break;
        if (discontinuity) {
          Packet error; error.error = kInterrupted; Queue(std::move(error));
          return;
        }
        have_packet = true;
        Queue(std::move(packet));
        failure = capture->GetNextPacketSize(&available);
        if (FAILED(failure)) break;
      }
      if (FAILED(failure)) break;
    }
    Check(failure);
  } catch (HRESULT hr) {
    Packet error; error.error = ErrorCode(hr); Queue(std::move(error));
  } catch (...) {
    Packet error; error.error = "analyzer_no_input"; Queue(std::move(error));
  }
}
