#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // See setup_link_drop().
  FlMethodChannel* drop_channel;
  gboolean drop_hovering;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Tells Dart whether a drag is held over the window, once per change:
// drag-motion fires on every movement of the pointer.
static void link_drop_hover(MyApplication* self, gboolean hovering) {
  if (self->drop_hovering == hovering) return;
  self->drop_hovering = hovering;
  g_autoptr(FlValue) args = fl_value_new_bool(hovering);
  fl_method_channel_invoke_method(self->drop_channel, "hover", args, nullptr,
                                  nullptr, nullptr);
}

static gboolean link_drop_motion_cb(GtkWidget* widget, GdkDragContext* context,
                                    gint x, gint y, guint time,
                                    gpointer user_data) {
  link_drop_hover(MY_APPLICATION(user_data), TRUE);
  return TRUE;
}

static void link_drop_leave_cb(GtkWidget* widget, GdkDragContext* context,
                               guint time, gpointer user_data) {
  link_drop_hover(MY_APPLICATION(user_data), FALSE);
}

// The address first, as on macOS: a browser dragging a link may offer its
// title as the plain text, but the uri-list holds the address. A drop of
// files alone is ignored, since a path is no link.
static void link_drop_received_cb(GtkWidget* widget, GdkDragContext* context,
                                  gint x, gint y, GtkSelectionData* data,
                                  guint info, guint time, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  link_drop_hover(self, FALSE);

  g_autofree gchar* text = nullptr;
  g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
  if (uris != nullptr) {
    for (gchar** uri = uris; *uri != nullptr; uri++) {
      if (!g_str_has_prefix(*uri, "file:")) {
        text = g_strdup(*uri);
        break;
      }
    }
  } else {
    text = reinterpret_cast<gchar*>(gtk_selection_data_get_text(data));
  }
  if (text == nullptr) return;

  g_autoptr(FlValue) args = fl_value_new_string(text);
  fl_method_channel_invoke_method(self->drop_channel, "drop", args, nullptr,
                                  nullptr, nullptr);
}

// Lets a link be dragged onto the window from a browser, and hands it to
// Dart (lib/services/share/link_drop.dart). Flutter takes no drops from
// other apps by itself, so the view is the drop target.
static void setup_link_drop(MyApplication* self, FlView* view) {
  GtkWidget* widget = GTK_WIDGET(view);
  // No GTK_DEST_DEFAULT_HIGHLIGHT: the theme draws that, and nothing of it
  // shows over the GL view. The Dart side draws its own.
  gtk_drag_dest_set(widget,
                    static_cast<GtkDestDefaults>(GTK_DEST_DEFAULT_MOTION |
                                                 GTK_DEST_DEFAULT_DROP),
                    nullptr, 0, GDK_ACTION_COPY);
  // Order matters: a drop asks for the first of these the source offers.
  gtk_drag_dest_add_uri_targets(widget);
  gtk_drag_dest_add_text_targets(widget);

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->drop_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "mytube/drop",
      FL_METHOD_CODEC(codec));

  g_signal_connect(widget, "drag-motion", G_CALLBACK(link_drop_motion_cb),
                   self);
  g_signal_connect(widget, "drag-leave", G_CALLBACK(link_drop_leave_cb), self);
  g_signal_connect(widget, "drag-data-received",
                   G_CALLBACK(link_drop_received_cb), self);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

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
    gtk_header_bar_set_title(header_bar, "mytube");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "mytube");
  }

  // Same shape as macOS (see macos/Runner/MainFlutterWindow.swift): keep the
  // picture at 16:9 and add width for the queue beside it, rather than
  // letterboxing a video into a box shaped for something else.
  //   video 1024x576 (16:9) + divider 20 + queue 380 = 1424 wide
  //   video 576 + app bar 56                          =  632 tall
  // The divider mirrors SplitView._dividerExtent, which the split adopts
  // two-column at 720pt wide.
  gtk_window_set_default_size(window, 1424, 632);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  setup_link_drop(self, view);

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
  g_clear_object(&self->drop_channel);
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
