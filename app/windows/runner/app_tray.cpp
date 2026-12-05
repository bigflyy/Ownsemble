#include "app_tray.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <utility>

#include "resource.h"

namespace {

// The message the icon sends its clicks with; lParam is the mouse message.
constexpr UINT kTrayCallback = WM_APP + 41;
constexpr UINT kIconId = 1;

// The menu's items, sent back as WM_COMMAND.
constexpr UINT kMenuOpen = 4101;
constexpr UINT kMenuPlayPause = 4102;
constexpr UINT kMenuNext = 4103;
constexpr UINT kMenuQuit = 4104;

// Agent checks run off-screen and must never come in front of the user's
// work; see Win32Window::Show.
bool IsBackgroundRun() {
  return GetEnvironmentVariableW(L"OWNSEMBLE_BACKGROUND_WINDOW", nullptr, 0) > 0;
}

// Converts UTF-8 text to the wide text Windows shows.
std::wstring ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int length =
      MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring wide(length - 1, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, wide.data(), length);
  return wide;
}

}  // namespace

AppTray::AppTray(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {
  icon_ = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "ownsemble/tray",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const MethodCall& call, std::unique_ptr<MethodResult> result) {
        HandleCall(call, std::move(result));
      });
}

AppTray::~AppTray() {
  channel_->SetMethodCallHandler(nullptr);
  RemoveIcon();
  if (icon_) DestroyIcon(icon_);
}

// static
bool AppTray::IsQuit(UINT message, WPARAM wparam) {
  return message == WM_COMMAND && HIWORD(wparam) == 0 &&
         LOWORD(wparam) == kMenuQuit;
}

// static
UINT AppTray::ShowWindowMessage() {
  static const UINT message = RegisterWindowMessageW(L"OwnsembleShowWindow");
  return message;
}

void AppTray::HandleCall(const MethodCall& call,
                         std::unique_ptr<MethodResult> result) {
  const std::string& method = call.method_name();
  if (method == "setIcon") {
    const auto* arguments = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!arguments) {
      result->Error("arguments", "setIcon needs on, tooltip and playing");
      return;
    }
    auto value = [&](const char* key) -> const EncodableValue* {
      const auto found = arguments->find(EncodableValue(key));
      return found == arguments->end() ? nullptr : &found->second;
    };
    const auto* on = value("on") ? std::get_if<bool>(value("on")) : nullptr;
    const auto* tooltip =
        value("tooltip") ? std::get_if<std::string>(value("tooltip")) : nullptr;
    const auto* playing =
        value("playing") ? std::get_if<bool>(value("playing")) : nullptr;
    SetIcon(on && *on, tooltip ? ToWide(*tooltip) : L"Ownsemble",
            playing && *playing);
    result->Success();
  } else if (method == "hideWindow") {
    // Before the first frame the window is not shown yet: FlutterWindow
    // hides it right after showing it (TakeEarlyHide).
    if (!IsWindowVisible(window_)) early_hide_ = true;
    ShowWindow(window_, SW_HIDE);
    result->Success();
  } else if (method == "state") {
    flutter::EncodableMap state;
    state[EncodableValue("windowVisible")] =
        EncodableValue(IsWindowVisible(window_) != FALSE);
    state[EncodableValue("iconShown")] = EncodableValue(icon_shown_);
    state[EncodableValue("playing")] = EncodableValue(playing_);
    result->Success(EncodableValue(state));
  } else {
    result->NotImplemented();
  }
}

void AppTray::SetIcon(bool on, const std::wstring& tooltip, bool playing) {
  icon_wanted_ = on;
  if (!on) {
    RemoveIcon();
    return;
  }
  playing_ = playing;
  tooltip_ = tooltip;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallback;
  data.hIcon = icon_;
  wcsncpy_s(data.szTip, tooltip.c_str(), _TRUNCATE);
  if (icon_shown_ && Shell_NotifyIconW(NIM_MODIFY, &data)) return;
  icon_shown_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
}

