#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <mmsystem.h>
#include <psapi.h>

#include <cwchar>
#include <cstdint>
#include <cstring>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

namespace {

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

// Windows 10 1903+ / Windows 11 uxtheme.dll ordinals for dark Win32 popup menus.
enum PreferredAppMode : int {
  kAppModeDefault = 0,
  kAppModeAllowDark = 1,
  kAppModeForceDark = 2,
  kAppModeForceLight = 3,
};

using SetPreferredAppModeFn = int(WINAPI*)(int);
using FlushMenuThemesFn = void(WINAPI*)();

void ApplyUxThemeAppMode(PreferredAppMode mode) {
  HMODULE uxtheme = ::LoadLibraryExW(L"uxtheme.dll", nullptr,
                                     LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!uxtheme) return;

  auto set_mode = reinterpret_cast<SetPreferredAppModeFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(135)));
  auto flush_menus = reinterpret_cast<FlushMenuThemesFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(136)));

  if (set_mode) {
    set_mode(static_cast<int>(mode));
  }
  if (flush_menus) {
    flush_menus();
  }
  ::FreeLibrary(uxtheme);
}

bool IsSystemDarkTheme() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  LSTATUS status = ::RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
  if (status == ERROR_SUCCESS) {
    return value == 0;
  }
  return false;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int needed = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                     static_cast<int>(utf8.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring out(static_cast<size_t>(needed), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        out.data(), needed);
  return out;
}

constexpr const wchar_t kMenuOwnerClassName[] = L"MATERIAL_SHARE_TRAY_MENU_OWNER";

LRESULT CALLBACK MenuOwnerWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  return ::DefWindowProcW(hwnd, msg, wp, lp);
}

