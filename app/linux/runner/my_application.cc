#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <string>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "app_tray.h"
#include "flutter/generated_plugin_registrant.h"
#include "secret_key.h"
#include "vk_login_window.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // The app's one window; a second start (activate again) shows it.
  GtkWindow* window;
  VkLoginWindow* login_window;
  SecretKeyChannel* secret_key;
  AppTray* tray;
  // Started at login by the autostart entry (--autostart): the window opens
  // minimized, or stays hidden when Dart puts the app in the tray.
  gboolean autostart;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  // Dart already hid it into the tray (a start at login with the tray on).
  if (self->tray != nullptr && app_tray_take_early_hide(self->tray)) return;
  GtkWidget* window = gtk_widget_get_toplevel(GTK_WIDGET(view));
  // Already shown on request (the tray's Open or a second start came before
  // the first frame): the start at login no longer minimizes it.
  const gboolean shown = gtk_widget_get_visible(window);
  gtk_widget_show(window);
  if (self->autostart && !shown) gtk_window_iconify(GTK_WINDOW(window));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window != nullptr) {
    // A second start: show the window, also when it is hidden in the tray.
    if (self->tray != nullptr) {
      app_tray_show_window(self->tray);
    } else {
      gtk_window_present(self->window);
    }
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  // Cleared when the window goes, so a second start arriving while the app
  // closes never shows a window that is gone.
  g_object_add_weak_pointer(G_OBJECT(window),
                            reinterpret_cast<gpointer*>(&self->window));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Ownsemble");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Ownsemble");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  // The smallest content size, as on Windows (kMinimumClientWidth and
  // kMinimumClientHeight in windows/runner/win32_window.cpp): the song list
  // keeps three rows and the player bar fits.
  gtk_widget_set_size_request(GTK_WIDGET(view), 480, 440);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // The app's own channels (plan 23): the VK login window, the keyring key
  // that seals kept logins, and the tray icon.
  FlBinaryMessenger* messenger =
      fl_engine_get_binary_messenger(fl_view_get_engine(view));
  self->login_window = vk_login_window_new(messenger, window);
  self->secret_key = secret_key_channel_new(messenger);
  self->tray = app_tray_new(messenger, window);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  for (gchar** argument = *arguments + 1; *argument != nullptr; argument++) {
    if (g_strcmp0(*argument, "--autostart") == 0) self->autostart = TRUE;
  }

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_pointer(&self->login_window, vk_login_window_free);
  g_clear_pointer(&self->secret_key, secret_key_channel_free);
  g_clear_pointer(&self->tray, app_tray_free);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

namespace {

// The data folder this start uses, as lib/main.dart and
// lib/platform/platform_features.dart pick it: --data-dir, else the XDG data
// folder. Empty for an agent check without its own folder (an integration
// test gets it as a build define, not an argument), which is never stopped,
// as on Windows.
std::string DataFolder(int argc, char** argv) {
  for (int i = 1; i + 1 < argc; i++) {
    if (g_strcmp0(argv[i], "--data-dir") == 0) {
      g_autofree gchar* full = g_canonicalize_filename(argv[i + 1], nullptr);
      return full;
    }
  }
  const char* background = g_getenv("OWNSEMBLE_BACKGROUND_WINDOW");
  if (background != nullptr && background[0] != '\0') return std::string();
  g_autofree gchar* folder =
      g_build_filename(g_get_user_data_dir(), "Ownsemble", "v2", nullptr);
  return folder;
}

}  // namespace

MyApplication* my_application_new(int argc, char** argv) {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // One copy per data folder: two would play over each other and write the
  // same library. The owner's own folder uses the plain application ID (the
  // launcher's); any other folder gets the ID with the folder's hash, so a
  // check's copy never stops, or is stopped by, the owner's app.
  const std::string folder = DataFolder(argc, argv);
  g_autofree gchar* default_folder =
      g_build_filename(g_get_user_data_dir(), "Ownsemble", "v2", nullptr);
  std::string id = APPLICATION_ID;
  if (!folder.empty() && folder != default_folder) {
    g_autofree gchar* suffix =
        g_strdup_printf(".f%08x", g_str_hash(folder.c_str()));
    id += suffix;
  }
  return MY_APPLICATION(g_object_new(
      my_application_get_type(), "application-id", id.c_str(), "flags",
      folder.empty() ? G_APPLICATION_NON_UNIQUE : G_APPLICATION_DEFAULT_FLAGS,
      nullptr));
}
