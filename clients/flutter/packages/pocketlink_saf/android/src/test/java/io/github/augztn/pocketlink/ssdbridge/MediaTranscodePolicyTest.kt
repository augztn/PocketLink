package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test

class MediaTranscodePolicyTest {
    @Test fun enforcesInputAndOutputBounds() {
        assertTrue(MediaTranscodePolicy.acceptsInputSize(1L))
        assertTrue(MediaTranscodePolicy.acceptsInputSize(MediaTranscodePolicy.MAX_INPUT_BYTES))
        assertFalse(MediaTranscodePolicy.acceptsInputSize(0L))
        assertFalse(MediaTranscodePolicy.acceptsInputSize(MediaTranscodePolicy.MAX_INPUT_BYTES + 1L))
        assertTrue(MediaTranscodePolicy.acceptsOutputSize(MediaTranscodePolicy.MAX_OUTPUT_BYTES))
        assertFalse(MediaTranscodePolicy.acceptsOutputSize(0L))
        assertFalse(MediaTranscodePolicy.acceptsOutputSize(MediaTranscodePolicy.MAX_OUTPUT_BYTES + 1L))
        assertTrue(MediaTranscodePolicy.MIN_FREE_SPACE_BYTES > MediaTranscodePolicy.MAX_OUTPUT_BYTES)
    }

    @Test fun cacheIdentityIsStableAndOpaque() {
        val first = MediaTranscodePolicy.cacheId("internal:Movies/clip.mkv:100:2048")
        val second = MediaTranscodePolicy.cacheId("internal:Movies/clip.mkv:100:2048")
        val changed = MediaTranscodePolicy.cacheId("internal:Movies/clip.mkv:101:2048")
        assertEquals(first, second)
        assertNotEquals(first, changed)
        assertEquals(32, first.length)
        assertTrue(first.matches(Regex("[a-f0-9]{32}")))
        assertFalse(first.contains("Movies"))
    }
}
