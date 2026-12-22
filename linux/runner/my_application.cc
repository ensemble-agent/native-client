#include "my_application.h"
#include "desktop_device_channel.h"

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include <cstring>
#include <string>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* main_window;
  GtkHeaderBar* header_bar;
  GtkCssProvider* css_provider;
  FlMethodChannel* window_channel;
  FlMethodChannel* desktop_device_channel;
  GSettings* gnome_interface_settings;
  guint gnome_signal_id;
  guint portal_sub_id;
  GDBusConnection* session_bus;
  bool current_dark_mode;
  GdkMonitor* current_monitor;
  gulong monitor_notify_id;
  gulong monitor_added_id;
  gulong monitor_removed_id;
  gulong window_configure_id;
  int current_refresh_mhz;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static bool string_ends_with_ci(const char* str, const char* suffix) {
  if (!str || !suffix) return false;
  size_t len = std::strlen(str);
  size_t slen = std::strlen(suffix);
  if (slen > len) return false;
  return g_ascii_strcasecmp(str + len - slen, suffix) == 0;
}

static bool query_system_dark_mode(MyApplication* self) {
  // 1. Query xdg-desktop-portal Settings (org.freedesktop.appearance color-scheme)
  if (self->session_bus) {
    g_autoptr(GError) err = nullptr;
    g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
        self->session_bus,
        "org.freedesktop.portal.Desktop",
        "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Settings",
        "Read",
        g_variant_new("(ss)", "org.freedesktop.appearance", "color-scheme"),
        G_VARIANT_TYPE("(v)"),
        G_DBUS_CALL_FLAGS_NONE,
        250,
        nullptr,
        &err);
    if (reply) {
      g_autoptr(GVariant) inner = nullptr;
      g_variant_get(reply, "(v)", &inner);
      if (inner && g_variant_is_of_type(inner, G_VARIANT_TYPE_VARIANT)) {
        g_autoptr(GVariant) val = g_variant_get_variant(inner);
        if (val && g_variant_is_of_type(val, G_VARIANT_TYPE_UINT32)) {
          guint32 scheme = g_variant_get_uint32(val);
          if (scheme == 1) return true;   // Prefer dark
          if (scheme == 2) return false;  // Prefer light
        }
      } else if (inner && g_variant_is_of_type(inner, G_VARIANT_TYPE_UINT32)) {
        guint32 scheme = g_variant_get_uint32(inner);
        if (scheme == 1) return true;
        if (scheme == 2) return false;
      }
    }
  }

  // 2. Query GNOME org.gnome.desktop.interface color-scheme / gtk-theme
  if (self->gnome_interface_settings) {
    g_autofree gchar* scheme =
        g_settings_get_string(self->gnome_interface_settings, "color-scheme");
    if (scheme) {
      if (std::strcmp(scheme, "prefer-dark") == 0) return true;
      if (std::strcmp(scheme, "prefer-light") == 0) return false;
    }
    g_autofree gchar* gtk_theme =
        g_settings_get_string(self->gnome_interface_settings, "gtk-theme");
    if (gtk_theme && string_ends_with_ci(gtk_theme, "-dark")) {
      return true;
    }
  }

  // 3. Fallback to GtkSettings
  GtkSettings* settings = gtk_settings_get_default();
  if (settings) {
    gboolean prefer_dark = FALSE;
    g_autofree gchar* theme_name = nullptr;
    g_object_get(settings,
                 "gtk-application-prefer-dark-theme", &prefer_dark,
                 "gtk-theme-name", &theme_name,
                 nullptr);
    if (prefer_dark) return true;
    if (theme_name && string_ends_with_ci(theme_name, "-dark")) return true;
  }

  return true;
}

static void apply_x11_theme_variant(GtkWindow* window, bool dark) {
#ifdef GDK_WINDOWING_X11
  if (!window || !gtk_widget_get_realized(GTK_WIDGET(window))) return;
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (!gdk_window || !GDK_IS_X11_WINDOW(gdk_window)) return;

  gdk_x11_window_set_theme_variant(
      gdk_window, const_cast<char*>(dark ? "dark" : "light"));
#else
  (void)window;
  (void)dark;
#endif
}

