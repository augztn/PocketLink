package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpGatewayTest {
    private fun gateway() = McpGateway(listOf(
        McpGateway.Tool("get_device_status", "Read the current device status.", handler = { _ ->
            JSONObject().put("battery_percent", 81)
        })
    ))

    private fun schemaGateway(): McpGateway {
        val schema = JSONObject()
            .put("type", "object")
            .put("properties", JSONObject()
                .put("limit", JSONObject().put("type", "integer").put("minimum", 1).put("maximum", 20))
                .put("query", JSONObject().put("type", "string").put("minLength", 1).put("maxLength", 40)))
            .put("required", JSONArray().put("limit"))
            .put("additionalProperties", false)
        return McpGateway(listOf(
            McpGateway.Tool("find_media", "Find indexed media.", inputSchema = schema, handler = { args ->
                JSONObject().put("limit", args.getInt("limit"))
            })
        ))
    }

    @Test fun initializeReturnsSupportedProtocolAndServerInfo() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 1).put("method", "initialize"))!!
        val result = response.getJSONObject("result")
        assertEquals(McpGateway.PROTOCOL_VERSION, result.getString("protocolVersion"))
        assertEquals("pocketlink-mcp", result.getJSONObject("serverInfo").getString("name"))
    }

    @Test fun initializeNegotiatesSupportedProtocolVersion() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 1).put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", "2025-03-26")))!!
        assertEquals("2025-03-26", response.getJSONObject("result").getString("protocolVersion"))
    }

    @Test fun initializeFallsBackWhenClientVersionIsUnsupported() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 1).put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", "unsupported")))!!
        assertEquals(McpGateway.PROTOCOL_VERSION, response.getJSONObject("result").getString("protocolVersion"))
    }

    @Test fun initializeRejectsNonStringProtocolVersion() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 1).put("method", "initialize")
            .put("params", JSONObject().put("protocolVersion", 2025)))!!
        assertEquals(-32602, response.getJSONObject("error").getInt("code"))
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

    @Test fun toolsCallValidatesRequiredTypesAndAdditionalProperties() {
        val valid = schemaGateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", "call-1").put("method", "tools/call")
            .put("params", JSONObject().put("name", "find_media")
                .put("arguments", JSONObject().put("limit", 5))))!!
        assertFalse(valid.getJSONObject("result").getBoolean("isError"))

        val missingRequired = schemaGateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 2).put("method", "tools/call")
            .put("params", JSONObject().put("name", "find_media").put("arguments", JSONObject())))!!
        assertEquals(-32602, missingRequired.getJSONObject("error").getInt("code"))

        val extraProperty = schemaGateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 3).put("method", "tools/call")
            .put("params", JSONObject().put("name", "find_media")
                .put("arguments", JSONObject().put("limit", 5).put("path", "/private"))))!!
        assertEquals(-32602, extraProperty.getJSONObject("error").getInt("code"))
    }

    @Test fun rejectsUnexpectedToolArguments() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 5).put("method", "tools/call")
            .put("params", JSONObject().put("name", "get_device_status")
                .put("arguments", JSONObject().put("path", "/"))))!!
        assertEquals(-32602, response.getJSONObject("error").getInt("code"))
    }

    @Test fun rejectsInvalidJsonRpcEnvelopeAndParams() {
        val invalid = gateway().handle(JSONObject()
            .put("jsonrpc", "1.0").put("id", 6).put("method", "ping"))!!
        assertEquals(-32600, invalid.getJSONObject("error").getInt("code"))

        val invalidParams = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 7).put("method", "tools/list").put("params", "wrong"))!!
        assertEquals(-32600, invalidParams.getJSONObject("error").getInt("code"))
    }

    @Test fun toolExceptionsAreSanitized() {
        val failing = McpGateway(listOf(
            McpGateway.Tool("read_status", "Read status.", handler = { _ ->
                throw IllegalStateException("private filesystem path /data/user/0/private")
            })
        ))
        val response = failing.handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 8).put("method", "tools/call")
            .put("params", JSONObject().put("name", "read_status")))!!
        val result = response.getJSONObject("result")
        assertTrue(result.getBoolean("isError"))
        val text = result.getJSONArray("content").getJSONObject(0).getString("text")
        assertEquals("Tool execution failed", text)
        assertFalse(text.contains("/data/user/0"))
    }

    @Test fun rejectsObjectRequestIds() {
        val response = gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", JSONObject()).put("method", "ping"))!!
        assertEquals(-32600, response.getJSONObject("error").getInt("code"))
    }

    @Test fun notificationsDoNotReturnAResponse() {
        assertNull(gateway().handle(JSONObject()
            .put("jsonrpc", "2.0").put("method", "notifications/initialized")))
    }

    @Test(expected = IllegalArgumentException::class)
    fun duplicateToolNamesAreRejected() {
        val tool = McpGateway.Tool("get_status", "Read status.", handler = { _ -> JSONObject() })
        McpGateway(listOf(tool, tool))
    }

    @Test(expected = IllegalArgumentException::class)
    fun writeToolsCannotBeRegisteredWithoutApprovalCoordinator() {
        McpGateway(listOf(McpGateway.Tool(
            name = "delete_file", description = "Delete a file.", readOnly = false,
            handler = { _ -> JSONObject() }
        )))
    }

    @Test fun toolCallsEmitPrivacySafeAuditMetadata() {
        val events = mutableListOf<McpGateway.AuditEvent>()
        val audited = McpGateway(
            listOf(McpGateway.Tool(
                name = "read_status",
                description = "Read status.",
                handler = { _ -> JSONObject().put("ok", true) }
            )),
            audit = events::add
        )
        val response = audited.handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 9).put("method", "tools/call")
            .put("params", JSONObject().put("name", "read_status")))!!

        assertFalse(response.getJSONObject("result").getBoolean("isError"))
        assertEquals(1, events.size)
        assertEquals("read_status", events.single().toolName)
        assertEquals(McpGateway.Risk.READ_ONLY, events.single().risk)
        assertEquals("succeeded", events.single().outcome)
        assertFalse(events.single().clientAuthenticated)
    }

    @Test fun auditCallbackFailureDoesNotInterruptToolExecution() {
        val audited = McpGateway(
            listOf(McpGateway.Tool(
                name = "read_status",
                description = "Read status.",
                handler = { _ -> JSONObject().put("ok", true) }
            )),
            audit = { throw IllegalStateException("diagnostics unavailable") }
        )
        val response = audited.handle(JSONObject()
            .put("jsonrpc", "2.0").put("id", 10).put("method", "tools/call")
            .put("params", JSONObject().put("name", "read_status")))!!
        assertFalse(response.getJSONObject("result").getBoolean("isError"))
    }


    @Test fun secureTunnelIdentityIsMarkedAuthenticatedInAudit() {
        val events = mutableListOf<McpGateway.AuditEvent>()
        val gateway = McpGateway(
            listOf(McpGateway.Tool(
                name = "read_status",
                description = "Read status.",
                handler = { _ -> JSONObject().put("ok", true) }
            )),
            audit = events::add
        )
        gateway.handle(
            JSONObject().put("jsonrpc", "2.0").put("id", 11).put("method", "tools/call")
                .put("params", JSONObject().put("name", "read_status")),
            authenticatedClientId = "openai-secure-tunnel",
            authenticatedScopes = setOf("read")
        )
        assertTrue(events.single().clientAuthenticated)
        assertEquals("succeeded", events.single().outcome)
    }


    @Test(expected = IllegalArgumentException::class)
    fun sensitiveToolCannotRequireOnlyReadScope() {
        McpGateway(listOf(McpGateway.Tool(
            name = "export_file",
            description = "Export a file.",
            readOnly = false,
            risk = McpGateway.Risk.SENSITIVE,
            requiredScope = "read",
            handler = { _ -> JSONObject() }
        )), approvals = McpApprovalCoordinator())
    }

    @Test(expected = IllegalArgumentException::class)
    fun destructiveToolCannotRequireOnlySensitiveScope() {
        McpGateway(listOf(McpGateway.Tool(
            name = "delete_file",
            description = "Delete a file.",
            readOnly = false,
            risk = McpGateway.Risk.DESTRUCTIVE,
            requiredScope = "sensitive",
            handler = { _ -> JSONObject() }
        )), approvals = McpApprovalCoordinator())
    }

}