std::vector<uint8_t> ExtractShellThumbnailBmp(const std::wstring& path,
                                              int target_size) {
  if (path.empty() || target_size <= 0) return {};
  IShellItemImageFactory* factory = nullptr;
  HRESULT hr = ::SHCreateItemFromParsingName(
      path.c_str(), nullptr, IID_PPV_ARGS(&factory));
  if (FAILED(hr) || factory == nullptr) return {};

  SIZE sz{target_size, target_size};
  HBITMAP hbm = nullptr;
  hr = factory->GetImage(sz, SIIGBF_THUMBNAILONLY | SIIGBF_BIGGERSIZEOK, &hbm);
  if (FAILED(hr) || hbm == nullptr) {
    hr = factory->GetImage(sz, SIIGBF_RESIZETOFIT, &hbm);
  }
  factory->Release();
  if (FAILED(hr) || hbm == nullptr) return {};

  BITMAP bm{};
  if (::GetObjectW(hbm, sizeof(bm), &bm) == 0 || bm.bmWidth <= 0 ||
      bm.bmHeight <= 0) {
    ::DeleteObject(hbm);
    return {};
  }

  BITMAPINFO bi{};
  bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bi.bmiHeader.biWidth = bm.bmWidth;
  bi.bmiHeader.biHeight = bm.bmHeight;  // bottom-up DIB
  bi.bmiHeader.biPlanes = 1;
  bi.bmiHeader.biBitCount = 32;
  bi.bmiHeader.biCompression = BI_RGB;

  const uint32_t pixel_bytes =
      static_cast<uint32_t>(bm.bmWidth) * static_cast<uint32_t>(bm.bmHeight) * 4;
  std::vector<uint8_t> bmp(sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER) +
                           pixel_bytes);

  HDC hdc = ::GetDC(nullptr);
  int lines = ::GetDIBits(
      hdc, hbm, 0, static_cast<UINT>(bm.bmHeight),
      bmp.data() + sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER), &bi,
      DIB_RGB_COLORS);
  ::ReleaseDC(nullptr, hdc);
  ::DeleteObject(hbm);

  if (lines == 0) return {};

  BITMAPFILEHEADER bfh{};
  bfh.bfType = 0x4D42;  // 'BM'
  bfh.bfOffBits = sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER);
  bfh.bfSize = static_cast<DWORD>(bmp.size());

  std::memcpy(bmp.data(), &bfh, sizeof(bfh));
  std::memcpy(bmp.data() + sizeof(bfh), &bi.bmiHeader, sizeof(bi.bmiHeader));
  return bmp;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  SetupShellChannel();
  ApplyThemeMode(theme_mode_);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!start_minimized_) {
      this->Show();
    } else {
      TrimProcessMemory();
    }
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  ::SetThreadExecutionState(ES_CONTINUOUS);
  shell_channel_.reset();
  if (taskbar_list_ != nullptr) {
    taskbar_list_->Release();
    taskbar_list_ = nullptr;
  }
  if (menu_owner_hwnd_ != nullptr) {
    ::DestroyWindow(menu_owner_hwnd_);
    menu_owner_hwnd_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::SetupShellChannel() {
  shell_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "dev.materialshare/windows_shell",
          &flutter::StandardMethodCodec::GetInstance());

  shell_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setThemeMode") {
          std::string mode = "system";
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("mode"));
            if (it != map->end()) {
              if (const auto* str = std::get_if<std::string>(&it->second)) {
                mode = *str;
              }
            }
          }
          ApplyThemeMode(mode);
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "popupTrayMenu") {
          if (const auto* items =
                  std::get_if<flutter::EncodableList>(call.arguments())) {
            const std::string chosen = ShowNativeTrayMenu(*items);
            if (chosen.empty()) {
              result->Success(flutter::EncodableValue());
            } else {
              result->Success(flutter::EncodableValue(chosen));
            }
          } else {
            result->Success(flutter::EncodableValue());
          }
        } else if (call.method_name() == "trimMemory") {
          TrimProcessMemory();
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "playSound") {
          std::string path;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("path"));
            if (it != map->end()) {
              if (const auto* s = std::get_if<std::string>(&it->second)) {
                path = *s;
              }
            }
          }
          if (!path.empty()) {
            std::wstring wide_path = Utf8ToWide(path);
            ::PlaySoundW(wide_path.c_str(), nullptr,
                         SND_FILENAME | SND_ASYNC | SND_NODEFAULT);
          }
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "setTaskbarProgress") {
          std::string state = "none";
          double progress = 0.0;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto st_it = map->find(flutter::EncodableValue("state"));
            if (st_it != map->end()) {
              if (const auto* s = std::get_if<std::string>(&st_it->second)) {
                state = *s;
              }
            }
            auto pr_it = map->find(flutter::EncodableValue("progress"));
            if (pr_it != map->end()) {
              if (const auto* d = std::get_if<double>(&pr_it->second)) {
                progress = *d;
              }
            }
          }
          SetTaskbarProgress(state, progress);
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "setWakeLock") {
          bool enabled = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("enabled"));
            if (it != map->end()) {
              if (const auto* b = std::get_if<bool>(&it->second)) {
                enabled = *b;
              }
            }
          }
          ::SetThreadExecutionState(
              enabled ? (ES_CONTINUOUS | ES_SYSTEM_REQUIRED) : ES_CONTINUOUS);
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "getFileThumbnail") {
          std::string path;
          int size = 160;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto p_it = map->find(flutter::EncodableValue("path"));
            if (p_it != map->end()) {
              if (const auto* s = std::get_if<std::string>(&p_it->second)) {
                path = *s;
              }
            }
            auto s_it = map->find(flutter::EncodableValue("size"));
            if (s_it != map->end()) {
              if (const auto* i = std::get_if<int32_t>(&s_it->second)) {
                size = *i;
              }
            }
          }
          auto bmp = ExtractShellThumbnailBmp(Utf8ToWide(path), size);
          if (bmp.empty()) {
            result->Success(flutter::EncodableValue());
          } else {
            result->Success(flutter::EncodableValue(bmp));
          }
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::ApplyThemeMode(const std::string& mode) {
  theme_mode_ = mode;
  PreferredAppMode ux_mode = kAppModeAllowDark;
  BOOL dark_title = FALSE;

  if (mode == "dark") {
    ux_mode = kAppModeForceDark;
    dark_title = TRUE;
  } else if (mode == "light") {
    ux_mode = kAppModeForceLight;
    dark_title = FALSE;
  } else {
    ux_mode = kAppModeAllowDark;
    dark_title = IsSystemDarkTheme() ? TRUE : FALSE;
  }

  ApplyUxThemeAppMode(ux_mode);
  HWND hwnd = GetHandle();
  if (hwnd != nullptr) {
    ::DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark_title,
                            sizeof(dark_title));
  }
}

HWND FlutterWindow::EnsureMenuOwnerWindow() {
  if (menu_owner_hwnd_ != nullptr && ::IsWindow(menu_owner_hwnd_)) {
    return menu_owner_hwnd_;
  }
  HINSTANCE hinst = ::GetModuleHandleW(nullptr);
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = MenuOwnerWndProc;
  wc.hInstance = hinst;
  wc.lpszClassName = kMenuOwnerClassName;
  ::RegisterClassExW(&wc);

  menu_owner_hwnd_ = ::CreateWindowExW(
      WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kMenuOwnerClassName, L"", WS_POPUP,
      0, 0, 0, 0, nullptr, nullptr, hinst, nullptr);
  return menu_owner_hwnd_;
}

