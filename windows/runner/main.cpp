#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Ensure cwd is always the executable's directory (important when launched via
// HKCU\...\Run autostart or Windows Explorer context menu).
void SetWorkingDirectoryToExecutableDir() {
  wchar_t path[MAX_PATH];
  const DWORD len = ::GetModuleFileNameW(nullptr, path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return;
  for (DWORD i = len; i > 0; --i) {
    if (path[i - 1] == L'\\' || path[i - 1] == L'/') {
      path[i - 1] = L'\0';
      ::SetCurrentDirectoryW(path);
      break;
    }
  }
}

bool ShouldStartMinimized(const std::vector<std::string>& args) {
  bool minimized = false;
  bool has_files = false;
  for (const auto& arg : args) {
    if (arg == "--minimized" || arg == "-m" || arg == "/minimized") {
      minimized = true;
    } else if (!arg.empty() && arg[0] != '-') {
      has_files = true;
    }
  }
  return minimized && !has_files;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  SetWorkingDirectoryToExecutableDir();

  // Named mutex lets the Inno Setup installer/uninstaller reliably detect a
  // running instance even when minimized to the system tray.
  HANDLE app_mutex =
      ::CreateMutexW(nullptr, FALSE, L"Local\\MaterialShareAppMutex");

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  const bool start_minimized = ShouldStartMinimized(command_line_arguments);

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  window.SetStartMinimized(start_minimized);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1020, 700);
  if (!window.Create(L"Material Share", origin, size)) {
    ::CoUninitialize();
    if (app_mutex != nullptr) {
      ::CloseHandle(app_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (app_mutex != nullptr) {
    ::CloseHandle(app_mutex);
  }
  return EXIT_SUCCESS;
}
