#include "app_tray.h"

// The GTK 3 AppIndicator library is marked deprecated in favour of
// libayatana-appindicator-glib, which Ubuntu 22.04 and 24.04 do not ship;
// this one works on all of them, so its warnings stay off here (Flutter
// builds with -Werror).
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#include <libayatana-appindicator/app-indicator.h>

#include <cstring>
#include <string>

struct AppTray {
  FlMethodChannel* channel;
  GtkWindow* window;
  AppIndicator* indicator;
  GtkWidget* menu;
  GtkWidget* song_item;
  GtkWidget* play_item;
  gboolean icon_shown;
  gboolean playing;
  gboolean early_hide;
};

namespace {

// The icon file in the bundle (linux/CMakeLists.txt installs it beside
// flutter_assets), found from this program's own path.
std::string IconPath() {
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe == nullptr) return "dev.ownsemble.ownsemble";
  g_autofree gchar* dir = g_path_get_dirname(exe);
  g_autofree gchar* path =
      g_build_filename(dir, "data", "app_icon.png", nullptr);
  return path;
}

void SendCommand(AppTray* self, const char* command) {
  g_autoptr(FlValue) argument = fl_value_new_string(command);
  fl_method_channel_invoke_method(self->channel, "command", argument, nullptr,
                                  nullptr, nullptr);
}

void OpenActivated(GtkMenuItem* item, gpointer data) {
  app_tray_show_window(static_cast<AppTray*>(data));
}

void PlayPauseActivated(GtkMenuItem* item, gpointer data) {
  SendCommand(static_cast<AppTray*>(data), "playPause");
}

void NextActivated(GtkMenuItem* item, gpointer data) {
  SendCommand(static_cast<AppTray*>(data), "next");
}

void QuitActivated(GtkMenuItem* item, gpointer data) {
  SendCommand(static_cast<AppTray*>(data), "quit");
}

GtkWidget* AddItem(GtkWidget* menu, const char* label, GCallback activated,
                   AppTray* self) {
  GtkWidget* item = gtk_menu_item_new_with_label(label);
  if (activated != nullptr) {
    g_signal_connect(item, "activate", activated, self);
  }
  gtk_widget_show(item);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
  return item;
}

void AddSeparator(GtkWidget* menu) {
  GtkWidget* separator = gtk_separator_menu_item_new();
  gtk_widget_show(separator);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), separator);
}

// The icon and its menu, made the first time the icon is wanted: with "Quits
// the app" (the default) nothing is registered on D-Bus at all.
void MakeIndicator(AppTray* self) {
  if (self->indicator != nullptr) return;
  const std::string icon = IconPath();
  self->indicator = app_indicator_new(
      "ownsemble", icon.c_str(), APP_INDICATOR_CATEGORY_APPLICATION_STATUS);
  app_indicator_set_title(self->indicator, "Ownsemble");

  self->menu = gtk_menu_new();
  g_object_ref_sink(self->menu);
  // The song playing, as the Windows icon's tooltip shows it: the top bar
  // icon has no tooltip of its own. Not clickable; hidden with no song.
  self->song_item = AddItem(self->menu, "", nullptr, self);
  gtk_widget_set_sensitive(self->song_item, FALSE);
  GtkWidget* open = AddItem(self->menu, "Open Ownsemble",
                            G_CALLBACK(OpenActivated), self);
  AddSeparator(self->menu);
  self->play_item =
      AddItem(self->menu, "Play", G_CALLBACK(PlayPauseActivated), self);
  AddItem(self->menu, "Next", G_CALLBACK(NextActivated), self);
  AddSeparator(self->menu);
  AddItem(self->menu, "Quit", G_CALLBACK(QuitActivated), self);
  app_indicator_set_menu(self->indicator, GTK_MENU(self->menu));
  // A click opens the menu in GNOME's top bar; a middle click opens the
  // window, as a left click on the Windows icon does.
  app_indicator_set_secondary_activate_target(self->indicator, open);
}

// Whether something shows tray icons now: GNOME's AppIndicator extension (or
// another StatusNotifier host) owns the watcher's name. Without one the icon
// goes nowhere (GNOME on Wayland shows no old-style tray icons), and a window
// hidden into it could only come back by starting the app again.
gboolean TrayHostPresent() {
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  if (bus == nullptr) return FALSE;
  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner",
      g_variant_new("(s)", "org.kde.StatusNotifierWatcher"),
      G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, nullptr);
  if (reply == nullptr) return FALSE;
  gboolean owned = FALSE;
  g_variant_get(reply, "(b)", &owned);
  return owned;
}

