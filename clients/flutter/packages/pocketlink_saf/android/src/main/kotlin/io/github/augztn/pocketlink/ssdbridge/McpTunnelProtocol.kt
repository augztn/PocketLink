package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.TimeUnit

internal object McpTunnelProtocol {
    internal data class Command(
        val requestId: String,
        val shardToken: String,
        val commandType: String,
        val channel: String,
        val jsonrpc: JSONObject?,
        val responseTimeoutMillis: Long?
    )

    internal data class ReceivedCommand(val command: Command, val receivedAtNanos: Long)

    fun parseCommands(body: String, receivedAtNanos: Long): List<ReceivedCommand> {
        val commands = JSONObject(body).optJSONArray("commands") ?: JSONArray()
        return buildList {
            for (index in 0 until commands.length()) {
                val item = commands.optJSONObject(index) ?: continue
                val requestId = item.optString("request_id").takeIf { it.isNotBlank() } ?: continue
                val shardToken = item.optString("shard_token").takeIf { it.isNotBlank() } ?: continue
                val commandType = item.optString("command_type").takeIf { it.isNotBlank() } ?: continue
                val channel = item.optString("channel").ifBlank { "main" }
                val timeout = parseResponseTimeoutMillis(item.opt("response_timeout"))
                add(
                    ReceivedCommand(
                        Command(
                            requestId = requestId,
                            shardToken = shardToken,
                            commandType = commandType,
                            channel = channel,
                            jsonrpc = item.optJSONObject("jsonrpc"),
                            responseTimeoutMillis = timeout
                        ),
                        receivedAtNanos
                    )
                )
            }
        }
    }

    fun parseResponseTimeoutMillis(value: Any?): Long? {
        val raw = value as? String ?: return null
        val match = RESPONSE_TIMEOUT.matchEntire(raw) ?: return null
        val amount = match.groupValues[1].toLongOrNull() ?: return null
        return try {
            when (match.groupValues[2]) {
                "ns" -> TimeUnit.NANOSECONDS.toMillis(amount)
                "us" -> TimeUnit.MICROSECONDS.toMillis(amount)
                "ms" -> amount
                "s" -> Math.multiplyExact(amount, 1_000L)
                "m" -> Math.multiplyExact(amount, 60_000L)
                "h" -> Math.multiplyExact(amount, 3_600_000L)
                else -> null
            }
        } catch (_: ArithmeticException) {
            null
        }
    }

    fun response(
        command: Command,
        jsonrpc: JSONObject?,
        responseCode: Int,
        responseType: String
    ): JSONObject {
        val result = JSONObject()
            .put("request_id", command.requestId)
            .put("channel", command.channel)
            .put("resp_code", responseCode)
            .put("resp_type", responseType)
            .put("resp_headers", JSONObject().put("Content-Type", JSONArray().put("application/json")))
        if (jsonrpc != null) {
            result.put("resp_json", jsonrpc)
            jsonrpc.optJSONObject("result")?.optString("protocolVersion")
                ?.takeIf { it.isNotBlank() }
                ?.let { result.getJSONObject("resp_headers").put("Mcp-Protocol-Version", JSONArray().put(it)) }
        }
        return result
    }

    private val RESPONSE_TIMEOUT = Regex("^(\\d+)(ns|us|ms|s|m|h)$")
}
