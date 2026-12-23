package io.github.augztn.pocketlink.ssdbridge

import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PacPlaybackSessionTest {
    @Test
    fun exposesTheCurrentOutputRouteFromTheActiveBackend() {
        val output = RecordingOutput().apply {
            routeName = "USB DAC"
            routeType = 22
        }
        val session = PacPlaybackSession(output = output)

        assertEquals("USB DAC", session.routedDeviceName)
        assertEquals(22, session.routedDeviceType)
        session.close()
    }

    @Test
    fun startsFromAResolvedDecoderSourceWithoutRequiringAPath() {
        val output = RecordingOutput()
        val decoder = RecordingDecoder(blocksBeforeEof = 1)
        val completed = CountDownLatch(1)
        val session = PacPlaybackSession(
            output = output,
            onCompleted = { completed.countDown() },
        )

        session.start { decoder }
        assertTrue(completed.await(2, TimeUnit.SECONDS))

        assertEquals(1, output.writeCount.get())
        assertEquals(PacPlaybackSession.State.COMPLETED, session.state)
        assertTrue(decoder.closed)
    }

    @Test
    fun appliesDspPresetThroughTheActiveDecoder() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 10)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        session.setDspPreset(2)

        assertEquals(2, decoder.dspPreset)
        session.close()
    }

    @Test
    fun appliesCustomEqBandsThroughTheActiveDecoder() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 10)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })
        val gains = listOf(2.0, 1.5, 1.0, 0.5, 0.0, -0.5, -1.0, -1.5, -2.0, -2.5)

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        val settings = gains + listOf(0.25, 1.1, 2.0, -1.0, 1.0, -18.0, 4.0, 3.0, 10.0, 100.0, 1.0)
        session.setDspSettings(settings)

        assertEquals(gains, decoder.eqBands)
        assertEquals(0.25, decoder.crossfeedMix, 0.0)
        assertEquals(1.1, decoder.stereoWidth, 0.0)
        assertEquals(2.0, decoder.bassDb, 0.0)
        assertEquals(-1.0, decoder.trebleDb, 0.0)
        assertEquals(1.0, decoder.compressorEnabled, 0.0)
        assertEquals(-18.0, decoder.thresholdDb, 0.0)
        assertEquals(1.0, decoder.limiterEnabled, 0.0)
        try {
            session.setDspSettings(listOf(1.0))
            throw AssertionError("Expected invalid EQ shape to be rejected")
        } catch (expected: IllegalArgumentException) {
            assertTrue(expected.message.orEmpty().contains("21 finite settings"))
        }
        try {
            session.setDspSettings(
                List(21) { index ->
                    if (index < 10) {
                        2.0
                    } else {
                        when (index) {
                            10 -> 0.25
                            11 -> 1.1
                            12, 13, 14 -> 0.0
                            15 -> -12.0
                            16 -> 3.0
                            17 -> 6.0
                            18 -> 8.0
                            19 -> 120.0
                            else -> 0.0
                        }
                    }
                }
            )
            throw AssertionError("Expected aggregate EQ headroom to be enforced")
        } catch (expected: IllegalArgumentException) {
            assertTrue(expected.message.orEmpty().contains("18 dB headroom budget"))
        }
        try {
            session.setDspSettings(settings.toMutableList().also { it[10] = 1.1 })
            throw AssertionError("Expected invalid crossfeed to be rejected")
        } catch (expected: IllegalArgumentException) {
            assertTrue(expected.message.orEmpty().contains("supported ranges"))
        }
        try {
            session.setDspSettings(settings.toMutableList().also { it[11] = 2.0 })
            throw AssertionError("Expected invalid stereo width to be rejected")
        } catch (expected: IllegalArgumentException) {
            assertTrue(expected.message.orEmpty().contains("supported ranges"))
        }
        try {
            session.setDspSettings(settings.toMutableList().also { it[14] = 0.5 })
            throw AssertionError("Expected non-boolean compressor flag to be rejected")
        } catch (expected: IllegalArgumentException) {
            assertTrue(expected.message.orEmpty().contains("supported ranges"))
        }
        session.close()
    }

    @Test
    fun appliesReplayGainToggleToActivePcmDecoder() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 10)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        session.setReplayGainEnabled(true)
        assertTrue(decoder.replayGainEnabled)
        session.setReplayGainEnabled(false)
        assertFalse(decoder.replayGainEnabled)
        session.close()
    }

    @Test
    fun rejectsReplayGainForDoPCarrierPlayback() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 10, isDopCarrier = true)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })

        session.start("test-dop")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        try {
            session.setReplayGainEnabled(true)
            throw AssertionError("DoP carrier playback must reject ReplayGain.")
        } catch (expected: IllegalStateException) {
            assertTrue(expected.message.orEmpty().contains("DoP carrier"))
        }
        session.close()
    }

    @Test
    fun rendersPcmUntilEndOfStreamAndReleasesResources() {
        val output = RecordingOutput()
        val decoder = RecordingDecoder(blocksBeforeEof = 2)
        val completed = CountDownLatch(1)
        val session = PacPlaybackSession(
            output = output,
            decoderFactory = { decoder },
            onCompleted = { completed.countDown() },
        )

        session.start("test-audio")
        assertTrue(completed.await(2, TimeUnit.SECONDS))

        assertEquals(PacPlaybackSession.State.COMPLETED, session.state)
        assertEquals(2, output.writeCount.get())
        assertEquals(1, output.prepareCount.get())
        assertEquals(1, output.stopCount.get())
        assertTrue(decoder.closed)
    }

    @Test
    fun pauseAndResumeRetriesThePendingPcmBlock() {
        val output = RecordingOutput().apply { pauseFirstWrite = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 1)
        val completed = CountDownLatch(1)
        val session = PacPlaybackSession(
            output = output,
            decoderFactory = { decoder },
            onCompleted = { completed.countDown() },
        )

        session.start("test-audio")
        assertTrue(output.firstWriteEntered.await(2, TimeUnit.SECONDS))
        session.pause()
        assertEquals(PacPlaybackSession.State.PAUSED, session.state)
        session.resume()
        assertTrue(completed.await(2, TimeUnit.SECONDS))

        assertEquals(2, output.writeAttempts.get())
        assertEquals(1, output.writeCount.get())
        assertEquals(PacPlaybackSession.State.COMPLETED, session.state)
        assertTrue(decoder.closed)
    }

    @Test
    fun seekWhilePausedFlushesPendingPcmAndResumesFromRequestedFrame() {
        val output = RecordingOutput().apply { pauseFirstWrite = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 2)
        val completed = CountDownLatch(1)
        val session = PacPlaybackSession(
            output = output,
            decoderFactory = { decoder },
            onCompleted = { completed.countDown() },
        )

        session.start("test-audio")
        assertTrue(output.firstWriteEntered.await(2, TimeUnit.SECONDS))
        session.pause()
        session.seekToFrame(1)
        session.resume()
        assertTrue(completed.await(2, TimeUnit.SECONDS))

        assertEquals(1L, decoder.lastSeekFrame)
        assertEquals(1, output.flushCount.get())
        assertEquals(2, output.writeAttempts.get())
        assertEquals(1, output.writeCount.get())
        assertEquals(PacPlaybackSession.State.COMPLETED, session.state)
        assertTrue(decoder.closed)
    }

    @Test
    fun seeksFromMillisecondsUsingTheDecodedSourceSampleRate() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 100)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        session.pause()
        session.seekToMilliseconds(1)

        assertEquals(48L, decoder.lastSeekFrame)
        session.close()
    }

    @Test
    fun seekDuringPlaybackDiscardsPendingPcmAndContinuesAtTargetFrame() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 2)
        val completed = CountDownLatch(1)
        val session = PacPlaybackSession(
            output = output,
            decoderFactory = { decoder },
            onCompleted = { completed.countDown() },
        )

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        session.seekToFrame(1)
        assertTrue(completed.await(2, TimeUnit.SECONDS))

        assertEquals(1L, decoder.lastSeekFrame)
        assertEquals(1, output.flushCount.get())
        assertEquals(2, output.writeAttempts.get())
        assertEquals(1, output.writeCount.get())
        assertEquals(PacPlaybackSession.State.COMPLETED, session.state)
        assertTrue(decoder.closed)
    }

    @Test
    fun seekWaitsForInFlightNativeReadAndDiscardsItsPreSeekPcm() {
        val readEntered = CountDownLatch(1)
        val releaseRead = CountDownLatch(1)
        val seekEntered = CountDownLatch(1)
        val completed = CountDownLatch(1)
        val readCount = AtomicInteger()
        val decoder = object : PacPlaybackDecoder {
            override val sampleRateHz = 48_000
            override val channelCount = 2
            override val encodingCode = 4
            @Volatile var lastSeekFrame = -1L
            override fun readInto(buffer: ByteBuffer): Int {
                if (readCount.incrementAndGet() > 1) return 0
                readEntered.countDown()
                check(releaseRead.await(2, TimeUnit.SECONDS))
                buffer.clear()
                buffer.put(ByteArray(16))
                buffer.flip()
                return 16
            }
            override fun seekToFrame(frame: Long) {
                seekEntered.countDown()
                lastSeekFrame = frame
            }
            override fun close() {}
        }
        val output = RecordingOutput()
        val session = PacPlaybackSession(
            output = output,
            onCompleted = { completed.countDown() },
        )

        session.start { decoder }
        assertTrue(readEntered.await(2, TimeUnit.SECONDS))
        val seekThread = Thread { session.seekToFrame(7) }
        seekThread.start()
        assertTrue(output.pauseObserved.await(2, TimeUnit.SECONDS))
        assertFalse(seekEntered.await(100, TimeUnit.MILLISECONDS))
        assertEquals(-1L, decoder.lastSeekFrame)

        releaseRead.countDown()
        assertTrue(seekEntered.await(2, TimeUnit.SECONDS))
        seekThread.join(2_000)
        assertFalse(seekThread.isAlive)
        assertEquals(7L, decoder.lastSeekFrame)
        assertTrue(completed.await(2, TimeUnit.SECONDS))
        assertEquals(0, output.writeCount.get())
        assertEquals(1, output.flushCount.get())
        assertTrue(readCount.get() >= 2)
    }

    @Test
    fun preparesNegotiatedOutputFormatButKeepsSeekCoordinatesInSourceFrames() {
        val output = RecordingOutput().apply { blockWrites = true }
        val readCount = AtomicInteger()
        val decoder = object : PacPlaybackDecoder {
            override val sampleRateHz = 96_000
            override val channelCount = 2
            override val encodingCode = 4
            override val outputSampleRateHz = 48_000
            override val outputChannelCount = 2
            override val outputEncodingCode = 2
            @Volatile var lastSeekFrame = -1L

            override fun readInto(buffer: ByteBuffer): Int {
                if (readCount.getAndIncrement() > 0) return 0
                buffer.clear()
                buffer.put(ByteArray(8))
                buffer.flip()
                return 8
            }

            override fun seekToFrame(frame: Long) {
                lastSeekFrame = frame
                readCount.set(0)
            }

            override fun close() {}
        }
        val session = PacPlaybackSession(output = output)

        session.start { decoder }
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        session.pause()
        session.seekToMilliseconds(1)

        assertEquals(96L, decoder.lastSeekFrame)
        assertEquals(48_000, output.preparedSampleRateHz)
        assertEquals(2, output.preparedChannelCount)
        assertEquals(2, output.preparedEncodingCode)
        session.close()
    }

    @Test
    fun passesThroughEverySupportedIntegerPcmEncoding() {
        for (encodingCode in listOf(2, 3, 4)) {
            val output = RecordingOutput()
            val decoder = RecordingDecoder(blocksBeforeEof = 1, encodingCode = encodingCode)
            val completed = CountDownLatch(1)
            val session = PacPlaybackSession(
                output = output,
                decoderFactory = { decoder },
                onCompleted = { completed.countDown() },
            )

            session.start("test-audio")
            assertTrue(completed.await(2, TimeUnit.SECONDS))
            assertEquals(encodingCode, output.preparedEncodingCode)
            assertEquals(1, output.writeCount.get())
            assertTrue(decoder.closed)
        }
    }

    @Test
    fun outputFailureInvalidatesSessionAndClosesDecoder() {
        val output = RecordingOutput().apply { failWrite = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 1)
        val failed = CountDownLatch(1)
        val session = PacPlaybackSession(
            output = output,
            decoderFactory = { decoder },
            onFailure = { failed.countDown() },
        )

        session.start("test-audio")
        assertTrue(failed.await(2, TimeUnit.SECONDS))

        assertEquals(PacPlaybackSession.State.FAILED, session.state)
        assertEquals(1, output.stopCount.get())
        assertTrue(decoder.closed)
    }

    @Test
    fun stopCancelsRendererAndClosesDecoder() {
        val output = RecordingOutput().apply { blockWrites = true }
        val decoder = RecordingDecoder(blocksBeforeEof = 10)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        session.stop()

        assertEquals(PacPlaybackSession.State.STOPPED, session.state)
        assertTrue(decoder.closed)
        assertFalse(output.playing)
    }

    @Test
    fun stopTimeoutDefersDecoderCloseUntilAnInFlightReadReturns() {
        val readEntered = CountDownLatch(1)
        val releaseRead = CountDownLatch(1)
        val decoderClosed = CountDownLatch(1)
        val decoder = object : PacPlaybackDecoder {
            override val sampleRateHz = 48_000
            override val channelCount = 2
            override val encodingCode = 4

            override fun readInto(buffer: ByteBuffer): Int {
                readEntered.countDown()
                while (releaseRead.count > 0) {
                    try {
                        releaseRead.await()
                    } catch (_: InterruptedException) {
                        // Model a native read that cannot be cancelled mid-call.
                    }
                }
                return 0
            }

            override fun seekToFrame(frame: Long) = Unit
            override fun close() { decoderClosed.countDown() }
        }
        val session = PacPlaybackSession(
            output = RecordingOutput(),
            stopJoinTimeoutMs = 25,
        )

        session.start { decoder }
        assertTrue(readEntered.await(2, TimeUnit.SECONDS))
        try {
            session.stop()
            throw AssertionError("Expected renderer stop timeout")
        } catch (failure: IllegalStateException) {
            assertTrue(failure.message.orEmpty().contains("did not stop within the timeout"))
        }

        assertEquals(PacPlaybackSession.State.STOPPED, session.state)
        assertFalse(decoderClosed.await(50, TimeUnit.MILLISECONDS))
        releaseRead.countDown()
        assertTrue(decoderClosed.await(2, TimeUnit.SECONDS))
        session.stop()
    }

    @Test
    fun stopFailureStillJoinsRendererAndClosesDecoder() {
        val output = RecordingOutput().apply {
            blockWrites = true
            failStop = true
        }
        val decoder = RecordingDecoder(blocksBeforeEof = 10)
        val session = PacPlaybackSession(output = output, decoderFactory = { decoder })

        session.start("test-audio")
        assertTrue(output.writeEntered.await(2, TimeUnit.SECONDS))
        try {
            session.stop()
            throw AssertionError("Expected output stop failure")
        } catch (failure: IllegalStateException) {
            assertTrue(failure.message.orEmpty().contains("output failed while stopping"))
        }

        assertEquals(PacPlaybackSession.State.STOPPED, session.state)
        assertTrue(decoder.closed)
    }

    private class RecordingDecoder(
        private val blocksBeforeEof: Int,
        override val encodingCode: Int = 4,
        override val isDopCarrier: Boolean = false,
    ) : PacPlaybackDecoder {
        override val sampleRateHz = 48_000
        override val channelCount = 2
        private var blocksRead = 0
        @Volatile var lastSeekFrame = -1L
            private set
        @Volatile var closed = false
            private set
        @Volatile var dspPreset = 0
            private set
        @Volatile var replayGainEnabled = false
            private set
        override fun setReplayGainEnabled(enabled: Boolean) {
            replayGainEnabled = enabled
        }
        @Volatile var eqBands: List<Double> = emptyList()
            private set

        override fun setDspPreset(preset: Int) { dspPreset = preset }
        @Volatile var crossfeedMix = 0.0
            private set
        @Volatile var stereoWidth = 1.0
            private set
        @Volatile var bassDb = 0.0
            private set
        @Volatile var trebleDb = 0.0
            private set
        @Volatile var compressorEnabled = 0.0
            private set
        @Volatile var thresholdDb = -12.0
            private set
        @Volatile var limiterEnabled = 0.0
            private set

        override fun setDspSettings(settings: List<Double>) {
            eqBands = settings.take(10)
            crossfeedMix = settings[10]
            stereoWidth = settings[11]
            bassDb = settings[12]
            trebleDb = settings[13]
            compressorEnabled = settings[14]
            thresholdDb = settings[15]
            limiterEnabled = settings[20]
        }

        override fun readInto(buffer: ByteBuffer): Int {
            if (blocksRead >= blocksBeforeEof) return 0
            blocksRead++
            buffer.clear()
            val frameBytes = channelCount * when (encodingCode) {
                2 -> 2
                3 -> 3
                4 -> 4
                else -> error("Unsupported test PCM encoding.")
            }
            val byteCount = 16 - 16 % frameBytes
            buffer.put(ByteArray(byteCount))
            buffer.flip()
            return byteCount
        }

        override fun seekToFrame(frame: Long) {
            require(frame in 0..blocksBeforeEof.toLong())
            lastSeekFrame = frame
            blocksRead = frame.toInt()
        }

        override fun close() { closed = true }
    }

    private class RecordingOutput : PacPlaybackOutput {
        @Volatile var routeName: String? = null
        @Volatile var routeType: Int? = null
        override val routedDeviceName: String?
            get() = routeName
        override val routedDeviceType: Int?
            get() = routeType
        val writeCount = AtomicInteger()
        val prepareCount = AtomicInteger()
        val stopCount = AtomicInteger()
        val flushCount = AtomicInteger()
        @Volatile var preparedSampleRateHz = 0
        @Volatile var preparedEncodingCode = 0
        @Volatile var preparedChannelCount = 0
        val writeEntered = CountDownLatch(1)
        val firstWriteEntered = CountDownLatch(1)
        val pauseObserved = CountDownLatch(1)
        val writeAttempts = AtomicInteger()
        @Volatile var playing = false
        @Volatile var failWrite = false
        @Volatile var blockWrites = false
        @Volatile var pauseFirstWrite = false
        @Volatile var failStop = false

        override fun prepare(sampleRateHz: Int, channelCount: Int, encodingCode: Int) {
            assertEquals(48_000, sampleRateHz)
            assertEquals(2, channelCount)
            assertTrue(encodingCode in setOf(2, 3, 4))
            preparedSampleRateHz = sampleRateHz
            preparedEncodingCode = encodingCode
            preparedChannelCount = channelCount
            prepareCount.incrementAndGet()
        }

        override fun play() { playing = true }
        override fun pause() {
            playing = false
            pauseObserved.countDown()
        }

        override fun write(pcm: ByteBuffer): Int {
            writeEntered.countDown()
            val attempt = writeAttempts.incrementAndGet()
            if (pauseFirstWrite && attempt == 1) {
                firstWriteEntered.countDown()
                check(pauseObserved.await(2, TimeUnit.SECONDS)) {
                    "Test did not observe the output pause."
                }
                throw InterruptedException("simulated pause cancellation")
            }
            if (failWrite) throw IllegalStateException("simulated output failure")
            if (blockWrites && attempt == 1) {
                while (pauseObserved.count > 0 && !Thread.currentThread().isInterrupted) Thread.sleep(2)
                throw InterruptedException("simulated output cancellation")
            }
            val bytes = pcm.remaining()
            val bytesPerSample = when (preparedEncodingCode) {
                2 -> 2
                3 -> 3
                4 -> 4
                else -> error("Unsupported prepared PCM encoding.")
            }
            check(bytes % (preparedChannelCount * bytesPerSample) == 0) {
                "PAC emitted a partial PCM frame."
            }
            pcm.position(pcm.limit())
            writeCount.incrementAndGet()
            return bytes
        }

        override fun flush() { flushCount.incrementAndGet() }

        override fun stop() {
            stopCount.incrementAndGet()
            if (failStop) throw IllegalStateException("simulated stop failure")
            playing = false
        }

        override fun close() = stop()
    }
}