std::string FlutterWindow::ShowNativeTrayMenu(
    const flutter::EncodableList& items) {
  // Refresh uxtheme menu palette right before showing so light/dark switches apply immediately.
  ApplyThemeMode(theme_mode_);

  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) return {};

  std::vector<std::string> id_to_key;
  constexpr UINT kMenuIdBase = 1024;

  for (const auto& entry : items) {
    const auto* map = std::get_if<flutter::EncodableMap>(&entry);
    if (!map) continue;

    std::string type = "normal";
    std::string key;
    std::string label;
    bool checked = false;

    if (auto it = map->find(flutter::EncodableValue("type"));
        it != map->end()) {
      if (const auto* s = std::get_if<std::string>(&it->second)) type = *s;
    }
    if (auto it = map->find(flutter::EncodableValue("key")); it != map->end()) {
      if (const auto* s = std::get_if<std::string>(&it->second)) key = *s;
    }
    if (auto it = map->find(flutter::EncodableValue("label"));
        it != map->end()) {
      if (const auto* s = std::get_if<std::string>(&it->second)) label = *s;
    }
    if (auto it = map->find(flutter::EncodableValue("checked"));
        it != map->end()) {
      if (const auto* b = std::get_if<bool>(&it->second)) checked = *b;
    }

    if (type == "separator") {
      ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      continue;
    }

    const UINT item_id = kMenuIdBase + static_cast<UINT>(id_to_key.size());
    id_to_key.push_back(key);

    UINT flags = MF_STRING;
    if (type == "checkbox") {
      flags |= checked ? MF_CHECKED : MF_UNCHECKED;
    }
    const std::wstring wide_label = Utf8ToWide(label);
    ::AppendMenuW(menu, flags, item_id, wide_label.c_str());
  }

  HWND owner = EnsureMenuOwnerWindow();
  if (owner == nullptr) {
    owner = GetHandle();
  }

  POINT cursor{};
  ::GetCursorPos(&cursor);

  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  HMONITOR screen = ::MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  if (screen == nullptr || !::GetMonitorInfoW(screen, &monitor)) {
    monitor.rcWork = {0, 0, ::GetSystemMetrics(SM_CXSCREEN),
                      ::GetSystemMetrics(SM_CYSCREEN)};
  }
  const RECT work = monitor.rcWork;

  UINT tpm_flags =
      TPM_RIGHTBUTTON | TPM_VERTICAL | TPM_RETURNCMD | TPM_NONOTIFY;
  int x = cursor.x;
  int y = cursor.y;

  if (cursor.y >= work.bottom) {
    tpm_flags |= TPM_BOTTOMALIGN;
    y = work.bottom;
    tpm_flags |=
        (cursor.x >= (work.left + work.right) / 2) ? TPM_RIGHTALIGN : TPM_LEFTALIGN;
  } else if (cursor.y <= work.top) {
    tpm_flags |= TPM_TOPALIGN;
    y = work.top;
    tpm_flags |=
        (cursor.x >= (work.left + work.right) / 2) ? TPM_RIGHTALIGN : TPM_LEFTALIGN;
  } else {
    tpm_flags |= TPM_LEFTALIGN | TPM_BOTTOMALIGN;
  }

  // MSDN requirement for TrackPopupMenuEx: owner must be foreground so clicking outside
  // dismisses the popup immediately; invisible tool owner avoids surfacing the main app window.
  if (!::SetForegroundWindow(owner)) {
    ::ShowWindow(owner, SW_SHOWNA);
    ::SetForegroundWindow(owner);
  }

  const UINT chosen_id = static_cast<UINT>(
      ::TrackPopupMenuEx(menu, tpm_flags, x, y, owner, nullptr));
  ::PostMessageW(owner, WM_NULL, 0, 0);
  ::ShowWindow(owner, SW_HIDE);
  ::DestroyMenu(menu);

  if (chosen_id >= kMenuIdBase) {
    const size_t idx = static_cast<size_t>(chosen_id - kMenuIdBase);
    if (idx < id_to_key.size()) {
      return id_to_key[idx];
    }
  }
  return {};
}

void FlutterWindow::TrimProcessMemory() {
  HANDLE proc = ::GetCurrentProcess();
  ::SetProcessWorkingSetSizeEx(proc, static_cast<SIZE_T>(-1),
                               static_cast<SIZE_T>(-1), 0);
  ::EmptyWorkingSet(proc);
}

void FlutterWindow::SetTaskbarProgress(const std::string& state,
                                       double progress) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) return;
  if (taskbar_list_ == nullptr) {
    if (FAILED(::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&taskbar_list_)))) {
      taskbar_list_ = nullptr;
      return;
    }
    if (FAILED(taskbar_list_->HrInit())) {
      taskbar_list_->Release();
      taskbar_list_ = nullptr;
      return;
    }
  }
  if (state == "none") {
    taskbar_list_->SetProgressState(hwnd, TBPF_NOPROGRESS);
  } else if (state == "error") {
    taskbar_list_->SetProgressState(hwnd, TBPF_ERROR);
    taskbar_list_->SetProgressValue(hwnd, 100, 100);
  } else if (state == "indeterminate") {
    taskbar_list_->SetProgressState(hwnd, TBPF_INDETERMINATE);
  } else {
    if (progress < 0.0) progress = 0.0;
    if (progress > 1.0) progress = 1.0;
    taskbar_list_->SetProgressState(hwnd, TBPF_NORMAL);
    taskbar_list_->SetProgressValue(
        hwnd, static_cast<ULONGLONG>(progress * 1000.0), 1000);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_SETTINGCHANGE:
      if (theme_mode_ == "system" && lparam != 0 &&
          std::wcscmp(reinterpret_cast<LPCWSTR>(lparam), L"ImmersiveColorSet") ==
              0) {
        ApplyThemeMode("system");
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
