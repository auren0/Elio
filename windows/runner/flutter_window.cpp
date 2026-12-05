#include "flutter_window.h"

#include <cwchar>
#include <optional>
#include <string>

#include <shellapi.h>
#include <windows.h>

#include "flutter/generated_plugin_registrant.h"

namespace {

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty() || utf8.size() > 32767) return std::wstring();
  const int length = MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
      static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring result(length, L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(),
                          static_cast<int>(utf8.size()), result.data(),
                          length) != length) {
    return std::wstring();
  }
  return result;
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

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  viewer_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "elio/viewer_window",
      &flutter::StandardMethodCodec::GetInstance());
  external_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "elio/external_media",
          &flutter::StandardMethodCodec::GetInstance());
  external_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "open" || !call.arguments() ||
        !std::holds_alternative<std::string>(*call.arguments())) {
      result->Error("invalid_arguments", "Expected a file path.");
      return;
    }
    const std::string& path = std::get<std::string>(*call.arguments());
    const std::wstring wide = Utf16FromUtf8(path);
    if (wide.empty()) {
      result->Error("invalid_arguments", "Invalid file path.");
      return;
    }
    const wchar_t* extension = std::wcsrchr(wide.c_str(), L'.');
    if (extension == nullptr ||
        (_wcsicmp(extension, L".heic") != 0 &&
         _wcsicmp(extension, L".heif") != 0)) {
      result->Error("invalid_file", "Only HEIC and HEIF files are supported.");
      return;
    }
    // Do not pre-check the association with AssocQueryString: packaged apps
    // such as Windows Photos do not expose a traditional executable, so that
    // check can reject a working handler. ShellExecute resolves the actual
    // handler (including packaged apps) and reports a missing association.
    const DWORD attributes = GetFileAttributesW(wide.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES ||
        (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
        (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
      result->Error("invalid_file", "The staged file is unavailable.");
      return;
    }
    const INT_PTR launched = reinterpret_cast<INT_PTR>(ShellExecuteW(
        GetHandle(), L"open", wide.c_str(), nullptr, nullptr, SW_SHOWNORMAL));
    if (launched <= 32) {
      if (launched == SE_ERR_NOASSOC ||
          launched == SE_ERR_ASSOCINCOMPLETE) {
        result->Error("no_association",
                      "No application is associated with HEIC/HEIF files.");
      } else {
        result->Error("launch_failed",
                      "ShellExecuteW failed with code " +
                          std::to_string(launched));
      }
      return;
    }
    result->Success();
  });

  viewer_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "fullscreen" || !call.arguments() ||
        !std::holds_alternative<bool>(*call.arguments())) {
      result->NotImplemented();
      return;
    }
    const bool enable = std::get<bool>(*call.arguments());
    HWND window = GetHandle();
    if (enable != viewer_fullscreen_) {
      if (enable) {
        MONITORINFO info{sizeof(MONITORINFO)};
        if (!GetWindowPlacement(window, &viewer_placement_) ||
            !GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &info)) {
          result->Error("fullscreen", "Could not determine window placement.");
          return;
        }
        viewer_style_ = GetWindowLongPtr(window, GWL_STYLE);
        SetWindowLongPtr(window, GWL_STYLE, viewer_style_ & ~WS_OVERLAPPEDWINDOW);
        SetWindowPos(window, HWND_TOP, info.rcMonitor.left, info.rcMonitor.top,
                     info.rcMonitor.right - info.rcMonitor.left, info.rcMonitor.bottom - info.rcMonitor.top,
                     SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      } else {
        SetWindowLongPtr(window, GWL_STYLE, viewer_style_);
        SetWindowPlacement(window, &viewer_placement_);
        SetWindowPos(window, nullptr, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      }
      viewer_fullscreen_ = enable;
    }
    result->Success();
  });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  external_channel_.reset();
  viewer_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
