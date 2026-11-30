package io.github.augztn.pocketlink.ssdbridge

import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.json.JSONObject
import java.io.File
import java.nio.file.Files

class PacAudioCoreTest {
    @Test
    fun frameSizeUsesPackedIntegerPcmWidth() {
        val format = PacPcmFormat(
            sampleRateHz = 96_000,
            channelCount = 2,
            encoding = PacPcmFormat.Encoding.PCM_S24_LE_PACKED,
        )

        assertEquals(6, format.bytesPerFrame)
        format.validateBuffer(ByteBuffer.allocate(600))
    }

    @Test
    fun rejectsPartialInterleavedPcmFrame() {
        val format = PacPcmFormat(
            sampleRateHz = 44_100,
            channelCount = 2,
            encoding = PacPcmFormat.Encoding.PCM_S16_LE,
        )

        assertThrows(IllegalArgumentException::class.java) {
            format.validateBuffer(ByteBuffer.allocate(5))
        }
    }

    @Test
    fun rejectsUnsupportedRateAndChannelLayout() {
        assertThrows(IllegalArgumentException::class.java) {
            PacPcmFormat(7_999, 2, PacPcmFormat.Encoding.PCM_S16_LE)
        }
        assertThrows(IllegalArgumentException::class.java) {
            PacPcmFormat(48_000, 3, PacPcmFormat.Encoding.PCM_S16_LE)
        }
    }

    @Test
    fun failedReprepareDoesNotLeaveEngineMarkedAsPlaying() {
        val output = RecordingOutput()
        val engine = PacAudioCore(output)
        val format = PacPcmFormat(48_000, 2, PacPcmFormat.Encoding.PCM_S16_LE)
        engine.prepare(format)
        engine.play()
        output.failStart = true

        assertThrows(IllegalStateException::class.java) {
            engine.prepare(format)
        }
        assertEquals(PacAudioEngineState.STOPPED, engine.state)
        assertEquals(null, output.activeFormat)
        assertEquals(1, output.stopCount)
    }

    @Test
    fun pcmWritesRequirePreparationAndCompleteFrames() {
        val output = RecordingOutput()
        val engine = PacAudioCore(output)
        val format = PacPcmFormat(48_000, 2, PacPcmFormat.Encoding.PCM_S16_LE)

        assertThrows(IllegalStateException::class.java) {
            engine.writePcm(ByteBuffer.allocateDirect(4))
        }
        engine.prepare(format)
        assertThrows(IllegalArgumentException::class.java) {
            engine.writePcm(ByteBuffer.allocateDirect(3))
        }
        val pcm = ByteBuffer.allocateDirect(8)
        engine.writePcm(pcm)
        assertEquals(1, output.writeCount)
        assertEquals(8, output.lastWriteBytes)
    }

    @Test
    fun outputWriteFailureStopsSessionBeforePropagating() {
        val output = RecordingOutput()
        val engine = PacAudioCore(output)
        val format = PacPcmFormat(48_000, 2, PacPcmFormat.Encoding.PCM_S16_LE)
        engine.prepare(format)
        engine.play()
        output.failWrite = true

        assertThrows(IllegalStateException::class.java) {
            engine.writePcm(ByteBuffer.allocateDirect(8))
        }
        assertEquals(PacAudioEngineState.STOPPED, engine.state)
        assertEquals(null, engine.activeFormat)
        assertEquals(1, output.stopCount)
    }

    @Test
    fun outputFailureIsRecordedWithSafeOperationalMetadata() {
        val directory = Files.createTempDirectory("pocketlink-pac-diagnostics").toFile()
        try {
            NativeDiagnostics.initializeForTesting(File(directory, "native.log"))
            val output = RecordingOutput()
            val engine = PacAudioCore(output)
            val format = PacPcmFormat(48_000, 2, PacPcmFormat.Encoding.PCM_S16_LE)
            engine.prepare(format)
            output.failWrite = true

            assertThrows(IllegalStateException::class.java) {
                engine.writePcm(ByteBuffer.allocateDirect(8))
            }

            val event = JSONObject(File(directory, "native.log").readLines().single())
            assertEquals("ERROR", event.getString("level"))
            assertEquals("audio", event.getString("category"))
            assertEquals("pac_engine", event.getString("component"))
            val fields = event.getJSONObject("fields")
            assertEquals("write", fields.getString("stage"))
            assertEquals("test", fields.getString("backend"))
            assertEquals(48_000, fields.getInt("sample_rate_hz"))
            assertEquals(2, fields.getInt("channel_count"))
            assertTrue(event.getString("error_type").contains("IllegalStateException"))
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test
    fun failedStopStillInvalidatesEngineState() {
        val output = RecordingOutput()
        val engine = PacAudioCore(output)
        val format = PacPcmFormat(
            sampleRateHz = 48_000,
            channelCount = 2,
            encoding = PacPcmFormat.Encoding.PCM_S16_LE,
        )
        engine.prepare(format)
        engine.play()
        output.failStop = true

        assertThrows(IllegalStateException::class.java) { engine.stop() }
        assertEquals(PacAudioEngineState.STOPPED, engine.state)
        assertEquals(null, engine.activeFormat)
    }

    @Test
    fun engineEnforcesPreparePlayPauseStopLifecycle() {
        val output = RecordingOutput()
        val engine = PacAudioCore(output)
        val format = PacPcmFormat(
            sampleRateHz = 48_000,
            channelCount = 2,
            encoding = PacPcmFormat.Encoding.PCM_S16_LE,
        )

        assertThrows(IllegalStateException::class.java) { engine.play() }
        engine.prepare(format)
        assertEquals(PacAudioEngineState.READY, engine.state)
        engine.play()
        assertEquals(PacAudioEngineState.PLAYING, engine.state)
        engine.pause()
        assertEquals(PacAudioEngineState.PAUSED, engine.state)
        engine.play()
        engine.flush()
        assertEquals(PacAudioEngineState.READY, engine.state)
        engine.stop()
        assertEquals(PacAudioEngineState.STOPPED, engine.state)
        assertEquals(1, output.startCount)
        assertEquals(2, output.playCount)
        assertEquals(1, output.pauseCount)
        assertEquals(1, output.flushCount)
        assertEquals(1, output.stopCount)
    }

    private class RecordingOutput : PacPcmOutputBackend {
        override val backendName = "test"
        override var activeFormat: PacPcmFormat? = null
            private set
        var startCount = 0
        var playCount = 0
        var pauseCount = 0
        var flushCount = 0
        var stopCount = 0
        var writeCount = 0
        var lastWriteBytes = 0
        var failStart = false
        var failStop = false
        var failWrite = false

        override fun start(format: PacPcmFormat) {
            if (failStart) throw IllegalStateException("start failed")
            activeFormat = format
            startCount++
        }

        override fun write(buffer: ByteBuffer) {
            if (failWrite) throw IllegalStateException("write failed")
            writeCount++
            lastWriteBytes = buffer.remaining()
            buffer.position(buffer.limit())
        }

        override fun play() { playCount++ }
        override fun pause() { pauseCount++ }
        override fun flush() { flushCount++ }
        override fun stop() {
            activeFormat = null
            stopCount++
            if (failStop) throw IllegalStateException("stop failed")
        }
    }
}
