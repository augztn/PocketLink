package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class McpGatewayTest {
    private fun gateway(): McpGateway {
        val schema = JSONObject()
            .put("type", "object")
            .put("properties", JSONObject()
                .put("limit", JSONObject().put("type", "integer").put("minimum", 1).put("maximum", 20))
                .put("query", JSONObject().put("type", "string").put("minLength", 1).put("maxLength", 40)))
            .put("required", JSONArray().put("limit"))
            .put("additionalProperties", false)
        return McpGateway(listOf(
            McpGateway.Tool(
                name = "find_media",
                description = "Find indexed media.",
                inputSchema = schema
            ) { args -> JSONObject().put("limit", args.getInt("limit")) }
        ))
    }

    @Test
    fun initializeNegotiatesSupportedProtocolVersion() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 1)
            .put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", "2025-03-26")))!!

        assertEquals("2025-03-26", response.getJSONObject("result").getString("protocolVersion"))
    }

    @Test
    fun initializeFallsBackWhenClientVersionIsUnsupported() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 1)
            .put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", "unsupported")))!!

        assertEquals(McpGateway.PROTOCOL_VERSION, response.getJSONObject("result").getString("protocolVersion"))
    }

    @Test
    fun initializeRejectsNonStringProtocolVersion() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 1)
            .put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", 2025)))!!

        assertEquals(-32602, response.getJSONObject("error").getInt("code"))
    }

    @Test
    fun toolsCallValidatesRequiredTypesAndAdditionalProperties() {
        val valid = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", "call-1")
            .put("method", "tools/call")
            .put("params", JSONObject()
                .put("name", "find_media")
                .put("arguments", JSONObject().put("limit", 5))))!!

        assertFalse(valid.getJSONObject("result").getBoolean("isError"))

        val missingRequired = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 2)
            .put("method", "tools/call")
            .put("params", JSONObject().put("name", "find_media").put("arguments", JSONObject())))!!
        assertEquals(-32602, missingRequired.getJSONObject("error").getInt("code"))

        val extraProperty = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("id", 3)
            .put("method", "tools/call")
            .put("params", JSONObject().put("name", "find_media")
                .put("arguments", JSONObject().put("limit", 5).put("path", "/private"))))!!
        assertEquals(-32602, extraProperty.getJSONObject("error").getInt("code"))
    }

    @Test
    fun rejectsInvalidJsonRpcEnvelopeAndParams() {
        val invalid = gateway().handle(JSONObject().put("jsonrpc", "1.0").put("id", 1).put("method", "ping"))!!
        assertEquals(-32600, invalid.getJSONObject("error").getInt("code"))

        val invalidParams = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 2).put("method", "tools/list").put("params", "wrong"))!!
        assertEquals(-32600, invalidParams.getJSONObject("error").getInt("code"))
    }

    @Test
    fun notificationsDoNotProduceResponses() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0")
            .put("method", "notifications/initialized"))
        assertNull(response)
    }

    @Test
    fun toolsListExposesReadOnlyAnnotations() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 4).put("method", "tools/list"))!!
        val tool = response.getJSONObject("result").getJSONArray("tools").getJSONObject(0)
        assertTrue(tool.getJSONObject("annotations").getBoolean("readOnlyHint"))
        assertEquals("object", tool.getJSONObject("inputSchema").getString("type"))
    }
}
