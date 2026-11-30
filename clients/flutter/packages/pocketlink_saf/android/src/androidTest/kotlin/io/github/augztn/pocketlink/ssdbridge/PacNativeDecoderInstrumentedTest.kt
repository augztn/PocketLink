package io.github.augztn.pocketlink.ssdbridge

import android.content.res.AssetFileDescriptor
import android.os.ParcelFileDescriptor
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PacNativeDecoderInstrumentedTest {
    @Test
    fun decodesLocalPcmWavIntoDirectBufferAndSupportsFrameSeek() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.cacheDir, "pac-native-decoder-test.wav")
        val samples = byteArrayOf(
            0x34, 0x12, 0xcc.toByte(), 0xed.toByte(),
            0x78, 0x56, 0x98.toByte(), 0xba.toByte(),
        )
        file.writeBytes(pcmWav(samples))

        try {
            PacNativeDecoder(file.absolutePath).use { decoder ->
                assertEquals(48_000, decoder.sampleRateHz)
                assertEquals(2, decoder.channelCount)
                assertEquals(4, decoder.encodingCode)
                assertTrue(decoder.hasKnownDuration)
                assertEquals(2L, decoder.durationFrames)

                val pcm = ByteBuffer.allocateDirect(32).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(16, decoder.readInto(pcm))
                val firstFrames = ByteArray(16)
                pcm.get(firstFrames)
                assertArrayEquals(
                    byteArrayOf(
                        0x00, 0x00, 0x34, 0x12,
                        0x00, 0x00, 0xcc.toByte(), 0xed.toByte(),
                        0x00, 0x00, 0x78, 0x56,
                        0x00, 0x00, 0x98.toByte(), 0xba.toByte(),
                    ),
                    firstFrames
                )

                decoder.seekToFrame(1)
                assertEquals(8, decoder.readInto(pcm))
                val lastFrame = ByteArray(8)
                pcm.get(lastFrame)
                assertArrayEquals(
                    byteArrayOf(0x00, 0x00, 0x78, 0x56, 0x00, 0x00, 0x98.toByte(), 0xba.toByte()),
                    lastFrame
                )
                assertEquals(0, decoder.readInto(pcm))
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun decodesAssetFileDescriptorUsingOnlyItsDeclaredOffsetAndLength() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.cacheDir, "pac-native-descriptor-test.bin")
        val samples = byteArrayOf(
            0x34, 0x12, 0xcc.toByte(), 0xed.toByte(),
            0x78, 0x56, 0x98.toByte(), 0xba.toByte(),
        )
        val wav = pcmWav(samples)
        val prefix = ByteArray(13) { 0x55 }
        val suffix = ByteArray(17) { 0x66 }
        file.writeBytes(prefix + wav + suffix)

        try {
            val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            val asset = AssetFileDescriptor(descriptor, prefix.size.toLong(), wav.size.toLong())
            PacNativeDecoder.fromAssetFileDescriptor(asset).use { decoder ->
                assertEquals(48_000, decoder.sampleRateHz)
                assertEquals(2L, decoder.durationFrames)
                val pcm = ByteBuffer.allocateDirect(32).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(16, decoder.readInto(pcm))
                val decoded = ByteArray(16)
                pcm.get(decoded)
                assertArrayEquals(
                    byteArrayOf(
                        0x00, 0x00, 0x34, 0x12,
                        0x00, 0x00, 0xcc.toByte(), 0xed.toByte(),
                        0x00, 0x00, 0x78, 0x56,
                        0x00, 0x00, 0x98.toByte(), 0xba.toByte(),
                    ),
                    decoded,
                )

                // Seeking must remain relative to the AssetFileDescriptor slice,
                // not the beginning of the backing file.
                decoder.seekToFrame(1)
                assertEquals(8, decoder.readInto(pcm))
                val soughtFrame = ByteArray(8)
                pcm.get(soughtFrame)
                assertArrayEquals(
                    byteArrayOf(
                        0x00, 0x00, 0x78, 0x56,
                        0x00, 0x00, 0x98.toByte(), 0xba.toByte(),
                    ),
                    soughtFrame,
                )
                assertEquals(0, decoder.readInto(pcm))
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun rejectsNonSeekableParcelFileDescriptors() {
        val pipe = ParcelFileDescriptor.createPipe()
        try {
            try {
                PacNativeDecoder.fromParcelFileDescriptor(pipe[0]).close()
                throw AssertionError("PAC must reject non-seekable descriptors.")
            } catch (expected: IllegalStateException) {
                assertTrue(expected.message.orEmpty().contains("seekable"))
            }
        } finally {
            runCatching { pipe[0].close() }
            pipe[1].close()
        }
    }

    private fun pcmWav(samples: ByteArray): ByteArray {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + samples.size)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1.toShort())
        header.putShort(2.toShort())
        header.putInt(48_000)
        header.putInt(48_000 * 2 * 2)
        header.putShort(4.toShort())
        header.putShort(16.toShort())
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(samples.size)
        return header.array() + samples
    }
}
