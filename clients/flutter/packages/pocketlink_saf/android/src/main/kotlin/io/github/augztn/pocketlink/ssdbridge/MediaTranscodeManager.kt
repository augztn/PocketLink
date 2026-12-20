package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.TransformationRequest
import java.io.File
import java.security.MessageDigest

internal object MediaTranscodePolicy {
    const val MAX_INPUT_BYTES = 4L * 1024L * 1024L * 1024L
    const val MAX_OUTPUT_BYTES = 2L * 1024L * 1024L * 1024L
    const val MAX_CACHE_BYTES = 4L * 1024L * 1024L * 1024L
    const val MIN_FREE_SPACE_BYTES = MAX_OUTPUT_BYTES + 512L * 1024L * 1024L
    const val CACHE_TTL_MS = 24L * 60L * 60L * 1000L

    fun acceptsInputSize(sizeBytes: Long): Boolean = sizeBytes in 1L..MAX_INPUT_BYTES
    fun acceptsOutputSize(sizeBytes: Long): Boolean = sizeBytes in 1L..MAX_OUTPUT_BYTES

    fun cacheId(sourceIdentity: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("pocketlink-h264-aac-v1:$sourceIdentity".toByteArray(Charsets.UTF_8))
        return digest.take(16).joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }
}

@OptIn(UnstableApi::class)
internal class MediaTranscodeManager(context: Context) {
    data class JobSnapshot(
        val id: String,
        val state: String,
        val progress: Int,
        val createdAtEpochMs: Long,
        val updatedAtEpochMs: Long,
        val error: String? = null
    )

    private class Job(
        val id: String,
        val output: File,
        val working: File,
        val createdAt: Long
    ) {
        @Volatile var transformer: Transformer? = null
        @Volatile var state: String = "running"
        @Volatile var progress: Int = 0
        @Volatile var updatedAt: Long = createdAt
        @Volatile var error: String? = null
    }

    private val appContext = context.applicationContext
    private val cacheDirectory = File(appContext.cacheDir, "pocketlink-media-transcode")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val lock = Any()
    private val jobs = LinkedHashMap<String, Job>()
    private var activeJob: Job? = null

    init {
        if (cacheDirectory.isDirectory) {
            cacheDirectory.listFiles()?.filter { it.name.endsWith(".part.mp4") }?.forEach { it.delete() }
            pruneCache(protected = null)
        }
    }

    fun enqueue(sourceUri: Uri, sourceIdentity: String, inputSizeBytes: Long): JobSnapshot {
        require(MediaTranscodePolicy.acceptsInputSize(inputSizeBytes)) {
            "Transcoding accepts known input sizes from 1 byte up to 4 GiB."
        }
        check(cacheDirectory.isDirectory || cacheDirectory.mkdirs()) {
            "Could not create the private transcode cache."
        }
        val id = MediaTranscodePolicy.cacheId(sourceIdentity)
        val output = File(cacheDirectory, "$id.mp4")
        val working = File(cacheDirectory, "$id.part.mp4")
        val now = System.currentTimeMillis()

        synchronized(lock) {
            jobs[id]?.let { existing ->
                if (existing.state == "running") return snapshot(existing)
                if (existing.state == "complete" && output.isFile &&
                    output.lastModified() + MediaTranscodePolicy.CACHE_TTL_MS > now &&
                    MediaTranscodePolicy.acceptsOutputSize(output.length())
                ) return snapshot(existing)
                jobs.remove(id)
            }
            if (output.isFile && output.lastModified() + MediaTranscodePolicy.CACHE_TTL_MS > now &&
                MediaTranscodePolicy.acceptsOutputSize(output.length())
            ) {
                val cached = JobSnapshot(id, "complete", 100, output.lastModified(), now)
                return cached
            }
            output.delete()
            working.delete()
            check(activeJob == null) { "Another transcode is already running. Retry after it completes." }
            cacheDirectory.listFiles()?.filter { it.name.endsWith(".part.mp4") }?.forEach { it.delete() }
            pruneCache(protected = output)
            val stats = StatFs(cacheDirectory.absolutePath)
            check(stats.availableBytes >= MediaTranscodePolicy.MIN_FREE_SPACE_BYTES) {
                "At least 2.5 GiB of free cache storage is required."
            }
            val job = Job(id, output, working, now)
            jobs[id] = job
            activeJob = job
            trimJobHistory()
            mainHandler.post {
                if (job.state != "running") return@post
                try {
                    val transformer = Transformer.Builder(appContext)
                        .setVideoMimeType(MimeTypes.VIDEO_H264)
                        .setAudioMimeType(MimeTypes.AUDIO_AAC)
                        .addListener(listenerFor(id, output, working))
                        .build()
                    job.transformer = transformer
                    transformer.start(MediaItem.fromUri(sourceUri), working.absolutePath)
                    scheduleProgress(job)
                } catch (error: Exception) {
                    fail(job, error.message ?: "The media transformer could not start.")
                }
            }
            return snapshot(job)
        }
    }

    fun list(): List<JobSnapshot> = synchronized(lock) {
        jobs.values.map(::snapshot).sortedByDescending { it.createdAtEpochMs }
    }

