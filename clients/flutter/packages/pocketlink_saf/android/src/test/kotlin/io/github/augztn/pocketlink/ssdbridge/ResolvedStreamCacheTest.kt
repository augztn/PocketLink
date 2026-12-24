package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ResolvedStreamCacheTest {
    @Test
    fun cachesAudioOnlyUrlUntilBeforeAdvertisedExpiry() {
        var now = 1_800_000_000L
        val cache = ResolvedStreamCache(
            maxEntries = 2,
            expirySafetySeconds = 30,
            nowEpochSeconds = { now }
        )
        val key = ResolvedStreamCache.Key("abcdefghijk", "best_available", "IN", "automatic")
        val payload = mapOf(
            "url" to "https://rr.googlevideo.com/audio?expire=${now + 120}",
            "audioOnly" to true,
            "codec" to "opus"
        )

        cache.put(key, payload)
        assertEquals(payload, cache.get(key))

        now += 91
        assertNull(cache.get(key))
    }

    @Test
    fun doesNotCacheUrlsWithoutExpiryOrNonAudioStreams() {
        val cache = ResolvedStreamCache(nowEpochSeconds = { 1_800_000_000L })
        val key = ResolvedStreamCache.Key("abcdefghijk", "best_available", "IN", "automatic")

        cache.put(key, mapOf("url" to "https://rr.googlevideo.com/audio", "audioOnly" to true))
        assertNull(cache.get(key))

        cache.put(
            key,
            mapOf(
                "url" to "https://rr.googlevideo.com/video?expire=1800000120",
                "audioOnly" to false
            )
        )
        assertNull(cache.get(key))
    }

    @Test
    fun usesExtractorExpiryWhenUrlDoesNotExposeExpireQuery() {
        val now = 1_800_000_000L
        val cache = ResolvedStreamCache(
            expirySafetySeconds = 30,
            nowEpochSeconds = { now }
        )
        val key = ResolvedStreamCache.Key("abcdefghijk", "best_available", "IN", "automatic")
        val payload = mapOf(
            "url" to "https://rr.googlevideo.com/audio?source=innertubex",
            "audioOnly" to true,
            "expiresAtEpochSeconds" to (now + 120)
        )

        cache.put(key, payload)
        assertEquals(payload, cache.get(key))
    }

    @Test
    fun evictsLeastRecentlyUsedEntryWhenBoundIsReached() {
        val cache = ResolvedStreamCache(
            maxEntries = 2,
            expirySafetySeconds = 0,
            nowEpochSeconds = { 1_800_000_000L }
        )
        fun payload(expiry: Long) = mapOf(
            "url" to "https://rr.googlevideo.com/audio?expire=$expiry",
            "audioOnly" to true
        )
        val first = ResolvedStreamCache.Key("aaaaaaaaaaa", "best_available", "IN", "automatic")
        val second = ResolvedStreamCache.Key("bbbbbbbbbbb", "best_available", "IN", "automatic")
        val third = ResolvedStreamCache.Key("ccccccccccc", "best_available", "IN", "automatic")

        cache.put(first, payload(1_800_000_300L))
        cache.put(second, payload(1_800_000_300L))
        cache.get(first)
        cache.put(third, payload(1_800_000_300L))

        assertEquals(payload(1_800_000_300L), cache.get(first))
        assertNull(cache.get(second))
        assertEquals(payload(1_800_000_300L), cache.get(third))
    }
}
