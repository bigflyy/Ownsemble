#include "vk_login_window.h"

#include <cairo.h>
#include <libsoup/soup.h>
#include <webkit2/webkit2.h>

#include <cstdlib>
#include <cstring>
#include <set>
#include <string>
#include <tuple>

struct VkLoginWindow {
  FlMethodChannel* channel;
  GtkWindow* owner;
  GtkWidget* window;
  WebKitWebView* view;
  WebKitWebContext* context;
  // Tells a late WebKit callback that its window was closed meanwhile.
  int generation;
};

namespace {

const int kWidth = 1020;
const int kHeight = 900;

// The addresses whose cookies make up a VK session, as on Windows and
// Android.
const char* const kCookieAddresses[] = {
    "https://vk.ru/",
    "https://login.vk.ru/",
    "https://api.vk.ru/",
    "https://vk.com/",
};
const size_t kCookieAddressCount =
    sizeof(kCookieAddresses) / sizeof(kCookieAddresses[0]);

// Agent checks: the window never takes focus, and sits off screen where the
// display allows a position (X11; the checks run in Xvfb with GDK_BACKEND=x11).
// Wayland ignores the position: a check must not run in the owner's session.
bool IsBackgroundRun() {
  const char* value = getenv("OWNSEMBLE_BACKGROUND_WINDOW");
  return value != nullptr && value[0] != '\0';
}

const gchar* StringArgument(FlValue* map, const char* name) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* value = fl_value_lookup_string(map, name);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(value);
}

void Respond(FlMethodCall* call, FlValue* value) {
  fl_method_call_respond_success(call, value, nullptr);
}

void Forget(VkLoginWindow* self) {
  self->generation++;
  self->window = nullptr;
  self->view = nullptr;
  // The ephemeral context holds the cookies: they go with it.
  g_clear_object(&self->context);
}

void OnDestroyed(GtkWidget* widget, gpointer data) {
  auto* self = static_cast<VkLoginWindow*>(data);
  if (self->window != widget) return;
  Forget(self);
  fl_method_channel_invoke_method(self->channel, "closed", nullptr, nullptr,
                                  nullptr, nullptr);
}

void CloseWindow(VkLoginWindow* self) {
  if (self->window != nullptr) gtk_widget_destroy(self->window);
}

struct CloseLater {
  VkLoginWindow* self;
  int generation;
};

gboolean CloseIfSame(gpointer data) {
  auto* later = static_cast<CloseLater*>(data);
  if (later->self->generation == later->generation) CloseWindow(later->self);
  g_free(later);
  return G_SOURCE_REMOVE;
}

// The page's web process crashed or was killed: close the window instead of
// leaving a blank one. Later, not inside WebKit's own signal, which must not
// see its view destroyed under it.
void OnWebProcessTerminated(WebKitWebView* view,
                            WebKitWebProcessTerminationReason reason,
                            gpointer data) {
  auto* self = static_cast<VkLoginWindow*>(data);
  if (self->view != view) return;
  auto* later = g_new0(CloseLater, 1);
  later->self = self;
  later->generation = self->generation;
  g_idle_add(CloseIfSame, later);
}

// Links that want a new window open in this page, as on Android.
GtkWidget* OnCreate(WebKitWebView* view, WebKitNavigationAction* action,
                    gpointer data) {
  WebKitURIRequest* request = webkit_navigation_action_get_request(action);
  const gchar* uri = webkit_uri_request_get_uri(request);
  if (uri != nullptr) webkit_web_view_load_uri(view, uri);
  return nullptr;
}

// Only web addresses: no other app is started from the login page.
gboolean OnDecidePolicy(WebKitWebView* view, WebKitPolicyDecision* decision,
                        WebKitPolicyDecisionType type, gpointer data) {
  if (type != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) return FALSE;
  WebKitNavigationAction* action = webkit_navigation_policy_decision_get_navigation_action(
      WEBKIT_NAVIGATION_POLICY_DECISION(decision));
  const gchar* uri =
      webkit_uri_request_get_uri(webkit_navigation_action_get_request(action));
  if (uri == nullptr) return FALSE;
  g_autofree gchar* scheme = g_uri_parse_scheme(uri);
  if (g_strcmp0(scheme, "https") == 0 || g_strcmp0(scheme, "http") == 0 ||
      g_strcmp0(scheme, "about") == 0 || g_strcmp0(scheme, "data") == 0 ||
      g_strcmp0(scheme, "blob") == 0) {
    return FALSE;
  }
  webkit_policy_decision_ignore(decision);
  return TRUE;
}

