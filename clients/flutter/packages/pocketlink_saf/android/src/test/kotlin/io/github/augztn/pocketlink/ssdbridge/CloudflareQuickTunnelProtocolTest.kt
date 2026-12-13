// SPDX-License-Identifier: GPL-3.0-only
package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudflareQuickTunnelProtocolTest {
    @Test
    fun extractsOnlyCloudflareQuickTunnelHostnames() {
        assertEquals(
            "https://quiet-marble-otter.trycloudflare.com",
            CloudflareQuickTunnelProtocol.extractUrl(
                "INF Registered tunnel connection. Visit https://quiet-marble-otter.trycloudflare.com"
            )
        )
        assertEquals(
            null,
            CloudflareQuickTunnelProtocol.extractUrl("https://files.example.com is not a Quick Tunnel")
        )
        assertEquals(
            null,
            CloudflareQuickTunnelProtocol.extractUrl("https://trycloudflare.com")
        )
        assertEquals(
            null,
            CloudflareQuickTunnelProtocol.extractUrl("https://quiet-marble.trycloudflare.com.evil.example")
        )
    }

    @Test
    fun requiresTheExpectedPublicPocketLinkHealthIdentity() {
        assertTrue(
            CloudflareQuickTunnelProtocol.isHealthy(
                200,
                """{"status":"ok","service":"pocketlink-native"}"""
            )
        )
        assertFalse(
            CloudflareQuickTunnelProtocol.isHealthy(
                200,
                """{"status":"ok","service":"another-service"}"""
            )
        )
        assertFalse(
            CloudflareQuickTunnelProtocol.isHealthy(
                503,
                """{"status":"ok","service":"pocketlink-native"}"""
            )
        )
        assertFalse(CloudflareQuickTunnelProtocol.isHealthy(200, "not-json"))
    }
    @Test
    fun selectsOnlyAnAbiWithABundledQuickTunnelRuntime() {
        assertEquals(
            "arm64-v8a",
            CloudflareQuickTunnelRuntime.selectAbi("arm64-v8a", arrayOf("arm64-v8a", "x86_64"))
        )
        assertEquals(
            "x86_64",
            CloudflareQuickTunnelRuntime.selectAbi("x86_64", arrayOf("x86_64", "x86"))
        )
        assertEquals(
            "x86",
            CloudflareQuickTunnelRuntime.selectAbi("x86", arrayOf("x86"))
        )
        assertEquals(
            null,
            CloudflareQuickTunnelRuntime.selectAbi("armeabi-v7a", arrayOf("armeabi-v7a", "x86_64"))
        )
    }

    @Test
    fun fallsBackToFirstSupportedDeviceAbiOnlyWhenPackageAbiIsUnknown() {
        assertEquals(
            "x86_64",
            CloudflareQuickTunnelRuntime.selectAbi(null, arrayOf("x86_64", "x86"))
        )
        assertEquals(
            null,
            CloudflareQuickTunnelRuntime.selectAbi(null, arrayOf("armeabi-v7a", "riscv64"))
        )
    }

}
