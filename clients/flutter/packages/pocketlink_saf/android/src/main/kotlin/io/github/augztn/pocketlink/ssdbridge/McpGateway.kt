package io.github.augztn.pocketlink.ssdbridge

import com.google.re2j.Pattern
import org.json.JSONArray
import org.json.JSONObject

/** Shared, transport-independent MCP tool registry and JSON-RPC dispatcher. */
internal class McpGateway(
    private val tools: List<Tool>,
    private val approvals: McpApprovalCoordinator? = null,
    private val audit: (AuditEvent) -> Unit = {}
) {
    internal enum class Risk { READ_ONLY, SENSITIVE, DESTRUCTIVE }

    internal data class AuditEvent(
        val toolName: String?,
        val risk: Risk?,
        val clientAuthenticated: Boolean,
        val outcome: String
    )

    internal data class Tool(
        val name: String,
        val description: String,
        val inputSchema: JSONObject = JSONObject()
            .put("type", "object")
            .put("properties", JSONObject())
            .put("additionalProperties", false),
        val readOnly: Boolean = true,
        val handler: (JSONObject) -> JSONObject,
        val risk: Risk = if (readOnly) Risk.READ_ONLY else Risk.SENSITIVE,
        val requiredScope: String? = when (risk) {
            Risk.READ_ONLY -> "read"
            Risk.SENSITIVE -> "sensitive"
            Risk.DESTRUCTIVE -> "destructive"
        }
    )

    private val toolsByName = tools.associateBy { it.name }

    init {
        require(tools.size == toolsByName.size) { "MCP tool names must be unique" }
        require(tools.all { it.name.matches(Regex("[a-z][a-z0-9_]{1,63}")) }) {
            "MCP tool names must be lowercase snake_case"
        }
        require(tools.all { it.inputSchema.optString("type") == "object" }) {
            "MCP tool input schemas must describe objects"
        }
        require(tools.all { it.readOnly == (it.risk == Risk.READ_ONLY) }) {
            "Tool readOnly flag must agree with its risk classification"
        }
        require(tools.all { tool ->
            val expectedScope = when (tool.risk) {
                Risk.READ_ONLY -> "read"
                Risk.SENSITIVE -> "sensitive"
                Risk.DESTRUCTIVE -> "destructive"
            }
            tool.requiredScope == expectedScope
        }) {
            "Tool required scope must match its risk classification"
        }
        require(tools.all { it.risk == Risk.READ_ONLY } || approvals != null) {
            "Mutation tools require an approval coordinator"
        }
    }

    /** authenticatedClientId must come from the transport's verified client identity, never request data. */
    fun handle(
        request: JSONObject,
        authenticatedClientId: String? = null,
        authenticatedScopes: Set<String> = emptySet()
    ): JSONObject? {
        val id = request.opt("id")
        val hasId = request.has("id")
        if (request.optString("jsonrpc") != "2.0" ||
            request.opt("method") !is String ||
            (hasId && !isValidId(id))) {
            return errorResponse(if (hasId && isValidId(id)) id else JSONObject.NULL, -32600, "Invalid Request")
        }

        val method = request.optString("method")
        if (method.isBlank()) {
            return errorResponse(if (hasId) id else JSONObject.NULL, -32600, "Invalid Request")
        }
        if (request.has("params") && request.opt("params") !is JSONObject) {
            return if (hasId) errorResponse(id, -32600, "Invalid params") else null
        }
        val params = request.optJSONObject("params") ?: JSONObject()
        if (!hasId || method.startsWith("notifications/")) return null

        return when (method) {
            "initialize" -> initialize(id, params)
            "ping" -> success(id, JSONObject())
            "tools/list" -> success(id, JSONObject().put("tools", toolDefinitions()))
            "tools/call" -> callTool(id, params, authenticatedClientId, authenticatedScopes)
            else -> errorResponse(id, -32601, "Method not found")
        }
    }

    private fun initialize(id: Any?, params: JSONObject): JSONObject {
        if (params.has("protocolVersion") && params.opt("protocolVersion") !is String) {
            return errorResponse(id, -32602, "protocolVersion must be a string")
        }
        val requested = params.optString("protocolVersion", PROTOCOL_VERSION)
        val negotiated = if (requested in SUPPORTED_PROTOCOL_VERSIONS) requested else PROTOCOL_VERSION
        return success(id, JSONObject()
            .put("protocolVersion", negotiated)
            .put("capabilities", JSONObject().put("tools", JSONObject().put("listChanged", false)))
            .put("serverInfo", JSONObject()
                .put("name", "pocketlink-mcp")
                .put("title", "PocketLink MCP Gateway")
                .put("version", SERVER_VERSION)))
    }

    private fun callTool(id: Any?, params: JSONObject, clientId: String?, scopes: Set<String>): JSONObject {
        val requestedName = params.opt("name") as? String
        val registeredTool = requestedName?.let(toolsByName::get)
        val response = executeTool(id, params, clientId, scopes)
        val outcome = when {
            response.has("error") -> "rejected"
            response.optJSONObject("result")?.optBoolean("isError") == true -> "failed"
            else -> "succeeded"
        }
        runCatching {
            audit(AuditEvent(
                toolName = requestedName?.takeIf { it.matches(Regex("[a-z][a-z0-9_]{1,63}")) },
                risk = registeredTool?.risk,
                clientAuthenticated = !clientId.isNullOrBlank(),
                outcome = outcome
            ))
        }
        return response
    }

    private fun executeTool(id: Any?, params: JSONObject, clientId: String?, scopes: Set<String>): JSONObject {
        val name = params.opt("name") as? String
            ?: return errorResponse(id ?: JSONObject.NULL, -32602, "Tool name is required")
        val tool = toolsByName[name]
            ?: return errorResponse(id ?: JSONObject.NULL, -32602, "Unknown tool")
        if (params.has("arguments") && params.opt("arguments") !is JSONObject) {
            return errorResponse(id ?: JSONObject.NULL, -32602, "Tool arguments must be an object")
        }
        val arguments = params.optJSONObject("arguments") ?: JSONObject()
        val validationError = validateObject(arguments, tool.inputSchema, "arguments")
        if (validationError != null) {
            return errorResponse(id ?: JSONObject.NULL, -32602, validationError)
        }

        if (tool.risk != Risk.READ_ONLY) {
            if (clientId.isNullOrBlank()) return toolFailure(id, "Authenticated client identity required")
            val requiredScope = tool.requiredScope
            if (requiredScope == null || requiredScope !in scopes ||
                (tool.risk == Risk.DESTRUCTIVE && "sensitive" !in scopes)) {
                return toolFailure(id, "Client is not authorized for this tool")
            }
            val coordinator = approvals ?: return toolFailure(id, "Mutation approvals unavailable")
            val approvalId = params.opt("approvalGrantId") as? String
            val approvalRequestId = params.opt("approvalRequestId") as? String
            val approved = when {
                !approvalId.isNullOrBlank() ->
                    coordinator.consumeSensitiveApproval(approvalId, clientId, name, arguments)
                !approvalRequestId.isNullOrBlank() ->
                    coordinator.consumePendingApproval(approvalRequestId, clientId, name, arguments)
                else -> {
                    if (coordinator.consumeApprovedRequest(clientId, name, arguments)) {
                        true
                    } else {
                        val pending = coordinator.requestApproval(clientId, name, arguments)
                        return if (pending == null) toolFailure(id, "Owner approval queue is full. Retry later.")
                        else toolApprovalRequired(id, pending.id)
                    }
                }
            }
            if (!approved) return toolFailure(id, "Approval is pending, expired, mismatched, or already used")
            if (tool.risk == Risk.DESTRUCTIVE) {
                val confirmationId = params.opt("deviceConfirmationGrantId") as? String
                    ?: return toolFailure(id, "Fresh on-device confirmation required")
                if (!coordinator.consumeDeviceConfirmation(confirmationId, clientId, name, arguments)) {
                    return toolFailure(id, "Device confirmation expired, mismatched, or already used")
                }
            }
        }

        return try {
            val result = tool.handler(arguments)
            success(id, JSONObject()
                .put("content", JSONArray().put(JSONObject().put("type", "text").put("text", result.toString())))
                .put("structuredContent", result)
                .put("isError", false))
        } catch (_: SecurityException) {
            toolFailure(id, "Permission denied")
        } catch (_: Exception) {
            toolFailure(id, "Tool execution failed")
        }
    }

    private fun validateObject(value: JSONObject, schema: JSONObject, path: String): String? {
        val properties = schema.optJSONObject("properties") ?: JSONObject()
        val required = schema.optJSONArray("required") ?: JSONArray()
        for (index in 0 until required.length()) {
            val key = required.optString(index)
            if (!value.has(key)) return "$path.$key is required"
        }
        val allowAdditional = schema.optBoolean("additionalProperties", true)
        val keys = value.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val propertySchema = properties.optJSONObject(key)
            if (propertySchema == null) {
                if (!allowAdditional) return "$path.$key is not allowed"
                continue
            }
            val error = validateValue(value.opt(key), propertySchema, "$path.$key")
            if (error != null) return error
        }
        return null
    }

    private fun validateValue(value: Any?, schema: JSONObject, path: String): String? {
        if (value == null || value == JSONObject.NULL) return if (schema.optString("type") == "null") null else "$path must not be null"
        val type = schema.optString("type")
        val valid = when (type) {
            "string" -> value is String
            "number" -> value is Number
            "integer" -> value is Number && value.toDouble() % 1.0 == 0.0
            "boolean" -> value is Boolean
            "object" -> value is JSONObject
            "array" -> value is JSONArray
            "null" -> false
            else -> true
        }
        if (!valid) return "$path must be $type"

        val enumValues = schema.optJSONArray("enum")
        if (enumValues != null && (0 until enumValues.length()).none { enumValues.opt(it) == value }) {
            return "$path has an unsupported value"
        }
        if (value is String) {
            if (schema.has("minLength") && value.length < schema.optInt("minLength")) return "$path is too short"
            if (schema.has("maxLength") && value.length > schema.optInt("maxLength")) return "$path is too long"
            if (schema.has("pattern")) {
                val pattern = schema.optString("pattern")
                if (pattern.length > 256 || !runCatching { Pattern.compile(pattern).matcher(value).find() }.getOrDefault(false)) {
                    return "$path has an invalid format"
                }
            }
        }
        if (value is Number) {
            val number = value.toDouble()
            if (!number.isFinite()) return "$path must be finite"
            if (schema.has("minimum") && number < schema.optDouble("minimum")) return "$path is below the minimum"
            if (schema.has("maximum") && number > schema.optDouble("maximum")) return "$path exceeds the maximum"
        }
        if (value is JSONObject) return validateObject(value, schema, path)
        if (value is JSONArray) {
            val itemSchema = schema.optJSONObject("items")
            if (itemSchema != null) {
                for (index in 0 until value.length()) {
                    val error = validateValue(value.opt(index), itemSchema, "$path[$index]")
                    if (error != null) return error
                }
            }
        }
        return null
    }

    private fun toolApprovalRequired(id: Any?, requestId: String) =
        success(id, JSONObject()
            .put("content", JSONArray().put(JSONObject().put("type", "text").put(
                "text", "PocketLink owner approval required. After the Host owner approves, retry this exact tool call."
            )))
            .put("structuredContent", JSONObject()
                .put("approval_required", true)
                .put("approval_request_id", requestId))
            .put("isError", true))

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
                    .put("readOnlyHint", tool.risk == Risk.READ_ONLY)
                    .put("destructiveHint", tool.risk == Risk.DESTRUCTIVE)
                    .put("idempotentHint", tool.risk == Risk.READ_ONLY)
                    .put("openWorldHint", false)))
        }
    }

    private fun isValidId(id: Any?): Boolean =
        id is String || (id is Number && id.toDouble().isFinite()) || id == JSONObject.NULL

    private fun success(id: Any?, result: JSONObject) =
        JSONObject().put("jsonrpc", "2.0").put("id", id ?: JSONObject.NULL).put("result", result)

    private fun errorResponse(id: Any?, code: Int, message: String) =
        JSONObject().put("jsonrpc", "2.0").put("id", id ?: JSONObject.NULL)
            .put("error", JSONObject().put("code", code).put("message", message))

    companion object {
        const val PROTOCOL_VERSION = "2025-06-18"
        const val SERVER_VERSION = "0.3.0"
        private val SUPPORTED_PROTOCOL_VERSIONS = setOf(
            "2025-06-18", "2025-03-26", "2024-11-05"
        )
    }
}
