// SPDX-License-Identifier: GPL-3.0-only
package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.os.Build
import android.os.SystemClock
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Runs the official cloudflared Quick Tunnel connector for the app's installed Android ABI.
 * The public URL is withheld until it reaches this device's native API health endpoint.
 */
internal class CloudflareQuickTunnel(context: Context) {
    private val appContext = context.applicationContext
    private val scheduler = Executors.newSingleThreadScheduledExecutor()
    private val outputReader = Executors.newSingleThreadExecutor()
    private val healthClient = OkHttpClient.Builder()
        .connectTimeout(8, TimeUnit.SECONDS)
        .readTimeout(8, TimeUnit.SECONDS)
        .callTimeout(12, TimeUnit.SECONDS)
        .followRedirects(false)
        .retryOnConnectionFailure(false)
        .build()

    @Volatile private var process: Process? = null
    @Volatile private var running = false
    @Volatile private var state = STATE_STOPPED
    @Volatile private var lastError: String? = null
    @Volatile private var candidateUrl: String? = null
    @Volatile private var verifiedUrl: String? = null
    @Volatile private var healthTask: ScheduledFuture<*>? = null
    @Volatile private var startedAtElapsedMs: Long? = null
    @Volatile private var candidateDetectedAtElapsedMs: Long? = null

    val isRunning: Boolean get() = running

    fun statusSnapshot(): Map<String, Any?> = mapOf(
        "state" to state,
        "connected" to (state == STATE_CONNECTED),
        "running" to running,
        "publicUrl" to verifiedUrl.takeIf { state == STATE_CONNECTED },
        "lastError" to lastError
    )

    @Synchronized
    fun start(): Result<Unit> {
        if (running && process?.isAlive == true) return Result.success(Unit)
        if (!BridgeService.apiRunning) {
            return Result.failure(IllegalStateException("Set the Native server password (at least 12 characters) and start the PocketLink host service before Quick Connect."))
        }
        val installedAbi = CloudflareQuickTunnelRuntime.selectAbi(Build.SUPPORTED_ABIS)
            ?: return failStart(
                "Quick Connect is not packaged for this Android ABI. Detected device ABIs: ${Build.SUPPORTED_ABIS.joinToString()}; supported ABIs: arm64-v8a, x86_64."
            )
        val executable = File(appContext.applicationInfo.nativeLibraryDir, "libcloudflared.so")
        if (!executable.isFile || !executable.canExecute()) {
            return failStart(
                "The Quick Connect runtime for $installedAbi is missing or not executable. Update PocketLink to a build that includes its cloudflared runtime."
            )
        }

        return try {
            verifiedUrl = null
            candidateUrl = null
            startedAtElapsedMs = SystemClock.elapsedRealtime()
            candidateDetectedAtElapsedMs = null
            lastError = null
            state = STATE_CONNECTING
            running = true
            CloudflareNetworkDiagnostics.recordSnapshot(appContext, "quick_tunnel_start")
            val home = File(appContext.filesDir, "cloudflared").apply { mkdirs() }
            val processBuilder = ProcessBuilder(
                executable.absolutePath,
                "--no-autoupdate",
                "tunnel",
                "--url", "http://127.0.0.1:${NativeApiServer.PORT}",
                "--protocol", "http2",
                "--loglevel", "info"
            ).redirectErrorStream(true).directory(home)
            processBuilder.environment()["HOME"] = home.absolutePath
            processBuilder.environment()["TMPDIR"] = appContext.cacheDir.absolutePath
            val started = processBuilder.start()
            process = started
            outputReader.execute { readOutput(started) }
            NativeDiagnostics.record(
                level = "INFO",
                category = "network",
                component = "cloudflare_quick_tunnel",
                message = "Cloudflare Quick Tunnel process started"
            )
            Result.success(Unit)
        } catch (error: Exception) {
            running = false
            state = STATE_ERROR
            lastError = "Could not launch cloudflared: ${error.message ?: error.javaClass.simpleName}"
            Result.failure(error)
        }
    }

    @Synchronized
    fun stop() {
        if (!running && process == null && state == STATE_STOPPED) return
        running = false
        healthTask?.cancel(false)
        healthTask = null
        candidateUrl = null
        verifiedUrl = null
        state = STATE_STOPPED
        lastError = null
        val stopping = process
        process = null
        if (stopping != null) {
            stopping.destroy()
            scheduler.execute {
                runCatching {
                    if (!stopping.waitFor(3, TimeUnit.SECONDS)) stopping.destroyForcibly()
                }
            }
        }
        NativeDiagnostics.record(
            level = "INFO",
            category = "network",
            component = "cloudflare_quick_tunnel",
            message = "Cloudflare Quick Tunnel stopped"
        )
    }

