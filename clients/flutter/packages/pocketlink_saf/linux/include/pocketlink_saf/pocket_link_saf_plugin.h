#ifndef FLUTTER_PLUGIN_POCKETLINK_SAF_PLUGIN_H_
#define FLUTTER_PLUGIN_POCKETLINK_SAF_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __attribute__((visibility("default")))
#else
#define FLUTTER_PLUGIN_EXPORT
#endif

G_DECLARE_FINAL_TYPE(PocketLinkSafPlugin, pocketlink_saf_plugin, POCKETLINK_SAF, PLUGIN, GObject)

FLUTTER_PLUGIN_EXPORT void pocket_link_saf_plugin_register_with_registrar(FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // FLUTTER_PLUGIN_POCKETLINK_SAF_PLUGIN_H_
