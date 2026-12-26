#include "flutter_window.h"

#include <optional>
#include <flutter/standard_method_codec.h>
#include <string>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool auxiliary)
    : project_(project), auxiliary_(auxiliary) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  if (!auxiliary_) {
    analyzer_capture_ = std::make_unique<AnalyzerCapture>(
        flutter_controller_->engine()->messenger(), GetHandle());
    SetPropW(GetHandle(), L"RemoteForAdi2.HostWindow", reinterpret_cast<HANDLE>(1));
    host_player_ = std::make_unique<HostPlayer>(
        flutter_controller_->engine()->messenger(), GetHandle());
  }
  activation_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "adi2/host_window",
      &flutter::StandardMethodCodec::GetInstance());
  activation_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "wheelNotchPixels") {
      UINT lines = 3;
      SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
      // Match FlutterWindow::UpdateScrollOffsetMultiplier and SendScroll's
      // integer multiplier. Framework PointerEventConverter applies the DPI.
      result->Success(flutter::EncodableValue(static_cast<double>(
          static_cast<int>(static_cast<float>(lines) * 100.0 / 3.0))));
      return;
    }
    if (call.method_name() != "allowExistingForeground") {
      result->NotImplemented(); return;
    }
    EnumWindows([](HWND window, LPARAM) -> BOOL {
      if (!GetPropW(window, L"RemoteForAdi2.HostWindow")) return TRUE;
      DWORD process_id = 0;
      GetWindowThreadProcessId(window, &process_id);
      if (process_id == GetCurrentProcessId()) return TRUE;
      // Only grant activation to another copy of this executable.
      HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id);
      if (!process) return TRUE;
      wchar_t owner_path[32768], own_path[32768];
      DWORD length = 32768;
      const bool same = QueryFullProcessImageNameW(process, 0, owner_path, &length) &&
          GetModuleFileNameW(nullptr, own_path, 32768) &&
          _wcsicmp(owner_path, own_path) == 0;
      CloseHandle(process);
      if (same) { AllowSetForegroundWindow(process_id); return FALSE; }
      return TRUE;
    }, 0);
    result->Success();
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Dart selects manual, autostart or auxiliary window visibility.

  // Auch ohne sichtbares Hauptfenster den Dart-Einstieg starten.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemovePropW(GetHandle(), L"RemoteForAdi2.HostWindow");
  activation_.reset();
  host_player_.reset();
  analyzer_capture_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == HostPlayer::kMessage) {
    if (host_player_) host_player_->Drain();
    return 0;
  }
  if (message == AnalyzerCapture::kMessage) {
    if (analyzer_capture_) analyzer_capture_->Drain();
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
