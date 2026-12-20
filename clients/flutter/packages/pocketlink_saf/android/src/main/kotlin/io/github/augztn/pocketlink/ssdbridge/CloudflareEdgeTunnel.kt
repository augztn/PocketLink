// SPDX-License-Identifier: GPL-3.0-only
package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.io.IOException
import java.net.URI
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Locale
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Authenticated outbound WebSocket reverse tunnel to the PocketLink Cloudflare Worker.
 * The public Worker can reach only this device's loopback API through this bridge.
 */
internal class CloudflareEdgeTunnel private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val quickTunnel = CloudflareQuickTunnel(appContext)
    private val scheduler = Executors.newSingleThreadScheduledExecutor()
    private val proxyExecutor = ThreadPoolExecutor(
        2, 8, 30L, TimeUnit.SECONDS,
        ArrayBlockingQueue(32),
        ThreadPoolExecutor.AbortPolicy()
    )
    private val client = OkHttpClient.Builder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .writeTimeout(60, TimeUnit.SECONDS)
        .retryOnConnectionFailure(true)
        .build()
    private val localClient = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .writeTimeout(60, TimeUnit.SECONDS)
        .followRedirects(false)
        .build()
    private val calls = ConcurrentHashMap<String, okhttp3.Call>()
    private val responseCredits = ConcurrentHashMap<String, Semaphore>()
    private val activeRequests = ConcurrentHashMap.newKeySet<String>()
    private val cancelledRequests = ConcurrentHashMap.newKeySet<String>()

    @Volatile private var running = false
    @Volatile private var socket: WebSocket? = null
    @Volatile private var reconnectAttempt = 0
    @Volatile private var heartbeatTask: ScheduledFuture<*>? = null
    @Volatile private var reconnectTask: ScheduledFuture<*>? = null
    @Volatile private var state = STATE_STOPPED
    @Volatile private var lastError: String? = null
    @Volatile private var requestsProxied = 0L
    @Volatile private var bytesProxied = 0L

    fun configSnapshot(): Map<String, Any> = mapOf(
        "workerUrl" to prefs.getString(KEY_WORKER_URL, "").orEmpty(),
        "hasSecret" to readSecret().isNotBlank(),
        "autoStart" to prefs.getBoolean(KEY_AUTO_START, false),
        "mode" to prefs.getString(KEY_MODE, MODE_PERMANENT).orEmpty()
    )

    fun statusSnapshot(): Map<String, Any?> {
        val mode = prefs.getString(KEY_MODE, MODE_PERMANENT).orEmpty()
        if (mode == MODE_QUICK) return quickTunnel.statusSnapshot() + ("mode" to MODE_QUICK)
        return mapOf(
            "mode" to MODE_PERMANENT,
            "state" to state,
            "connected" to (state == STATE_CONNECTED),
            "running" to running,
            "publicUrl" to prefs.getString(KEY_WORKER_URL, "").orEmpty().takeIf { state == STATE_CONNECTED && it.isNotBlank() },
            "lastError" to lastError,
            "requestsProxied" to requestsProxied,
            "bytesProxied" to bytesProxied
        )
    }

    @Synchronized
    fun saveConfig(workerUrl: String, secret: String, autoStart: Boolean, mode: String): Map<String, Any> {
        require(mode == MODE_PERMANENT || mode == MODE_QUICK) { "Choose Permanent Connect or Quick Connect." }
        val normalized = if (mode == MODE_QUICK) prefs.getString(KEY_WORKER_URL, "").orEmpty() else if (workerUrl.isBlank()) "" else CloudflareTunnelProtocol.normalizeWorkerUrl(workerUrl)
        val cleanSecret = if (mode == MODE_PERMANENT) secret.trim() else ""
        if (cleanSecret.isNotEmpty()) {
            require(cleanSecret.length in MIN_SECRET_LENGTH..MAX_SECRET_LENGTH) {
                "Tunnel secret must be 32–256 characters. Generate one in PocketLink."
            }
        }
        require(mode != MODE_PERMANENT || !autoStart || normalized.isNotBlank() &&
            (cleanSecret.length >= MIN_SECRET_LENGTH || readSecret().length >= MIN_SECRET_LENGTH)) {
            "Permanent Connect auto-start requires a Worker URL and a saved tunnel secret."
        }
        val previousMode = prefs.getString(KEY_MODE, MODE_PERMANENT).orEmpty()
        val previousWorkerUrl = prefs.getString(KEY_WORKER_URL, "").orEmpty()
        val previousSecret = readSecret()
        val wasRunning = running || quickTunnel.isRunning
        val configChangedWhileRunning = wasRunning && (
            mode != previousMode ||
                (mode == MODE_PERMANENT && normalized != previousWorkerUrl) ||
                (mode == MODE_PERMANENT && cleanSecret.isNotEmpty() && cleanSecret != previousSecret)
            )
        val shouldStartAfterSave = !wasRunning && autoStart && BridgeService.apiRunning
        if (cleanSecret.isNotEmpty()) writeSecret(cleanSecret)
        check(prefs.edit()
            .putString(KEY_WORKER_URL, normalized)
            .putString(KEY_MODE, mode)
            .putBoolean(KEY_AUTO_START, autoStart)
            .commit()) { "Could not save Cloudflare tunnel settings." }
        if (configChangedWhileRunning || shouldStartAfterSave) {
            if (configChangedWhileRunning) stop()
            start().getOrThrow()
        }
        return configSnapshot()
    }

    @Synchronized
    fun generateSecret(): String {
        if (running || quickTunnel.isRunning) stop()
        val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val secret = Base64.encodeToString(
            bytes,
            Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING
        )
        writeSecret(secret)
        return secret
    }

    fun startIfConfigured(): Result<Unit>? =
        if (prefs.getBoolean(KEY_AUTO_START, false)) start() else null

    @Synchronized
    fun start(): Result<Unit> {
        if (prefs.getString(KEY_MODE, MODE_PERMANENT).orEmpty() == MODE_QUICK) {
            return quickTunnel.start()
        }
        val workerUrl = prefs.getString(KEY_WORKER_URL, "").orEmpty()
        val secret = readSecret()
        if (workerUrl.isBlank()) return Result.failure(IllegalStateException("Set the Cloudflare Worker URL first."))
        if (secret.length < MIN_SECRET_LENGTH) return Result.failure(IllegalStateException("Generate and save a tunnel secret first."))
        if (!BridgeService.apiRunning) return Result.failure(IllegalStateException("Start the PocketLink storage service before the Cloudflare tunnel."))
        if (running) return Result.success(Unit)

        running = true
        reconnectAttempt = 0
        heartbeatTask?.cancel(false)
        heartbeatTask = scheduler.scheduleAtFixedRate({
            if (running) socket?.send("ping")
        }, HEARTBEAT_SECONDS, HEARTBEAT_SECONDS, TimeUnit.SECONDS)
        requestsProxied = 0L
        bytesProxied = 0L
        lastError = null
        state = STATE_CONNECTING
        connect(workerUrl, secret)
        return Result.success(Unit)
    }

    @Synchronized
    fun stop() {
        quickTunnel.stop()
        running = false
        heartbeatTask?.cancel(false)
        heartbeatTask = null
        reconnectTask?.cancel(false)
        reconnectTask = null
        state = STATE_STOPPED
        lastError = null
        socket?.close(1000, "Stopped by PocketLink host")
        socket = null
        cancelPendingCalls()
    }

    private fun connect(workerUrl: String, secret: String) {
        if (!running) return
        val wsUrl = "wss://" + workerUrl.removePrefix("https://") + TUNNEL_PATH
        val request = Request.Builder()
            .url(wsUrl)
            .header("X-PocketLink-Tunnel-Key", secret)
            .header("User-Agent", "PocketLink-Android-Host/1.0")
            .build()
        socket?.cancel()
        socket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                if (!running || socket !== webSocket) {
                    webSocket.close(1000, "Host stopped")
                    return
                }
                reconnectAttempt = 0
                state = STATE_CONNECTING
                lastError = null

                // A WebSocket handshake proves only that the Worker accepted the host.
                // Verify the complete Worker -> host -> local API path before publishing the URL.
                val healthRequest = Request.Builder().url("$workerUrl/health").get().build()
                client.newCall(healthRequest).enqueue(object : okhttp3.Callback {
                    override fun onFailure(call: okhttp3.Call, error: IOException) {
                        if (!running || socket !== webSocket) return
                        lastError = "Tunnel opened, but the PocketLink host health check failed: " +
                            (error.message ?: "No response from the local API.")
                        webSocket.close(1011, "Host health check failed")
                    }

                    override fun onResponse(call: okhttp3.Call, healthResponse: Response) {
                        val healthy = runCatching {
                            healthResponse.use { result ->
                                result.code == 200 && runCatching {
                                    val payload = JSONObject(result.body?.string().orEmpty())
                                    payload.optString("status") == "ok" &&
                                        payload.optString("service") == "pocketlink-native"
                                }.getOrDefault(false)
                            }
                        }.getOrDefault(false)
                        if (!running || socket !== webSocket) return
                        if (!healthy) {
                            lastError = "Cloudflare relay connected, but the PocketLink host API health check failed."
                            webSocket.close(1011, "Host health check failed")
                            return
                        }

                        reconnectAttempt = 0
                        state = STATE_CONNECTED
                        lastError = null
                        NativeDiagnostics.record(
                            level = "INFO",
                            category = "network",
                            component = "cloudflare_tunnel",
                            message = "Cloudflare Edge Bridge passed end-to-end host health check",
                            fields = mapOf("worker" to workerUrl)
                        )
                    }
                })
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (!running || webSocket !== socket) return
                if (text.length > MAX_FRAME_CHARS) {
                    webSocket.close(1009, "Frame too large")
                    return
                }
                val frame = runCatching { JSONObject(text) }.getOrNull() ?: return
                when (frame.optString("type")) {
                    "pong" -> Unit
                    "http_request" -> dispatchRequest(webSocket, frame)
                    "http_request_cancel" -> cancelRequest(frame.optString("id"))
                    "http_response_credit" -> responseCredits[frame.optString("id")]?.release()
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (socket !== webSocket) return
                socket = null
                cancelPendingCalls()
                if (running) {
                    val detail = lastError ?: "Cloudflare socket closed ($code)."
                    scheduleReconnect(workerUrl, secret, detail)
                }
            }

            override fun onFailure(webSocket: WebSocket, error: Throwable, response: Response?) {
                if (socket !== webSocket) return
                socket = null
                cancelPendingCalls()
                if (!running) return
                val message = when (response?.code) {
                    401 -> "Tunnel secret does not match the Cloudflare Worker TUNNEL_SECRET."
                    404 -> "Cloudflare Worker tunnel endpoint is missing. Deploy the PocketLink relay Worker."
                    else -> error.message ?: "Could not connect to Cloudflare."
                }
                if (response?.code == 401 || response?.code == 404) {
                    running = false
                    heartbeatTask?.cancel(false)
                    heartbeatTask = null
                    reconnectTask?.cancel(false)
                    reconnectTask = null
                    state = STATE_ERROR
                    lastError = message
                    NativeDiagnostics.record(
                        level = "ERROR",
                        category = "network",
                        component = "cloudflare_tunnel",
                        message = message
                    )
                } else {
                    scheduleReconnect(workerUrl, secret, message)
                }
            }
        })
    }

    private fun scheduleReconnect(workerUrl: String, secret: String, message: String) {
        if (!running) return
        state = STATE_CONNECTING
        lastError = message
        val attempt = ++reconnectAttempt
        val delaySeconds = when (attempt) {
            1 -> 2L
            2 -> 4L
            3 -> 8L
            4 -> 15L
            else -> 30L
        }
        reconnectTask?.cancel(false)
        reconnectTask = scheduler.schedule({ if (running) connect(workerUrl, secret) }, delaySeconds, TimeUnit.SECONDS)
    }

    private fun cancelPendingCalls() {
        cancelledRequests.addAll(activeRequests)
        calls.values.forEach { it.cancel() }
        calls.clear()
        responseCredits.values.forEach { it.release() }
        responseCredits.clear()
    }

    private fun cancelRequest(id: String) {
        if (!id.matches(Regex("[A-Za-z0-9-]{1,64}")) || !activeRequests.contains(id)) return
        cancelledRequests.add(id)
        calls.remove(id)?.cancel()
        responseCredits.remove(id)?.release()
    }

    private fun dispatchRequest(webSocket: WebSocket, frame: JSONObject) {
        val id = frame.optString("id").takeIf { it.matches(Regex("[A-Za-z0-9-]{1,64}")) } ?: return
        if (!activeRequests.add(id)) {
            sendError(webSocket, id, 409, "Duplicate relay request identifier.")
            return
        }
        try {
            proxyExecutor.execute { proxyRequest(webSocket, id, frame) }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            activeRequests.remove(id)
            cancelledRequests.remove(id)
            sendError(webSocket, id, 503, "PocketLink host is busy. Retry shortly.")
        }
    }

    private fun proxyRequest(webSocket: WebSocket, id: String, frame: JSONObject) {
        try {
            if (!running || webSocket !== socket || cancelledRequests.contains(id)) return
            val method = frame.optString("method", "GET").uppercase(Locale.US)
            require(method in ALLOWED_METHODS) { "HTTP method is not supported." }
            val path = CloudflareTunnelProtocol.validatePath(frame.optString("path", "/"))
            val encodedBody = frame.optString("body_b64", "")
            require(encodedBody.length <= MAX_BODY_BASE64_CHARS) { "Request body exceeds the 4 MiB relay limit." }
            val bodyBytes = if (encodedBody.isEmpty()) ByteArray(0) else Base64.decode(encodedBody, Base64.DEFAULT)
            require(bodyBytes.size <= MAX_BODY_BYTES) { "Request body exceeds the 4 MiB relay limit." }

            val headers = frame.optJSONObject("headers") ?: JSONObject()
            require(headers.length() <= MAX_HEADERS) { "Too many request headers." }
            val requestBuilder = Request.Builder().url("http://127.0.0.1:${NativeApiServer.PORT}$path")
            val keys = headers.keys()
            while (keys.hasNext()) {
                val name = keys.next()
                val value = headers.optString(name)
                if (CloudflareTunnelProtocol.isHopByHopHeader(name)) continue
                if (name.length > 128 || value.length > 8192 || value.contains('\r') || value.contains('\n')) continue
                requestBuilder.header(name, value)
            }
            requestBuilder.header("X-Forwarded-Proto", "https")
            val mediaType = headers.optString("content-type").takeIf { it.isNotBlank() }?.toMediaTypeOrNull()
            val requestBody = when (method) {
                "GET", "HEAD" -> null
                else -> bodyBytes.toRequestBody(mediaType)
            }
            requestBuilder.method(method, requestBody)
            val call = localClient.newCall(requestBuilder.build())
            calls[id] = call
            if (!running || webSocket !== socket || cancelledRequests.contains(id)) {
                call.cancel()
                return
            }
            call.execute().use { response ->
                if (webSocket !== socket || !running || cancelledRequests.contains(id)) return
                val responseHeaders = JSONObject()
                for (index in 0 until response.headers.size) {
                    val name = response.headers.name(index)
                    if (!CloudflareTunnelProtocol.isHopByHopHeader(name)) {
                        responseHeaders.put(name, response.headers.value(index))
                    }
                }
                var transferred = bodyBytes.size.toLong()
                val stream = response.body?.byteStream()
                val streamBodyAllowed = method != "HEAD" &&
                    response.code !in setOf(204, 205, 304) && stream != null
                val credits = if (streamBodyAllowed) {
                    Semaphore(0).also { responseCredits[id] = it }
                } else {
                    null
                }

                if (!webSocket.send(
                    JSONObject()
                        .put("type", "http_response_start")
                        .put("id", id)
                        .put("status", response.code)
                        .put("headers", responseHeaders)
                        .toString()
                )) return

                if (streamBodyAllowed) {
                    val buffer = ByteArray(RESPONSE_CHUNK_BYTES)
                    val creditGate = checkNotNull(credits)
                    while (running && webSocket === socket && !cancelledRequests.contains(id)) {
                        if (!creditGate.tryAcquire(RESPONSE_CREDIT_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
                            throw IOException("Timed out waiting for the client to receive the next response chunk.")
                        }
                        if (!running || webSocket !== socket || cancelledRequests.contains(id)) break
                        val count = stream!!.read(buffer)
                        if (count < 0) break
                        if (count == 0) continue
                        if (webSocket.queueSize() > MAX_SOCKET_QUEUE_BYTES) {
                            throw IOException("Cloudflare tunnel send queue is full.")
                        }
                        val chunk = Base64.encodeToString(buffer, 0, count, Base64.NO_WRAP)
                        if (!webSocket.send(
                            JSONObject()
                                .put("type", "http_response_chunk")
                                .put("id", id)
                                .put("data_b64", chunk)
                                .toString()
                        )) break
                        transferred += count
                    }
                }
                if (!cancelledRequests.contains(id) && running && webSocket === socket) {
                    webSocket.send(JSONObject().put("type", "http_response_end").put("id", id).toString())
                    requestsProxied += 1
                    bytesProxied += transferred
                }
            }
        } catch (error: Exception) {
            if (!cancelledRequests.contains(id)) {
                sendError(webSocket, id, 502, error.message ?: "Local PocketLink API request failed.")
            }
        } finally {
            calls.remove(id)
            responseCredits.remove(id)
            cancelledRequests.remove(id)
            activeRequests.remove(id)
        }
    }

    private fun sendError(webSocket: WebSocket, id: String, status: Int, message: String) {
        if (webSocket === socket && running) {
            webSocket.send(
                JSONObject()
                    .put("type", "http_response_error")
                    .put("id", id)
                    .put("status", status)
                    .put("message", message.take(400))
                    .toString()
            )
        }
    }

    private fun writeSecret(secret: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(secret.toByteArray(Charsets.UTF_8))
        val payload = "gcm:" +
            Base64.encodeToString(iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(encrypted, Base64.NO_WRAP)
        check(prefs.edit().putString(KEY_SECRET, payload).commit()) {
            "Could not persist the encrypted Cloudflare tunnel secret."
        }
    }

    private fun readSecret(): String {
        val payload = prefs.getString(KEY_SECRET, null) ?: return ""
        val parts = payload.removePrefix("gcm:").split(':')
        if (parts.size != 2 || !payload.startsWith("gcm:")) return ""
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                getOrCreateKey(),
                GCMParameterSpec(128, Base64.decode(parts[0], Base64.NO_WRAP))
            )
            String(cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP)), Charsets.UTF_8)
        }.getOrDefault("")
    }

    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    companion object {
        private const val STATE_STOPPED = "STOPPED"
        private const val STATE_CONNECTING = "CONNECTING"
        private const val STATE_CONNECTED = "CONNECTED"
        private const val STATE_ERROR = "ERROR"
        private const val PREFS_NAME = "pocketlink_cloudflare"
        private const val KEY_ALIAS = "pocketlink_cloudflare_tunnel_key"
        private const val KEY_WORKER_URL = "worker_url"
        private const val KEY_SECRET = "worker_secret_gcm"
        private const val KEY_AUTO_START = "auto_start"
        private const val KEY_MODE = "connection_mode"
        private const val MODE_PERMANENT = "permanent"
        private const val MODE_QUICK = "quick"
        private const val TUNNEL_PATH = "/__pocketlink_tunnel"
        private const val MIN_SECRET_LENGTH = 32
        private const val MAX_SECRET_LENGTH = 256
        private const val MAX_BODY_BYTES = 4 * 1024 * 1024
        private const val MAX_BODY_BASE64_CHARS = ((MAX_BODY_BYTES + 2) / 3) * 4 + 16
        private const val MAX_FRAME_CHARS = MAX_BODY_BASE64_CHARS + 16 * 1024
        private const val MAX_HEADERS = 64
        private const val RESPONSE_CHUNK_BYTES = 48 * 1024
        private const val MAX_SOCKET_QUEUE_BYTES = 4L * 1024 * 1024
        private const val HEARTBEAT_SECONDS = 25L
        private const val RESPONSE_CREDIT_TIMEOUT_SECONDS = 65L
        private val ALLOWED_METHODS = setOf("GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "PROPFIND")

        @Volatile private var instance: CloudflareEdgeTunnel? = null

        fun getInstance(context: Context): CloudflareEdgeTunnel =
            instance ?: synchronized(this) {
                instance ?: CloudflareEdgeTunnel(context).also { instance = it }
            }
    }
}