// Seed cookies are added one by one; the page loads when all are in.
struct SeedState {
  VkLoginWindow* self;
  int generation;
  int left;
  gchar* url;
};

void LoadWhenSeeded(SeedState* state) {
  if (--state->left > 0) return;
  VkLoginWindow* self = state->self;
  if (self->generation == state->generation && self->view != nullptr) {
    webkit_web_view_load_uri(self->view, state->url);
  }
  g_free(state->url);
  g_free(state);
}

void SeedCookieAdded(GObject* source, GAsyncResult* result, gpointer data) {
  webkit_cookie_manager_add_cookie_finish(WEBKIT_COOKIE_MANAGER(source), result,
                                          nullptr);
  LoadWhenSeeded(static_cast<SeedState*>(data));
}

void Open(VkLoginWindow* self, FlMethodCall* call) {
  FlValue* args = fl_method_call_get_args(call);
  // A second click on Log in finds the window open.
  if (self->window != nullptr) {
    if (!IsBackgroundRun()) gtk_window_present(GTK_WINDOW(self->window));
    g_autoptr(FlValue) yes = fl_value_new_bool(TRUE);
    Respond(call, yes);
    return;
  }
  const gchar* url = StringArgument(args, "url");
  if (url == nullptr) {
    fl_method_call_respond_error(call, "bad_args", nullptr, nullptr, nullptr);
    return;
  }

  self->context = webkit_web_context_new_ephemeral();
  // VK's cookies set from its other site (vk.com from a vk.ru page) are
  // kept, as on Android (setAcceptThirdPartyCookies) and in WebView2.
  webkit_cookie_manager_set_accept_policy(
      webkit_web_context_get_cookie_manager(self->context),
      WEBKIT_COOKIE_POLICY_ACCEPT_ALWAYS);
  self->view = WEBKIT_WEB_VIEW(webkit_web_view_new_with_context(self->context));
  WebKitSettings* settings = webkit_web_view_get_settings(self->view);
  // The browser the app's own VK requests claim to be (vkUserAgent in
  // lib/vk/vk_client.dart): the session is made by and for the desktop web
  // client, as on Windows and Android.
  const gchar* agent = StringArgument(args, "userAgent");
  if (agent != nullptr && agent[0] != '\0') {
    webkit_settings_set_user_agent(settings, agent);
  }
  // The page's console lines stay out of the app's output: VK's scripts may
  // print addresses that hold tokens.
  webkit_settings_set_enable_write_console_messages_to_stdout(settings, FALSE);
  g_signal_connect(self->view, "web-process-terminated",
                   G_CALLBACK(OnWebProcessTerminated), self);
  g_signal_connect(self->view, "create", G_CALLBACK(OnCreate), self);
  g_signal_connect(self->view, "decide-policy", G_CALLBACK(OnDecidePolicy),
                   self);

  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  self->window = window;
  gtk_window_set_title(GTK_WINDOW(window), "Log in to VK");
  GdkRectangle area = {0, 0, kWidth, kHeight};
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->owner));
  GdkMonitor* monitor =
      display != nullptr ? gdk_display_get_primary_monitor(display) : nullptr;
  if (monitor != nullptr) gdk_monitor_get_workarea(monitor, &area);
  gtk_window_set_default_size(GTK_WINDOW(window), MIN(kWidth, area.width),
                              MIN(kHeight, area.height));
  if (IsBackgroundRun()) {
    gtk_window_set_focus_on_map(GTK_WINDOW(window), FALSE);
    gtk_window_set_accept_focus(GTK_WINDOW(window), FALSE);
    gtk_window_move(GTK_WINDOW(window), -20000, -20000);
  } else {
    gtk_window_set_transient_for(GTK_WINDOW(window), self->owner);
    gtk_window_set_position(GTK_WINDOW(window),
                            GTK_WIN_POS_CENTER_ON_PARENT);
  }
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(self->view));
  g_signal_connect(window, "destroy", G_CALLBACK(OnDestroyed), self);
  gtk_widget_show_all(window);

  // The agent's login check: its cookies before the page loads.
  FlValue* seed = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                      ? fl_value_lookup_string(args, "cookies")
                      : nullptr;
  auto* state = g_new0(SeedState, 1);
  state->self = self;
  state->generation = self->generation;
  state->left = 1;  // Released below, after every add has started.
  state->url = g_strdup(url);
  if (seed != nullptr && fl_value_get_type(seed) == FL_VALUE_TYPE_LIST) {
    WebKitCookieManager* manager =
        webkit_web_context_get_cookie_manager(self->context);
    for (size_t i = 0; i < fl_value_get_length(seed); i++) {
      FlValue* entry = fl_value_get_list_value(seed, i);
      const gchar* name = StringArgument(entry, "name");
      const gchar* value = StringArgument(entry, "value");
      const gchar* domain = StringArgument(entry, "domain");
      if (name == nullptr || value == nullptr || domain == nullptr) continue;
      SoupCookie* cookie = soup_cookie_new(name, value, domain, "/", -1);
      soup_cookie_set_secure(cookie, TRUE);
      state->left++;
      webkit_cookie_manager_add_cookie(manager, cookie, nullptr,
                                       SeedCookieAdded, state);
      soup_cookie_free(cookie);
    }
  }
  LoadWhenSeeded(state);

  g_autoptr(FlValue) yes = fl_value_new_bool(TRUE);
  Respond(call, yes);
}

