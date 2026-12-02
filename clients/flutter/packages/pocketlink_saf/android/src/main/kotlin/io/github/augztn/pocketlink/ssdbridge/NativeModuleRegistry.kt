package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject

/**
 * Read-only inventory of built-in PocketLink modules.
 *
 * Lifecycle controls are exposed only when the underlying service has a safe,
 * independently managed lifecycle. Core host services are intentionally not
 * switchable from this inventory.
 */
internal object NativeModuleRegistry {
    const val SCHEMA_VERSION = 1

    fun manifest(
        hostRunning: Boolean,
        mediaIndexState: String,
        automaticScanningEnabled: Boolean,
        downloadServiceRunning: Boolean
    ): JSONObject {
        val modules = JSONArray()
        module(
            modules,
            id = "storage.internal",
            title = "Internal storage",
            category = "Storage",
            description = "Browse and manage files in Android shared storage.",
            state = if ( hostRunning) "available" else "stopped",
            enabled = true,
            management = "core"
        )
        module(
            modules,
            id = "storage.saf",
            title = "USB and SSD storage",
            category = "Storage",
            description = "Access removable volumes through Android Storage Access Framework permissions.",
            state = "permission_dependent",
            enabled = true,
            management = "permissions"
        )
        module(
            modules,
            id = "media.index",
            title = "Media and file index",
            category = "Media",
            description = "Maintains the searchable media and file catalogue.",
            state = mediaIndexState.ifBlank { "unknown" },
            enabled = true,
            management = "settings",
            settings = JSONObject().put("automatic_scanning", automaticScanningEnabled)
        )
        module(
            modules,
            id = "downloads.host",
            title = "Host download manager",
            category = "Transfers",
            description = "Fetches URL downloads directly to host storage and preserves transfer state.",
            state = if (downloadServiceRunning) "running" else "stopped",
            enabled = downloadServiceRunning,
            management = "core"
        )
        module(
            modules,
            id = "system.telemetry",
            title = "System telemetry",
            category = "System",
            description = "Reports device, CPU, memory, storage and battery information.",
            state = if (hostRunning) "available" else "stopped",
            enabled = true,
            management = "core"
        )
        module(
            modules,
            id = "web.ui",
            title = "Browser interface",
            category = "Interface",
            description = "Provides the authenticated same-origin PocketLink browser experience.",
            state = if (hostRunning) "available" else "stopped",
            enabled = true,
            management = "core"
        )
        module(
            modules,
            id = "diagnostics",
            title = "Diagnostics",
            category = "System",
            description = "Records bounded operational events with sensitive values redacted.",
            state = "available",
            enabled = true,
            management = "core"
        )
        return JSONObject()
            .put("schema_version", SCHEMA_VERSION)
            .put("modules", modules)
            .put(
                "management_note",
                "Built-in modules are currently inventory-managed. Core host services cannot be disabled independently."
            )
    }

    private fun module(
        target: JSONArray,
        id: String,
        title: String,
        category: String,
        description: String,
        state: String,
        enabled: Boolean,
        management: String,
        settings: JSONObject? = null
    ) {
        val item = JSONObject()
            .put("id", id)
            .put("title", title)
            .put("category", category)
            .put("description", description)
            .put("installed", true)
            .put("enabled", enabled)
            .put("state", state)
            .put("management", management)
        if (settings != null) item.put("settings", settings)
        target.put(item)
    }
}
