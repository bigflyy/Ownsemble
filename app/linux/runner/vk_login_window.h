#ifndef RUNNER_VK_LOGIN_WINDOW_H_
#define RUNNER_VK_LOGIN_WINDOW_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// The VK login window on Linux (plan 23 B1): a separate top-level window with
// WebKitGTK in it, where the user types their login into VK's own page. The
// app never sees those fields; Dart only asks for the session cookies the
// page ends up with. The same channel as windows/runner/vk_login_window.cpp
// and android/.../VkLoginWindow.kt.
//
// The page runs in an ephemeral WebKit context: cookies and site data live
// in memory only and are gone when the window closes, like WebView2's
// private mode on Windows.
//
// Channel "ownsemble/vk_login":
//   open {url, userDataDir, userAgent?, cookies?} - opens the window, or
//       shows it if it is open. `cookies` are set before the page loads;
//       only the agent's login check uses them.
//   cookies - the current VK cookies as a list of {name, value, domain}.
//   location - host and path of the current page, without its query.
//   capture {path} - saves a PNG of the page, for the agent's login check.
//   close - closes the window.
// and to Dart:
//   closed - the window is gone, whoever closed it.
struct VkLoginWindow;

VkLoginWindow* vk_login_window_new(FlBinaryMessenger* messenger,
                                   GtkWindow* owner);
void vk_login_window_free(VkLoginWindow* window);

#endif  // RUNNER_VK_LOGIN_WINDOW_H_
