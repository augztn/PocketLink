package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test

class MediaShareTokenStoreTest {
    private class MemoryPersistence : MediaShareTokenStore.Persistence {
        var grants = emptyList<MediaShareTokenStore.ShareGrant>()
        override fun load() = grants.toList()
        override fun save(grants: List<MediaShareTokenStore.ShareGrant>) {
            this.grants = grants.toList()
        }
    }

    @Test fun createsOpaqueTokenAndPersistsOnlyItsHash() {
        val persistence = MemoryPersistence()
        val store = MediaShareTokenStore(persistence)
        val created = store.create(null, "Music/track.flac", 60_000L, 1_000L)

        assertEquals(43, created.token.length)
        assertTrue(created.token.matches(Regex("[A-Za-z0-9_-]{43}")))
        assertFalse(persistence.grants.single().tokenHash.contains(created.token))
        assertEquals(created.id, store.find(created.token, 1_001L)?.id)
    }

    @Test fun expiredGrantIsNotResolvedAndIsPruned() {
        val persistence = MemoryPersistence()
        val store = MediaShareTokenStore(persistence)
        val created = store.create("usb1", "Movies/clip.mkv", 60_000L, 1_000L)

        assertNull(store.find(created.token, 61_000L))
        assertTrue(persistence.grants.isEmpty())
    }

    @Test fun revocationImmediatelyInvalidatesToken() {
        val store = MediaShareTokenStore(MemoryPersistence())
        val created = store.create(null, "Documents/report.pdf", 60_000L, 1_000L)

        assertTrue(store.revoke(created.id, 2_000L))
        assertNull(store.find(created.token, 2_001L))
        assertFalse(store.revoke(created.id, 2_002L))
    }

    @Test fun rejectsTraversalAbsoluteAndMalformedVolumePaths() {
        val store = MediaShareTokenStore(MemoryPersistence())
        listOf("../secret", "Music/../secret", "/etc/passwd", "Music\\secret", "Music//track.mp3")
            .forEach { path ->
                try {
                    store.create(null, path, 60_000L, 1_000L)
                    fail("Expected path rejection for $path")
                } catch (_: IllegalArgumentException) { }
            }
        try {
            store.create("../usb", "track.mp3", 60_000L, 1_000L)
            fail("Expected volume rejection")
        } catch (_: IllegalArgumentException) { }
    }

    @Test fun enforcesExpiryBounds() {
        val store = MediaShareTokenStore(MemoryPersistence())
        listOf(59_999L, MediaShareTokenStore.MAX_TTL_MS + 1L).forEach { ttl ->
            try {
                store.create(null, "track.mp3", ttl, 1_000L)
                fail("Expected TTL rejection for $ttl")
            } catch (_: IllegalArgumentException) { }
        }
    }
}
