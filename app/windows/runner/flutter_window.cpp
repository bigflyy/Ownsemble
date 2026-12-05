#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "window_placement.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             const std::wstring& placement_path)
    : project_(project), placement_path_(placement_path) {}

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
  vk_login_window_ = std::make_unique<VkLoginWindow>(
      flutter_controller_->engine()->messenger(), GetHandle());
  app_tray_ = std::make_unique<AppTray>(
      flutter_controller_->engine()->messenger(), GetHandle());
  if (instance_id_ != 0) {
    SetPropW(GetHandle(), kInstanceProperty,
             reinterpret_cast<HANDLE>(instance_id_));
  }
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // Shown first in any case: an agent check's window is moved off-screen
    // there. The start by Windows with the tray chosen then hides it.
    this->Show();
    if (app_tray_ && app_tray_->TakeEarlyHide()) {
      ShowWindow(GetHandle(), SW_HIDE);
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  vk_login_window_ = nullptr;
  app_tray_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Here and not at WM_DESTROY: Flutter handles the close, and the app ends
  // the process from there without destroying this window.
  if (message == WM_CLOSE || AppTray::IsQuit(message, wparam)) {
    SaveWindowPlacement(hwnd, placement_path_);
  }
  if (message == WM_DESTROY) {
    RemovePropW(hwnd, kInstanceProperty);
  }

  // The tray icon's clicks and menu, and a second start of the app.
  if (app_tray_) {
    if (const auto result = app_tray_->HandleMessage(message, wparam, lparam)) {
      return *result;
    }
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
