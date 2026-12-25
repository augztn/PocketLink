package io.github.augztn.pocketlink.ssdbridge

import android.util.Base64

/**
 * Validates HTTP Basic credentials, legacy host-password Bearer credentials,
 * and revocable per-device Bearer credentials.
 */
internal class NativeApiAuthentication(
    private val username: () -> String,
    private val verifyPassword: (CharArray) -> Boolean,
    private val verifyDeviceToken: (String) -> Boolean = { false },
    private val decodeBase64: (String) -> ByteArray = { Base64.decode(it, Base64.DEFAULT) }
) {
    fun isAuthorized(headers: Map<String, String>): Boolean {
        val header = headers.entries.firstOrNull { it.key.equals("authorization", ignoreCase = true) }?.value
            ?: return false
        if (header.startsWith("Bearer ", ignoreCase = true)) {
            val token = header.substringAfter(' ').trim()
            if (token.isEmpty() || token.length > MAX_BEARER_LENGTH) return false
            if (runCatching { verifyDeviceToken(token) }.getOrDefault(false)) return true
            return verifyPassword(token.toCharArray())
        }
        if (!header.startsWith("Basic ", ignoreCase = true)) return false

        val decoded = try {
            val encoded = header.substringAfter(' ').trim().filterNot { it.isWhitespace() }
            String(decodeBase64(encoded), Charsets.UTF_8)
        } catch (_: IllegalArgumentException) {
            return false
        }

        val separator = decoded.indexOf(':')
        if (separator <= 0 || decoded.substring(0, separator) != username()) return false
        return verifyPassword(decoded.substring(separator + 1).toCharArray())
    }

    fun isDeviceToken(headers: Map<String, String>): Boolean {
        val header = headers.entries.firstOrNull { it.key.equals("authorization", ignoreCase = true) }?.value
            ?: return false
        if (!header.startsWith("Bearer ", ignoreCase = true)) return false
        val token = header.substringAfter(' ').trim()
        return token.isNotEmpty() && token.length <= MAX_BEARER_LENGTH &&
            runCatching { verifyDeviceToken(token) }.getOrDefault(false)
    }

    companion object {
        private const val MAX_BEARER_LENGTH = 256
    }
}
