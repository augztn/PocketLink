package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpHttpEndpointTest {
    private class MemoryPersistence : McpClientIdentityStore.Persistence {
        var value: String? = null
        override fun read(): String? = value
        override fun write(value: String) { this.value = value }
    }

    private fun endpoint(
        scopes: Set<String> = setOf("read"),
        dispatch: (JSONObject, McpBearerAuthenticator.Principal) -> JSONObject? =
            { request, _ -> JSONObject().put("method", request.optString("method")) }
    ): Pair<McpHttpEndpoint, String> {
        val identities = McpClientIdentityStore(MemoryPersistence())
        val paired = identities.pair("MCP test client", scopes, approvedOnDevice = true)!!
        return McpHttpEndpoint(McpBearerAuthenticator(identities), dispatch) to
            "Bearer ${paired.bearerToken}"
    }

    @Test fun rejectsMissingOrInvalidBearerCredentials() {
        val (endpoint, _) = endpoint()
        assertEquals(401, endpoint.handle(null, "{}").statusCode)
        assertEquals(401, endpoint.handle("Bearer invalid", "{}").statusCode)
    }

    @Test fun requiresReadScopeBeforeDispatch() {
        var dispatched = false
        val (endpoint, token) = endpoint(setOf("sensitive")) { _, _ ->
            dispatched = true
            JSONObject()
        }
        assertEquals(403, endpoint.handle(token, "{}").statusCode)
        assertFalse(dispatched)
    }

    @Test fun authenticatedReadClientCanDispatchMcpRequests() {
        var principalId: String? = null
        val (endpoint, token) = endpoint { request, principal ->
            principalId = principal.clientId
            JSONObject().put("method", request.getString("method"))
        }
        val response = endpoint.handle(
            token,
            JSONObject().put("jsonrpc", "2.0").put("id", 1).put("method", "tools/list").toString()
        )
        assertEquals(200, response.statusCode)
        assertEquals("tools/list", response.body?.getString("method"))
        assertNotNull(principalId)
    }

    @Test fun notificationsReturnAcceptedWithoutBody() {
        val (endpoint, token) = endpoint { _, _ -> null }
        val response = endpoint.handle(
            token,
            JSONObject().put("jsonrpc", "2.0").put("method", "notifications/initialized").toString()
        )
        assertEquals(202, response.statusCode)
        assertNull(response.body)
    }

    @Test fun rejectsMalformedAndOversizedBodies() {
        val (endpoint, token) = endpoint()
        assertEquals(400, endpoint.handle(token, "{").statusCode)
        assertEquals(400, endpoint.handle(token, " ").statusCode)
        assertEquals(413, endpoint.handle(token, " ".repeat(McpHttpEndpoint.MAX_REQUEST_CHARS + 1)).statusCode)
    }

    @Test fun rejectsUntrustedBrowserOrigins() {
        val (endpoint, token) = endpoint()
        assertEquals(403, endpoint.handle(token, "{}", originHeader = "https://attacker.example").statusCode)
        assertEquals(403, endpoint.handle(token, "{}", originHeader = "null").statusCode)
        assertEquals(200, endpoint.handle(token, "{}", originHeader = "http://localhost:8000").statusCode)
        assertEquals(200, endpoint.handle(token, "{}", originHeader = "http://[::1]").statusCode)
    }

    @Test fun rejectsUnsupportedProtocolHeader() {
        val (endpoint, token) = endpoint()
        assertEquals(400, endpoint.handle(token, "{}", protocolVersionHeader = "unsupported").statusCode)
        assertEquals(200, endpoint.handle(token, "{}", protocolVersionHeader = "2025-06-18").statusCode)
    }


    @Test fun repeatedInvalidBearerTokensTriggerPeerCooldown() {
        var now = 1_000L
        val identities = McpClientIdentityStore(MemoryPersistence())
        val paired = identities.pair("MCP test client", setOf("read"), approvedOnDevice = true)!!
        val limiter = McpAuthRateLimiter(nowMillis = { now }, maxFailures = 2, cooldownMillis = 5_000)
        val endpoint = McpHttpEndpoint(
            McpBearerAuthenticator(identities),
            { _, _ -> JSONObject() },
            limiter
        )
        assertEquals(401, endpoint.handle("Bearer wrong", "{}", remotePeer = "10.0.0.2").statusCode)
        assertEquals(401, endpoint.handle("Bearer wrong", "{}", remotePeer = "10.0.0.2").statusCode)
        val blocked = endpoint.handle("Bearer ${paired.bearerToken}", "{}", remotePeer = "10.0.0.2")
        assertEquals(429, blocked.statusCode)
        assertEquals(5L, blocked.retryAfterSeconds)
        now += 5_001
        assertEquals(200, endpoint.handle("Bearer ${paired.bearerToken}", "{}", remotePeer = "10.0.0.2").statusCode)
    }

}
