package io.github.augztn.pocketlink.ssdbridge

import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean

/**
 * End-to-end local-file PAC session:
 * Symphonia/JNI decoder -> direct PCM buffer -> Android AudioTrack.
 *
 * The Android media-channel adapter owns this session for local PAC playback;
 * MPV remains the fallback and playlist/timeline coordinator.
 */
internal interface PacPlaybackDecoder : Closeable {
    val sampleRateHz: Int
    val channelCount: Int
    val encodingCode: Int
    val outputSampleRateHz: Int get() = sampleRateHz
    val outputChannelCount: Int get() = channelCount
    val outputEncodingCode: Int get() = encodingCode
    val isDopCarrier: Boolean get() = false
    val durationFrames: Long get() = -1L
    val hasKnownDuration: Boolean get() = false
    fun readInto(buffer: ByteBuffer): Int
    fun seekToFrame(frame: Long)
    fun setDspPreset(preset: Int) {}
    fun setDspSettings(settings: List<Double>) {}
    fun setReplayGainEnabled(enabled: Boolean) {}
}

internal interface PacPlaybackOutput : Closeable {
    val routedDeviceName: String? get() = null
    val routedDeviceType: Int? get() = null
    fun prepare(sampleRateHz: Int, channelCount: Int, encodingCode: Int)
    fun prepare(sampleRateHz: Int, channelCount: Int, encodingCode: Int, isDopCarrier: Boolean) =
        prepare(sampleRateHz, channelCount, encodingCode)
    fun play()
    fun pause()
    fun write(pcm: ByteBuffer): Int
    fun flush()
    fun stop()
}

