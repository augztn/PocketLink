package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test

class McpTunnelCredentialStoreTest {
    @Test fun acceptsCurrentAndNamespacedTunnelIdentifiers() {
        assertTrue(McpTunnelCredentialStore.isValidTunnelId("tunnel_0123456789abcdef0123456789abcdef"))
        assertTrue(McpTunnelCredentialStore.isValidTunnelId("tunnel_ab12_0123456789abcdef0123456789abcdef"))
    }

    @Test fun rejectsMalformedTunnelIdentifiers() {
        assertFalse(McpTunnelCredentialStore.isValidTunnelId("https://api.openai.com/tunnel"))
        assertFalse(McpTunnelCredentialStore.isValidTunnelId("tunnel_ABCDEF0123456789ABCDEF0123456789"))
        assertFalse(McpTunnelCredentialStore.isValidTunnelId("tunnel_0123456789abcdef"))
        assertFalse(McpTunnelCredentialStore.isValidTunnelId("tunnel_abcd_0123456789abcdef0123456789abcdef_extra"))
    }

    @Test fun runtimeKeysMustBeBoundedPrintableAscii() {
        assertTrue(McpTunnelCredentialStore.isValidApiKey("sk-runtime-example-123"))
        assertFalse(McpTunnelCredentialStore.isValidApiKey(""))
        assertFalse(McpTunnelCredentialStore.isValidApiKey("contains space"))
        assertFalse(McpTunnelCredentialStore.isValidApiKey("line\nbreak"))
        assertFalse(McpTunnelCredentialStore.isValidApiKey("x".repeat(513)))
    }
}
