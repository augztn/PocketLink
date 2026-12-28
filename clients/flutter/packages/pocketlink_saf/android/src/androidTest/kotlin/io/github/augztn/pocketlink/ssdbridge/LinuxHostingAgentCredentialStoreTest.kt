package io.github.augztn.pocketlink.ssdbridge

import androidx.test.core.app.ApplicationProvider
import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class LinuxHostingAgentCredentialStoreTest {
    private fun store(): LinuxHostingAgentCredentialStore =
        LinuxHostingAgentCredentialStore(ApplicationProvider.getApplicationContext<Context>())

    @Test
    fun credentialsRoundTripAndDisconnectClearsThem() {
        val store = store()
        store.clear()
        val endpoint = "https://hosting.example.ts.net"
        val token = "agent-token-0123456789-abcdefghijklmnopqrstuvwxyz"
        store.save(endpoint, token)

        val restored = requireNotNull(store.read())
        assertEquals(endpoint, restored.endpoint)
        assertEquals(token, restored.token)

        store.clear()
        assertNull(store.read())
    }

    @Test
    fun rejectsInsecureRemoteEndpointsAndMalformedCredentials() {
        val store = store()
        store.clear()
        val token = "agent-token-0123456789-abcdefghijklmnopqrstuvwxyz"

        assertThrows(IllegalArgumentException::class.java) {
            store.save("http://hosting.example.com", token)
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.save("https://user:pass@hosting.example.com", token)
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.save("https://hosting.example.com/path", token)
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.save("https://hosting.example.com", "short")
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.save("https://hosting.example.com", "token-with-whitespace 12345678901234567890")
        }
    }

    @Test
    fun permitsLoopbackHttpForLocalDevelopment() {
        val store = store()
        val token = "agent-token-0123456789-abcdefghijklmnopqrstuvwxyz"
        store.save("http://127.0.0.1:8765", token)
        assertEquals("http://127.0.0.1:8765", requireNotNull(store.read()).endpoint)
        store.clear()
    }
}