internal class PacPlaybackSession(
    private val output: PacPlaybackOutput = PacAudioTrackOutput(),
    private val decoderFactory: (String) -> PacPlaybackDecoder = ::PacNativeDecoder,
    private val onCompleted: () -> Unit = {},
    private val onFailure: (Throwable) -> Unit = {},
    private val stopJoinTimeoutMs: Long = STOP_JOIN_TIMEOUT_MS,
) : Closeable {
    init {
        require(stopJoinTimeoutMs > 0) { "PAC renderer stop timeout must be positive." }
    }

    enum class State { STOPPED, PLAYING, PAUSED, COMPLETED, FAILED }

    private val monitor = Object()
    private val lifecycleLock = Any()
    // JNI decoder handles are mutable; serialize native reads against seeks.
    private val decoderLock = Any()
    private val stopped = AtomicBoolean(true)
    private val seekGeneration = java.util.concurrent.atomic.AtomicLong(0)

    @Volatile
    private var outputPrepared = false

    @Volatile
    var state: State = State.STOPPED
        private set

    @Volatile
    private var decoder: PacPlaybackDecoder? = null

    @Volatile
    private var worker: Thread? = null

    val sampleRateHz: Int get() = decoder?.sampleRateHz ?: 0
    val channelCount: Int get() = decoder?.channelCount ?: 0
    val encodingCode: Int get() = decoder?.encodingCode ?: 0
    val outputSampleRateHz: Int get() = decoder?.outputSampleRateHz ?: 0
    val outputChannelCount: Int get() = decoder?.outputChannelCount ?: 0
    val outputEncodingCode: Int get() = decoder?.outputEncodingCode ?: 0
    val isDopCarrier: Boolean get() = decoder?.isDopCarrier ?: false
    val routedDeviceName: String? get() = output.routedDeviceName
    val routedDeviceType: Int? get() = output.routedDeviceType
    val durationFrames: Long get() = decoder?.durationFrames ?: -1L
    val hasKnownDuration: Boolean get() = decoder?.hasKnownDuration ?: false

    /** Opens a local path and starts rendering. Replaces any previous session. */
    fun start(path: String) = start { decoderFactory(path) }

    /** Starts from an already-resolved source, including a SAF descriptor-backed decoder. */
    fun start(openDecoder: () -> PacPlaybackDecoder) = synchronized(lifecycleLock) {
        stopInternal()
        val opened = openDecoder()
        try {
            output.prepare(
                sampleRateHz = opened.outputSampleRateHz,
                channelCount = opened.outputChannelCount,
                encodingCode = opened.outputEncodingCode,
                isDopCarrier = opened.isDopCarrier,
            )
            outputPrepared = true
            decoder = opened
            stopped.set(false)
            output.play()
            state = State.PLAYING
            worker = Thread({ renderLoop(opened) }, "PAC-PCM-Renderer").apply {
                isDaemon = true
                start()
            }
        } catch (failure: Throwable) {
            stopped.set(true)
            if (outputPrepared) runCatching { output.stop() }
            outputPrepared = false
            opened.close()
            decoder = null
            state = State.FAILED
            throw failure
        }
    }

    fun pause() = synchronized(lifecycleLock) {
        if (state != State.PLAYING) return@synchronized
        state = State.PAUSED
        try {
            output.pause()
        } catch (failure: Throwable) {
            state = State.PLAYING
            synchronized(monitor) { monitor.notifyAll() }
            throw failure
        }
        synchronized(monitor) { monitor.notifyAll() }
    }

    /** Converts milliseconds to source frames and seeks without leaking pre-seek PCM. */
    fun seekToMilliseconds(positionMs: Long) {
        require(positionMs >= 0) { "PAC seek position must be non-negative." }
        val sampleRate = sampleRateHz
        check(sampleRate > 0) { "PAC decoder sample rate is unavailable." }
        val frame = Math.multiplyExact(positionMs, sampleRate.toLong()) / 1_000L
        seekToFrame(frame)
    }

    /** Seek to an absolute source frame without allowing buffered pre-seek PCM to escape. */
    fun seekToFrame(frame: Long) = synchronized(lifecycleLock) {
        require(frame >= 0) { "PAC seek position must be non-negative." }
        check(state == State.PLAYING || state == State.PAUSED) {
            "PAC can only seek during an active playback session."
        }
        val resumeAfterSeek = state == State.PLAYING
        if (resumeAfterSeek) {
            // Publish PAUSED before cancelling the output write. The renderer
            // may wake immediately from that cancellation and must not resume
            // reading the decoder while the seek is still in progress.
            state = State.PAUSED
            try {
                output.pause()
            } catch (failure: Throwable) {
                state = State.PLAYING
                synchronized(monitor) { monitor.notifyAll() }
                throw failure
            }
            synchronized(monitor) { monitor.notifyAll() }
        }
        try {
            synchronized(decoderLock) {
                checkNotNull(decoder) { "PAC decoder is not available." }.seekToFrame(frame)
            }
            // Invalidate any renderer buffer as soon as the decoder moves.
            // Even if output.flush fails, pre-seek PCM must never be replayed.
            seekGeneration.incrementAndGet()
            output.flush()
        } catch (failure: Throwable) {
            if (resumeAfterSeek) {
                runCatching { output.play() }.onSuccess {
                    state = State.PLAYING
                    synchronized(monitor) { monitor.notifyAll() }
                }
            }
            throw failure
        }
        if (resumeAfterSeek) {
            output.play()
            state = State.PLAYING
            synchronized(monitor) { monitor.notifyAll() }
        }
    }

    fun setReplayGainEnabled(enabled: Boolean) = synchronized(lifecycleLock) {
        if (enabled) {
            check(state == State.PLAYING || state == State.PAUSED) {
                "PAC ReplayGain can only change during an active playback session."
            }
            check(!isDopCarrier) { "ReplayGain is unavailable for DoP carrier playback." }
        }
        synchronized(decoderLock) {
            checkNotNull(decoder) { "PAC decoder is not available." }
                .setReplayGainEnabled(enabled)
        }
    }

    fun setDspPreset(preset: Int) = synchronized(lifecycleLock) {
        require(preset in 0..3) { "PAC DSP preset must be between 0 and 3." }
        check(state == State.PLAYING || state == State.PAUSED) {
            "PAC DSP can only change during an active playback session."
        }
        synchronized(decoderLock) {
            checkNotNull(decoder) { "PAC decoder is not available." }.setDspPreset(preset)
        }
    }

    fun setDspSettings(settings: List<Double>) = synchronized(lifecycleLock) {
        require(settings.size == 21 && settings.all { it.isFinite() }) {
            "PAC DSP requires 21 finite settings."
        }
        val gains = settings.take(10)
        val crossfeedMix = settings[10]
        val stereoWidth = settings[11]
        val bassDb = settings[12]
        val trebleDb = settings[13]
        val compressorEnabled = settings[14]
        val threshold = settings[15]
        val ratio = settings[16]
        val knee = settings[17]
        val attack = settings[18]
        val release = settings[19]
        val limiterEnabled = settings[20]
        val spatialGain = (1.0 + crossfeedMix * 0.5) * maxOf(1.0, stereoWidth)
        val requiredHeadroom = gains.filter { it > 0.0 }.sum() +
            maxOf(0.0, bassDb) +
            maxOf(0.0, trebleDb) +
            20.0 * kotlin.math.log10(spatialGain)
        require(gains.all { it in -12.0..12.0 } &&
            crossfeedMix in 0.0..1.0 && stereoWidth in 0.0..1.6 &&
            bassDb in -12.0..12.0 &&
            trebleDb in -12.0..12.0 &&
            (compressorEnabled == 0.0 || compressorEnabled == 1.0) &&
            threshold in -60.0..0.0 &&
            ratio in 1.0..20.0 && knee in 0.0..24.0 &&
            attack in 1.0..100.0 && release in 10.0..1_000.0 &&
            (limiterEnabled == 0.0 || limiterEnabled == 1.0) &&
            requiredHeadroom.isFinite() &&
            requiredHeadroom <= 18.0) {
            "PAC DSP settings exceed supported ranges or the combined 18 dB headroom budget."
        }
        check(state == State.PLAYING || state == State.PAUSED) {
            "PAC DSP can only change during an active playback session."
        }
        synchronized(decoderLock) {
            checkNotNull(decoder) { "PAC decoder is not available." }.setDspSettings(settings)
        }
    }

    fun resume() = synchronized(lifecycleLock) {
        if (state != State.PAUSED) return@synchronized
        output.play()
        state = State.PLAYING
        synchronized(monitor) { monitor.notifyAll() }
    }

    fun stop() = synchronized(lifecycleLock) { stopInternal() }

    private fun stopInternal() {
        stopped.set(true)
        state = State.STOPPED
        synchronized(monitor) { monitor.notifyAll() }
        // Cancels an in-progress non-blocking AudioTrack write.
        val outputStopFailure = if (outputPrepared) {
            outputPrepared = false
            runCatching { output.stop() }.exceptionOrNull()
        } else {
            null
        }
        val oldWorker = worker
        oldWorker?.interrupt()
        if (oldWorker != null && oldWorker !== Thread.currentThread()) {
            oldWorker.join(stopJoinTimeoutMs)
            check(!oldWorker.isAlive) { "PAC renderer did not stop within the timeout." }
        }
        synchronized(this) {
            if (worker === oldWorker) worker = null
            decoder?.close()
            decoder = null
            state = State.STOPPED
        }
        if (outputStopFailure != null) {
            throw IllegalStateException("PAC output failed while stopping.", outputStopFailure)
        }
    }

    override fun close() = stop()

    private fun renderLoop(activeDecoder: PacPlaybackDecoder) {
        // Native reads require complete interleaved frames. In particular,
        // stereo packed S24 uses six-byte frames, so 128 KiB must be rounded down.
        val bytesPerSample = when (activeDecoder.outputEncodingCode) {
            PCM_S16_LE -> 2
            PCM_S24_LE_PACKED -> 3
            PCM_S32_LE -> 4
            else -> error("PAC decoder returned an unsupported PCM encoding.")
        }
        val frameBytes = Math.multiplyExact(activeDecoder.outputChannelCount, bytesPerSample)
        check(frameBytes > 0) { "PAC decoder returned an invalid PCM frame size." }
        val alignedBufferBytes = PCM_BUFFER_BYTES - PCM_BUFFER_BYTES % frameBytes
        val pcm = ByteBuffer.allocateDirect(alignedBufferBytes)
        var hasPcm = false
        var observedSeekGeneration = seekGeneration.get()
        try {
            while (!stopped.get()) {
                if (!awaitPlaying()) break
                val currentSeekGeneration = seekGeneration.get()
                if (currentSeekGeneration != observedSeekGeneration) {
                    pcm.clear()
                    hasPcm = false
                    observedSeekGeneration = currentSeekGeneration
                }

                if (!hasPcm) {
                    pcm.clear()
                    val bytesRead = synchronized(decoderLock) {
                        activeDecoder.readInto(pcm)
                    }
                    // A seek may pause the session while a native read is in flight.
                    // Wait for it to finish before allowing any pre-seek PCM to reach output.
                    if (!awaitPlaying()) break
                    if (seekGeneration.get() != observedSeekGeneration) {
                        observedSeekGeneration = seekGeneration.get()
                        hasPcm = false
                        continue
                    }
                    if (bytesRead == 0) {
                        completeSession()
                        return
                    }
                    if (seekGeneration.get() != observedSeekGeneration) {
                        observedSeekGeneration = seekGeneration.get()
                        hasPcm = false
                        continue
                    }
                    hasPcm = true
                }

                try {
                    // Keep the same buffer and its current position if pause
                    // cancels a partial non-blocking write.
                    output.write(pcm)
                    hasPcm = false
                } catch (_: InterruptedException) {
                    if (stopped.get()) return
                    if (!awaitPlaying()) return
                }
            }
        } catch (failure: Throwable) {
            if (!stopped.get()) failSession(failure)
        } finally {
            // If stop timed out while a native read was blocked, release the
            // decoder only after that read has returned and the worker exits.
            if (stopped.get()) closeDecoderIfOwned(activeDecoder)
        }
    }

    private fun closeDecoderIfOwned(activeDecoder: PacPlaybackDecoder) {
        val shouldClose = synchronized(this) {
            if (decoder !== activeDecoder) {
                false
            } else {
                decoder = null
                if (worker === Thread.currentThread()) worker = null
                true
            }
        }
        if (shouldClose) runCatching { activeDecoder.close() }
    }

    private fun awaitPlaying(): Boolean = synchronized(monitor) {
        while (!stopped.get() && state == State.PAUSED) {
            try {
                monitor.wait()
            } catch (_: InterruptedException) {
                if (stopped.get()) return@synchronized false
            }
        }
        !stopped.get() && state == State.PLAYING
    }

    @Synchronized
    private fun completeSession() {
        if (stopped.get()) return
        stopped.set(true)
        if (outputPrepared) {
            outputPrepared = false
            runCatching { output.stop() }
        }
        decoder?.close()
        decoder = null
        state = State.COMPLETED
        onCompleted()
    }

    @Synchronized
    private fun failSession(failure: Throwable) {
        if (stopped.get()) return
        stopped.set(true)
        if (outputPrepared) {
            outputPrepared = false
            runCatching { output.stop() }
        }
        runCatching { decoder?.close() }
        decoder = null
        state = State.FAILED
        onFailure(failure)
    }

    private companion object {
        const val PCM_S16_LE = 2
        const val PCM_S24_LE_PACKED = 3
        const val PCM_S32_LE = 4
        const val PCM_BUFFER_BYTES = 128 * 1024
        const val STOP_JOIN_TIMEOUT_MS = 2_000L
    }
}
