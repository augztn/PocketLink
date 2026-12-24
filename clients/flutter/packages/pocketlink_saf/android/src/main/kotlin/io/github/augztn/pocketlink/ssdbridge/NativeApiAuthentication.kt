package io.github.augztn.pocketlink.ssdbridge

import android.util.Base64

/**
 * Validates HTTP Basic or Bearer credentials before delegating password
 * verification to the salted credential store.
 */
internal class NativeApiAuthentication(
    private val username: () -> String,
    private val verifyPassword: (CharArray) -> Boolean,
    private val decodeBase64: (String) -> ByteArray = { Base64.decode(it, Base64.DEFAULT) }
) {
    fun isAuthorized(headers: Map<String, String>): Boolean {
        val header = headers["authorization"] ?: return false
        if (header.startsWith("Bearer ", ignoreCase = true)) {
            val token = header.substringAfter(' ').trim()
            if (token.isEmpty() || token.length > 256) return false
            return verifyPassword(token.toCharArray())
        }
        if (!header.startsWith("Basic ", ignoreCase = true)) return false

        val decoded = try {
            val encoded = header.substringAfter(' ').trim()
                .filterNot { it.isWhitespace() }
            String(decodeBase64(encoded), Charsets.UTF_8)
        } catch (_: IllegalArgumentException) {
            return false
        }

        val separator = decoded.indexOf(':')
        if (separator <= 0 || decoded.substring(0, separator) != username()) return false
        return verifyPassword(decoded.substring(separator + 1).toCharArray())
    }
}