    private fun failStart(message: String): Result<Unit> {
        running = false
        state = STATE_ERROR
        lastError = message
        return Result.failure(IllegalStateException(message))
    }

    private fun readOutput(started: Process) {
        try {
            started.inputStream.bufferedReader(Charsets.UTF_8).useLines { lines ->
                lines.forEach { line ->
                    if (!running || process !== started) return@forEach
                    val match = CloudflareQuickTunnelProtocol.extractUrl(line) ?: return@forEach
                    acceptCandidate(match)
                }
            }
            val exitCode = started.waitFor()
            if (running && process === started) {
                fail("cloudflared exited before the tunnel was stopped (exit code $exitCode).")
            }
        } catch (error: Exception) {
            if (running && process === started) {
                fail("cloudflared output ended unexpectedly: ${error.message ?: "unknown error"}")
            }
        }
    }

    @Synchronized
    private fun acceptCandidate(url: String) {
        if (!running || candidateUrl != null) return
        val candidate = url.trimEnd('/')
        candidateUrl = candidate
        candidateDetectedAtElapsedMs = SystemClock.elapsedRealtime()
        NativeDiagnostics.record(
            level = "INFO",
            category = "network",
            component = "cloudflare_quick_tunnel",
            message = "Quick Tunnel URL detected; beginning public host verification",
            fields = mapOf(
                "tunnel_startup_elapsed_ms" to startedAtElapsedMs?.let { candidateDetectedAtElapsedMs!! - it }
            )
        )
        healthTask = scheduler.schedule(
            { verifyHealth(candidate, 0) },
            0,
            TimeUnit.SECONDS
        )
    }

    private fun verifyHealth(url: String, attempt: Int) {
        if (!running || candidateUrl != url) return
        val result = try {
            val request = Request.Builder().url("$url/health").get().build()
            healthClient.newCall(request).execute().use { response ->
                val body = response.body?.string().orEmpty()
                val healthy = CloudflareQuickTunnelProtocol.isHealthy(response.code, body)
                HealthCheckResult(
                    healthy = healthy,
                    statusCode = response.code,
                    contentType = response.header("Content-Type"),
                    bodyLength = body.length,
                    failureReason = if (healthy) null else if (response.code != 200) "unexpected_http_status" else "unexpected_health_response"
                )
            }
        } catch (error: Exception) {
            val failureReason = when (error) {
                is java.net.UnknownHostException -> "dns_resolution_failed"
                is java.net.SocketTimeoutException -> "request_timeout"
                else -> "request_exception"
            }
            HealthCheckResult(
                healthy = false,
                failureReason = failureReason,
                errorType = error.javaClass.simpleName,
                errorMessage = error.message?.take(MAX_ERROR_MESSAGE_LENGTH)
            )
        }

        if (!running || candidateUrl != url) return
        if (result.healthy) {
            verifiedUrl = url
            state = STATE_CONNECTED
            lastError = null
            healthTask = scheduler.schedule(
                { verifyHealth(url, 0) },
                HEALTH_MONITOR_SECONDS,
                TimeUnit.SECONDS
            )
            NativeDiagnostics.record(
                level = "INFO",
                category = "network",
                component = "cloudflare_quick_tunnel",
                message = "Quick Tunnel passed the public PocketLink host health check",
                fields = mapOf(
                    "attempt" to attempt + 1,
                    "http_status" to result.statusCode,
                    "content_type" to result.contentType,
                    "response_body_length" to result.bodyLength,
                    "public_verification_elapsed_ms" to candidateDetectedAtElapsedMs?.let {
                        SystemClock.elapsedRealtime() - it
                    },
                    "total_startup_elapsed_ms" to startedAtElapsedMs?.let {
                        SystemClock.elapsedRealtime() - it
                    }
                )
            )
        } else {
            if (result.failureReason == "dns_resolution_failed" && attempt == 0) {
                CloudflareNetworkDiagnostics.recordSnapshot(appContext, "quick_tunnel_dns_failure")
            }
            NativeDiagnostics.record(
                level = "WARN",
                category = "network",
                component = "cloudflare_quick_tunnel",
                message = "Quick Tunnel public health check failed",
                fields = mapOf(
                    "attempt" to attempt + 1,
                    "max_attempts" to MAX_HEALTH_ATTEMPTS + 1,
                    "reason" to result.failureReason,
                    "http_status" to result.statusCode,
                    "content_type" to result.contentType,
                    "response_body_length" to result.bodyLength,
                    "error_type" to result.errorType,
                    "error_message" to result.errorMessage,
                    "verification_elapsed_ms" to candidateDetectedAtElapsedMs?.let {
                        SystemClock.elapsedRealtime() - it
                    }
                )
            )
            if (attempt >= MAX_HEALTH_ATTEMPTS) {
                if (result.failureReason == "dns_resolution_failed") {
                    state = STATE_ERROR
                    verifiedUrl = null
                    lastError = CloudflareQuickTunnelProtocol.dnsResolutionFailureMessage()
                    NativeDiagnostics.record(
                        level = "WARN",
                        category = "network",
                        component = "cloudflare_quick_tunnel",
                        message = "Quick Tunnel remains active while system DNS verification recovers",
                        fields = mapOf(
                            "retry_interval_seconds" to DNS_RECOVERY_RETRY_SECONDS,
                            "candidate_hostname" to runCatching { java.net.URI(url).host }.getOrNull()
                        )
                    )
                    healthTask = scheduler.schedule(
                        { verifyHealth(url, 0) },
                        DNS_RECOVERY_RETRY_SECONDS,
                        TimeUnit.SECONDS
                    )
                } else {
                    val reason = when (result.failureReason) {
                        "unexpected_http_status" -> "HTTP ${result.statusCode ?: "unknown"}"
                        "unexpected_health_response" -> "unexpected response from the PocketLink health endpoint"
                        "request_timeout" -> "network request timed out"
                        else -> "network request failed (${result.errorType ?: "unknown error"})"
                    }
                    fail("Cloudflare created a Quick Tunnel URL, but public health verification failed: $reason.")
                }
            } else {
                if (state == STATE_CONNECTED) {
                    state = STATE_CONNECTING
                    verifiedUrl = null
                }
                healthTask = scheduler.schedule(
                    { verifyHealth(url, attempt + 1) },
                    HEALTH_RETRY_SECONDS,
                    TimeUnit.SECONDS
                )
            }
        }
    }