internal object CloudflareTunnelProtocol {
    fun normalizeWorkerUrl(raw: String): String {
        val clean = raw.trim().removeSuffix("/")
        require(clean.isNotBlank()) { "Enter the HTTPS URL of your deployed Cloudflare Worker." }
        val uri = URI(if (clean.startsWith("https://", ignoreCase = true)) clean else "https://$clean")
        val host = uri.host?.lowercase(Locale.US)
        require(uri.scheme.equals("https", ignoreCase = true) && !host.isNullOrBlank()) {
            "Cloudflare Worker URL must be a valid HTTPS URL."
        }
        require(uri.userInfo == null && (uri.rawPath.isNullOrEmpty() || uri.rawPath == "/")) {
            "Enter the Worker origin only, without a path."
        }
        require(uri.rawQuery == null && uri.rawFragment == null && uri.port in listOf(-1, 443)) {
            "Worker URL must not include a query, fragment or non-standard port."
        }
        require('.' in host && host != "localhost" && host != "127.0.0.1") {
            "Enter the public Cloudflare Worker hostname."
        }
        return "https://$host"
    }

    fun validatePath(path: String): String {
        require(path.startsWith("/") && !path.startsWith("//")) { "Invalid relay request path." }
        require(path.length <= 8192 && !path.contains('\\') &&
            !path.any { it == '\r' || it == '\n' || it == '\u0000' }) {
            "Invalid relay request path."
        }
        return path
    }

    fun isHopByHopHeader(name: String): Boolean = name.trim().lowercase(Locale.US) in HOP_BY_HOP_HEADERS

    private val HOP_BY_HOP_HEADERS = setOf(
        "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
        "te", "trailer", "transfer-encoding", "upgrade", "host", "content-length",
        "accept-encoding", "remote-addr", "http-client-ip", "x-real-ip",
        "x-forwarded-for", "cf-connecting-ip", "true-client-ip", "x-pocketlink-tunnel-key"
    )
}
