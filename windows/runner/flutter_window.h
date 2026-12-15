#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "win32_window.h"
#include "keyboard_bridge.h"
#include "desktop_bridge.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project, bool autostart = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<KeyboardBridge> keyboard_bridge_;
  std::unique_ptr<DesktopBridge> desktop_bridge_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> workspace_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> storage_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> wifi_channel_;
  bool closing_ = false;
  bool autostart_ = false;
  void Quit();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