void AppTray::RemoveIcon() {
  if (!icon_shown_) return;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = window_;
  data.uID = kIconId;
  Shell_NotifyIconW(NIM_DELETE, &data);
  icon_shown_ = false;
}

bool AppTray::TakeEarlyHide() {
  const bool hide = early_hide_;
  early_hide_ = false;
  return hide;
}

void AppTray::ShowMainWindow() {
  early_hide_ = false;
  if (IsBackgroundRun()) {
    // Shown, but never activated: it stays behind the user's work.
    ShowWindow(window_, IsIconic(window_) ? SW_SHOWMINNOACTIVE
                                          : SW_SHOWNOACTIVATE);
    return;
  }
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
}

void AppTray::ShowMenu() {
  // An agent check's icon is in the user's tray too: its menu would open at
  // the user's mouse and take the focus.
  if (IsBackgroundRun()) return;
  // The menu's owner: never shown, so the main window does not come in
  // front. It lives only while the menu is open: Flutter treats the close
  // button as the app's quit only while the main window is the process's
  // last top-level window (a lasting second one made close destroy the
  // window and end the app; tray check 82c).
  HWND owner = CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"", WS_POPUP, 0,
                               0, 0, 0, nullptr, nullptr,
                               GetModuleHandle(nullptr), nullptr);
  if (!owner) return;
  HMENU menu = CreatePopupMenu();
  if (!menu) {
    DestroyWindow(owner);
    return;
  }
  AppendMenuW(menu, MF_STRING, kMenuOpen, L"Open Ownsemble");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuPlayPause, playing_ ? L"Pause" : L"Play");
  AppendMenuW(menu, MF_STRING, kMenuNext, L"Next");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"Quit");
  SetMenuDefaultItem(menu, kMenuOpen, FALSE);
  POINT point;
  GetCursorPos(&point);
  // Without a foreground owner the menu does not close when the user clicks
  // elsewhere (Microsoft's documented need for tray menus). The owner is
  // the hidden menu window, so the main window stays where it is. Only after
  // the user's own right-click on the icon.
  SetForegroundWindow(owner);
  const UINT chosen = static_cast<UINT>(TrackPopupMenu(
      menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_RETURNCMD | TPM_NONOTIFY,
      point.x, point.y, 0, owner, nullptr));
  PostMessageW(owner, WM_NULL, 0, 0);
  DestroyMenu(menu);
  DestroyWindow(owner);
  // The item goes to the main window as WM_COMMAND, as Windows would send
  // it to a menu's owner.
  if (chosen != 0) PostMessageW(window_, WM_COMMAND, chosen, 0);
}

void AppTray::SendCommand(const char* command) {
  channel_->InvokeMethod("command",
                         std::make_unique<EncodableValue>(std::string(command)));
}

std::optional<LRESULT> AppTray::HandleMessage(UINT message, WPARAM wparam,
                                              LPARAM lparam) {
  if (message == kTrayCallback) {
    switch (LOWORD(lparam)) {
      case WM_LBUTTONUP:
        ShowMainWindow();
        break;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowMenu();
        break;
    }
    return 0;
  }
  if (message == WM_COMMAND && HIWORD(wparam) == 0) {
    switch (LOWORD(wparam)) {
      case kMenuOpen:
        ShowMainWindow();
        return 0;
      case kMenuPlayPause:
        SendCommand("playPause");
        return 0;
      case kMenuNext:
        SendCommand("next");
        return 0;
      case kMenuQuit:
        SendCommand("quit");
        return 0;
    }
    return std::nullopt;
  }
  if (message == ShowWindowMessage()) {
    ShowMainWindow();
    return 0;
  }
  if (message == taskbar_created_ && icon_wanted_) {
    // The taskbar is (back) there: Explorer started after the app at
    // sign-in, or restarted and forgot the icon. Add it again.
    icon_shown_ = false;
    SetIcon(true, tooltip_, playing_);
    return 0;
  }
  return std::nullopt;
}
