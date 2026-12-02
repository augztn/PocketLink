package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ThreadLocalRandom
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * Outbound-only OpenAI Secure MCP Tunnel client.
 *
 * It polls the documented control-plane API and dispatches each JSON-RPC command
 * to the same native MCP gateway used by the local authenticated endpoint.
 */
internal class McpTunnelRuntime(
    context: Context,
    private val apiServer: NativeApiServer
) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val credentialStore = McpTunnelCredentialStore(appContext)
    private val http = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .writeTimeout(15, TimeUnit.SECONDS)
        .followRedirects(false)
        .followSslRedirects(false)
        .retryOnConnectionFailure(true)
        .build()
    private val instanceId = UUID.randomUUID().toString()
    private val activeCalls = ConcurrentHashMap.newKeySet<okhttp3.Call>()
    private val requestsHandled = AtomicLong(0)
    private val failures = AtomicLong(0)

    @Volatile private var running = false
    @Volatile private var state = STATE_STOPPED
    @Volatile private var lastError: String? = null
    @Volatile private var lastCallEpochMillis = 0L
    @Volatile private var pollThread: Thread? = null
    @Volatile private var workers: ThreadPoolExecutor? = null

    @Synchronized
    fun configure(tunnelId: String, apiKey: String): Map<String, Any?> {
        if (!McpTunnelCredentialStore.isValidTunnelId(tunnelId) ||
            !McpTunnelCredentialStore.isValidApiKey(apiKey)
        ) {
            throw IllegalArgumentException("Enter a valid Secure MCP Tunnel ID and runtime key.")
        }
        when (validateCredentials(tunnelId, apiKey)) {
            "valid" -> Unit
            "invalid_key" -> throw IllegalArgumentException("The Secure MCP Tunnel runtime key was rejected.")
            "invalid_tunnel" -> throw IllegalArgumentException("The Secure MCP Tunnel ID was not found.")
            else -> throw IOException("OpenAI Secure MCP Tunnel validation is unavailable.")
        }
        credentialStore.save(tunnelId, apiKey)
        if (isEnabled()) restart()
        return statusSnapshot()
    }

    @Synchronized
    fun setEnabled(enabled: Boolean): Map<String, Any?> {
        if (enabled && credentialStore.load() == null) {
            throw IllegalStateException("Configure a Secure MCP Tunnel before enabling it.")
        }
        check(prefs.edit().putBoolean(KEY_ENABLED, enabled).commit()) {
            "Could not save Secure MCP Tunnel state."
        }
        if (enabled) start() else stop()
        return statusSnapshot()
    }

    @Synchronized
    fun clear(): Map<String, Any?> {
        stop()
        check(prefs.edit().putBoolean(KEY_ENABLED, false).commit()) {
            "Could not disable Secure MCP Tunnel."
        }
        credentialStore.clear()
        return statusSnapshot()
    }

    @Synchronized
    fun restoreIfEnabled() {
        if (isEnabled()) start()
    }

    @Synchronized
    fun stop() {
        running = false
        activeCalls.forEach { it.cancel() }
        pollThread?.interrupt()
        workers?.shutdownNow()
        workers = null
        pollThread = null
        state = STATE_STOPPED
    }

    @Synchronized
    private fun restart() {
        stop()
        if (isEnabled()) start()
    }

    @Synchronized
    private fun start() {
        if (running) return
        val credentials = runCatching { credentialStore.load() }.getOrNull()
        if (credentials == null) {
            state = STATE_NOT_CONFIGURED
            lastError = "credentials_unavailable"
            return
        }
        val pool = ThreadPoolExecutor(
            WORKER_COUNT,
            WORKER_COUNT,
            0L,
            TimeUnit.MILLISECONDS,
            ArrayBlockingQueue(WORK_QUEUE_CAPACITY),
            { runnable -> Thread(runnable, "pocketlink-mcp-tunnel-worker").apply { isDaemon = true } }
        )
        pool.prestartAllCoreThreads()
        workers = pool
        running = true
        state = STATE_CONNECTING
        lastError = null
        pollThread = Thread({ pollLoop(credentials, pool) }, "pocketlink-mcp-tunnel-poll").apply {
            isDaemon = true
            start()
        }
    }

    fun statusSnapshot(): Map<String, Any?> {
        val configured = runCatching { credentialStore.load() != null }.getOrDefault(false)
        return mapOf(
            "configured" to configured,
            "enabled" to isEnabled(),
            "state" to state,
            "lastError" to lastError,
            "lastCallAtMillis" to lastCallEpochMillis,
            "requestsHandled" to requestsHandled.get(),
            "failures" to failures.get()
        )
    }

    private fun isEnabled(): Boolean = prefs.getBoolean(KEY_ENABLED, false)

    private fun pollLoop(credentials: McpTunnelCredentialStore.Credentials, pool: ThreadPoolExecutor) {
        var attempt = 0
        try {
            while (running && !Thread.currentThread().isInterrupted) {
                try {
                    val commands = pollOnce(credentials)
                    state = STATE_CONNECTED
                    lastError = null
                    attempt = 0
                    if (commands.isEmpty()) {
                        Thread.sleep(150)
                    } else {
                        commands.forEach { received ->
                            // The bounded queue applies backpressure to polling rather than dropping commands.
                            pool.queue.put(Runnable { process(received, credentials) })
                        }
                    }
                } catch (error: InterruptedException) {
                    Thread.currentThread().interrupt()
                    break
                } catch (error: TunnelAuthorizationException) {
                    failures.incrementAndGet()
                    state = STATE_AUTH_FAILED
                    lastError = "authorization_failed"
                    recordDiagnostic("Tunnel authorization failed", "authorization")
                    running = false
                    break
                } catch (error: TunnelNotFoundException) {
                    failures.incrementAndGet()
                    state = STATE_TUNNEL_NOT_FOUND
                    lastError = "tunnel_not_found"
                    recordDiagnostic("Configured tunnel was not found", "not_found")
                    running = false
                    break
                } catch (error: TunnelRejectedException) {
                    failures.incrementAndGet()
                    state = STATE_ERROR
                    lastError = "control_plane_rejected"
                    recordDiagnostic("OpenAI rejected the tunnel client request", "control_plane_rejected")
                    running = false
                    break
                } catch (error: Exception) {
                    failures.incrementAndGet()
                    attempt += 1
                    state = STATE_RECONNECTING
                    lastError = classifyFailure(error)
                    recordDiagnostic("Secure MCP Tunnel connection interrupted", lastError.orEmpty())
                    Thread.sleep(backoffMillis(attempt))
                }
            }
        } finally {
            pool.shutdownNow()
            synchronized(this) {
                if (workers === pool) workers = null
                if (pollThread === Thread.currentThread()) pollThread = null
                if (!running && state !in setOf(STATE_AUTH_FAILED, STATE_TUNNEL_NOT_FOUND, STATE_ERROR)) {
                    state = STATE_STOPPED
                }
            }
        }
    }

    private fun pollOnce(credentials: McpTunnelCredentialStore.Credentials): List<McpTunnelProtocol.ReceivedCommand> {
        val request = commonRequest(
            "$OPENAI_API/v1/tunnels/${credentials.tunnelId}/poll?limit=$POLL_LIMIT&timeout_ms=$POLL_TIMEOUT_MS",
            credentials.apiKey
        ).get().build()
        return execute(request) { response ->
            val receivedAt = System.nanoTime()
            when (response.code) {
                204 -> emptyList()
                401, 403 -> throw TunnelAuthorizationException()
                404 -> throw TunnelNotFoundException()
                429 -> throw IOException("retryable_http_429")
                in 500..599 -> throw IOException("retryable_http_${response.code}")
                in 200..299 -> {
                    val body = readBoundedBody(response, MAX_POLL_BODY_BYTES)
                    McpTunnelProtocol.parseCommands(body, receivedAt)
                }
                else -> throw TunnelRejectedException(response.code)
            }
        }
    }

    private fun process(
        received: McpTunnelProtocol.ReceivedCommand,
        credentials: McpTunnelCredentialStore.Credentials
    ) {
        if (!running || Thread.currentThread().isInterrupted) return
        val command = received.command
        if (command.channel != "main") {
            recordDiagnostic("Unsupported MCP tunnel channel", "unsupported_channel")
            return
        }
        val deadline = command.responseTimeoutMillis?.let {
            val duration = TimeUnit.MILLISECONDS.toNanos(it)
            if (duration > Long.MAX_VALUE - received.receivedAtNanos) Long.MAX_VALUE
            else received.receivedAtNanos + duration
        }
        if (isExpired(deadline)) return

        try {
            val response = when (command.commandType) {
                "jsonrpc" -> {
                    val request = command.jsonrpc ?: return
                    val tooLarge = request.toString().toByteArray(Charsets.UTF_8).size > MAX_JSONRPC_REQUEST_BYTES
                    val result = when {
                        tooLarge && !request.has("id") -> null
                        tooLarge -> JSONObject()
                            .put("jsonrpc", "2.0")
                            .put("id", request.opt("id") ?: JSONObject.NULL)
                            .put("error", JSONObject().put("code", -32600).put("message", "Request too large"))
                        else -> apiServer.handleMcpTunnelRequest(
                            request,
                            clientId = "openai-secure-tunnel",
                            scopes = setOf("read")
                        )
                    }
                    if (isExpired(deadline)) return
                    when {
                        tooLarge && result != null -> McpTunnelProtocol.response(command, result, 413, "jsonrpc_response")
                        result == null -> McpTunnelProtocol.response(command, null, 202, "notify_ack")
                        else -> McpTunnelProtocol.response(command, result, 200, "jsonrpc_response")
                    }
                }
                "session_termination" -> JSONObject()
                    .put("request_id", command.requestId)
                    .put("channel", command.channel)
                    .put("resp_code", 204)
                    .put("resp_type", "session_termination_response")
                else -> {
                    recordDiagnostic("Unsupported MCP tunnel command type", "unsupported_command")
                    return
                }
            }
            if (isExpired(deadline)) return
            postResponse(command, response, credentials, deadline)
            requestsHandled.incrementAndGet()
            lastCallEpochMillis = System.currentTimeMillis()
        } catch (error: InterruptedException) {
            Thread.currentThread().interrupt()
        } catch (error: Exception) {
            failures.incrementAndGet()
            recordDiagnostic("MCP tunnel command failed", classifyFailure(error))
        }
    }

    private fun postResponse(
        command: McpTunnelProtocol.Command,
        payload: JSONObject,
        credentials: McpTunnelCredentialStore.Credentials,
        deadlineNanos: Long?
    ) {
        val body = payload.toString().toRequestBody(JSON_MEDIA_TYPE)
        var attempt = 0
        while (running && !Thread.currentThread().isInterrupted && !isExpired(deadlineNanos)) {
            val request = commonRequest(
                "$OPENAI_API/v1/tunnels/${credentials.tunnelId}/response",
                credentials.apiKey
            )
                .header("X-Tunnel-Shard-Token", command.shardToken)
                .post(body)
                .build()
            try {
                val remainingNanos = deadlineNanos?.minus(System.nanoTime())
                if (remainingNanos != null && remainingNanos <= 0) return
                val delivered = execute(request, remainingNanos) { response ->
                    when {
                        response.isSuccessful -> true
                        response.code == 404 -> true
                        response.code in RETRYABLE_RESPONSE_CODES -> throw IOException("retryable_http_${response.code}")
                        else -> throw TunnelRejectedException(response.code)
                    }
                }
                if (delivered) return
            } catch (error: Exception) {
                attempt += 1
                if (attempt >= MAX_RESPONSE_RETRIES || error !is IOException) throw error
                Thread.sleep(backoffMillis(attempt))
            }
        }
    }

    private fun validateCredentials(tunnelId: String, apiKey: String): String {
        val request = Request.Builder()
            .url("$OPENAI_API/v1/tunnels/$tunnelId")
            .header("Authorization", "Bearer $apiKey")
            .header("Accept", "application/json")
            .header("User-Agent", "$CLIENT_NAME/$CLIENT_VERSION")
            .header("X-Tunnel-Client-Name", CLIENT_NAME)
            .header("X-Tunnel-Client-Version", CLIENT_VERSION)
            .header("X-Tunnel-Client-Instance-Id", instanceId)
            .header("X-Tunnel-Client-Wire-Protocol-Version", WIRE_PROTOCOL_VERSION)
            .header("X-Tunnel-MCP-Server-Info", MCP_SERVER_INFO)
            .get()
            .build()
        return try {
            execute(request) { response ->
                when (response.code) {
                    200 -> "valid"
                    401, 403 -> "invalid_key"
                    404 -> "invalid_tunnel"
                    else -> "unavailable"
                }
            }
        } catch (_: Exception) {
            "unavailable"
        }
    }

    private fun commonRequest(url: String, apiKey: String): Request.Builder = Request.Builder()
        .url(url)
        .header("Authorization", "Bearer $apiKey")
        .header("Accept", "application/json")
        .header("User-Agent", "$CLIENT_NAME/$CLIENT_VERSION")
        .header("X-Tunnel-Client-Name", CLIENT_NAME)
        .header("X-Tunnel-Client-Version", CLIENT_VERSION)
        .header("X-Tunnel-Client-Instance-Id", instanceId)
        .header("X-Tunnel-Client-Wire-Protocol-Version", WIRE_PROTOCOL_VERSION)
        .header("X-Tunnel-MCP-Server-Info", MCP_SERVER_INFO)

    private fun <T> execute(
        request: Request,
        timeoutNanos: Long? = null,
        block: (Response) -> T
    ): T {
        val call = http.newCall(request)
        if (timeoutNanos != null) call.timeout().timeout(timeoutNanos, TimeUnit.NANOSECONDS)
        activeCalls.add(call)
        try {
            return call.execute().use(block)
        } finally {
            activeCalls.remove(call)
        }
    }

    private fun readBoundedBody(response: Response, maxBytes: Int): String {
        val body = response.body ?: throw IOException("missing_response_body")
        val declared = body.contentLength()
        if (declared > maxBytes) throw IOException("response_body_too_large")
        val output = java.io.ByteArrayOutputStream()
        body.byteStream().use { input ->
            val buffer = ByteArray(8 * 1024)
            var total = 0
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > maxBytes) throw IOException("response_body_too_large")
                output.write(buffer, 0, count)
            }
        }
        return output.toString(Charsets.UTF_8.name())
    }

    private fun isExpired(deadlineNanos: Long?): Boolean =
        deadlineNanos != null && System.nanoTime() >= deadlineNanos

    private fun backoffMillis(attempt: Int): Long {
        val shift = attempt.coerceIn(1, 6)
        val base = (INITIAL_BACKOFF_MS shl shift).coerceAtMost(MAX_BACKOFF_MS)
        return base + ThreadLocalRandom.current().nextLong(0, BACKOFF_JITTER_MS)
    }

    private fun classifyFailure(error: Throwable): String {
        val message = error.message.orEmpty()
        return when {
            message.contains("http_401") || message.contains("http_403") -> "authorization_failed"
            message.contains("http_404") -> "tunnel_not_found"
            message.contains("http_429") -> "rate_limited"
            message.contains("http_5") -> "control_plane_unavailable"
            error is java.net.UnknownHostException -> "dns_unavailable"
            error is javax.net.ssl.SSLException -> "tls_failure"
            error is java.net.SocketTimeoutException -> "request_timeout"
            error is IOException -> "network_unavailable"
            else -> "runtime_error"
        }
    }

    private fun recordDiagnostic(message: String, category: String) {
        NativeDiagnostics.record(
            level = if (category in setOf("authorization", "not_found", "unsupported_command", "unsupported_channel", "control_plane_rejected")) "WARN" else "INFO",
            category = "network",
            component = "mcp_tunnel",
            message = message,
            fields = mapOf("category" to category, "state" to state)
        )
    }

    private class TunnelAuthorizationException : IOException("tunnel_authorization_failed")
    private class TunnelNotFoundException : IOException("tunnel_not_found")
    private class TunnelRejectedException(val status: Int) : IllegalStateException("control_plane_rejected_http_$status")

    companion object {
        private const val PREFS_NAME = "pocketlink_mcp_tunnel"
        private const val KEY_ENABLED = "enabled"
        private const val OPENAI_API = "https://api.openai.com"
        private const val CLIENT_NAME = "pocketlink-android"
        private const val CLIENT_VERSION = "0.1.0"
        private const val WIRE_PROTOCOL_VERSION = "2026-08-25"
        private const val POLL_LIMIT = 25
        private const val POLL_TIMEOUT_MS = 15_000
        private const val WORKER_COUNT = 4
        private const val WORK_QUEUE_CAPACITY = 32
        private const val MAX_POLL_BODY_BYTES = 1024 * 1024
        private const val MAX_JSONRPC_REQUEST_BYTES = 256 * 1024
        private const val MAX_RESPONSE_RETRIES = 4
        private const val INITIAL_BACKOFF_MS = 500L
        private const val MAX_BACKOFF_MS = 30_000L
        private const val BACKOFF_JITTER_MS = 250L
        private const val MCP_SERVER_INFO =
            """{"version":1,"channels":[{"name":"main","proc_affinity":true}]}"""
        private val JSON_MEDIA_TYPE = "application/json".toMediaType()
        private val RETRYABLE_RESPONSE_CODES = setOf(408, 429, 502, 503, 504)

        private const val STATE_STOPPED = "stopped"
        private const val STATE_NOT_CONFIGURED = "not_configured"
        private const val STATE_CONNECTING = "connecting"
        private const val STATE_CONNECTED = "connected"
        private const val STATE_RECONNECTING = "reconnecting"
        private const val STATE_AUTH_FAILED = "auth_failed"
        private const val STATE_TUNNEL_NOT_FOUND = "tunnel_not_found"
        private const val STATE_ERROR = "error"
    }
}
