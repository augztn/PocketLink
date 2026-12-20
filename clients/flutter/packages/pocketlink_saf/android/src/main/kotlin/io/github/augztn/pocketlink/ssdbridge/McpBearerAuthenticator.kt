package io.github.augztn.pocketlink.ssdbridge

/**
 * Converts one HTTP Authorization header value into a verified MCP principal.
 *
 * The HTTP transport must reject duplicate Authorization headers before calling
 * this adapter. The bearer token is never copied into the returned principal.
 */
internal class McpBearerAuthenticator(
    private val identities: McpClientIdentityStore
) {
    internal data class Principal(
        val clientId: String,
        val label: String,
        val scopes: Set<String>
    )

    fun authenticate(authorizationHeader: String?): Principal? {
        val header = authorizationHeader ?: return null
        if (header.length !in MIN_HEADER_LENGTH..MAX_HEADER_LENGTH ||
            !header.regionMatches(0, BEARER_PREFIX, 0, BEARER_PREFIX.length, ignoreCase = true)
        ) return null

        val token = header.substring(BEARER_PREFIX.length)
        if (token.isEmpty() || token.any(Char::isWhitespace)) return null

        val client = identities.authenticate(token) ?: return null
        return Principal(client.id, client.label, client.scopes.toSet())
    }

    private companion object {
        const val BEARER_PREFIX = "Bearer "
        const val MIN_HEADER_LENGTH = BEARER_PREFIX.length + 1
        const val MAX_HEADER_LENGTH = 128
    }
}
