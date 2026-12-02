package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeModuleRegistryTest {
    @Test
    fun manifestListsBuiltInModulesAndPreservesCoreServiceControls() {
        val manifest = NativeModuleRegistry.manifest(
            hostRunning = true,
            mediaIndexState = "scanning",
            automaticScanningEnabled = false,
            downloadServiceRunning = true
        )
        val modules = manifest.getJSONArray("modules")
        val byId = (0 until modules.length()).associate {
            val module = modules.getJSONObject(it)
            module.getString("id") to module
        }

        assertEquals(1, manifest.getInt("schema_version"))
        assertTrue(byId.keys.containsAll(
            listOf(
                "storage.internal",
                "storage.saf",
                "media.index",
                "downloads.host",
                "system.telemetry",
                "web.ui",
                "diagnostics"
            )
        ))
        assertEquals("scanning", byId.getValue("media.index").getString("state"))
        assertFalse(
            byId.getValue("media.index").getJSONObject("settings")
                .getBoolean("automatic_scanning")
        )
        assertEquals("running", byId.getValue("downloads.host").getString("state"))
        assertEquals("core", byId.getValue("downloads.host").getString("management"))
        assertTrue(byId.values.all { it.getBoolean("installed") })
    }

    @Test
    fun manifestReportsStoppedHostWithoutPretendingCoreModulesAreRunning() {
        val manifest = NativeModuleRegistry.manifest(
            hostRunning = false,
            mediaIndexState = "idle",
            automaticScanningEnabled = false,
            downloadServiceRunning = false
        )
        val modules = manifest.getJSONArray("modules")
        val internal = (0 until modules.length())
            .map { modules.getJSONObject(it) }
            .single { it.getString("id") == "storage.internal" }
        val downloads = (0 until modules.length())
            .map { modules.getJSONObject(it) }
            .single { it.getString("id") == "downloads.host" }

        assertEquals("stopped", internal.getString("state"))
        assertEquals("stopped", downloads.getString("state"))
        assertFalse(downloads.getBoolean("enabled"))
    }
}
