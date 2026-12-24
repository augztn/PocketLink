package io.github.augztn.pocketlink.ssdbridge

import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

/**
 * Read-only bearer-token grants for externally shared media.
 *
 * Only token hashes are persisted. A grant identifies a path beneath either
 * PocketLink internal shared storage (null volumeId) or one persisted SAF
 * volume. Callers must resolve the path through the existing storage adapter
 * on every request; this store never turns a path into a filesystem handle.
 */
internal class MediaShareTokenStore(
    private val persistence: Persistence,
    private val random: SecureRandom = SecureRandom()
) {
    interface Persistence {
        fun load(): List<ShareGrant>
        /** Replace the persisted grant set atomically. */
        fun save(grants: List<ShareGrant>)
    }

    data class ShareGrant(
        val id: String,
        val tokenHash: String,
        val volumeId: String?,
        val relativePath: String,
        val createdAtEpochMs: Long,
        val expiresAtEpochMs: Long
    )

    data class CreatedShare(
        val id: String,
        /** Returned only at creation time; never persisted. */
        val token: String,
        val volumeId: String?,
        val relativePath: String,
        val createdAtEpochMs: Long,
        val expiresAtEpochMs: Long
    )

    private val lock = Any()

    fun create(
        volumeId: String?,
        relativePath: String,
        ttlMs: Long,
        nowEpochMs: Long = System.currentTimeMillis()
    ): CreatedShare {
        require(ttlMs in MIN_TTL_MS..MAX_TTL_MS) { "Share expiry must be between 1 minute and 30 days." }
        validateVolumeId(volumeId)
        val safePath = validateRelativePath(relativePath)
        require(nowEpochMs > 0L && nowEpochMs <= Long.MAX_VALUE - ttlMs) { "Invalid share creation time." }

        synchronized(lock) {
            val current = liveGrants(nowEpochMs)
            val token = newToken()
            val grant = ShareGrant(
                id = UUID.randomUUID().toString(),
                tokenHash = hashToken(token),
                volumeId = volumeId,
                relativePath = safePath,
                createdAtEpochMs = nowEpochMs,
                expiresAtEpochMs = nowEpochMs + ttlMs
            )
            persistence.save(current + grant)
            return CreatedShare(
                id = grant.id,
                token = token,
                volumeId = grant.volumeId,
                relativePath = grant.relativePath,
                createdAtEpochMs = grant.createdAtEpochMs,
                expiresAtEpochMs = grant.expiresAtEpochMs
            )
        }
    }

    /** Returns a live grant only; callers must still enforce read-only path resolution. */
    fun find(token: String, nowEpochMs: Long = System.currentTimeMillis()): ShareGrant? {
        if (!TOKEN_PATTERN.matches(token)) return null
        val candidate = hashToken(token)
        synchronized(lock) {
            val live = liveGrants(nowEpochMs)
            val match = live.firstOrNull { constantTimeEquals(it.tokenHash, candidate) }
            if (live.size != persistence.load().size) persistence.save(live)
            return match
        }
    }

    fun revoke(id: String, nowEpochMs: Long = System.currentTimeMillis()): Boolean {
        if (id.isBlank()) return false
        synchronized(lock) {
            val current = liveGrants(nowEpochMs)
            val updated = current.filterNot { it.id == id }
            val revoked = updated.size != current.size
            if (revoked || updated.size != persistence.load().size) persistence.save(updated)
            return revoked
        }
    }

    fun list(nowEpochMs: Long = System.currentTimeMillis()): List<ShareGrant> = synchronized(lock) {
        val live = liveGrants(nowEpochMs)
        if (live.size != persistence.load().size) persistence.save(live)
        live.toList()
    }

    private fun liveGrants(nowEpochMs: Long): List<ShareGrant> =
        persistence.load().filter { it.expiresAtEpochMs > nowEpochMs }

    private fun newToken(): String {
        val bytes = ByteArray(TOKEN_BYTES)
        random.nextBytes(bytes)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    private fun hashToken(token: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(token.toByteArray(Charsets.US_ASCII))
        return digest.joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
    }

    private fun constantTimeEquals(left: String, right: String): Boolean =
        MessageDigest.isEqual(left.toByteArray(Charsets.US_ASCII), right.toByteArray(Charsets.US_ASCII))

    private fun validateVolumeId(volumeId: String?) {
        require(volumeId == null || VOLUME_PATTERN.matches(volumeId)) { "Invalid storage volume identifier." }
    }

    private fun validateRelativePath(path: String): String {
        require(!path.startsWith('/') && !path.startsWith('\\')) { "Share paths must be relative." }
        require(!path.contains('\\') && !path.any { it.code < 0x20 || it.code == 0x7f }) {
            "Share path contains an invalid character."
        }
        if (path.isEmpty()) return path
        val segments = path.split('/')
        require(segments.none { it.isEmpty() || it == "." || it == ".." }) {
            "Share path contains an invalid path segment."
        }
        return path
    }

    companion object {
        const val MIN_TTL_MS = 60_000L
        const val MAX_TTL_MS = 30L * 24L * 60L * 60L * 1000L
        private const val TOKEN_BYTES = 32
        private val TOKEN_PATTERN = Regex("[A-Za-z0-9_-]{43}")
        private val VOLUME_PATTERN = Regex("[A-Za-z0-9_-]{1,80}")
    }
}
