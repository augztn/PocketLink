package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject

/**
 * Describes the native API features that are implemented by this host build.
 *
 * This is a discovery contract, not an authorization grant: callers still
 * authenticate normally and each operation retains its existing checks.
 * Keep this list synchronized with NativeApiServer and the API contract.
 */
internal object NativeCapabilities {
    const val SCHEMA_VERSION = 1

    fun manifest(): JSONObject {
        val capabilities = JSONArray()
        capability(
            capabilities,
            id = "auth.check",
            title = "Authentication check",
            operations = listOf("GET /api/auth/check", "POST /api/auth/logout")
        )
        capability(
            capabilities,
            id = "storage.internal",
            title = "Internal storage",
            operations = listOf(
                "GET /api/files/",
                "GET /api/files/download",
                "GET /api/files/stream",
                "POST /api/files/upload",
                "POST /api/files/mkdir",
                "PATCH /api/files/rename",
                "DELETE /api/files/item"
            )
        )
        capability(
            capabilities,
            id = "storage.saf",
            title = "SAF removable storage",
            operations = listOf(
                "GET /api/storage/volumes",
                "GET /api/storage/list",
                "GET /api/storage/download",
                "POST /api/storage/upload",
                "POST /api/storage/mkdir",
                "POST /api/storage/rename",
                "DELETE /api/storage/item"
            ),
            note = "Availability and write access depend on the granted Android SAF tree and provider."
        )
        capability(
            capabilities,
            id = "media.metadata",
            title = "Media metadata and previews",
            operations = listOf(
                "GET /api/media/metadata",
                "GET /api/media/audio-metadata",
                "GET /api/media/thumbnail"
            )
        )
        capability(
            capabilities,
            id = "media.index",
            title = "Persistent media and file index",
            operations = listOf(
                "GET /api/index/status",
                "GET /api/index/sources",
                "POST /api/index/source",
                "GET /api/index/settings",
                "POST /api/index/settings",
                "POST /api/index/retry",
                "POST /api/index/scan",
                "GET /api/index/media",
                "GET /api/index/files"
            )
        )
        capability(
            capabilities,
            id = "downloads.host",
            title = "Host-side URL downloads",
            operations = listOf(
                "GET /api/downloads",
                "POST /api/downloads",
                "POST /api/downloads/{id}/pause",
                "POST /api/downloads/{id}/resume",
                "POST /api/downloads/{id}/cancel",
                "DELETE /api/downloads/{id}"
            )
        )
        capability(
            capabilities,
            id = "ai.models",
            title = "Host-managed GGUF models",
            operations = listOf(
                "GET /api/ai/models",
                "POST /api/ai/models/import",
                "GET /api/ai/models/download?filename={filename}",
                "POST /api/ai/models/download",
                "GET /api/ai/runtime",
                "PUT /api/ai/runtime/settings",
                "POST /api/ai/runtime/load",
                "POST /api/ai/runtime/unload",
                "GET /v1/models",
                "POST /v1/chat/completions"
            ),
            note = "OpenAI-compatible model discovery and text chat use the loaded Host model. Authenticate with the Host password as a Bearer token or the existing HTTP Basic credentials. Streaming and non-streaming text completions are supported."
        )
        capability(
            capabilities,
            id = "mcp.gateway",
            title = "Internal MCP gateway",
            operations = listOf("MethodChannel pocketlink/saf: mcpRequest", "POST /mcp"),
            note = "Authenticated Streamable HTTP JSON-RPC endpoint with scoped bearer clients, approval-gated mutations, and secure outbound tunnel support. The Flutter MethodChannel remains available for in-process Host access."
        )
        capability(
            capabilities,
            id = "discover.music",
            title = "YouTube Music discovery and stream resolution",
            operations = listOf(
                "GET /api/discover/home",
                "GET /api/discover/home/more",
                "GET /api/discover/search",
                "GET /api/discover/moods",
                "GET /api/discover/moods/browse",
                "GET /api/discover/radio",
                "GET /api/discover/resolve",
                "GET /api/discover/stream",
                "GET /api/discover/lyrics"
            ),
            note = "Uses the native bounded NewPipe and alternate player resolvers. Stream URLs are temporary and browser codec support remains client-dependent."
        )
        capability(
            capabilities,
            id = "hosting.apps",
            title = "Application registry",
            operations = listOf(
                "GET /api/hosting/terminal/capabilities",
                "POST /api/hosting/apps/{id}/terminal",
                "GET /api/hosting/runtimes",
                "GET /api/hosting/apps",
                "POST /api/hosting/apps",
                "GET /api/hosting/apps/{id}",
                "DELETE /api/hosting/apps/{id}",
                "POST /api/hosting/apps/{id}/deployments",
                "POST /api/hosting/apps/{id}/deployments/github",
                "GET /api/hosting/apps/{id}/deployments",
                "POST /api/hosting/apps/{id}/rollback",
                "GET /api/hosting/apps/{id}/secrets",
                "POST /api/hosting/apps/{id}/secrets",
                "DELETE /api/hosting/apps/{id}/secrets/{key}",
                "GET|HEAD /api/hosting/apps/{id}/site/{path}"
            ),
            note = "GET /api/hosting/runtimes reports platform-specific runtime availability. This Android Host supports authenticated static ZIP and public GitHub source-archive deployments, encrypted per-app environment secrets, a restricted per-app workspace console, and authenticated static asset serving. Dynamic Node.js, Python, Go and PHP runtimes are explicitly unavailable: staged archives are not executable Android runtimes. The workspace console performs bounded filesystem operations only; it does not execute shell commands or uploaded code. Build pipelines, custom domains, HTTPS and public ingress are not available on this Android Host."
        )
        capability(
            capabilities,
            id = "host.settings",
            title = "Remote Host service settings",
            operations = listOf(
                "GET|POST /api/network-sharing/webdav",
                "GET|POST /api/network-sharing/dlna",
                "GET|POST /api/network-sharing/transcoding",
                "GET|POST /api/index/settings",
                "GET /api/remote/cloudflare",
                "POST /api/remote/cloudflare/config",
                "POST /api/remote/cloudflare/start",
                "POST /api/remote/cloudflare/stop",
                "GET|POST /api/remote/mcp",
                "DELETE /api/remote/mcp/clients",
                "DELETE /api/remote/mcp/approvals",
                "GET|DELETE /api/diagnostics",
                "POST /api/diagnostics/browser",
                "GET /api/system/telemetry"
            ),
            note = "Remote controls are limited to settings explicitly exposed by the Host API. Android runtime permissions, SAF grants, MCP client pairing and sensitive approvals, and OS-level controls require Host-device interaction. Cloudflare tunnel configuration and lifecycle are remotely manageable through authenticated endpoints."
        )
        capability(
            capabilities,
            id = "system.telemetry",
            title = "Host telemetry",
            operations = listOf("GET /api/system/telemetry")
        )
        capability(
            capabilities,
            id = "diagnostics.browser",
            title = "Allow-listed browser diagnostics",
            operations = listOf("POST /api/diagnostics/browser")
        )

        return JSONObject()
            .put("schema_version", SCHEMA_VERSION)
            .put("api_base_path", "/api")
            .put("openai_compatible_api_base_path", "/v1")
            .put("api_versioning", "legacy-unversioned")
            .put("capabilities", capabilities)
    }

    private fun capability(
        target: JSONArray,
        id: String,
        title: String,
        operations: List<String>,
        note: String? = null
    ) {
        val item = JSONObject()
            .put("id", id)
            .put("title", title)
            .put("available", true)
            .put("operations", JSONArray(operations))
        if (note != null) item.put("note", note)
        target.put(item)
    }
}