void SetIcon(AppTray* self, gboolean on, const gchar* tooltip,
             gboolean playing) {
  if (!on) {
    if (self->indicator != nullptr) {
      app_indicator_set_status(self->indicator, APP_INDICATOR_STATUS_PASSIVE);
    }
    self->icon_shown = FALSE;
    return;
  }
  MakeIndicator(self);
  self->playing = playing;
  // The tooltip is "Ownsemble" or "Ownsemble\nArtist - Title".
  const gchar* newline = tooltip != nullptr ? strchr(tooltip, '\n') : nullptr;
  if (newline != nullptr && newline[1] != '\0') {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->song_item), newline + 1);
    gtk_widget_show(self->song_item);
  } else {
    gtk_widget_hide(self->song_item);
  }
  gtk_menu_item_set_label(GTK_MENU_ITEM(self->play_item),
                          playing ? "Pause" : "Play");
  app_indicator_set_status(self->indicator, APP_INDICATOR_STATUS_ACTIVE);
  self->icon_shown = TRUE;
}

void HandleCall(FlMethodChannel* channel, FlMethodCall* call, gpointer data) {
  AppTray* self = static_cast<AppTray*>(data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(method, "setIcon") == 0) {
    if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
      fl_method_call_respond_error(call, "arguments",
                                   "setIcon needs on, tooltip and playing",
                                   nullptr, nullptr);
      return;
    }
    auto flag = [&](const char* name) {
      FlValue* value = fl_value_lookup_string(args, name);
      return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
             fl_value_get_bool(value);
    };
    FlValue* tooltip = fl_value_lookup_string(args, "tooltip");
    SetIcon(self, flag("on"),
            tooltip != nullptr &&
                    fl_value_get_type(tooltip) == FL_VALUE_TYPE_STRING
                ? fl_value_get_string(tooltip)
                : "Ownsemble",
            flag("playing"));
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (self->window == nullptr) {
    fl_method_call_respond_error(call, "no_window", nullptr, nullptr, nullptr);
  } else if (g_strcmp0(method, "hideWindow") == 0) {
    if (!TrayHostPresent()) {
      // No tray to come back from: minimize instead, so the window stays in
      // the dock and the window switcher. Before the first frame nothing is
      // done: a start at login is minimized by first_frame_cb anyway.
      if (gtk_widget_get_visible(GTK_WIDGET(self->window))) {
        gtk_window_iconify(self->window);
      }
    } else if (!gtk_widget_get_visible(GTK_WIDGET(self->window))) {
      // Before the first frame the window is not shown yet: the first frame
      // would show it (first_frame_cb in my_application.cc), so it asks here.
      self->early_hide = TRUE;
    } else {
      gtk_widget_hide(GTK_WIDGET(self->window));
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (g_strcmp0(method, "closeWindow") == 0) {
    // Agent checks only: the close button's own path (delete-event, then
    // Flutter asks Dart), as the Windows check posts WM_CLOSE.
    const char* background = g_getenv("OWNSEMBLE_BACKGROUND_WINDOW");
    if (background == nullptr || background[0] == '\0') {
      fl_method_call_respond_error(call, "not_a_check", nullptr, nullptr,
                                   nullptr);
      return;
    }
    gtk_window_close(self->window);
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (g_strcmp0(method, "state") == 0) {
    g_autoptr(FlValue) state = fl_value_new_map();
    fl_value_set_string_take(
        state, "windowVisible",
        fl_value_new_bool(gtk_widget_get_visible(GTK_WIDGET(self->window))));
    fl_value_set_string_take(state, "iconShown",
                             fl_value_new_bool(self->icon_shown));
    fl_value_set_string_take(state, "playing", fl_value_new_bool(self->playing));
    fl_method_call_respond_success(call, state, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

}  // namespace

AppTray* app_tray_new(FlBinaryMessenger* messenger, GtkWindow* window) {
  AppTray* self = g_new0(AppTray, 1);
  self->window = window;
  // Cleared when the window goes (the app closing), so a late menu click or
  // call never reaches a window that is gone.
  g_object_add_weak_pointer(G_OBJECT(window),
                            reinterpret_cast<gpointer*>(&self->window));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(messenger, "ownsemble/tray",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, HandleCall, self,
                                            nullptr);
  return self;
}

void app_tray_free(AppTray* self) {
  if (self == nullptr) return;
  fl_method_channel_set_method_call_handler(self->channel, nullptr, nullptr,
                                            nullptr);
  g_clear_object(&self->channel);
  if (self->window != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(self->window),
                                 reinterpret_cast<gpointer*>(&self->window));
  }
  // Unref'ing the indicator takes its icon off the bus.
  g_clear_object(&self->indicator);
  if (self->menu != nullptr) {
    gtk_widget_destroy(self->menu);
    g_clear_object(&self->menu);
  }
  g_free(self);
}

void app_tray_show_window(AppTray* self) {
  self->early_hide = FALSE;
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
}

gboolean app_tray_take_early_hide(AppTray* self) {
  const gboolean hide = self->early_hide;
  self->early_hide = FALSE;
  return hide;
}

#pragma GCC diagnostic pop
