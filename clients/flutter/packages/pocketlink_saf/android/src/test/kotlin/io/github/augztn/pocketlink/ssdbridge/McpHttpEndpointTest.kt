package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class McpHttpEndpointTest {
    private class MemoryPersistence : McpClientIdentityStore.Persistence {
        private var value: String? = null
        override fun read(): String? = value
        override fun write(value: String) { this.value = value }
    }

    private fun store() = McpClientIdentityStore(
        persistence = MemoryPersistence(),
        randomBytes = { size -> ByteArray(size) { (it + 1).toByte() } },
        nowMillis = { 1_700_000_000_000L }
    )

    private fun request() = """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"""

    @Test
    fun acceptsPairedReadClientAndDispatchesRequest() {
        val identities = store()
        val paired = identities.pair("Claude Desktop", setOf("read"), approvedOnDevice = true)!!
        var dispatched: JSONObject? = null
        val endpoint = McpHttpEndpoint(
            authenticator = McpBearerAuthenticator(identities),
            dispatch = { body, principal ->
                assertEquals(paired.client.id, principal.clientId)
                assertEquals(setOf("read"), principal.scopes)
                dispatched = body
                JSONObject().put("jsonrpc", "2.0").put("id", 1).put("result", JSONObject())
            }
        )

        val result = endpoint.handle(
            authorizationHeader = "Bearer ${paired.bearerToken}",
            rawBody = request(),
            protocolVersionHeader = "2025-06-18",
            remotePeer = "100.64.0.2"
        )

        assertEquals(200, result.statusCode)
        assertNotNull(dispatched)
        assertNotNull(result.body)
    }

    @Test
    fun rejectsMissingOrInvalidBearerCredentialsBeforeDispatch() {
        val identities = store()
        identities.pair("Claude Desktop", setOf("read"), approvedOnDevice = true)
        var dispatchCount = 0
        val endpoint = McpHttpEndpoint(McpBearerAuthenticator(identities), { _, _ ->
            dispatchCount += 1
            JSONObject()
        })

        assertEquals(401, endpoint.handle(null, request(), remotePeer = "peer-a").statusCode)
        assertEquals(401, endpoint.handle("Bearer invalid", request(), remotePeer = "peer-b").statusCode)
        assertEquals(0, dispatchCount)
    }

    @Test
    fun rejectsClientsWithoutReadScope() {
        val identities = store()
        val paired = identities.pair("Restricted client", setOf("sensitive"), approvedOnDevice = true)!!
        val endpoint = McpHttpEndpoint(McpBearerAuthenticator(identities), { _, _ -> JSONObject() })

        assertEquals(
            403,
            endpoint.handle("Bearer ${paired.bearerToken}", request(), remotePeer = "peer").statusCode
        )
    }

    @Test
    fun rejectsUntrustedOriginsAndUnsupportedProtocolVersions() {
        val identities = store()
        val paired = identities.pair("Claude Desktop", setOf("read"), approvedOnDevice = true)!!
        val endpoint = McpHttpEndpoint(McpBearerAuthenticator(identities), { _, _ -> JSONObject() })
        val authorization = "Bearer ${paired.bearerToken}"

        assertEquals(403, endpoint.handle(authorization, request(), originHeader = "https://claude.ai").statusCode)
        assertEquals(403, endpoint.handle(authorization, request(), originHeader = "null").statusCode)
        assertEquals(400, endpoint.handle(authorization, request(), protocolVersionHeader = "2099-01-01").statusCode)
        assertEquals(200, endpoint.handle(authorization, request(), protocolVersionHeader = "2025-06-18").statusCode)
        assertTrue(McpHttpEndpoint.originAllowed(null))
        assertTrue(McpHttpEndpoint.originAllowed("http://localhost"))
        assertTrue(McpHttpEndpoint.originAllowed("http://127.0.0.1"))
        assertTrue(McpHttpEndpoint.originAllowed("http://[::1]"))
    }

    @Test
    fun rejectsMissingBlankMalformedAndOversizedBodies() {
        val identities = store()
        val paired = identities.pair("Claude Desktop", setOf("read"), approvedOnDevice = true)!!
        val endpoint = McpHttpEndpoint(McpBearerAuthenticator(identities), { _, _ -> JSONObject() })
        val authorization = "Bearer ${paired.bearerToken}"

        assertEquals(400, endpoint.handle(authorization, null).statusCode)
        assertEquals(400, endpoint.handle(authorization, " ").statusCode)
        assertEquals(400, endpoint.handle(authorization, "not-json").statusCode)
        assertEquals(413, endpoint.handle(authorization, " ".repeat(McpHttpEndpoint.MAX_REQUEST_BYTES + 1)).statusCode)
        assertNull(endpoint.handle(authorization, request()).body?.optString("error"))
    }

    @Test
    fun rateLimitsRepeatedInvalidCredentialsPerPeer() {
        val identities = store()
        identities.pair("Claude Desktop", setOf("read"), approvedOnDevice = true)
        var now = 10_000L
        val limiter = McpAuthRateLimiter(nowMillis = { now }, maxFailures = 2, cooldownMillis = 5_000L)
        val endpoint = McpHttpEndpoint(McpBearerAuthenticator(identities), { _, _ -> JSONObject() }, limiter)

        assertEquals(401, endpoint.handle("Bearer invalid", request(), remotePeer = "peer").statusCode)
        assertEquals(401, endpoint.handle("Bearer invalid", request(), remotePeer = "peer").statusCode)
        val blocked = endpoint.handle("Bearer invalid", request(), remotePeer = "peer")
        assertEquals(429, blocked.statusCode)
        assertEquals(5L, blocked.retryAfterSeconds)
        now += 5_001L
        assertEquals(401, endpoint.handle("Bearer invalid", request(), remotePeer = "peer").statusCode)
    }
}