static void apply_gtk_theme(MyApplication* self, bool dark) {
  self->current_dark_mode = dark;

  GtkSettings* settings = gtk_settings_get_default();
  if (settings) {
    g_object_set(settings,
                 "gtk-application-prefer-dark-theme",
                 dark ? TRUE : FALSE,
                 nullptr);
  }

  if (self->css_provider) {
    const char* css = dark ?
        "headerbar#ensemble-headerbar,\n"
        "headerbar#ensemble-headerbar:backdrop {\n"
        "  background-color: #212121;\n"
        "  background-image: none;\n"
        "  color: #ececec;\n"
        "  border-bottom: 1px solid rgba(255, 255, 255, 0.08);\n"
        "  box-shadow: none;\n"
        "  min-height: 36px;\n"
        "  padding: 0 10px;\n"
        "}\n"
        "headerbar#ensemble-headerbar title,\n"
        "headerbar#ensemble-headerbar label {\n"
        "  color: #b4b4b4;\n"
        "  font-size: 12.5px;\n"
        "  font-weight: 500;\n"
        "}\n"
        "headerbar#ensemble-headerbar button.titlebutton,\n"
        "headerbar#ensemble-headerbar button.titlebutton:backdrop {\n"
        "  color: #ececec;\n"
        "  background-color: transparent;\n"
        "  background-image: none;\n"
        "  border: none;\n"
        "  border-radius: 9999px;\n"
        "  box-shadow: none;\n"
        "  min-width: 26px;\n"
        "  min-height: 26px;\n"
        "}\n"
        "headerbar#ensemble-headerbar button.titlebutton:hover {\n"
        "  background-color: #3a3a3a;\n"
        "  color: #ffffff;\n"
        "}\n"
        "headerbar#ensemble-headerbar button.titlebutton:active {\n"
        "  background-color: #4a4a4a;\n"
        "}\n"
        "window.background,\n"
        "window.csd {\n"
        "  background-color: #212121;\n"
        "}\n"
        :
        "headerbar#ensemble-headerbar,\n"
        "headerbar#ensemble-headerbar:backdrop {\n"
        "  background-color: #ffffff;\n"
        "  background-image: none;\n"
        "  color: #0d0d0d;\n"
        "  border-bottom: 1px solid rgba(0, 0, 0, 0.08);\n"
        "  box-shadow: none;\n"
        "  min-height: 36px;\n"
        "  padding: 0 10px;\n"
        "}\n"
        "headerbar#ensemble-headerbar title,\n"
        "headerbar#ensemble-headerbar label {\n"
        "  color: #5d5d5d;\n"
        "  font-size: 12.5px;\n"
        "  font-weight: 500;\n"
        "}\n"
        "headerbar#ensemble-headerbar button.titlebutton,\n"
        "headerbar#ensemble-headerbar button.titlebutton:backdrop {\n"
        "  color: #0d0d0d;\n"
        "  background-color: transparent;\n"
        "  background-image: none;\n"
        "  border: none;\n"
        "  border-radius: 9999px;\n"
        "  box-shadow: none;\n"
        "  min-width: 26px;\n"
        "  min-height: 26px;\n"
        "}\n"
        "headerbar#ensemble-headerbar button.titlebutton:hover {\n"
        "  background-color: #ececec;\n"
        "  color: #0d0d0d;\n"
        "}\n"
        "headerbar#ensemble-headerbar button.titlebutton:active {\n"
        "  background-color: #e0e0e0;\n"
        "}\n"
        "window.background,\n"
        "window.csd {\n"
        "  background-color: #ffffff;\n"
        "}\n";
    gtk_css_provider_load_from_data(self->css_provider, css, -1, nullptr);
  }

  apply_x11_theme_variant(self->main_window, dark);
}

