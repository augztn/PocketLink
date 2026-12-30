package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.MultipartBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.MediaType.Companion.toMediaType
import org.json.JSONObject
import java.net.URI
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FilterInputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.concurrent.TimeUnit

/** Authenticated Host-side pairing and narrowly allowlisted browser proxy for a Linux Agent. */
internal class NativeLinuxHostingAgentRoutes(
    private val store: LinuxHostingAgentCredentialStore,
    private val parseJsonBody: (NanoHTTPD.IHTTPSession) -> JSONObject?,
    private val parseMultipartFile: (NanoHTTPD.IHTTPSession) -> Pair<String, File>?,
    private val json: (JSONObject) -> NanoHTTPD.Response,
    private val bad: (String) -> NanoHTTPD.Response,
    private val error: (NanoHTTPD.Response.Status, String) -> NanoHTTPD.Response
) {
    private val client by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS)
            .callTimeout(20, TimeUnit.SECONDS).build()
    }
    private val backupClient by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .connectTimeout(10, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS)
            .callTimeout(15, TimeUnit.MINUTES).build()
    }

    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (session.uri == CONNECTION_PATH) return when (session.method) {
            NanoHTTPD.Method.GET -> connectionStatus()
            NanoHTTPD.Method.POST -> connect(session)
            NanoHTTPD.Method.DELETE -> disconnect()
            else -> error(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Unsupported Agent connection operation")
        }
        if (session.uri == "$PROXY_PATH/apps/restore" && session.method == NanoHTTPD.Method.POST) {
            return restoreApplication(session)
        }
        val backupDownload = Regex("^$PROXY_PATH/apps/([a-f0-9]{32})/backup$").matchEntire(session.uri)
        if (backupDownload != null && session.method == NanoHTTPD.Method.GET) {
            return downloadApplicationBackup(backupDownload.groupValues[1])
        }
        if (session.uri.startsWith("$PROXY_PATH/")) {
            val target = resolveProxyTarget(session) ?: return error(
                NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED,
                "This Agent route or HTTP method is not available through the Host proxy."
            )
            val body = if (target.method == "POST" || target.method == "PATCH") {
                val parsed = parseJsonBody(session)
                if (target.requiresBody && parsed == null) return bad("A JSON request body is required.")
                parsed
            } else null
            if (body != null && body.toString().toByteArray(StandardCharsets.UTF_8).size > MAX_REQUEST_BYTES) {
                return bad("Agent request body is too large.")
            }
            return proxy(target.path, target.method, body)
        }
        return null
    }

    private data class ProxyTarget(
        val path: String,
        val method: String,
        val requiresBody: Boolean = false
    )

    private fun resolveProxyTarget(session: NanoHTTPD.IHTTPSession): ProxyTarget? {
        val path = session.uri.removePrefix(PROXY_PATH)
        if (path == "/capabilities" && session.method == NanoHTTPD.Method.GET) {
            return ProxyTarget("/api/capabilities", "GET")
        }
        if (path == "/apps" && session.method == NanoHTTPD.Method.GET) {
            return ProxyTarget("/api/apps", "GET")
        }
        if (path == "/apps" && session.method == NanoHTTPD.Method.POST) {
            return ProxyTarget("/api/apps", "POST", requiresBody = true)
        }
        when {
            path == "/sftp/status" && session.method == NanoHTTPD.Method.GET ->
                return ProxyTarget("/api/sftp/status", "GET")
            path == "/sftp/users" && session.method == NanoHTTPD.Method.GET ->
                return ProxyTarget("/api/sftp/users", "GET")
            path == "/sftp/users" && session.method == NanoHTTPD.Method.POST ->
                return ProxyTarget("/api/sftp/users", "POST", requiresBody = true)
            path == "/sftp/enable" && session.method == NanoHTTPD.Method.POST ->
                return ProxyTarget("/api/sftp/enable", "POST")
            path == "/sftp/disable" && session.method == NanoHTTPD.Method.POST ->
                return ProxyTarget("/api/sftp/disable", "POST")
        }
        val sftpUser = Regex("^/sftp/users/([a-z][a-z0-9_-]{2,31})$").matchEntire(path)
        if (sftpUser != null) {
            val username = sftpUser.groupValues[1]
            return when (session.method) {
                NanoHTTPD.Method.PATCH -> ProxyTarget("/api/sftp/users/$username", "PATCH", requiresBody = true)
                NanoHTTPD.Method.DELETE -> ProxyTarget("/api/sftp/users/$username", "DELETE")
                else -> null
            }
        }
        val sftpUserKeys = Regex("^/sftp/users/([a-z][a-z0-9_-]{2,31})/keys$").matchEntire(path)
        if (sftpUserKeys != null) {
            val username = sftpUserKeys.groupValues[1]
            return when (session.method) {
                NanoHTTPD.Method.GET -> ProxyTarget("/api/sftp/users/$username/keys", "GET")
                NanoHTTPD.Method.POST -> ProxyTarget("/api/sftp/users/$username/keys", "POST", requiresBody = true)
                else -> null
            }
        }
        val sftpUserKey = Regex("^/sftp/users/([a-z][a-z0-9_-]{2,31})/keys/([a-f0-9]{32})$").matchEntire(path)
        if (sftpUserKey != null && session.method == NanoHTTPD.Method.DELETE) {
            val username = sftpUserKey.groupValues[1]
            val keyId = sftpUserKey.groupValues[2]
            return ProxyTarget("/api/sftp/users/$username/keys/$keyId", "DELETE")
        }
        val app = Regex("^/apps/([a-f0-9]{32})(?:/(.*))?$").matchEntire(path) ?: return null
        val appId = app.groupValues[1]
        val action = app.groupValues[2]
        if (action == "databases") {
            return when (session.method) {
                NanoHTTPD.Method.GET -> ProxyTarget("/api/apps/" + appId + "/databases", "GET")
                NanoHTTPD.Method.POST -> ProxyTarget("/api/apps/" + appId + "/databases", "POST", requiresBody = true)
                else -> null
            }
        }
        val databaseQuery = Regex("^databases/([a-z][a-z0-9_-]{0,47})/query$").matchEntire(action)
        if (databaseQuery != null && session.method == NanoHTTPD.Method.POST) {
            return ProxyTarget(
                "/api/apps/" + appId + "/databases/" + databaseQuery.groupValues[1] + "/query",
                "POST",
                requiresBody = true
            )
        }
        val databaseSchema = Regex("^databases/([a-z][a-z0-9_-]{0,47})/schema$").matchEntire(action)
        if (databaseSchema != null && session.method == NanoHTTPD.Method.GET) {
            return ProxyTarget(
                "/api/apps/" + appId + "/databases/" + databaseSchema.groupValues[1] + "/schema",
                "GET"
            )
        }
        val databaseName = Regex("^databases/([a-z][a-z0-9_-]{0,47})$").matchEntire(action)
        if (databaseName != null && session.method == NanoHTTPD.Method.DELETE) {
            return ProxyTarget("/api/apps/" + appId + "/databases/" + databaseName.groupValues[1], "DELETE")
        }
        if (action == "webhook") {
            return when (session.method) {
                NanoHTTPD.Method.GET -> ProxyTarget("/api/apps/$appId/webhook", "GET")
                NanoHTTPD.Method.POST -> ProxyTarget("/api/apps/$appId/webhook", "POST", requiresBody = true)
                NanoHTTPD.Method.DELETE -> ProxyTarget("/api/apps/$appId/webhook", "DELETE")
                else -> null
            }
        }
        if (action == "secrets") {
            return when (session.method) {
                NanoHTTPD.Method.GET -> ProxyTarget("/api/apps/$appId/secrets", "GET")
                NanoHTTPD.Method.POST -> ProxyTarget("/api/apps/$appId/secrets", "POST", requiresBody = true)
                else -> null
            }
        }
        val secretName = Regex("^secrets/([A-Z_][A-Z0-9_]{0,127})$").matchEntire(action)
        if (secretName != null && session.method == NanoHTTPD.Method.DELETE) {
            return ProxyTarget("/api/apps/$appId/secrets/${secretName.groupValues[1]}", "DELETE")
        }
        if (action == "schedules") {
            return when (session.method) {
                NanoHTTPD.Method.GET -> ProxyTarget("/api/apps/$appId/schedules", "GET")
                NanoHTTPD.Method.POST -> ProxyTarget("/api/apps/$appId/schedules", "POST", requiresBody = true)
                else -> null
            }
        }
        val scheduleId = Regex("^schedules/([a-f0-9]{32})$").matchEntire(action)
        if (scheduleId != null) {
            val id = scheduleId.groupValues[1]
            return when (session.method) {
                NanoHTTPD.Method.PATCH -> ProxyTarget("/api/apps/$appId/schedules/$id", "PATCH", requiresBody = true)
                NanoHTTPD.Method.DELETE -> ProxyTarget("/api/apps/$appId/schedules/$id", "DELETE")
                else -> null
            }
        }
        if (action == "terminal/ssh-keys") {
            return when (session.method) {
                NanoHTTPD.Method.GET -> ProxyTarget("/api/apps/$appId/terminal/ssh-keys", "GET")
                NanoHTTPD.Method.POST -> ProxyTarget("/api/apps/$appId/terminal/ssh-keys", "POST", requiresBody = true)
                else -> null
            }
        }
        val sshKey = Regex("^terminal/ssh-keys/([a-f0-9]{32})$").matchEntire(action)
        if (sshKey != null && session.method == NanoHTTPD.Method.DELETE) {
            return ProxyTarget("/api/apps/$appId/terminal/ssh-keys/${sshKey.groupValues[1]}", "DELETE")
        }
        return when {
            action.isEmpty() && session.method == NanoHTTPD.Method.DELETE ->
                ProxyTarget("/api/apps/$appId", "DELETE")
            action == "deploy/github" && session.method == NanoHTTPD.Method.POST ->
                ProxyTarget("/api/apps/$appId/deploy/github", "POST", requiresBody = true)
            action == "deploy/source/github" && session.method == NanoHTTPD.Method.POST ->
                ProxyTarget("/api/apps/$appId/deploy/source/github", "POST", requiresBody = true)
            action == "status" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/status", "GET")
            action == "logs" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/logs", "GET")
            action == "deployments" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/deployments", "GET")
            action == "builds" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/builds", "GET")
            action == "resource-limits" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/resource-limits", "GET")
            action == "resource-limits" && session.method == NanoHTTPD.Method.PUT ->
                ProxyTarget("/api/apps/$appId/resource-limits", "PUT", requiresBody = true)
            action == "resource-limits" && session.method == NanoHTTPD.Method.DELETE ->
                ProxyTarget("/api/apps/$appId/resource-limits", "DELETE")
            action == "health-recovery" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/health-recovery", "GET")
            action == "health-recovery" && session.method == NanoHTTPD.Method.PUT ->
                ProxyTarget("/api/apps/$appId/health-recovery", "PUT", requiresBody = true)
            action == "health-check" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/health-check", "GET")
            action == "health-check" && session.method == NanoHTTPD.Method.PUT ->
                ProxyTarget("/api/apps/$appId/health-check", "PUT", requiresBody = true)
            action == "health-check" && session.method == NanoHTTPD.Method.DELETE ->
                ProxyTarget("/api/apps/$appId/health-check", "DELETE")
            action == "metrics" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/metrics", "GET")
            action == "metrics/history" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/metrics/history", "GET")
            action == "alerts" && session.method == NanoHTTPD.Method.GET ->
                ProxyTarget("/api/apps/$appId/alerts", "GET")
            action in setOf("start", "stop", "restart") && session.method == NanoHTTPD.Method.POST ->
                ProxyTarget("/api/apps/$appId/$action", "POST")
            action == "domain" && session.method == NanoHTTPD.Method.POST ->
                ProxyTarget("/api/apps/$appId/domain", "POST", requiresBody = true)
            action == "domain" && session.method == NanoHTTPD.Method.DELETE ->
                ProxyTarget("/api/apps/$appId/domain", "DELETE")
            action == "rollback" && session.method == NanoHTTPD.Method.POST ->
                ProxyTarget("/api/apps/$appId/rollback", "POST", requiresBody = true)
            else -> null
        }
    }

    private fun downloadApplicationBackup(appId: String): NanoHTTPD.Response {
        val config = store.read()
            ?: return error(NanoHTTPD.Response.Status.CONFLICT, "Connect a Linux Hosting Agent first.")
        val request = request(config.endpoint, "/api/apps/$appId/backup", config.token)
            ?: return error(BAD_GATEWAY, "Stored Agent endpoint is invalid.")
        val upstream = try { backupClient.newCall(request).execute() } catch (_: Exception) {
            return error(NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE, "Linux Hosting Agent is unreachable.")
        }
        if (upstream.code !in 200..299) {
            upstream.close()
            return error(BAD_GATEWAY, "Linux Hosting Agent backup failed (HTTP ${upstream.code}).")
        }
        val body = upstream.body
        if (body == null || body.contentLength() > MAX_BACKUP_BYTES) {
            upstream.close()
            return error(BAD_GATEWAY, "Linux Hosting Agent returned an invalid or oversized backup.")
        }
        val length = body.contentLength()
        val stream = object : FilterInputStream(body.byteStream()) {
            private var transferred = 0L
            override fun read(): Int {
                val value = super.read()
                if (value >= 0 && ++transferred > MAX_BACKUP_BYTES) throw IOException("Backup exceeds the 1 GiB transfer limit.")
                return value
            }
            override fun read(buffer: ByteArray, offset: Int, count: Int): Int {
                val read = super.read(buffer, offset, count)
                if (read > 0) {
                    transferred += read
                    if (transferred > MAX_BACKUP_BYTES) throw IOException("Backup exceeds the 1 GiB transfer limit.")
                }
                return read
            }
            override fun close() {
                try { super.close() } finally { upstream.close() }
            }
        }
        val response = if (length >= 0) {
            NanoHTTPD.newFixedLengthResponse(NanoHTTPD.Response.Status.OK, "application/zip", stream, length)
        } else {
            NanoHTTPD.newChunkedResponse(NanoHTTPD.Response.Status.OK, "application/zip", stream)
        }
        response.addHeader("Content-Disposition", "attachment; filename=\"pocketlink-$appId-backup.zip\"")
        response.addHeader("X-Content-Type-Options", "nosniff")
        return response.noStore()
    }

    private fun restoreApplication(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val config = store.read()
            ?: return error(NanoHTTPD.Response.Status.CONFLICT, "Connect a Linux Hosting Agent first.")
        val contentLength = session.headers["content-length"]?.toLongOrNull()
            ?: return bad("A bounded multipart ZIP upload is required.")
        if (contentLength <= 0 || contentLength > MAX_BACKUP_BYTES + MAX_MULTIPART_OVERHEAD) {
            return bad("Backup upload must not exceed 1 GiB.")
        }
        if (session.headers["content-type"]?.startsWith("multipart/form-data", ignoreCase = true) != true) {
            return bad("Backup restore requires a multipart/form-data ZIP upload.")
        }
        val upload = try { parseMultipartFile(session) } catch (_: Exception) {
            return bad("Could not parse the multipart backup upload.")
        } ?: return bad("A multipart ZIP file field is required.")
        val (filename, file) = upload
        try {
            if (!filename.lowercase().endsWith(".zip") || !file.isFile || file.length() <= 0L ||
                file.length() > MAX_BACKUP_BYTES) {
                return bad("Upload a valid PocketLink ZIP backup no larger than 1 GiB.")
            }
            val multipart = MultipartBody.Builder().setType(MultipartBody.FORM)
                .addFormDataPart("file", "pocketlink-application-backup.zip",
                    file.asRequestBody("application/zip".toMediaType()))
                .build()
            val request = Request.Builder().url(config.endpoint + "/api/apps/restore")
                .header("Authorization", "Bearer ${config.token}")
                .header("Accept", "application/json")
                .post(multipart).build()
            val upstream = try { backupClient.newCall(request).execute() } catch (_: Exception) {
                return error(NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE, "Linux Hosting Agent is unreachable.")
            }
            upstream.use {
                if (it.code == 401 || it.code == 403) {
                    return error(BAD_GATEWAY, "Linux Hosting Agent rejected the stored credential.")
                }
                if (it.code !in 200..299) {
                    return error(BAD_GATEWAY, "Linux Hosting Agent restore failed (HTTP ${it.code}).")
                }
                val bytes = readBody(it)
                    ?: return error(BAD_GATEWAY, "Linux Hosting Agent returned an oversized restore response.")
                return NanoHTTPD.newFixedLengthResponse(NanoHTTPD.Response.Status.OK,
                    "application/json; charset=utf-8", String(bytes, StandardCharsets.UTF_8)).noStore()
            }
        } finally {
            runCatching { file.delete() }
        }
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
                return error(BAD_GATEWAY, "Agent returned an invalid capability response.")
            }
            val capabilities = try { JSONObject(String(bytes, StandardCharsets.UTF_8)) } catch (_: Exception) {
                return error(BAD_GATEWAY, "Agent returned malformed capability data.")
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

    private fun proxy(path: String, method: String, body: JSONObject?): NanoHTTPD.Response {
        val config = store.read() ?: return error(NanoHTTPD.Response.Status.CONFLICT, "Connect a Linux Hosting Agent first.")
        val request = request(config.endpoint, path, config.token, method, body)
            ?: return error(BAD_GATEWAY, "Stored Agent endpoint is invalid.")
        val upstream = try { client.newCall(request).execute() } catch (_: Exception) {
            return error(NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE, "Linux Hosting Agent is unreachable.")
        }
        upstream.use {
            if (it.code == 401 || it.code == 403) {
                return error(BAD_GATEWAY, "Linux Hosting Agent rejected the stored credential.")
            }
            if (it.code !in 200..299) {
                return error(BAD_GATEWAY, "Linux Hosting Agent request failed (HTTP ${it.code}).")
            }
            val bytes = readBody(it)
            if (bytes == null) {
                return error(BAD_GATEWAY, "Linux Hosting Agent returned an oversized response.")
            }
            return NanoHTTPD.newFixedLengthResponse(NanoHTTPD.Response.Status.OK,
                "application/json; charset=utf-8", String(bytes, StandardCharsets.UTF_8)).noStore()
        }
    }

    private fun request(
        endpoint: String,
        path: String,
        token: String,
        method: String = "GET",
        body: JSONObject? = null
    ): Request? {
        val url = endpoint + path
        val builder = Request.Builder().url(url)
            .header("Authorization", "Bearer $token")
            .header("Accept", "application/json")
        return when (method) {
            "GET" -> builder.get().build()
            "DELETE" -> builder.delete().build()
            "POST" -> {
                val bytes = body?.toString()?.toByteArray(StandardCharsets.UTF_8) ?: ByteArray(0)
                builder.post(bytes.toRequestBody("application/json; charset=utf-8".toMediaType())).build()
            }
            "PUT" -> {
                val bytes = body?.toString()?.toByteArray(StandardCharsets.UTF_8) ?: ByteArray(0)
                builder.put(bytes.toRequestBody("application/json; charset=utf-8".toMediaType())).build()
            }
            "PATCH" -> {
                val bytes = body?.toString()?.toByteArray(StandardCharsets.UTF_8) ?: ByteArray(0)
                builder.patch(bytes.toRequestBody("application/json; charset=utf-8".toMediaType())).build()
            }
            else -> null
        }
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
        private const val MAX_REQUEST_BYTES = 32 * 1024
        private const val MAX_BACKUP_BYTES = 1024L * 1024L * 1024L
        private const val MAX_MULTIPART_OVERHEAD = 1024L * 1024L
        private val BAD_GATEWAY = NanoHTTPD.Response.Status.lookup(502) ?: NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE
        private val LOCAL_HTTP_HOSTS = setOf("localhost", "127.0.0.1", "::1")
    }
}
