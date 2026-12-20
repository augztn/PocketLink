package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject
import java.net.URI

/**
 * Authenticated, stateless Streamable HTTP POST boundary for the local MCP gateway.
 *
 * This endpoint serves paired MCP clients over loopback or Tailscale. It is not a public
 * listener: the owning NanoHTTPD server still applies NetworkAccessPolicy before routing here.
 */
internal class McpHttpEndpoint(
    private val authenticator: McpBearerAuthenticator,
    private val dispatch: (JSONObject, McpBearerAuthenticator.Principal) -> JSONObject?,
    private val authRateLimiter: McpAuthRateLimiter = McpAuthRateLimiter()
) {
    internal data class Result(
        val statusCode: Int,
        val body: JSONObject? = null,
        val retryAfterSeconds: Long? = null
    )

    fun handle(
        authorizationHeader: String?,
        rawBody: String?,
        protocolVersionHeader: String? = null,
        originHeader: String? = null,
        remotePeer: String? = null
    ): Result {
        if (!originAllowed(originHeader)) return Result(403)
        val peer = remotePeer.orEmpty()
        if (!authRateLimiter.tryBeginAttempt(peer)) {
            val remaining = authRateLimiter.remainingCooldownMillis(peer)
            return Result(429, retryAfterSeconds = ((remaining + 999) / 1000).coerceAtLeast(1))
        }
        val principal = try {
            authenticator.authenticate(authorizationHeader)
        } catch (error: Exception) {
            authRateLimiter.recordFailure(peer)
            throw error
        }
        if (principal == null) {
            authRateLimiter.recordFailure(peer)
            return Result(401)
        }
        authRateLimiter.recordSuccess(peer)
        if ("read" !in principal.scopes) return Result(403)
        if (protocolVersionHeader != null && protocolVersionHeader !in SUPPORTED_HTTP_VERSIONS) {
            return Result(400)
        }

        if (rawBody == null) return Result(400)
        if (rawBody.toByteArray(Charsets.UTF_8).size > MAX_REQUEST_BYTES) return Result(413)
        if (rawBody.isBlank()) return Result(400)
        val request = try {
            JSONObject(rawBody)
        } catch (_: Exception) {
            return Result(400)
        }

        val response = try {
            dispatch(request, principal)
        } catch (_: Exception) {
            return Result(500)
        }
        return if (response == null) Result(202) else Result(200, response)
    }

    companion object {
        const val MAX_REQUEST_BYTES = 256 * 1024
        const val MAX_REQUEST_CHARS = MAX_REQUEST_BYTES

        internal fun originAllowed(origin: String?): Boolean {
            if (origin == null) return true
            if (origin == "null") return false
            return runCatching {
                val uri = URI(origin)
                val host = uri.host?.removeSurrounding("[", "]")?.lowercase()
                uri.scheme.equals("http", ignoreCase = true) &&
                    uri.userInfo == null &&
                    host in setOf("localhost", "127.0.0.1", "::1") &&
                    uri.rawPath.isNullOrEmpty() &&
                    uri.rawQuery == null &&
                    uri.rawFragment == null
            }.getOrDefault(false)
        }

        private val SUPPORTED_HTTP_VERSIONS = setOf("2025-03-26", "2025-06-18")
    }
}
