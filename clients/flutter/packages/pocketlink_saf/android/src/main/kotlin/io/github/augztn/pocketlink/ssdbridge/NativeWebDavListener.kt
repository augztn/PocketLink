package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD

/**
 * Dedicated WebDAV listener on port 8081. Cleartext access is restricted to
 * loopback and Tailscale peers; the existing port-8000 listener is unchanged.
 */
internal class NativeWebDavListener(
    port: Int,
    private val authenticate: (Map<String, String>) -> Boolean,
    private val rateLimiter: PeerAuthRateLimiter,
    private val serveRoutes: (NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response
) : NanoHTTPD("0.0.0.0", port) {

    override fun serve(session: IHTTPSession): Response {
        val peer = session.remoteIpAddress
        if (!NetworkAccessPolicy.allowsCleartextPeer(peer)) {
            return response(Response.Status.FORBIDDEN, "Cleartext WebDAV access is limited to localhost and Tailscale peers")
        }

        val authorization = session.headers["authorization"]
        val hasCredentials = authorization?.startsWith("Basic ", ignoreCase = true) == true ||
            authorization?.startsWith("Bearer ", ignoreCase = true) == true
        val reserved = hasCredentials && rateLimiter.tryBeginAttempt(peer)
        if (hasCredentials && !reserved) {
            val remaining = rateLimiter.remainingCooldownMillis(peer)
            val retryAfter = ((remaining + 999) / 1000).coerceAtLeast(1)
            return response(
                Response.Status.lookup(429) ?: Response.Status.SERVICE_UNAVAILABLE,
                "Too many failed authentication attempts. Retry later."
            ).apply { addHeader("Retry-After", retryAfter.toString()) }
        }

        val authorized = try {
            authenticate(session.headers)
        } catch (error: Exception) {
            if (reserved) rateLimiter.recordFailure(peer)
            throw error
        }
        if (!authorized) {
            if (reserved) rateLimiter.recordFailure(peer)
            return response(Response.Status.UNAUTHORIZED, "Unauthorized")
                .apply { addHeader("WWW-Authenticate", "Basic realm=\"PocketLink WebDAV\"") }
        }
        if (reserved) rateLimiter.recordSuccess(peer)

        return serveRoutes(session).apply {
            addHeader("X-Content-Type-Options", "nosniff")
            addHeader("Cache-Control", "private, no-store")
        }
    }

    private fun response(status: Response.Status, message: String): Response =
        newFixedLengthResponse(status, "text/plain; charset=utf-8", message).apply {
            addHeader("X-Content-Type-Options", "nosniff")
            addHeader("Cache-Control", "no-store")
        }
}