// The cookies for each VK address, one address after another; a cookie
// already found for another address is not repeated.
struct CookieState {
  FlMethodCall* call;
  WebKitWebContext* context;
  FlValue* found;
  std::set<std::tuple<std::string, std::string, std::string>>* seen;
  size_t next;
};

void CollectNext(CookieState* state);

void CookiesRead(GObject* source, GAsyncResult* result, gpointer data) {
  auto* state = static_cast<CookieState*>(data);
  GList* cookies = webkit_cookie_manager_get_cookies_finish(
      WEBKIT_COOKIE_MANAGER(source), result, nullptr);
  for (GList* item = cookies; item != nullptr; item = item->next) {
    auto* cookie = static_cast<SoupCookie*>(item->data);
    const char* name = soup_cookie_get_name(cookie);
    const char* value = soup_cookie_get_value(cookie);
    const char* domain = soup_cookie_get_domain(cookie);
    auto key = std::make_tuple(std::string(name ? name : ""),
                               std::string(value ? value : ""),
                               std::string(domain ? domain : ""));
    if (!state->seen->insert(key).second) continue;
    FlValue* map = fl_value_new_map();
    fl_value_set_string_take(map, "name", fl_value_new_string(std::get<0>(key).c_str()));
    fl_value_set_string_take(map, "value", fl_value_new_string(std::get<1>(key).c_str()));
    fl_value_set_string_take(map, "domain", fl_value_new_string(std::get<2>(key).c_str()));
    fl_value_append_take(state->found, map);
  }
  g_list_free_full(cookies, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
  state->next++;
  CollectNext(state);
}

void CollectNext(CookieState* state) {
  if (state->next < kCookieAddressCount) {
    webkit_cookie_manager_get_cookies(
        webkit_web_context_get_cookie_manager(state->context),
        kCookieAddresses[state->next], nullptr, CookiesRead, state);
    return;
  }
  Respond(state->call, state->found);
  fl_value_unref(state->found);
  g_object_unref(state->call);
  g_object_unref(state->context);
  delete state->seen;
  g_free(state);
}

void Cookies(VkLoginWindow* self, FlMethodCall* call) {
  if (self->context == nullptr) {
    g_autoptr(FlValue) none = fl_value_new_list();
    Respond(call, none);
    return;
  }
  auto* state = g_new0(CookieState, 1);
  state->call = FL_METHOD_CALL(g_object_ref(call));
  state->context = WEBKIT_WEB_CONTEXT(g_object_ref(self->context));
  state->found = fl_value_new_list();
  state->seen = new std::set<std::tuple<std::string, std::string, std::string>>();
  state->next = 0;
  CollectNext(state);
}

// Host and path of the page: queries and fragments can hold tokens.
void Location(VkLoginWindow* self, FlMethodCall* call) {
  std::string bare;
  const gchar* uri =
      self->view != nullptr ? webkit_web_view_get_uri(self->view) : nullptr;
  if (uri != nullptr) {
    bare = uri;
    bare = bare.substr(0, bare.find_first_of("?#"));
    const size_t scheme_end = bare.find("://");
    if (scheme_end != std::string::npos) bare = bare.substr(scheme_end + 3);
  }
  g_autoptr(FlValue) answer = fl_value_new_string(bare.c_str());
  Respond(call, answer);
}

struct CaptureState {
  FlMethodCall* call;
  gchar* path;
};

void SnapshotTaken(GObject* source, GAsyncResult* result, gpointer data) {
  auto* state = static_cast<CaptureState*>(data);
  cairo_surface_t* surface = webkit_web_view_get_snapshot_finish(
      WEBKIT_WEB_VIEW(source), result, nullptr);
  bool written = false;
  if (surface != nullptr) {
    written = cairo_surface_write_to_png(surface, state->path) ==
              CAIRO_STATUS_SUCCESS;
    cairo_surface_destroy(surface);
  }
  g_autoptr(FlValue) answer = fl_value_new_bool(written);
  Respond(state->call, answer);
  g_object_unref(state->call);
  g_free(state->path);
  g_free(state);
}

void Capture(VkLoginWindow* self, FlMethodCall* call) {
  const gchar* path = StringArgument(fl_method_call_get_args(call), "path");
  if (self->view == nullptr || path == nullptr || path[0] == '\0') {
    g_autoptr(FlValue) no = fl_value_new_bool(FALSE);
    Respond(call, no);
    return;
  }
  auto* state = g_new0(CaptureState, 1);
  state->call = FL_METHOD_CALL(g_object_ref(call));
  state->path = g_strdup(path);
  webkit_web_view_get_snapshot(self->view, WEBKIT_SNAPSHOT_REGION_VISIBLE,
                               WEBKIT_SNAPSHOT_OPTIONS_NONE, nullptr,
                               SnapshotTaken, state);
}

void HandleCall(FlMethodChannel* channel, FlMethodCall* call, gpointer data) {
  auto* self = static_cast<VkLoginWindow*>(data);
  const gchar* method = fl_method_call_get_name(call);
  if (g_strcmp0(method, "open") == 0) {
    Open(self, call);
  } else if (g_strcmp0(method, "cookies") == 0) {
    Cookies(self, call);
  } else if (g_strcmp0(method, "location") == 0) {
    Location(self, call);
  } else if (g_strcmp0(method, "capture") == 0) {
    Capture(self, call);
  } else if (g_strcmp0(method, "close") == 0) {
    CloseWindow(self);
    Respond(call, nullptr);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

}  // namespace

VkLoginWindow* vk_login_window_new(FlBinaryMessenger* messenger,
                                   GtkWindow* owner) {
  auto* self = g_new0(VkLoginWindow, 1);
  self->owner = owner;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(messenger, "ownsemble/vk_login",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, HandleCall, self,
                                            nullptr);
  return self;
}

void vk_login_window_free(VkLoginWindow* self) {
  if (self == nullptr) return;
  if (self->window != nullptr) {
    // The app is going: no "closed" to a Dart side that is gone.
    g_signal_handlers_disconnect_by_data(self->window, self);
    if (self->view != nullptr) {
      g_signal_handlers_disconnect_by_data(self->view, self);
    }
    GtkWidget* window = self->window;
    Forget(self);
    gtk_widget_destroy(window);
  }
  g_clear_object(&self->channel);
  g_free(self);
}
