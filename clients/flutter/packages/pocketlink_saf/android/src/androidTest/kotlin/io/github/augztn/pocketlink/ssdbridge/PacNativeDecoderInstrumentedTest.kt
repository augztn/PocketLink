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
import org.junit.Assert.assertFalse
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
                assertEquals(2, decoder.encodingCode)
                assertTrue(decoder.hasKnownDuration)
                assertEquals(2L, decoder.durationFrames)
                // WAV fixture has no ReplayGain tags; enabling the option must
                // preserve the RAW byte-exact path.
                decoder.setReplayGainEnabled(true)

                val pcm = ByteBuffer.allocateDirect(32).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(8, decoder.readInto(pcm))
                val firstFrames = ByteArray(8)
                pcm.get(firstFrames)
                assertArrayEquals(samples, firstFrames)

                decoder.seekToFrame(1)
                assertEquals(4, decoder.readInto(pcm))
                val lastFrame = ByteArray(4)
                pcm.get(lastFrame)
                assertArrayEquals(
                    byteArrayOf(0x78, 0x56, 0x98.toByte(), 0xba.toByte()),
                    lastFrame
                )
                assertEquals(0, decoder.readInto(pcm))
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun appliesCustomEqThroughJniAndRebuildsItsStateAfterSeek() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.cacheDir, "pac-native-custom-eq-test.wav")
        val source = ByteBuffer.allocate(1024 * 4).order(ByteOrder.LITTLE_ENDIAN)
        repeat(1024) { frame ->
            val sample = (kotlin.math.sin(2.0 * Math.PI * 125.0 * frame / 48_000.0) * 12_000)
                .toInt()
                .toShort()
            source.putShort(sample)
            source.putShort(sample)
        }
        val samples = source.array()
        file.writeBytes(pcmWav(samples))

        try {
            PacNativeDecoder(file.absolutePath).use { decoder ->
                decoder.setDspSettings(
                    listOf(
                        0.0, 0.0, -4.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
                        0.0, 1.0, 2.0, -1.0, 1.0, -18.0, 4.0, 10.0, 5.0, 150.0, 1.0,
                    ),
                )
                val processed = ByteBuffer.allocateDirect(samples.size).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(samples.size, decoder.readInto(processed))
                val firstPass = ByteArray(samples.size)
                processed.get(firstPass)
                assertFalse(firstPass.contentEquals(samples))

                decoder.seekToFrame(0)
                val afterSeek = ByteBuffer.allocateDirect(samples.size).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(samples.size, decoder.readInto(afterSeek))
                val secondPass = ByteArray(samples.size)
                afterSeek.get(secondPass)
                assertArrayEquals(firstPass, secondPass)
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun rejectsCustomEqForDoPCarrierWithoutChangingCarrierBytes() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.cacheDir, "pac-native-dop-eq-test.dsf")
        file.writeBytes(dsfFixture())

        try {
            PacNativeDecoder(file.absolutePath, dop = true).use { decoder ->
                try {
                    decoder.setReplayGainEnabled(true)
                    throw AssertionError("DoP carrier playback must reject ReplayGain.")
                } catch (expected: IllegalStateException) {
                    assertTrue(expected.message.orEmpty().contains("ReplayGain is unavailable"))
                }
                try {
                    decoder.setDspSettings(
                        listOf(
                            0.0, 0.0, -4.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
                            0.0, 1.0, 0.0, 0.0, 0.0, -12.0, 3.0, 6.0, 8.0, 120.0, 0.0,
                        ),
                    )
                    throw AssertionError("DoP carrier playback must reject custom EQ.")
                } catch (expected: IllegalStateException) {
                    assertTrue(expected.message.orEmpty().contains("DSP is unavailable"))
                }
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun seeksDsfPcmThroughTheNativeJniBridgeWithoutFIRBoundaryArtifacts() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.cacheDir, "pac-native-dsf-seek-test.dsf")
        file.writeBytes(dsfFixture(sampleCountPerChannel = 512, blockSize = 8))

        try {
            PacNativeDecoder(file.absolutePath).use { decoder ->
                assertEquals(44_100, decoder.sampleRateHz)
                assertEquals(2, decoder.channelCount)
                assertEquals(4, decoder.encodingCode)
                assertEquals(8L, decoder.durationFrames)

                val complete = ByteBuffer.allocateDirect(8 * 2 * 4).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(complete.capacity(), decoder.readInto(complete))
                val expected = ByteArray(complete.capacity())
                complete.get(expected)

                decoder.seekToFrame(3)
                val sought = ByteBuffer.allocateDirect(5 * 2 * 4).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(sought.capacity(), decoder.readInto(sought))
                val actual = ByteArray(sought.capacity())
                sought.get(actual)
                assertArrayEquals(expected.copyOfRange(3 * 2 * 4, expected.size), actual)
                assertEquals(0, decoder.readInto(sought))
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun decodesDsfIntoDoPCarrierThroughTheNativeJniBridge() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File(context.cacheDir, "pac-native-dop-test.dsf")
        file.writeBytes(dsfFixture())

        try {
            PacNativeDecoder(file.absolutePath, dop = true).use { decoder ->
                assertEquals(176_400, decoder.sampleRateHz)
                assertEquals(2, decoder.channelCount)
                assertEquals(3, decoder.encodingCode)
                assertTrue(decoder.hasKnownDuration)
                assertEquals(16L, decoder.durationFrames)

                val dop = ByteBuffer.allocateDirect(16 * 2 * 3).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(16 * 2 * 3, decoder.readInto(dop))
                assertEquals(0x05, dop.get(2).toInt() and 0xff)
                assertEquals(0x05, dop.get(5).toInt() and 0xff)
                assertEquals(0xFA, dop.get(8).toInt() and 0xff)
                assertEquals(0xFA, dop.get(11).toInt() and 0xff)
                assertEquals(0, decoder.readInto(dop))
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
                assertEquals(8, decoder.readInto(pcm))
                val decoded = ByteArray(8)
                pcm.get(decoded)
                assertArrayEquals(samples, decoded)

                // Seeking must remain relative to the AssetFileDescriptor slice,
                // not the beginning of the backing file.
                decoder.seekToFrame(1)
                assertEquals(4, decoder.readInto(pcm))
                val soughtFrame = ByteArray(4)
                pcm.get(soughtFrame)
                assertArrayEquals(
                    byteArrayOf(0x78, 0x56, 0x98.toByte(), 0xba.toByte()),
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

    private fun dsfFixture(
        sampleCountPerChannel: Long = 256L,
        blockSize: Int = 4,
    ): ByteArray {
        val channels = 2
        val blockCount = ((sampleCountPerChannel + blockSize * 8 - 1) / (blockSize * 8)).toInt()
        val dataBytes = blockCount * blockSize * channels
        val fileSize = 28 + 52 + 12 + dataBytes
        val header = ByteBuffer.allocate(28).order(ByteOrder.LITTLE_ENDIAN)
        header.put("DSD ".toByteArray(Charsets.US_ASCII))
        header.putLong(28)
        header.putLong(fileSize.toLong())
        header.putLong(0)

        val format = ByteBuffer.allocate(52).order(ByteOrder.LITTLE_ENDIAN)
        format.put("fmt ".toByteArray(Charsets.US_ASCII))
        format.putLong(52)
        format.putInt(1)
        format.putInt(0)
        format.putInt(2)
        format.putInt(channels)
        format.putInt(2_822_400)
        format.putInt(1)
        format.putLong(sampleCountPerChannel)
        format.putInt(blockSize)
        format.putInt(0)

        val data = ByteBuffer.allocate(12 + dataBytes).order(ByteOrder.LITTLE_ENDIAN)
        data.put("data".toByteArray(Charsets.US_ASCII))
        data.putLong((12 + dataBytes).toLong())
        repeat(blockCount) {
            repeat(blockSize) { data.put(0x96.toByte()) }
            repeat(blockSize) { data.put(0x69.toByte()) }
        }
        return header.array() + format.array() + data.array()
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
