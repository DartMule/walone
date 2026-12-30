#include "flutter_window.h"

#include <wlanapi.h>
#include <filesystem>
#include <optional>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

#pragma comment(lib, "wlanapi.lib")

namespace {
constexpr wchar_t kWindowKey[] = L"Software\\Soyjanks\\Walone";
constexpr wchar_t kWindowValue[] = L"MainWindowRect";

void SaveWindowFrame(HWND hwnd) {
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  if (!GetWindowPlacement(hwnd, &placement)) return;
  const RECT& rect = placement.rcNormalPosition;
  RegSetKeyValueW(HKEY_CURRENT_USER, kWindowKey, kWindowValue, REG_BINARY,
                  &rect, sizeof(rect));
}

void RestoreWindowFrame(HWND hwnd) {
  RECT rect{};
  DWORD bytes = sizeof(rect);
  if (RegGetValueW(HKEY_CURRENT_USER, kWindowKey, kWindowValue, RRF_RT_REG_BINARY,
                   nullptr, &rect, &bytes) != ERROR_SUCCESS ||
      bytes != sizeof(rect) || IsRectEmpty(&rect)) {
    return;
  }

  // SetWindowPlacement учитывает рабочую область и отключённые мониторы.
  // Окно показываем только после первого кадра, кроме автозапуска в трей.
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  placement.showCmd = SW_HIDE;
  placement.rcNormalPosition = rect;
  SetWindowPlacement(hwnd, &placement);
}

std::optional<std::string> CurrentWifi() {
  HANDLE client = nullptr;
  DWORD version = 0;
  if (WlanOpenHandle(2, nullptr, &version, &client) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  std::optional<std::string> name;
  WLAN_INTERFACE_INFO_LIST* interfaces = nullptr;
  if (WlanEnumInterfaces(client, nullptr, &interfaces) == ERROR_SUCCESS) {
    for (DWORD i = 0; i < interfaces->dwNumberOfItems; ++i) {
      const auto& adapter = interfaces->InterfaceInfo[i];
      if (adapter.isState != wlan_interface_state_connected) continue;
      DWORD size = 0;
      void* data = nullptr;
      if (WlanQueryInterface(client, &adapter.InterfaceGuid,
                             wlan_intf_opcode_current_connection, nullptr,
                             &size, &data, nullptr) != ERROR_SUCCESS) {
        break;
      }
      const auto& ssid = static_cast<WLAN_CONNECTION_ATTRIBUTES*>(data)
                             ->wlanAssociationAttributes.dot11Ssid;
      const char* bytes = reinterpret_cast<const char*>(ssid.ucSSID);
      if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes,
                              static_cast<int>(ssid.uSSIDLength), nullptr, 0) > 0) {
        name.emplace(bytes, ssid.uSSIDLength);
      }
      WlanFreeMemory(data);
      break;
    }
    WlanFreeMemory(interfaces);
  }
  WlanCloseHandle(client, nullptr);
  return name;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool autostart)
    : project_(project), autostart_(autostart) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RestoreWindowFrame(GetHandle());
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
  keyboard_bridge_ = std::make_unique<KeyboardBridge>(GetHandle(), flutter_controller_->engine()->messenger());
  workspace_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.soyjanks.walone/workspace", &flutter::StandardMethodCodec::GetInstance());
  wifi_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.soyjanks.walone/wifi",
      &flutter::StandardMethodCodec::GetInstance());
  wifi_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "ssid") {
      result->NotImplemented();
      return;
    }
    const auto name = CurrentWifi();
    if (name) result->Success(flutter::EncodableValue(*name));
    else result->Success();
  });
  storage_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.soyjanks.walone/storage",
      &flutter::StandardMethodCodec::GetInstance());
  storage_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    const auto* path = std::get_if<std::string>(call.arguments());
    if (call.method_name() != "availableBytes" || !path) {
      result->NotImplemented();
      return;
    }
    std::error_code error;
    const auto space = std::filesystem::space(std::filesystem::u8path(*path), error);
    if (error) {
      result->Success();
    } else {
      result->Success(flutter::EncodableValue(static_cast<int64_t>(space.available)));
    }
  });
  desktop_bridge_ = std::make_unique<DesktopBridge>(GetHandle(), flutter_controller_->engine()->messenger(), [this]() { Quit(); });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (autostart_) desktop_bridge_->Hide();
    else desktop_bridge_->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  desktop_bridge_.reset();
  wifi_channel_.reset();
  storage_channel_.reset();
  workspace_channel_.reset();
  keyboard_bridge_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::Quit() {
  if (closing_ || !workspace_channel_) return;
  closing_ = true;
  const HWND hwnd = GetHandle();
  SetTimer(hwnd, 0x5741, 5000, nullptr);
  auto finish = [hwnd]() { if (IsWindow(hwnd)) { KillTimer(hwnd, 0x5741); PostMessage(hwnd, WM_APP + 43, 0, 0); } };
  workspace_channel_->InvokeMethod("shutdown", nullptr,
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [finish](const flutter::EncodableValue*) { finish(); },
          [finish](const std::string&, const std::string&, const flutter::EncodableValue*) { finish(); },
          [finish]() { finish(); }));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_EXITSIZEMOVE || message == WM_QUERYENDSESSION ||
      message == WM_DESTROY) {
    SaveWindowFrame(hwnd);
  }
  if (message == WM_CLOSE && desktop_bridge_) {
    if (!closing_) desktop_bridge_->Hide();
    return 0;
  }
  if (message == WM_APP + 43) { DestroyWindow(hwnd); return 0; }
  if (message == WM_TIMER && wparam == 0x5741 && closing_) { KillTimer(hwnd, 0x5741); DestroyWindow(hwnd); return 0; }
  if (desktop_bridge_ && desktop_bridge_->HandleMessage(message, wparam, lparam)) return 0;
  if (message == WM_GETMINMAXINFO) {
    auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
    const UINT dpi = GetDpiForWindow(hwnd);
    limits->ptMinTrackSize.x = MulDiv(560, dpi ? dpi : 96, 96);
    limits->ptMinTrackSize.y = MulDiv(680, dpi ? dpi : 96, 96);
    return 0;
  }
  if (keyboard_bridge_) keyboard_bridge_->HandleMessage(message, wparam, lparam);
  if (message == WM_INPUT) return DefWindowProc(hwnd, message, wparam, lparam);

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
