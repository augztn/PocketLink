package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeCapabilitiesTest {
    @Test
    fun manifestDescribesOnlyImplementedApiGroups() {
        val manifest = NativeCapabilities.manifest()
        val capabilities = manifest.getJSONArray("capabilities")
        val ids = (0 until capabilities.length()).map {
            capabilities.getJSONObject(it).getString("id")
        }

        assertEquals(1, manifest.getInt("schema_version"))
        assertEquals("/api", manifest.getString("api_base_path"))
        assertEquals("/v1", manifest.getString("openai_compatible_api_base_path"))
        assertEquals("legacy-unversioned", manifest.getString("api_versioning"))
        assertEquals(
            listOf(
                "auth.check",
                "storage.internal",
                "storage.saf",
                "media.metadata",
                "media.index",
                "downloads.host",
                "ai.models",
                "mcp.gateway",
                "discover.music",
                "hosting.apps",
                "host.settings",
                "system.telemetry",
                "diagnostics.browser"
            ),
            ids
        )
        assertTrue((0 until capabilities.length()).all {
            val capability = capabilities.getJSONObject(it)
            capability.getBoolean("available") &&
                capability.getJSONArray("operations").length() > 0
        })
    }

    @Test
    fun manifestAdvertisesRemoteHostSettingsAndLocalOnlyBoundaries() {
        val capabilities = NativeCapabilities.manifest().getJSONArray("capabilities")
        val hostSettings = (0 until capabilities.length())
            .map { capabilities.getJSONObject(it) }
            .single { it.getString("id") == "host.settings" }
        val operations = hostSettings.getJSONArray("operations").toString()

        assertTrue(operations.contains("/api/network-sharing/webdav"))
        assertTrue(operations.contains("/api/network-sharing/dlna"))
        assertTrue(operations.contains("/api/network-sharing/transcoding"))
        assertTrue(operations.contains("/api/index/settings"))
        assertTrue(operations.contains("/api/remote/cloudflare"))
        assertTrue(operations.contains("/api/remote/cloudflare/config"))
        assertTrue(operations.contains("/api/remote/mcp"))
        assertTrue(operations.contains("/api/remote/mcp/clients"))
        assertTrue(operations.contains("/api/remote/mcp/approvals"))
        assertTrue(operations.contains("/api/diagnostics"))
        assertTrue(hostSettings.getString("note").contains("Host-device interaction"))
    }

    @Test
    fun manifestAdvertisesHostLocalAiChatEndpoints() {
        val capabilities = NativeCapabilities.manifest().getJSONArray("capabilities")
        val ai = (0 until capabilities.length())
            .map { capabilities.getJSONObject(it) }
            .single { it.getString("id") == "ai.models" }
        val operations = ai.getJSONArray("operations").toString()

        assertTrue(operations.contains("GET /v1/models"))
        assertTrue(operations.contains("POST /v1/chat/completions"))
        assertTrue(operations.contains("GET /api/ai/runtime"))
        assertTrue(operations.contains("PUT /api/ai/runtime/settings"))
        assertTrue(operations.contains("POST /api/ai/runtime/load"))
        assertTrue(operations.contains("POST /api/ai/runtime/unload"))
    }

    @Test
    fun manifestDocumentsSafProviderAvailabilityConstraint() {
        val capabilities = NativeCapabilities.manifest().getJSONArray("capabilities")
        val saf = (0 until capabilities.length())
            .map { capabilities.getJSONObject(it) }
            .single { it.getString("id") == "storage.saf" }

        assertTrue(saf.getString("note").contains("SAF"))
        assertTrue(saf.getJSONArray("operations").toString().contains("/api/storage/volumes"))
    }
}
