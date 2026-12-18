#include "my_application.h"

int main(int argc, char** argv) {
  // WebKitGTK's DMA-BUF renderer leaves the VK login page blank on GNOME
  // Wayland with the NVIDIA driver (the page loads, nothing is drawn), and its
  // web process crashed in the NVIDIA EGL library under Xvfb. The login page
  // needs no GPU sharing, so use WebKit's plain path. Must be set before WebKit
  // starts its first process; a value the user set is kept.
  g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
  g_autoptr(MyApplication) app = my_application_new(argc, argv);
  return g_application_run(G_APPLICATION(app), argc, argv);
}
