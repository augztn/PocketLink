package io.github.augztn.pocketlink.ssdbridge

import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

/**
 * Process-local cache for signed audio URLs. Entries are never persisted and
 * are evicted before the URL's advertised expiry.
 */
internal class ResolvedStreamCache(
    private val maxEntries: Int = 64,
    private val expirySafetySeconds: Long = 30,
    private val nowEpochSeconds: () -> Long = { System.currentTimeMillis() / 1_000L }
) {
    internal data class Key(
        val videoId: String,
        val quality: String,
        val region: String,
        val resolverProfile: String
    )

    private data class Entry(
        val payload: Map<String, Any>,
        val expiresAtEpochSeconds: Long
    )

    private val entries = LinkedHashMap<Key, Entry>(16, 0.75f, true)

    @Synchronized
    fun get(key: Key): Map<String, Any>? {
        val entry = entries[key] ?: return null
        if (entry.expiresAtEpochSeconds <= nowEpochSeconds() + expirySafetySeconds) {
            entries.remove(key)
            return null
        }
        return entry.payload
    }

    @Synchronized
    fun put(key: Key, payload: Map<String, Any>) {
        if (maxEntries <= 0 || payload["audioOnly"] != true) return
        val url = payload["url"] as? String ?: return
        if (!url.startsWith("https://", ignoreCase = true)) return
        val expiresAt = (payload["expiresAtEpochSeconds"] as? Number)?.toLong()
            ?: advertisedExpiry(url)
            ?: return
        if (expiresAt <= nowEpochSeconds() + expirySafetySeconds) return

        entries[key] = Entry(payload.toMap(), expiresAt)
        while (entries.size > maxEntries) {
            val eldest = entries.entries.iterator()
            if (!eldest.hasNext()) break
            eldest.next()
            eldest.remove()
        }
    }

    @Synchronized
    fun clear() = entries.clear()

    private fun advertisedExpiry(url: String): Long? = runCatching {
        val query = URI(url).rawQuery ?: return null
        query.split('&').firstNotNullOfOrNull { part ->
            val name = part.substringBefore('=')
            if (URLDecoder.decode(name, StandardCharsets.UTF_8.name()) != "expire") {
                null
            } else {
                URLDecoder.decode(part.substringAfter('=', ""), StandardCharsets.UTF_8.name())
                    .toLongOrNull()
            }
        }
    }.getOrNull()
}
