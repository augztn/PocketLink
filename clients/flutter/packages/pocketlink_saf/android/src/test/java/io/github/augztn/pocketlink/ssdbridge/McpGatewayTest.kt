package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpGatewayTest {
    private fun gateway() = McpGateway(listOf(
        McpGateway.Tool("get_device_status", "Read the current device status.") {
            JSONObject().put("battery_percent", 81)
        }
    ))

    @Test fun initializeReturnsSupportedProtocolAndServerInfo() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 1).put("method", "initialize"))!!
        val result = response.getJSONObject("result")
        assertEquals(McpGateway.PROTOCOL_VERSION, result.getString("protocolVersion"))
        assertEquals("pocketlink-mcp", result.getJSONObject("serverInfo").getString("name"))
    }

    @Test fun toolsListExposesOnlyRegisteredReadOnlyTools() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 2).put("method", "tools/list"))!!
        val tools = response.getJSONObject("result").getJSONArray("tools")
        assertEquals(1, tools.length())
        assertEquals("get_device_status", tools.getJSONObject(0).getString("name"))
        assertTrue(tools.getJSONObject(0).getJSONObject("annotations").getBoolean("readOnlyHint"))
    }

    @Test fun toolCallReturnsStructuredResult() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 3).put("method", "tools/call")
            .put("params", JSONObject().put("name", "get_device_status")))!!
        assertEquals(81, response.getJSONObject("result")
            .getJSONObject("structuredContent").getInt("battery_percent"))
    }

    @Test fun unknownToolReturnsInvalidParamsError() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 4).put("method", "tools/call")
            .put("params", JSONObject().put("name", "run_shell")))!!
        assertEquals(-32602, response.getJSONObject("error").getInt("code"))
    }

    @Test fun rejectsUnexpectedToolArguments() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 5).put("method", "tools/call")
            .put("params", JSONObject()
                .put("name", "get_device_status")
                .put("arguments", JSONObject().put("path", "/"))))!!
        assertEquals(-32602, response.getJSONObject("error").getInt("code"))
    }

    @Test fun rejectsInvalidJsonRpcVersion() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "1.0").put("id", 6).put("method", "ping"))!!
        assertEquals(-32600, response.getJSONObject("error").getInt("code"))
    }

    @Test fun notificationsDoNotReturnAResponse() {
        assertNull(gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("method", "notifications/initialized")))
    }

    @Test(expected = IllegalArgumentException::class)
    fun duplicateToolNamesAreRejected() {
        val tool = McpGateway.Tool("get_status", "Read status.") { JSONObject() }
        McpGateway(listOf(tool, tool))
    }

    @Test(expected = IllegalArgumentException::class)
    fun writeToolsCannotBeRegisteredWithoutApprovalCoordinator() {
        McpGateway(listOf(McpGateway.Tool(
            name = "delete_file", description = "Delete a file.", readOnly = false
        ) { JSONObject() }))
    }
}
