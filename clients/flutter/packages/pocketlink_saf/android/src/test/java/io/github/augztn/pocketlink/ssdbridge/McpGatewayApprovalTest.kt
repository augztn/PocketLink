package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpGatewayApprovalTest {
    private fun arguments() = JSONObject().put("fileId", "f-12")
    private fun request(vararg extras: Pair<String, Any?>) = JSONObject()
        .put("jsonrpc", "2.0").put("id", 10).put("method", "tools/call")
        .put("params", JSONObject().put("name", "export_file").put("arguments", arguments()).apply {
            extras.forEach { (key, value) -> put(key, value) }
        })

    private fun gateway(coordinator: McpApprovalCoordinator) = McpGateway(
        listOf(McpGateway.Tool(
            name = "export_file",
            description = "Export a selected file.",
            inputSchema = JSONObject()
                .put("type", "object")
                .put("properties", JSONObject().put("fileId", JSONObject().put("type", "string")))
                .put("required", org.json.JSONArray().put("fileId"))
                .put("additionalProperties", false),
            readOnly = false,
            handler = { JSONObject().put("exported", it.getString("fileId")) },
            risk = McpGateway.Risk.SENSITIVE
        )),
        coordinator
    )

    @Test fun mutationRequiresAuthenticatedClientAndApproval() {
        val coordinator = McpApprovalCoordinator()
        val gateway = gateway(coordinator)
        val noIdentity = gateway.handle(request(), null)!!.getJSONObject("result")
        assertTrue(noIdentity.getBoolean("isError"))
        val noGrant = gateway.handle(request(), "client-a")!!.getJSONObject("result")
        assertTrue(noGrant.getBoolean("isError"))
    }

    @Test fun missingGrantCreatesOwnerApprovalRequestAndApprovedRetryExecutes() {
        val coordinator = McpApprovalCoordinator()
        val gateway = gateway(coordinator)
        val first = gateway.handle(request(), "client-a", setOf("sensitive"))!!
            .getJSONObject("result")
        assertTrue(first.getBoolean("isError"))
        val requestId = first.getJSONObject("structuredContent").getString("approval_request_id")
        assertEquals(1, coordinator.listPendingApprovals().size)
        assertNotNull(coordinator.approvePendingRequest(requestId, true))
        val retry = gateway.handle(request("approvalRequestId" to requestId), "client-a", setOf("sensitive"))!!
            .getJSONObject("result")
        assertFalse(retry.getBoolean("isError"))
        assertEquals("f-12", retry.getJSONObject("structuredContent").getString("exported"))
    }

    @Test fun validGrantAuthorizesOnlyBoundMutation() {
        val coordinator = McpApprovalCoordinator()
        val gateway = gateway(coordinator)
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", arguments(), true)!!
        val result = gateway.handle(request("approvalGrantId" to grant.id), "client-a", setOf("sensitive"))!!
            .getJSONObject("result")
        assertFalse(result.getBoolean("isError"))
        assertEquals("f-12", result.getJSONObject("structuredContent").getString("exported"))
    }

    @Test fun destructiveToolRequiresSeparateDeviceConfirmation() {
        val coordinator = McpApprovalCoordinator()
        val destructive = McpGateway(listOf(McpGateway.Tool(
            name = "delete_file",
            description = "Delete a selected file.",
            inputSchema = JSONObject()
                .put("type", "object")
                .put("properties", JSONObject().put("fileId", JSONObject().put("type", "string")))
                .put("required", org.json.JSONArray().put("fileId"))
                .put("additionalProperties", false),
            readOnly = false,
            handler = { JSONObject().put("deleted", true) },
            risk = McpGateway.Risk.DESTRUCTIVE
        )), coordinator)
        val args = JSONObject().put("fileId", "f-12")
        val approval = coordinator.issueSensitiveApproval("client-a", "delete_file", args, true)!!
        val withoutDevice = JSONObject().put("jsonrpc", "2.0").put("id", 1).put("method", "tools/call")
            .put("params", JSONObject().put("name", "delete_file").put("arguments", args)
                .put("approvalGrantId", approval.id))
        assertTrue(destructive.handle(withoutDevice, "client-a", setOf("sensitive", "destructive"))!!
            .getJSONObject("result").getBoolean("isError"))
    }

    @Test fun missingScopeBlocksOtherwiseValidApproval() {
        val coordinator = McpApprovalCoordinator()
        val gateway = gateway(coordinator)
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", arguments(), true)!!
        val result = gateway.handle(request("approvalGrantId" to grant.id), "client-a", setOf("read"))!!
            .getJSONObject("result")
        assertTrue(result.getBoolean("isError"))
    }

    @Test fun toolListReflectsRiskAnnotations() {
        val coordinator = McpApprovalCoordinator()
        val gateway = gateway(coordinator)
        val tools = gateway.handle(JSONObject().put("jsonrpc", "2.0").put("id", 1)
            .put("method", "tools/list"))!!.getJSONObject("result").getJSONArray("tools")
        assertFalse(tools.getJSONObject(0).getJSONObject("annotations").getBoolean("readOnlyHint"))
    }
}