static void notify_system_theme_changed(MyApplication* self) {
  if (!self->window_channel) return;
  bool dark = query_system_dark_mode(self);
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "dark", fl_value_new_bool(dark));
  fl_method_channel_invoke_method(self->window_channel,
                                  "onSystemDarkModeChanged",
                                  args,
                                  nullptr,
                                  nullptr,
                                  nullptr);
}

static void on_gnome_setting_changed(GSettings* settings,
                                     gchar* key,
                                     gpointer user_data) {
  (void)settings;
  if (!key) return;
  if (std::strcmp(key, "color-scheme") == 0 ||
      std::strcmp(key, "gtk-theme") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    notify_system_theme_changed(self);
  }
}

static void on_portal_setting_changed(GDBusConnection* connection,
                                      const gchar* sender_name,
                                      const gchar* object_path,
                                      const gchar* interface_name,
                                      const gchar* signal_name,
                                      GVariant* parameters,
                                      gpointer user_data) {
  (void)connection;
  (void)sender_name;
  (void)object_path;
  (void)interface_name;
  (void)signal_name;
  if (!parameters) return;
  const gchar* ns = nullptr;
  const gchar* key = nullptr;
  g_autoptr(GVariant) val = nullptr;
  g_variant_get(parameters, "(&s&sv)", &ns, &key, &val);
  if (ns && key &&
      std::strcmp(ns, "org.freedesktop.appearance") == 0 &&
      std::strcmp(key, "color-scheme") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    notify_system_theme_changed(self);
  }
}

static FlValue* build_display_info_value(MyApplication* self) {
  FlValue* map = fl_value_new_map();
  GdkMonitor* monitor = self->current_monitor;
  if (!monitor && self->main_window) {
    GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->main_window));
    GdkDisplay* display = gdk_window ? gdk_window_get_display(gdk_window)
                                     : gdk_display_get_default();
    if (display && gdk_window) {
      monitor = gdk_display_get_monitor_at_window(display, gdk_window);
    } else if (display && gdk_display_get_n_monitors(display) > 0) {
      monitor = gdk_display_get_monitor(display, 0);
    }
  }
  int mhz = monitor ? gdk_monitor_get_refresh_rate(monitor) : 0;
  double hz = mhz > 0 ? mhz / 1000.0 : 0.0;
  GdkDisplay* display = gdk_display_get_default();
  int n_monitors = display ? gdk_display_get_n_monitors(display) : 0;
  const gchar* model = monitor ? gdk_monitor_get_model(monitor) : nullptr;
  fl_value_set_string_take(map, "platform", fl_value_new_string("linux"));
  fl_value_set_string_take(map, "refreshRateMhz", fl_value_new_int(mhz));
  fl_value_set_string_take(map, "refreshRateHz", fl_value_new_float(hz));
  fl_value_set_string_take(map, "monitorCount", fl_value_new_int(n_monitors));
  if (model) {
    fl_value_set_string_take(map, "monitorModel", fl_value_new_string(model));
  }
  // Note: Flutter 3.50.3's FlDisplayMonitor already passes gdk_monitor_get_refresh_rate
  // via FlutterEngineNotifyDisplayUpdate, but fl_engine.cc leaves
  // FlutterProjectArgs.vsync_callback == nullptr, so the engine falls back to
  // VsyncWaiterFallback (60 Hz). Tracked in flutter/flutter#183703, #191245, #196776.
  fl_value_set_string_take(
      map, "note",
      fl_value_new_string(
          "GTK embedder passes monitor Hz to FlutterEngineNotifyDisplayUpdate, "
          "but stable Flutter 3.50.3 fl_engine.cc leaves vsync_callback unset "
          "(60 Hz fallback; see flutter/flutter#196776)."));
  return map;
}

static void on_monitor_notify(GObject* object,
                              GParamSpec* pspec,
                              gpointer user_data);

