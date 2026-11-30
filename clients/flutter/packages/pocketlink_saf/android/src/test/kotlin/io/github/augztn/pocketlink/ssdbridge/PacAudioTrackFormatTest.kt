package io.github.augztn.pocketlink.ssdbridge

import android.media.AudioFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class PacAudioTrackFormatTest {
    @Test
    fun resolvesMonoAndStereoSigned32BitPcm() {
        val mono = PacAudioTrackFormat.resolve(48_000, 1, 4, 35)
        assertEquals(AudioFormat.CHANNEL_OUT_MONO, mono.channelMask)
        assertEquals(AudioFormat.ENCODING_PCM_32BIT, mono.encoding)

        val stereo = PacAudioTrackFormat.resolve(96_000, 2, 4, 35)
        assertEquals(AudioFormat.CHANNEL_OUT_STEREO, stereo.channelMask)
        assertEquals(96_000, stereo.sampleRateHz)
    }

    @Test
    fun rejectsUnsupportedApiAndPcmEncodings() {
        assertThrows(IllegalStateException::class.java) {
            PacAudioTrackFormat.resolve(48_000, 2, 4, 30)
        }
        assertThrows(IllegalArgumentException::class.java) {
            PacAudioTrackFormat.resolve(48_000, 2, 2, 35)
        }
    }

    @Test
    fun rejectsUnsupportedChannelLayoutsAndSampleRates() {
        assertThrows(IllegalArgumentException::class.java) {
            PacAudioTrackFormat.resolve(48_000, 6, 4, 35)
        }
        assertThrows(IllegalArgumentException::class.java) {
            PacAudioTrackFormat.resolve(7_999, 2, 4, 35)
        }
    }
}
