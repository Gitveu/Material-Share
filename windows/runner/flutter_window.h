#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <shobjidl.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that hosts the Material Share Flutter view and native Windows shell helpers
// (themed auto-dismiss tray context menu, DWM/uxtheme dark mode sync, working-set trim).
class FlutterWindow : public Win32Window {
 public:
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  void SetStartMinimized(bool minimized) { start_minimized_ = minimized; }

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupShellChannel();
  void ApplyThemeMode(const std::string& mode);
  HWND EnsureMenuOwnerWindow();
  std::string ShowNativeTrayMenu(const flutter::EncodableList& items);
  void TrimProcessMemory();
  void SetTaskbarProgress(const std::string& state, double progress);

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> shell_channel_;
  HWND menu_owner_hwnd_ = nullptr;
  ITaskbarList3* taskbar_list_ = nullptr;
  std::string theme_mode_ = "system";
  bool start_minimized_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