static void refresh_window_monitor(MyApplication* self, bool notify_dart) {
  if (!self->main_window) return;
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->main_window));
  GdkDisplay* display = gdk_window ? gdk_window_get_display(gdk_window)
                                   : gdk_display_get_default();
  if (!display) return;
  GdkMonitor* monitor = gdk_window
                            ? gdk_display_get_monitor_at_window(display, gdk_window)
                            : (gdk_display_get_n_monitors(display) > 0
                                   ? gdk_display_get_monitor(display, 0)
                                   : nullptr);

  if (self->current_monitor != monitor) {
    if (self->current_monitor && self->monitor_notify_id) {
      g_signal_handler_disconnect(self->current_monitor, self->monitor_notify_id);
      self->monitor_notify_id = 0;
    }
    g_clear_object(&self->current_monitor);
    if (monitor) {
      self->current_monitor = GDK_MONITOR(g_object_ref(monitor));
      self->monitor_notify_id = g_signal_connect(
          monitor, "notify::refresh-rate", G_CALLBACK(on_monitor_notify), self);
    }
  }

  int mhz = monitor ? gdk_monitor_get_refresh_rate(monitor) : 0;
  if (mhz != self->current_refresh_mhz) {
    self->current_refresh_mhz = mhz;
    if (notify_dart && self->window_channel) {
      g_autoptr(FlValue) info = build_display_info_value(self);
      fl_method_channel_invoke_method(self->window_channel, "displayInfoChanged",
                                      info, nullptr, nullptr, nullptr);
    }
  }
}

static void on_monitor_notify(GObject* object,
                              GParamSpec* pspec,
                              gpointer user_data) {
  (void)object;
  (void)pspec;
  refresh_window_monitor(MY_APPLICATION(user_data), true);
}

static gboolean on_window_configure_event(GtkWidget* widget,
                                          GdkEvent* event,
                                          gpointer user_data) {
  (void)widget;
  (void)event;
  refresh_window_monitor(MY_APPLICATION(user_data), true);
  return FALSE;
}

static void on_display_monitors_changed(GdkDisplay* display,
                                        GdkMonitor* monitor,
                                        gpointer user_data) {
  (void)display;
  (void)monitor;
  refresh_window_monitor(MY_APPLICATION(user_data), true);
}