    private data class HealthCheckResult(
        val healthy: Boolean,
        val statusCode: Int? = null,
        val contentType: String? = null,
        val bodyLength: Int? = null,
        val failureReason: String? = null,
        val errorType: String? = null,
        val errorMessage: String? = null
    )
    @Synchronized
    private fun fail(message: String) {
        if (!running) return
        running = false
        state = STATE_ERROR
        lastError = message
        verifiedUrl = null
        candidateUrl = null
        healthTask?.cancel(false)
        healthTask = null
        val failedProcess = process
        process = null
        failedProcess?.destroy()
        failedProcess?.let { stopping ->
            scheduler.execute {
                runCatching {
                    if (!stopping.waitFor(3, TimeUnit.SECONDS)) stopping.destroyForcibly()
                }
            }
        }
        NativeDiagnostics.record(
            level = "ERROR",
            category = "network",
            component = "cloudflare_quick_tunnel",
            message = message,
            fields = mapOf(
                "total_startup_elapsed_ms" to startedAtElapsedMs?.let {
                    SystemClock.elapsedRealtime() - it
                }
            )
        )
    }

    companion object {
        private const val STATE_STOPPED = "STOPPED"
        private const val STATE_CONNECTING = "CONNECTING"
        private const val STATE_CONNECTED = "CONNECTED"
        private const val STATE_ERROR = "ERROR"
        private const val MAX_HEALTH_ATTEMPTS = 30
        private const val MAX_ERROR_MESSAGE_LENGTH = 240
        private const val HEALTH_RETRY_SECONDS = 2L
        private const val HEALTH_MONITOR_SECONDS = 30L
        private const val DNS_RECOVERY_RETRY_SECONDS = 30L
    }
}

internal object CloudflareQuickTunnelRuntime {
    private val SUPPORTED_ABIS = setOf("arm64-v8a", "x86_64")

    fun selectAbi(supportedAbis: Array<String>): String? =
        supportedAbis.firstOrNull { it in SUPPORTED_ABIS }
}

internal object CloudflareQuickTunnelProtocol {
    private val URL_PATTERN = Regex(
        "https://[a-z0-9-]+\\.trycloudflare\\.com(?=$|[\\s/?:,;)])",
        RegexOption.IGNORE_CASE
    )

    fun extractUrl(line: String): String? = URL_PATTERN.find(line)?.value?.trimEnd('/')

    fun dnsResolutionFailureMessage(): String =
        "The assigned Quick Tunnel hostname is not resolving yet. This can be caused by delayed Cloudflare DNS publication or the network DNS resolver. PocketLink is keeping the tunnel running and will retry automatically every 30 seconds. Do not restart Quick Connect while waiting; restarting creates a new temporary hostname."

    fun isHealthy(statusCode: Int, body: String): Boolean {
        if (statusCode != 200) return false
        return runCatching {
            val payload = JSONObject(body)
            payload.optString("status") == "ok" &&
                payload.optString("service") == "pocketlink-native"
        }.getOrDefault(false)
    }
}
