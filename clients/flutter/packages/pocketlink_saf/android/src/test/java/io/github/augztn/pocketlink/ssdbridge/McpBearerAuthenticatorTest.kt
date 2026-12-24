package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test

class McpBearerAuthenticatorTest {
    private class MemoryPersistence : McpClientIdentityStore.Persistence {
        var value: String? = null
        override fun read(): String? = value
        override fun write(value: String) { this.value = value }
    }

    @Test fun resolvesBearerToPrincipalWithoutReturningCredential() {
        val identities = McpClientIdentityStore(MemoryPersistence())
        val paired = identities.pair("ChatGPT", setOf("read", "sensitive"), true)!!
        val authenticator = McpBearerAuthenticator(identities)

        val principal = authenticator.authenticate("Bearer ${paired.bearerToken}")!!

        assertEquals(paired.client.id, principal.clientId)
        assertEquals("ChatGPT", principal.label)
        assertEquals(setOf("read", "sensitive"), principal.scopes)
    }

    @Test fun rejectsMissingMalformedAndUnknownCredentials() {
        val identities = McpClientIdentityStore(MemoryPersistence())
        val authenticator = McpBearerAuthenticator(identities)

        assertNull(authenticator.authenticate(null))
        assertNull(authenticator.authenticate(""))
        assertNull(authenticator.authenticate("Basic abc"))
        assertNull(authenticator.authenticate("Bearer "))
        assertNull(authenticator.authenticate("Bearer token with-spaces"))
        assertNull(authenticator.authenticate("Bearer ${"x".repeat(200)}"))
        assertNull(authenticator.authenticate("Bearer plmcp_unknown"))
    }

    @Test fun revokedAndRotatedCredentialsStopAuthenticating() {
        val identities = McpClientIdentityStore(MemoryPersistence())
        val paired = identities.pair("Desktop", setOf("read"), true)!!
        val authenticator = McpBearerAuthenticator(identities)

        val rotated = identities.rotate(paired.client.id, true)!!
        assertNull(authenticator.authenticate("Bearer ${paired.bearerToken}"))
        assertNotNull(authenticator.authenticate("Bearer $rotated"))
        identities.revoke(paired.client.id)
        assertNull(authenticator.authenticate("Bearer $rotated"))
    }

    @Test fun bearerSchemeIsCaseInsensitiveButWhitespaceIsNotNormalized() {
        val identities = McpClientIdentityStore(MemoryPersistence())
        val paired = identities.pair("Client", setOf("read"), true)!!
        val authenticator = McpBearerAuthenticator(identities)

        assertNotNull(authenticator.authenticate("bEaReR ${paired.bearerToken}"))
        assertNull(authenticator.authenticate(" Bearer ${paired.bearerToken}"))
        assertNull(authenticator.authenticate("Bearer  ${paired.bearerToken}"))
    }
}
