package io.github.augztn.pocketlink.ssdbridge

import android.media.AudioFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PacAudioTrackFormatTest {
    @Test
    fun resolvesS16PackedS24AndS32WithCorrectFrameWidths() {
        val pcm16 = PacAudioTrackFormat.resolve(44_100, 2, 2, 30)
        assertEquals(AudioFormat.ENCODING_PCM_16BIT, pcm16.encoding)
        assertEquals(2, pcm16.bytesPerSample)
        assertEquals(4, pcm16.bytesPerFrame)

        val packed24 = PacAudioTrackFormat.resolve(96_000, 2, 3, 35)
        assertEquals(AudioFormat.ENCODING_PCM_24BIT_PACKED, packed24.encoding)
        assertEquals(3, packed24.bytesPerSample)
        assertEquals(6, packed24.bytesPerFrame)

        val pcm32 = PacAudioTrackFormat.resolve(96_000, 2, 4, 35)
        assertEquals(AudioFormat.ENCODING_PCM_32BIT, pcm32.encoding)
        assertEquals(4, pcm32.bytesPerSample)
        assertEquals(8, pcm32.bytesPerFrame)
    }

    @Test
    fun usesFloatFallbackForHighResolutionPcmOnAndroid11AndPreservesNativeFormatsOnAndroid12() {
        val packed24Fallback = PacAudioTrackFormat.resolve(48_000, 2, 3, 30)
        assertEquals(AudioFormat.ENCODING_PCM_FLOAT, packed24Fallback.encoding)
        assertEquals(3, packed24Fallback.bytesPerSample)
        assertEquals(6, packed24Fallback.bytesPerFrame)
        assertEquals(8, packed24Fallback.outputBytesPerFrame)
        assertEquals(true, packed24Fallback.requiresFloatConversion)

        val pcm32Fallback = PacAudioTrackFormat.resolve(48_000, 2, 4, 30)
        assertEquals(AudioFormat.ENCODING_PCM_FLOAT, pcm32Fallback.encoding)
        assertEquals(4, pcm32Fallback.bytesPerSample)
        assertEquals(true, pcm32Fallback.requiresFloatConversion)
        assertEquals(8, pcm32Fallback.outputBytesPerFrame)

        val pcm32Native = PacAudioTrackFormat.resolve(48_000, 2, 4, 31)
        assertEquals(AudioFormat.ENCODING_PCM_32BIT, pcm32Native.encoding)
        assertEquals(false, pcm32Native.requiresFloatConversion)
        assertEquals(8, pcm32Native.outputBytesPerFrame)
        assertThrows(IllegalArgumentException::class.java) {
            PacAudioTrackFormat.resolve(48_000, 2, 8, 35)
        }
    }

    @Test
    fun rejectsUnsupportedChannelLayoutsAndSampleRates() {
        assertThrows(IllegalArgumentException::class.java) {
            PacAudioTrackFormat.resolve(48_000, 4, 4, 35)
        }
        assertThrows(IllegalArgumentException::class.java) {
            PacAudioTrackFormat.resolve(7_999, 2, 4, 35)
        }
    }
}
