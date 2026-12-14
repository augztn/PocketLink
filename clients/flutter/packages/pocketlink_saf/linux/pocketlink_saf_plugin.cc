#include "include/pocketlink_saf/pocketlink_saf_plugin.h"

#include <cstdlib>
#include <cstring>
#include <exception>
#include <filesystem>
#include <fstream>
#include <map>
#include <string>
#include <vector>

#include <gtk/gtk.h>
#include <unistd.h>

namespace {

struct IconPath {
  const char* data;
  const char* color;
  int width;
};

const std::map<std::string, std::vector<IconPath>>& IconPaths() {
  static const std::map<std::string, std::vector<IconPath>> icons = {
      {"horizontal_link", {{"M18 50 L38 32 C48 23 58 23 68 33 L82 47", "#B8C4FF", 11},
                           {"M18 53 L32 67 C42 77 52 77 62 67 L82 49", "#B8C4FF", 11}}},
      {"diagonal_fusion", {{"M28 24 L20 34 C12 45 20 55 30 65 L42 77", "#B8C4FF", 10},
                           {"M72 76 L80 66 C88 55 80 45 70 35 L58 23", "#B8C4FF", 10},
                           {"M35 65 L65 35", "#536DFE", 9}}},
      {"color_reversal", {{"M22 50 C22 30 43 23 54 38 L68 52", "#536DFE", 11},
                          {"M78 50 C78 70 57 77 46 62 L32 48", "#B8C4FF", 11}}},
      {"circuit_link", {{"M18 32 L35 32 L44 42 L44 58 L35 68 L18 68", "#B8C4FF", 10},
                        {"M82 32 L65 32 L56 42 L56 58 L65 68 L82 68", "#536DFE", 10}}},
      {"dual_tone", {{"M20 57 C20 40 34 28 48 42 L58 52", "#536DFE", 12},
                     {"M80 43 C80 60 66 72 52 58 L42 48", "#B8C4FF", 12}}},
      {"p_link_monogram", {{"M28 78 L28 24 L54 24 C80 24 80 55 54 55 L36 55", "#B8C4FF", 11},
                           {"M48 68 L70 68 L78 60", "#536DFE", 8}}},
      {"magnetic_link", {{"M18 34 L39 34 C48 34 48 43 48 50 C48 57 48 66 39 66 L18 66", "#B8C4FF", 11},
                         {"M82 34 L61 34 C52 34 52 43 52 50 C52 57 52 66 61 66 L82 66", "#536DFE", 11}}},
      {"pocket_link", {{"M25 38 L40 25 L60 25 L75 38 L75 62 L60 75 L40 75 L25 62 Z", "#B8C4FF", 9},
                       {"M37 50 L63 50", "#536DFE", 9},
                       {"M50 37 L50 63", "#536DFE", 9}}},
  };
  return icons;
}

std::string SvgFor(const std::string& id) {
  const auto found = IconPaths().find(id);
  if (found == IconPaths().end()) return {};
  std::string svg =
      "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 100\">"
      "<rect width=\"100\" height=\"100\" rx=\"23\" fill=\"#080A12\"/>";
  for (const auto& path : found->second) {
    svg += "<path d=\"" + std::string(path.data) +
           "\" fill=\"none\" stroke=\"" + path.color +
           "\" stroke-width=\"" + std::to_string(path.width) +
           "\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>";
  }
  svg += "</svg>\n";
  return svg;
}

std::string DesktopQuote(const std::string& value) {
  std::string quoted = "\"";
  for (char ch : value) {
    if (ch == '\\' || ch == '"') quoted += '\\';
    quoted += ch;
  }
  quoted += "\"";
  return quoted;
}

bool ApplyLinuxIcon(const std::string& icon_id, std::string* error) {
  const std::string svg = SvgFor(icon_id);
  if (svg.empty()) {
    *error = "Unknown PocketLink app icon.";
    return false;
  }

  const char* home = std::getenv("HOME");
  if (home == nullptr || *home == '\0') {
    *error = "HOME is not set; cannot update the Linux launcher icon.";
    return false;
  }

  try {
    const std::filesystem::path home_dir(home);
    const auto icon_dir = home_dir / ".local/share/icons/hicolor/scalable/apps";
    const auto applications_dir = home_dir / ".local/share/applications";
    std::filesystem::create_directories(icon_dir);
    std::filesystem::create_directories(applications_dir);

    const auto icon_file = icon_dir / "pocketlink.svg";
    {
      std::ofstream output(icon_file, std::ios::binary | std::ios::trunc);
      if (!output || !(output << svg)) {
        *error = "Could not write the selected PocketLink icon.";
        return false;
      }
    }

    const char* appimage = std::getenv("APPIMAGE");
    std::string executable;
    if (appimage != nullptr && *appimage != '\0') {
      executable = appimage;
    } else {
      char buffer[4096];
      const ssize_t length = readlink("/proc/self/exe", buffer, sizeof(buffer) - 1);
      if (length <= 0) {
        *error = "Could not locate the PocketLink executable for its desktop launcher.";
        return false;
      }
      buffer[length] = '\0';
      executable = buffer;
    }

    const auto desktop_file = applications_dir / "pocketlink.desktop";
    {
      std::ofstream output(desktop_file, std::ios::binary | std::ios::trunc);
      if (!output) {
        *error = "Could not update the PocketLink desktop launcher.";
        return false;
      }
      output << "[Desktop Entry]\n"
             << "Type=Application\n"
             << "Name=PocketLink\n"
             << "Comment=Manage your private PocketLink server\n"
             << "Exec=" << DesktopQuote(executable) << "\n"
             << "Icon=pocketlink\n"
             << "Terminal=false\n"
             << "Categories=Utility;FileTransfer;\n";
    }
    return true;
  } catch (const std::exception& exception) {
    *error = exception.what();
    return false;
  }
}

void HandleMethodCall(FlMethodChannel* channel, FlMethodCall* method_call,
                      gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  if (strcmp(method, "setLauncherIcon") != 0) {
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }

  g_autoptr(FlMethodResponse) response = nullptr;
  FlValue* args = fl_method_call_get_args(method_call);
  FlValue* icon_value = args == nullptr ? nullptr : fl_value_lookup_string(args, "iconId");
  if (icon_value == nullptr || fl_value_get_type(icon_value) != FL_VALUE_TYPE_STRING) {
    g_autoptr(FlValue) details = fl_value_new_string("A valid iconId is required.");
    response = FL_METHOD_ERROR_RESPONSE(fl_method_error_response_new(
        "INVALID_APP_ICON", "A valid PocketLink icon ID is required.", details));
  } else {
    std::string error;
    const std::string icon_id = fl_value_get_string(icon_value);
    if (ApplyLinuxIcon(icon_id, &error)) {
      response = FL_METHOD_SUCCESS_RESPONSE(fl_method_success_response_new(fl_value_new_bool(TRUE)));
    } else {
      g_autoptr(FlValue) details = fl_value_new_string(error.c_str());
      response = FL_METHOD_ERROR_RESPONSE(fl_method_error_response_new(
          "APP_ICON_UPDATE_FAILED", error.c_str(), details));
    }
  }
  fl_method_call_respond(method_call, response, nullptr);
}

}  // namespace

struct _PocketLinkSafPlugin {
  GObject parent_instance;
};

G_DEFINE_TYPE(PocketLinkSafPlugin, pocketlink_saf_plugin, G_TYPE_OBJECT)

static void pocketlink_saf_plugin_dispose(GObject* object) {
  G_OBJECT_CLASS(pocketlink_saf_plugin_parent_class)->dispose(object);
}

static void pocketlink_saf_plugin_class_init(PocketLinkSafPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = pocketlink_saf_plugin_dispose;
}

static void pocketlink_saf_plugin_init(PocketLinkSafPlugin* self) {}

void pocketlink_saf_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_plugin_registrar_get_messenger(registrar), "pocketlink/saf",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, HandleMethodCall, nullptr, nullptr);
}