static void window_channel_call_cb(FlMethodChannel* channel,
                                   FlMethodCall* method_call,
                                   gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (std::strcmp(method, "setDarkMode") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    bool dark = true;
    if (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* dark_val = fl_value_lookup_string(args, "dark");
      if (dark_val && fl_value_get_type(dark_val) == FL_VALUE_TYPE_BOOL) {
        dark = fl_value_get_bool(dark_val);
      }
    }
    apply_gtk_theme(self, dark);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (std::strcmp(method, "getSystemDarkMode") == 0) {
    bool dark = query_system_dark_mode(self);
    g_autoptr(FlValue) result = fl_value_new_bool(dark);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (std::strcmp(method, "present") == 0) {
    if (self->main_window) gtk_window_present(self->main_window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (std::strcmp(method, "getDisplayInfo") == 0) {
    refresh_window_monitor(self, false);
    g_autoptr(FlValue) info = build_display_info_value(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(info));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

static void on_window_realize(GtkWidget* widget, gpointer user_data) {
  (void)widget;
  MyApplication* self = MY_APPLICATION(user_data);
  apply_x11_theme_variant(self->main_window, self->current_dark_mode);
  refresh_window_monitor(self, true);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  (void)self;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  g_autoptr(GError) bus_err = nullptr;
  self->session_bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &bus_err);

  GSettingsSchemaSource* schema_source = g_settings_schema_source_get_default();
  if (schema_source) {
    g_autoptr(GSettingsSchema) schema = g_settings_schema_source_lookup(
        schema_source, "org.gnome.desktop.interface", TRUE);
    if (schema) {
      self->gnome_interface_settings =
          g_settings_new("org.gnome.desktop.interface");
      self->gnome_signal_id = g_signal_connect(
          self->gnome_interface_settings, "changed",
          G_CALLBACK(on_gnome_setting_changed), self);
    }
  }

  if (self->session_bus) {
    self->portal_sub_id = g_dbus_connection_signal_subscribe(
        self->session_bus,
        "org.freedesktop.portal.Desktop",
        "org.freedesktop.portal.Settings",
        "SettingChanged",
        "/org/freedesktop/portal/desktop",
        "org.freedesktop.appearance",
        G_DBUS_SIGNAL_FLAGS_NONE,
        on_portal_setting_changed,
        self,
        nullptr);
  }

  bool initial_dark = query_system_dark_mode(self);

  self->css_provider = gtk_css_provider_new();
  gtk_style_context_add_provider_for_screen(
      gdk_screen_get_default(),
      GTK_STYLE_PROVIDER(self->css_provider),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->main_window = window;
  gtk_window_set_default_size(window, 1280, 720);
  gtk_window_set_title(window, "Ensemble");
  g_signal_connect(window, "realize", G_CALLBACK(on_window_realize), self);
  self->window_configure_id = g_signal_connect(
      window, "configure-event", G_CALLBACK(on_window_configure_event), self);
  GdkDisplay* default_display = gdk_display_get_default();
  if (default_display) {
    self->monitor_added_id = g_signal_connect(
        default_display, "monitor-added",
        G_CALLBACK(on_display_monitors_changed), self);
    self->monitor_removed_id = g_signal_connect(
        default_display, "monitor-removed",
        G_CALLBACK(on_display_monitors_changed), self);
  }

  // Native GTK HeaderBar so GNOME dark mode & window controls integrate directly.
  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  self->header_bar = header_bar;
  gtk_widget_set_name(GTK_WIDGET(header_bar), "ensemble-headerbar");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_header_bar_set_has_subtitle(header_bar, FALSE);
  gtk_header_bar_set_title(header_bar, "Ensemble");
  gtk_widget_show(GTK_WIDGET(header_bar));
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  apply_gtk_theme(self, initial_dark);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, initial_dark ? "#212121" : "#FFFFFF");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      messenger, "dev.ensemble.ensemble_client/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_channel_call_cb, self, nullptr);
  self->desktop_device_channel = desktop_device_channel_new(messenger);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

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
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->gnome_interface_settings && self->gnome_signal_id) {
    g_signal_handler_disconnect(self->gnome_interface_settings,
                                self->gnome_signal_id);
    self->gnome_signal_id = 0;
  }
  if (self->session_bus && self->portal_sub_id) {
    g_dbus_connection_signal_unsubscribe(self->session_bus,
                                         self->portal_sub_id);
    self->portal_sub_id = 0;
  }
  g_clear_object(&self->gnome_interface_settings);
  g_clear_object(&self->session_bus);
  if (self->current_monitor && self->monitor_notify_id) {
    g_signal_handler_disconnect(self->current_monitor, self->monitor_notify_id);
    self->monitor_notify_id = 0;
  }
  g_clear_object(&self->current_monitor);
  GdkDisplay* default_display = gdk_display_get_default();
  if (default_display) {
    if (self->monitor_added_id) {
      g_signal_handler_disconnect(default_display, self->monitor_added_id);
      self->monitor_added_id = 0;
    }
    if (self->monitor_removed_id) {
      g_signal_handler_disconnect(default_display, self->monitor_removed_id);
      self->monitor_removed_id = 0;
    }
  }
  if (self->main_window && self->window_configure_id) {
    g_signal_handler_disconnect(self->main_window, self->window_configure_id);
    self->window_configure_id = 0;
  }
  g_clear_object(&self->window_channel);
  g_clear_object(&self->desktop_device_channel);
  g_clear_object(&self->css_provider);
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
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

static void my_application_init(MyApplication* self) {
  self->current_dark_mode = true;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
