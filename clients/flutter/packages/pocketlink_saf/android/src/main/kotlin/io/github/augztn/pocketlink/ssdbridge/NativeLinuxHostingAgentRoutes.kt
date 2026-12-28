package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.net.URI
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets
import java.util.concurrent.TimeUnit

/** Authenticated Host-side pairing and read-only browser proxy for a Linux Agent. */
internal class NativeLinuxHostingAgentRoutes(
    private val store: LinuxHostingAgentCredentialStore,
    private val parseJsonBody: (NanoHTTPD.IHTTPSession) -> JSONObject?,
    private val json: (JSONObject) -> NanoHTTPD.Response,
    private val bad: (String) -> NanoHTTPD.Response,
    private val error: (NanoHTTPD.Response.Status, String) -> NanoHTTPD.Response
) {
    private val client by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS)
            .callTimeout(20, TimeUnit.SECONDS).build()
    }

    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (session.uri == CONNECTION_PATH) return when (session.method) {
            NanoHTTPD.Method.GET -> connectionStatus()
            NanoHTTPD.Method.POST -> connect(session)
            NanoHTTPD.Method.DELETE -> disconnect()
            else -> error(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Unsupported Agent connection operation")
        }
        val upstreamPath = when {
            session.uri == "$PROXY_PATH/capabilities" && session.method == NanoHTTPD.Method.GET -> "/api/capabilities"
            session.uri == "$PROXY_PATH/apps" && session.method == NanoHTTPD.Method.GET -> "/api/apps"
            session.uri.startsWith("$PROXY_PATH/") ->
                return error(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Only Agent capabilities and application listing are available through this proxy")
            else -> return null
        }
        return proxy(upstreamPath)
    }

    private fun connectionStatus(): NanoHTTPD.Response {
        val config = store.read()
        return json(JSONObject().put("connected", config != null)
            .put("endpoint", config?.endpoint ?: JSONObject.NULL)).noStore()
    }

    private fun connect(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val body = parseJsonBody(session) ?: return bad("A JSON Agent connection body is required")
        val endpoint = body.optString("endpoint").trim().trimEnd('/')
        val token = body.optString("token").trim()
        if (!isValidEndpoint(endpoint)) return bad("Use an HTTPS Agent URL without credentials, path, query or fragment. HTTP is allowed only for localhost.")
        if (!isValidToken(token)) return bad("The Agent bearer token must be at least 32 characters without whitespace.")
        val probe = request(endpoint, "/api/capabilities", token) ?: return bad("Invalid Agent URL")
        val response = try { client.newCall(probe).execute() } catch (_: Exception) {
            return error(NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE, "Could not reach the Linux Hosting Agent.")
        }
        response.use {
            if (!it.isSuccessful || it.code != 200) {
                return error(BAD_GATEWAY, "Agent authentication or capability check failed (HTTP ${it.code}).")
            }
            val bytes = readBody(it)
            if (bytes == null || bytes.isEmpty()) {
                return error(NanoHTTPD.Response.Status.BAD_GATEWAY, "Agent returned an invalid capability response.")
            }
            val capabilities = try { JSONObject(String(bytes, StandardCharsets.UTF_8)) } catch (_: Exception) {
                return error(NanoHTTPD.Response.Status.BAD_GATEWAY, "Agent returned malformed capability data.")
            }
            return try {
                store.save(endpoint, token)
                json(JSONObject().put("connected", true).put("endpoint", endpoint)
                    .put("capabilities", capabilities)).noStore()
            } catch (failure: Exception) {
                error(NanoHTTPD.Response.Status.INTERNAL_ERROR, failure.message ?: "Could not securely save Agent credentials.")
            }
        }
    }

    private fun disconnect(): NanoHTTPD.Response = try {
        store.clear()
        json(JSONObject().put("disconnected", true)).noStore()
    } catch (_: Exception) {
        error(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not clear Agent credentials.")
    }

    private fun proxy(path: String): NanoHTTPD.Response {
        val config = store.read() ?: return error(NanoHTTPD.Response.Status.CONFLICT, "Connect a Linux Hosting Agent first.")
        val request = request(config.endpoint, path, config.token)
            ?: return error(NanoHTTPD.Response.Status.BAD_GATEWAY, "Stored Agent endpoint is invalid.")
        val upstream = try { client.newCall(request).execute() } catch (_: Exception) {
            return error(NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE, "Linux Hosting Agent is unreachable.")
        }
        upstream.use {
            if (it.code == 401 || it.code == 403) {
                return error(NanoHTTPD.Response.Status.BAD_GATEWAY, "Linux Hosting Agent rejected the stored credential.")
            }
            if (it.code != 200) {
                return error(NanoHTTPD.Response.Status.BAD_GATEWAY, "Linux Hosting Agent request failed (HTTP ${it.code}).")
            }
            val bytes = readBody(it)
            if (bytes == null || bytes.isEmpty()) {
                return error(NanoHTTPD.Response.Status.BAD_GATEWAY, "Linux Hosting Agent returned an invalid or oversized response.")
            }
            return NanoHTTPD.newFixedLengthResponse(NanoHTTPD.Response.Status.OK,
                "application/json; charset=utf-8", String(bytes, StandardCharsets.UTF_8)).noStore()
        }
    }

    private fun request(endpoint: String, path: String, token: String): Request? {
        val uri = runCatching { URI(endpoint) }.getOrNull() ?: return null
        val url = runCatching {
            endpoint + path
        }.getOrNull() ?: return null
        return Request.Builder().url(url).header("Authorization", "Bearer $token")
            .header("Accept", "application/json").get().build()
    }

    private fun readBody(response: okhttp3.Response): ByteArray? {
        val body = response.body ?: return null
        if (body.contentLength() > MAX_RESPONSE_BYTES) return null
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        return try {
            body.byteStream().use { input ->
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (output.size() + count > MAX_RESPONSE_BYTES) return null
                    output.write(buffer, 0, count)
                }
            }
            output.toByteArray()
        } catch (_: Exception) {
            null
        }
    }

    private fun isValidEndpoint(value: String): Boolean {
        val uri = runCatching { URI(value) }.getOrNull() ?: return false
        if (!uri.isAbsolute || uri.rawAuthority == null || uri.userInfo != null ||
            uri.rawQuery != null || uri.rawFragment != null ||
            (uri.rawPath != null && uri.rawPath.isNotEmpty() && uri.rawPath != "/")) return false
        val scheme = uri.scheme?.lowercase() ?: return false
        val host = uri.host?.lowercase() ?: return false
        return host.isNotBlank() && (scheme == "https" ||
            (scheme == "http" && host in LOCAL_HTTP_HOSTS))
    }

    private fun isValidToken(value: String): Boolean =
        value.length >= 32 && value.none(Char::isWhitespace) && '\u0000' !in value

    private fun NanoHTTPD.Response.noStore(): NanoHTTPD.Response = apply {
        addHeader("Cache-Control", "no-store")
        addHeader("Pragma", "no-cache")
    }

    companion object {
        private const val CONNECTION_PATH = "/api/hosting-agent/connection"
        private const val PROXY_PATH = "/api/hosting-agent/proxy"
        private const val MAX_RESPONSE_BYTES = 1024 * 1024
        private val BAD_GATEWAY = NanoHTTPD.Response.Status.lookup(502) ?: NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE
        private val LOCAL_HTTP_HOSTS = setOf("localhost", "127.0.0.1", "::1")
    }
}
