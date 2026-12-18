#ifndef RUNNER_APP_TRAY_H_
#define RUNNER_APP_TRAY_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// The tray icon in the top bar and hiding the main window (plan 23 C1), the
// Linux side of lib/platform/app_tray.dart; windows/runner/app_tray.cpp is the
// Windows one. The icon is an AppIndicator (StatusNotifierItem over D-Bus),
// which Ubuntu's AppIndicator extension shows in GNOME's top bar.
//
// Channel "ownsemble/tray":
//   setIcon {on, tooltip, playing} - shows or removes the icon; the menu's
//     first line is the song from the tooltip's second line, and its
//     Play/Pause item follows [playing].
//   hideWindow - hides the main window; the icon's Open brings it back. With
//     no tray host on the bus it minimizes the window instead.
//   state - {windowVisible, iconShown, playing}, for checks.
//   closeWindow - agent checks only (OWNSEMBLE_BACKGROUND_WINDOW): closes the
//     window as its close button does.
// Calls Dart's "command" with "playPause", "next" or "quit" from the menu.
// "Open Ownsemble" (also a middle click on the icon) is the native side's own.
struct AppTray;

AppTray* app_tray_new(FlBinaryMessenger* messenger, GtkWindow* window);
void app_tray_free(AppTray* tray);

// Shows the main window, also when it is hidden in the tray.
void app_tray_show_window(AppTray* tray);

// True when Dart hid the window before its first frame (a start at login
// with the tray chosen): the first frame then leaves it hidden. Clears it.
gboolean app_tray_take_early_hide(AppTray* tray);

#endif  // RUNNER_APP_TRAY_H_
