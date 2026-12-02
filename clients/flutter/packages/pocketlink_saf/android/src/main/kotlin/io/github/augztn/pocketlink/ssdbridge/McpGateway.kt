package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject

/** Shared, transport-independent MCP tool registry and JSON-RPC dispatcher. */
internal class McpGateway(private val tools: List<Tool>) {
    internal data class Tool(
        val name: String,
        val description: String,
        val inputSchema: JSONObject = JSONObject()
            .put("type", "object")
            .put("properties", JSONObject())
            .put("additionalProperties", false),
        val readOnly: Boolean = true,
        val handler: (JSONObject) -> JSONObject
    )

    private val toolsByName = tools.associateBy { it.name }

    init {
        require(tools.size == toolsByName.size) { "MCP tool names must be unique" }
        require(tools.all { it.name.matches(Regex("[a-z][a-z0-9_]{1,63}")) }) {
            "MCP tool names must be lowercase snake_case"
        }
        require(tools.all { it.readOnly }) {
            "Only read-only tools may be registered without an approval coordinator"
        }
    }

    fun handle(request: JSONObject): JSONObject? {
        if (request.optString("jsonrpc") != "2.0" || !request.has("method") ||
            request.opt("method") !is String) {
            return errorResponse(request.opt("id"), -32600, "Invalid Request")
        }
        val id = request.opt("id")
        val hasId = request.has("id") && id != JSONObject.NULL
        val method = request.optString("method")
        if (method.isBlank()) return errorResponse(if (hasId) id else JSONObject.NULL, -32600, "Invalid Request")
        val params = request.optJSONObject("params") ?: JSONObject()

        if (method == "notifications/initialized" || method.startsWith("notifications/")) return null

        return when (method) {
            "initialize" -> success(id, JSONObject()
                .put("protocolVersion", PROTOCOL_VERSION)
                .put("capabilities", JSONObject().put("tools", JSONObject().put("listChanged", false)))
                .put("serverInfo", JSONObject()
                    .put("name", "pocketlink-mcp")
                    .put("title", "PocketLink MCP Gateway")
                    .put("version", SERVER_VERSION)))
            "ping" -> success(id, JSONObject())
            "tools/list" -> success(id, JSONObject().put("tools", toolDefinitions()))
            "tools/call" -> callTool(id, params)
            else -> errorResponse(if (hasId) id else JSONObject.NULL, -32601, "Method not found")
        }
    }

    private fun callTool(id: Any?, params: JSONObject): JSONObject {
        val name = params.optString("name")
        val tool = toolsByName[name]
            ?: return errorResponse(id ?: JSONObject.NULL, -32602, "Unknown tool")
        if (params.has("arguments") && params.opt("arguments") !is JSONObject) {
            return errorResponse(id ?: JSONObject.NULL, -32602, "Tool arguments must be an object")
        }
        val arguments = params.optJSONObject("arguments") ?: JSONObject()
        if (arguments.length() != 0) {
            return errorResponse(id ?: JSONObject.NULL, -32602, "This read-only tool does not accept arguments")
        }
        return try {
            val result = tool.handler(arguments)
            success(id, JSONObject()
                .put("content", JSONArray().put(JSONObject().put("type", "text").put("text", result.toString())))
                .put("structuredContent", result)
                .put("isError", false))
        } catch (error: IllegalArgumentException) {
            errorResponse(id ?: JSONObject.NULL, -32602, error.message ?: "Invalid tool arguments")
        } catch (_: SecurityException) {
            toolFailure(id, "Permission denied")
        } catch (_: Exception) {
            toolFailure(id, "Tool execution failed")
        }
    }

    private fun toolFailure(id: Any?, message: String) =
        success(id, JSONObject()
            .put("content", JSONArray().put(JSONObject().put("type", "text").put("text", message)))
            .put("isError", true))

    private fun toolDefinitions(): JSONArray = JSONArray().also { array ->
        tools.forEach { tool ->
            array.put(JSONObject()
                .put("name", tool.name)
                .put("description", tool.description)
                .put("inputSchema", tool.inputSchema)
                .put("annotations", JSONObject()
                    .put("readOnlyHint", true)
                    .put("destructiveHint", false)
                    .put("idempotentHint", true)
                    .put("openWorldHint", false)))
        }
    }

    private fun success(id: Any?, result: JSONObject) =
        JSONObject().put("jsonrpc", "2.0").put("id", id ?: JSONObject.NULL).put("result", result)

    private fun errorResponse(id: Any?, code: Int, message: String) =
        JSONObject().put("jsonrpc", "2.0").put("id", id ?: JSONObject.NULL)
            .put("error", JSONObject().put("code", code).put("message", message))

    companion object {
        const val PROTOCOL_VERSION = "2025-03-26"
        const val SERVER_VERSION = "0.1.0"
    }
}
