package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpTunnelProtocolTest {
    @Test fun parsesCommandsAndKeepsOpaqueRoutingValues() {
        val receivedAt = 123_456L
        val parsed = McpTunnelProtocol.parseCommands(
            JSONObject().put("commands", JSONArray().put(
                JSONObject()
                    .put("request_id", "req_opaque")
                    .put("shard_token", "opaque-shard")
                    .put("command_type", "jsonrpc")
                    .put("channel", "main")
                    .put("response_timeout", "30s")
                    .put("jsonrpc", JSONObject().put("jsonrpc", "2.0").put("id", 1).put("method", "ping"))
            )).toString(),
            receivedAt
        )
        assertEquals(1, parsed.size)
        assertEquals("req_opaque", parsed.single().command.requestId)
        assertEquals("opaque-shard", parsed.single().command.shardToken)
        assertEquals(30_000L, parsed.single().command.responseTimeoutMillis)
        assertEquals(receivedAt, parsed.single().receivedAtNanos)
    }

    @Test fun ignoresMalformedCommandsWithoutRejectingTheWholeBatch() {
        val parsed = McpTunnelProtocol.parseCommands(
            JSONObject().put("commands", JSONArray()
                .put(JSONObject().put("request_id", "missing-fields"))
                .put(JSONObject()
                    .put("request_id", "valid")
                    .put("shard_token", "opaque")
                    .put("command_type", "jsonrpc")
                    .put("jsonrpc", JSONObject().put("method", "ping")))
            ).toString(),
            1L
        )
        assertEquals(1, parsed.size)
        assertEquals("valid", parsed.single().command.requestId)
    }

    @Test fun responseTimeoutParserUsesStrictUnitsAndFailsOpen() {
        assertEquals(1L, McpTunnelProtocol.parseResponseTimeoutMillis("1500us"))
        assertEquals(30_000L, McpTunnelProtocol.parseResponseTimeoutMillis("30s"))
        assertEquals(60_000L, McpTunnelProtocol.parseResponseTimeoutMillis("1m"))
        assertNull(McpTunnelProtocol.parseResponseTimeoutMillis("1.5s"))
        assertNull(McpTunnelProtocol.parseResponseTimeoutMillis("-1s"))
        assertNull(McpTunnelProtocol.parseResponseTimeoutMillis("1d"))
        assertNull(McpTunnelProtocol.parseResponseTimeoutMillis("999999999999999999999999h"))
        assertNull(McpTunnelProtocol.parseResponseTimeoutMillis(JSONObject.NULL))
    }

    @Test fun responsesKeepShardTokenOutOfTheBodyAndCarryProtocolHeader() {
        val command = McpTunnelProtocol.Command("req", "secret-shard", "jsonrpc", "main", null, null)
        val rpc = JSONObject().put("jsonrpc", "2.0").put("id", 1)
            .put("result", JSONObject().put("protocolVersion", "2025-06-18"))
        val response = McpTunnelProtocol.response(command, rpc, 200, "jsonrpc_response")
        assertEquals("req", response.getString("request_id"))
        assertFalse(response.has("shard_token"))
        assertEquals("2025-06-18", response.getJSONObject("resp_headers")
            .getJSONArray("Mcp-Protocol-Version").getString(0))
    }
}
