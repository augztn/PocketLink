package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject

/**
 * Authenticated, stateless Streamable HTTP POST boundary for the local MCP gateway.
 *
 * This endpoint is intended for a local tunnel runtime. It is not a public listener:
 * the owning NanoHTTPD server still applies NetworkAccessPolicy before routing here.
 */
internal class McpHttpEndpoint(
    private val authenticator: McpBearerAuthenticator,
    private val dispatch: (JSONObject, McpBearerAuthenticator.Principal) -> JSONObject?
) {
    internal data class Result(val statusCode: Int, val body: JSONObject? = null)

    fun handle(authorizationHeader: String?, rawBody: String?): Result {
        val principal = authenticator.authenticate(authorizationHeader)
            ?: return Result(401)
        if ("read" !in principal.scopes) return Result(403)

        if (rawBody.isNullOrBlank()) return Result(400)
        if (rawBody.length > MAX_REQUEST_CHARS) return Result(413)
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
        const val MAX_REQUEST_CHARS = 256 * 1024
    }
}