    fun cancel(id: String): Boolean {
        val job = synchronized(lock) { jobs[id]?.takeIf { it.state == "running" } } ?: return false
        mainHandler.post {
            synchronized(lock) {
                if (job.state != "running") return@post
                job.state = "cancelled"
                job.error = null
                job.updatedAt = System.currentTimeMillis()
                if (activeJob === job) activeJob = null
            }
            job.transformer?.let { runCatching { it.cancel() } }
            job.working.delete()
        }
        return true
    }

    fun outputFile(id: String): File? {
        if (!id.matches(Regex("[a-f0-9]{32}"))) return null
        val file = File(cacheDirectory, "$id.mp4")
        if (!file.isFile || !MediaTranscodePolicy.acceptsOutputSize(file.length())) return null
        val job = synchronized(lock) { jobs[id] }
        if (job != null && job.state != "complete") return null
        if (file.lastModified() + MediaTranscodePolicy.CACHE_TTL_MS <= System.currentTimeMillis()) {
            file.delete()
            return null
        }
        return file
    }

    fun close() {
        val current = synchronized(lock) { activeJob }
        if (current != null) cancel(current.id)
    }

    private fun listenerFor(id: String, output: File, working: File) = object : Transformer.Listener {
        override fun onCompleted(composition: Composition, exportResult: ExportResult) {
            val job = synchronized(lock) { jobs[id]?.takeIf { it.state == "running" } } ?: return
            if (!MediaTranscodePolicy.acceptsOutputSize(working.length())) {
                fail(job, "The transcoded output exceeded the 2 GiB limit or was empty.")
                working.delete()
                return
            }
            output.delete()
            if (!working.renameTo(output)) {
                fail(job, "The completed transcode could not be moved into the cache.")
                working.delete()
                return
            }
            synchronized(lock) {
                job.state = "complete"
                job.progress = 100
                job.updatedAt = System.currentTimeMillis()
                if (activeJob === job) activeJob = null
            }
            pruneCache(protected = output)
        }

        override fun onFallbackApplied(
            composition: Composition,
            originalTransformationRequest: TransformationRequest,
            fallbackTransformationRequest: TransformationRequest
        ) {
            val job = synchronized(lock) { jobs[id]?.takeIf { it.state == "running" } } ?: return
            fail(job, "This device cannot satisfy the requested H.264/AAC output profile.")
            job.transformer?.let { runCatching { it.cancel() } }
        }

        override fun onError(
            composition: Composition,
            exportResult: ExportResult,
            exportException: ExportException
        ) {
            val job = synchronized(lock) { jobs[id]?.takeIf { it.state == "running" } } ?: return
            fail(job, exportException.message ?: "The media could not be transcoded on this device.")
            working.delete()
        }
    }

    private fun scheduleProgress(job: Job) {
        mainHandler.postDelayed({
            if (job.state != "running") return@postDelayed
            val transformer = job.transformer
            if (transformer == null) {
                scheduleProgress(job)
                return@postDelayed
            }
            if (job.working.length() > MediaTranscodePolicy.MAX_OUTPUT_BYTES) {
                runCatching { transformer.cancel() }
                fail(job, "The transcoded output exceeded the 2 GiB limit.")
                job.working.delete()
                return@postDelayed
            }
            val progress = ProgressHolder()
            if (runCatching { transformer.getProgress(progress) }.getOrNull() ==
                Transformer.PROGRESS_STATE_AVAILABLE
            ) {
                job.progress = progress.progress.coerceIn(0, 99)
                job.updatedAt = System.currentTimeMillis()
            }
            scheduleProgress(job)
        }, PROGRESS_POLL_MS)
    }

    private fun fail(job: Job, message: String) {
        synchronized(lock) {
            job.state = "failed"
            job.error = message.take(MAX_ERROR_CHARS)
            job.updatedAt = System.currentTimeMillis()
            if (activeJob === job) activeJob = null
        }
        job.working.delete()
    }

    private fun snapshot(job: Job) = JobSnapshot(
        id = job.id,
        state = job.state,
        progress = job.progress,
        createdAtEpochMs = job.createdAt,
        updatedAtEpochMs = job.updatedAt,
        error = job.error
    )

    private fun pruneCache(protected: File?) {
        val files = cacheDirectory.listFiles()?.filter { it.isFile && it != protected } ?: return
        val now = System.currentTimeMillis()
        files.filter { it.lastModified() + MediaTranscodePolicy.CACHE_TTL_MS <= now }
            .forEach { it.delete() }
        val remaining = cacheDirectory.listFiles()?.filter { it.isFile && it != protected }
            ?.sortedBy { it.lastModified() } ?: return
        var total = remaining.sumOf { it.length() }
        val protectedBytes = protected?.length()?.coerceAtMost(MediaTranscodePolicy.MAX_CACHE_BYTES) ?: 0L
        val remainingBudget = (MediaTranscodePolicy.MAX_CACHE_BYTES - protectedBytes).coerceAtLeast(0L)
        for (file in remaining) {
            if (total <= remainingBudget) break
            val size = file.length()
            if (file.delete()) total -= size
        }
    }

    private fun trimJobHistory() {
        while (jobs.size > MAX_RETAINED_JOBS) {
            val oldest = jobs.values.firstOrNull { it.state != "running" } ?: return
            jobs.remove(oldest.id)
        }
    }

    companion object {
        private const val PROGRESS_POLL_MS = 250L
        private const val MAX_ERROR_CHARS = 240
        private const val MAX_RETAINED_JOBS = 40
    }
}
