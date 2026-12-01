// SPDX-License-Identifier: GPL-3.0-only
package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudflareTunnelProtocolTest {
    @Test
    fun normalizesOnlyPublicHttpsWorkerOrigins() {
        assertEquals(
            "https://pocketlink.example.workers.dev",
            CloudflareTunnelProtocol.normalizeWorkerUrl("pocketlink.example.workers.dev/")
        )
        assertEquals(
            "https://files.example.com",
            CloudflareTunnelProtocol.normalizeWorkerUrl("https://files.example.com")
        )
        assertTrue(runCatching {
            CloudflareTunnelProtocol.normalizeWorkerUrl("http://files.example.com")
        }.isFailure)
        assertTrue(runCatching {
            CloudflareTunnelProtocol.normalizeWorkerUrl("https://user:pass@files.example.com")
        }.isFailure)
        assertTrue(runCatching {
            CloudflareTunnelProtocol.normalizeWorkerUrl("https://files.example.com/relay")
        }.isFailure)
        assertTrue(runCatching {
            CloudflareTunnelProtocol.normalizeWorkerUrl("https://files.example.com?token=x")
        }.isFailure)
        assertTrue(runCatching {
            CloudflareTunnelProtocol.normalizeWorkerUrl("https://localhost")
        }.isFailure)
    }

    @Test
    fun validatesLocalOnlyRequestPaths() {
        assertEquals("/api/auth/check?probe=1", CloudflareTunnelProtocol.validatePath("/api/auth/check?probe=1"))
        listOf("//evil.example/path", "https://evil.example", "/a\\b", "/a\r\nb", "/a\u0000b")
            .forEach { path ->
                assertTrue("Expected rejection for path: $path", runCatching {
                    CloudflareTunnelProtocol.validatePath(path)
                }.isFailure)
            }
        assertTrue(runCatching {
            CloudflareTunnelProtocol.validatePath("/" + "a".repeat(8192))
        }.isFailure)
    }

    @Test
    fun stripsTransportAndClientAddressHeadersButKeepsAuthAndRange() {
        assertTrue(CloudflareTunnelProtocol.isHopByHopHeader("Connection"))
        assertTrue(CloudflareTunnelProtocol.isHopByHopHeader("X-Forwarded-For"))
        assertTrue(CloudflareTunnelProtocol.isHopByHopHeader("Content-Length"))
        assertTrue(CloudflareTunnelProtocol.isHopByHopHeader("X-PocketLink-Tunnel-Key"))
        assertFalse(CloudflareTunnelProtocol.isHopByHopHeader("Authorization"))
        assertFalse(CloudflareTunnelProtocol.isHopByHopHeader("Range"))
    }
}
