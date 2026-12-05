#ifndef RUNNER_APP_TRAY_H_
#define RUNNER_APP_TRAY_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <optional>
#include <string>

// The tray icon by the clock and showing or hiding the main window (plan 13
// D4: "Keeps playing in the tray").
//
// Channel "ownsemble/tray":
//   Dart -> here: setIcon {on, tooltip, playing}: shows, changes or removes
//     the icon; hideWindow: hides the main window; state: {windowVisible,
//     iconShown, playing} for the agent's real check.
//   here -> Dart: command "playPause" | "next" | "quit", from the icon's menu.
// "Open Ownsemble" and a click on the icon show the window here, without Dart.
class AppTray {
 public:
  AppTray(flutter::BinaryMessenger* messenger, HWND window);
  ~AppTray();

  AppTray(const AppTray&) = delete;
  AppTray& operator=(const AppTray&) = delete;

  // Handles the icon's clicks, its menu's items, a restarted Explorer and a
  // second start of the app; empty for every other message.
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                       LPARAM lparam);

  // Shows the main window again, restored and in front (a second start of
  // the app asks for this; see main.cpp).
  void ShowMainWindow();

  // The message a second start of the app posts to the running one.
  static UINT ShowWindowMessage();

  // Whether Dart asked to hide the window before it was first shown (the
  // start by Windows with the tray chosen); asks once.
  bool TakeEarlyHide();

  // Whether |message| is the tray menu's Quit (the window saves its place
  // first, as for the close button).
  static bool IsQuit(UINT message, WPARAM wparam);

 private:
  using EncodableValue = flutter::EncodableValue;
  using MethodCall = flutter::MethodCall<EncodableValue>;
  using MethodResult = flutter::MethodResult<EncodableValue>;

  void HandleCall(const MethodCall& call, std::unique_ptr<MethodResult> result);
  void SetIcon(bool on, const std::wstring& tooltip, bool playing);
  void RemoveIcon();
  void ShowMenu();
  void SendCommand(const char* command);

  HWND window_;
  HICON icon_ = nullptr;
  bool icon_shown_ = false;
  // Dart wants the icon: kept also when adding it failed (Explorer not
  // ready at sign-in), so TaskbarCreated adds it then.
  bool icon_wanted_ = false;
  bool playing_ = false;
  bool early_hide_ = false;
  std::wstring tooltip_;
  UINT taskbar_created_;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
};

#endif  // RUNNER_APP_TRAY_H_
