package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max

/**
 * Persistent URL-to-host-storage queue. Jobs are stored in app-private preferences;
 * payload bytes are streamed directly to a staging file and atomically finalized.
 */
internal class ServerDownloadManager(
    context: Context,
    private val root: () -> File,
    private val markMediaIndexDirty: () -> Unit,
    callFactory: okhttp3.Call.Factory? = null,
    private val persistSnapshot: ((String) -> Boolean)? = null,
    private val moveFile: ((File, File) -> Unit)? = null
) : AutoCloseable {
    private data class Job(
        val id: String,
        val url: String,
        var fileName: String,
        val requestedDirectory: String?,
        val requestedFileName: String?,
        val requireHttps: Boolean,
        var destinationPath: String?,
        val createdAt: Long,
        var downloadedBytes: Long = 0,
        var totalBytes: Long? = null,
        var speedBytesPerSecond: Long = 0,
        var status: String = QUEUED,
        var error: String? = null,
        var attemptGeneration: Long = 0
    )

    private val preferences = context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
    private val lock = Any()
    private val jobs = LinkedHashMap<String, Job>()
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "PocketLink-server-downloads").apply { isDaemon = true }
    }
    private val client = OkHttpClient.Builder()
        .dns(ValidatingDns)
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(45, TimeUnit.SECONDS)
        .writeTimeout(20, TimeUnit.SECONDS)
        .callTimeout(0, TimeUnit.MILLISECONDS)
        .build()
    private val callFactory = callFactory ?: client
    @Volatile private var activeCall: okhttp3.Call? = null
    @Volatile private var started = false
    private var starting = false
    @Volatile private var closed = false

    init {
        load()
    }

    fun start() {
        val recovery = synchronized(lock) {
            if (closed || started || starting) return
            starting = true
            val interrupted = jobs.values.filter {
                it.status == DOWNLOADING || it.status == FINALIZING
            }
            val pendingFinalization = mutableListOf<Job>()
            var alreadyFinalizedCount = 0
            val persisted = persistMutationLocked {
                trimTerminalHistoryLocked(MAX_JOBS)
                interrupted.forEach { job ->
                    val target = job.destinationPath?.let(::File)
                    val partial = job.destinationPath?.let { File("$it.part") }
                    val expectedBytes = job.totalBytes
                    when (job.status) {
                        DOWNLOADING -> when {
                            target?.isFile == true && partial?.exists() != true &&
                                expectedBytes != null && target.length() == expectedBytes -> {
                                // The rename may have completed just before process death.
                                job.status = COMPLETED
                                job.downloadedBytes = target.length()
                                job.speedBytesPerSecond = 0
                                job.error = null
                                alreadyFinalizedCount++
                            }
                            target?.exists() != true && partial?.isFile == true &&
                                expectedBytes != null && partial.length() == expectedBytes -> {
                                // Persist FINALIZING before performing the filesystem rename.
                                job.status = FINALIZING
                                job.speedBytesPerSecond = 0
                                pendingFinalization += job
                            }
                            target?.exists() == true -> {
                                job.status = FAILED
                                job.error = "Interrupted download has an ambiguous destination/staging state"
                                job.speedBytesPerSecond = 0
                            }
                            else -> {
                                job.status = QUEUED
                                job.downloadedBytes = partial?.takeIf { it.isFile }?.length() ?: 0L
                                job.speedBytesPerSecond = 0
                            }
                        }
                        FINALIZING -> when {
                            target?.isFile == true && partial?.exists() != true &&
                                expectedBytes != null && target.length() == expectedBytes -> {
                                job.status = COMPLETED
                                job.downloadedBytes = target.length()
                                job.speedBytesPerSecond = 0
                                job.error = null
                                alreadyFinalizedCount++
                            }
                            target?.exists() != true && partial?.isFile == true &&
                                expectedBytes != null && partial.length() == expectedBytes -> {
                                // The durable FINALIZING journal already exists; rename outside
                                // the rollback-sensitive preference transaction below.
                                pendingFinalization += job
                            }
                            target?.exists() != true && partial?.isFile == true -> {
                                job.status = QUEUED
                                job.downloadedBytes = partial.length()
                                job.speedBytesPerSecond = 0
                            }
                            else -> {
                                job.status = FAILED
                                job.error = "Interrupted finalization could not be safely reconciled"
                                job.speedBytesPerSecond = 0
                            }
                        }
                    }
                }
            }
            if (!persisted) {
                starting = false
                return
            }
            Triple(interrupted.size, pendingFinalization.toList(), alreadyFinalizedCount)
        }

        var finalizedCount = recovery.third
        try {
            recovery.second.forEach { job ->
                val destinationPath = synchronized(lock) {
                    if (closed || jobs[job.id] !== job || job.status != FINALIZING) null
                    else job.destinationPath
                } ?: return@forEach
                synchronized(lock) {
                    // Keep the job lifecycle locked across rename and completion commit so
                    // remove/pause/cancel cannot race startup finalization and orphan a file.
                    if (closed || jobs[job.id] !== job || job.status != FINALIZING) {
                        return@synchronized
                    }
                    val target = File(destinationPath)
                    val partial = File("$destinationPath.part")
                    val moved = runCatching { moveStagedFile(partial, target) }.isSuccess
                    val persisted = persistMutationLocked {
                        if (moved) {
                            job.status = COMPLETED
                            job.downloadedBytes = target.length()
                            job.totalBytes = target.length()
                            job.speedBytesPerSecond = 0
                            job.error = null
                        } else {
                            job.status = FAILED
                            job.error = "Interrupted finalization could not be safely completed"
                            job.speedBytesPerSecond = 0
                        }
                    }
                    if (!persisted) return
                    if (moved) finalizedCount++
                }
            }

            synchronized(lock) {
                if (closed) return
                started = true
                starting = false
            }
        } finally {
            synchronized(lock) { starting = false }
        }

        if (recovery.first > 0) {
            NativeDiagnostics.record(
                level = "WARN",
                category = "transfer",
                component = "server_downloads",
                message = "Recovered interrupted host download jobs",
                fields = mapOf("recovered_jobs" to recovery.first)
            )
        }
        if (finalizedCount > 0) markMediaIndexDirty()
        pump()
    }

    fun enqueue(
        rawUrl: String,
        directory: String?,
        filenameOverride: String?,
        requireHttps: Boolean = false
    ): JSONObject {
        val url = validateUrl(rawUrl, requireHttps).toString()
        val normalizedDirectory = directory?.trim()?.trim('/')?.takeIf { it.isNotEmpty() }
        if (normalizedDirectory != null) resolveDirectory(normalizedDirectory)
        val normalizedFileName = filenameOverride?.trim()?.takeIf { it.isNotEmpty() }?.let { sanitizeFilename(it) }
        val job = Job(
            id = UUID.randomUUID().toString(),
            url = url,
            fileName = normalizedFileName ?: filenameFromUrl(url),
            requestedDirectory = normalizedDirectory,
            requestedFileName = normalizedFileName,
            requireHttps = requireHttps,
            destinationPath = null,
            createdAt = System.currentTimeMillis()
        )
        synchronized(lock) {
            check(!closed) { "Download service is unavailable" }
            check(persistMutationLocked {
                trimTerminalHistoryLocked(MAX_JOBS - 1)
                check(jobs.size < MAX_JOBS) {
                    "Download queue is full; remove or finish existing jobs before adding another"
                }
                jobs[job.id] = job
            }) { "Could not save download queue" }
        }
        recordJobEvent("INFO", "queued", job.id, QUEUED)
        pump()
        return jobJson(job)
    }

    fun list(): JSONObject = synchronized(lock) {
        val values = JSONArray()
        jobs.values.sortedByDescending { it.createdAt }.forEach { values.put(jobJson(it)) }
        JSONObject().put("items", values)
    }

    fun pause(id: String): JSONObject? {
        val (job, callToCancel) = synchronized(lock) {
            val value = jobs[id] ?: return null
            if (value.status == COMPLETED || value.status == CANCELLED) return@synchronized jobJson(value) to null
            val call = if (value.status == DOWNLOADING) activeCall else null
            check(persistMutationLocked {
                value.status = PAUSED
                value.attemptGeneration++
                value.speedBytesPerSecond = 0
            }) { "Could not save download queue" }
            jobJson(value) to call
        }
        callToCancel?.cancel()
        recordJobEvent("INFO", "paused", id, PAUSED)
        return job
    }

    fun resume(id: String): JSONObject? {
        val result = synchronized(lock) {
            val job = jobs[id] ?: return null
            if (job.status == COMPLETED) return jobJson(job)
            check(persistMutationLocked {
                job.status = QUEUED
                job.attemptGeneration++
                job.error = null
                job.speedBytesPerSecond = 0
            }) { "Could not save download queue" }
            jobJson(job)
        }
        recordJobEvent("INFO", "resumed", id, QUEUED)
        pump()
        return result
    }

    fun cancel(id: String): JSONObject? {
        val (result, callToCancel) = synchronized(lock) {
            val job = jobs[id] ?: return null
            val call = if (job.status == DOWNLOADING && job.status != COMPLETED) activeCall else null
            check(persistMutationLocked {
                if (job.status != COMPLETED) {
                    job.status = CANCELLED
                    job.attemptGeneration++
                }
                job.speedBytesPerSecond = 0
            }) { "Could not save download queue" }
            jobJson(job) to call
        }
        callToCancel?.cancel()
        if (result.optString("status") == CANCELLED) {
            recordJobEvent("INFO", "cancelled", id, CANCELLED)
        }
        return result
    }

    fun remove(id: String, deleteFile: Boolean): Boolean {
        val (job, callToCancel) = synchronized(lock) {
            val value = jobs[id] ?: return false
            val call = if (value.status == DOWNLOADING) activeCall else null
            if (!persistMutationLocked {
                    jobs.remove(id)
                    value.status = CANCELLED
                    value.attemptGeneration++
                }) return false
            value to call
        }
        callToCancel?.cancel()
        job.destinationPath?.let { path ->
            runCatching { File("$path.part").delete() }
            if (deleteFile) runCatching { File(path).delete() }
        }
        recordJobEvent("INFO", "removed", id, "removed")
        return true
    }

    private fun pump() {
        val next = synchronized(lock) {
            if (!started || closed || jobs.values.any { it.status == DOWNLOADING }) return
            val queued = jobs.values.firstOrNull { it.status == QUEUED } ?: return@synchronized null
            if (!persistMutationLocked {
                    queued.status = DOWNLOADING
                    queued.attemptGeneration++
                    queued.error = null
                }) return@synchronized null
            queued
        } ?: return
        val generation = next.attemptGeneration
        recordJobEvent("INFO", "started", next.id, DOWNLOADING)
        executor.execute { runJob(next, generation) }
    }

    private fun runJob(job: Job, generation: Long) {
        var response: okhttp3.Response? = null
        try {
            val existingTarget = job.destinationPath?.let(::File)
            val existingPart = job.destinationPath?.let { File("$it.part") }
            if (existingTarget?.exists() == true) {
                if (existingTarget.isFile && existingPart?.exists() != true &&
                    job.totalBytes != null && existingTarget.length() == job.totalBytes) {
                    synchronized(lock) {
                        if (!isCurrentAttemptLocked(job, generation)) return
                        check(persistMutationLocked {
                            job.status = COMPLETED
                            job.downloadedBytes = existingTarget.length()
                            job.speedBytesPerSecond = 0
                            job.error = null
                        }) { "Could not save recovered download completion" }
                    }
                    recordJobEvent("INFO", "completed", job.id, COMPLETED)
                    markMediaIndexDirty()
                    return
                }
                throw IOException("An existing destination prevents safe download recovery")
            }
            var currentUrl = job.url
            var redirects = 0
            var call: okhttp3.Call
            while (true) {
                val uri = validateUrl(currentUrl, job.requireHttps)
                val requestBuilder = Request.Builder().url(uri.toString()).get()
                val currentPart = job.destinationPath?.let { File("$it.part") }
                val offset = currentPart?.takeIf { it.isFile }?.length() ?: 0L
                if (offset > 0) requestBuilder.header("Range", "bytes=$offset-")
                call = callFactory.newCall(requestBuilder.build())
                val registered = synchronized(lock) {
                    if (!isCurrentAttemptLocked(job, generation)) false
                    else {
                        activeCall = call
                        true
                    }
                }
                if (!registered) throw InterruptedDownload()
                response = call.execute()
                if (response!!.code in 300..399) {
                    val location = response!!.header("Location")
                        ?: throw IOException("Download redirect did not include a destination")
                    if (++redirects > MAX_REDIRECTS) throw IOException("Too many download redirects")
                    currentUrl = uri.resolve(location)?.toString()
                        ?: throw IOException("Invalid download redirect")
                    validateUrl(currentUrl, job.requireHttps)
                    response!!.close()
                    response = null
                    continue
                }
                break
            }

            val result = response!!
            if (!result.isSuccessful) throw IOException("Download server returned HTTP ${result.code}")
            val body = result.body ?: throw IOException("Download response was empty")
            val name = job.requestedFileName
                ?: filenameFromHeaders(result.header("Content-Disposition"), currentUrl)
            if (job.destinationPath == null) {
                val directory = destinationDirectory(job.requestedDirectory, name, result.header("Content-Type"))
                val target = uniqueFile(directory, name)
                synchronized(lock) {
                    if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                    if (job.destinationPath == null) {
                        check(persistMutationLocked {
                            job.fileName = name
                            job.destinationPath = target.canonicalPath
                        }) { "Could not save download destination" }
                    }
                }
            }
            val target = File(job.destinationPath!!)
            val part = File("${target.path}.part")
            target.parentFile?.let { if (!it.exists() && !it.mkdirs()) throw IOException("Cannot create download folder") }
            val offset = if (part.exists()) part.length() else 0L
            val partialResponse = result.code == 206
            val contentRange = result.header("Content-Range")
            val parsedRange = contentRange?.let {
                Regex("^bytes (\\d+)-(\\d+)/(\\d+)$").matchEntire(it.trim())
            }
            val rangeStart = parsedRange?.groupValues?.get(1)?.toLongOrNull()
            val rangeEnd = parsedRange?.groupValues?.get(2)?.toLongOrNull()
            val contentRangeTotal = parsedRange?.groupValues?.get(3)?.toLongOrNull()
            if (partialResponse) {
                val validRange = rangeStart == offset &&
                    rangeEnd != null && contentRangeTotal != null &&
                    rangeEnd >= offset && contentRangeTotal > rangeEnd &&
                    (body.contentLength() < 0 || body.contentLength() == rangeEnd - offset + 1)
                if (!validRange) {
                    // Preserve the existing staging file: a malformed range response
                    // must not destroy bytes that may still be resumable.
                    throw IOException("Download server returned an invalid partial content range")
                }
            }
            val append = offset > 0 && partialResponse
            if (offset > 0 && !partialResponse && !part.delete()) {
                throw IOException("Cannot restart partial download")
            }
            synchronized(lock) {
                if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                check(persistMutationLocked {
                    job.totalBytes = contentRangeTotal ?: body.contentLength().takeIf { it >= 0 }?.let {
                        it + if (append) offset else 0L
                    }
                    job.downloadedBytes = if (append) offset else 0L
                }) { "Could not save download response metadata" }
            }
            val startedAt = System.nanoTime()
            var sampleAt = startedAt
            var sampleBytes = job.downloadedBytes
            var lastPersistAt = startedAt
            var lastPersistBytes = job.downloadedBytes
            val output = synchronized(lock) {
                if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                FileOutputStream(part, append)
            }
            body.byteStream().use { input ->
                output.use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        synchronized(lock) {
                            if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                        }
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        val now = System.nanoTime()
                        synchronized(lock) {
                            if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                            job.downloadedBytes += count
                            if (now - sampleAt >= 500_000_000L) {
                                job.speedBytesPerSecond = ((job.downloadedBytes - sampleBytes) * 1_000_000_000L /
                                    max(1L, now - sampleAt))
                                sampleAt = now
                                sampleBytes = job.downloadedBytes
                            }
                            if (now - lastPersistAt >= PROGRESS_PERSIST_INTERVAL_NANOS ||
                                job.downloadedBytes - lastPersistBytes >= PROGRESS_PERSIST_BYTE_INTERVAL) {
                                persistProgressLocked()
                                lastPersistAt = now
                                lastPersistBytes = job.downloadedBytes
                            }
                        }
                    }
                    output.fd.sync()
                }
            }
            synchronized(lock) {
                if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                persistLocked()
            }
            val expectedBytes = job.totalBytes
            val actualBytes = part.length()
            if (expectedBytes != null && actualBytes != expectedBytes) {
                throw IOException("Download ended before the expected file size")
            }
            val completionPersisted = synchronized(lock) {
                if (!isCurrentAttemptLocked(job, generation)) throw InterruptedDownload()
                if (target.exists()) throw IOException("A file with this name already exists")
                check(persistMutationLocked {
                    job.status = FINALIZING
                    job.downloadedBytes = actualBytes
                    job.totalBytes = actualBytes
                    job.speedBytesPerSecond = 0
                    job.error = null
                }) { "Could not save download finalization state" }
                try {
                    moveStagedFile(part, target)
                } catch (error: Exception) {
                    check(persistMutationLocked {
                        job.status = DOWNLOADING
                    }) { "Could not restore download state after finalization failure" }
                    throw IOException("Could not finalize downloaded file without replacing an existing destination", error)
                }
                persistMutationLocked {
                    job.status = COMPLETED
                    job.downloadedBytes = target.length()
                    job.totalBytes = target.length()
                    job.speedBytesPerSecond = 0
                    job.error = null
                }
            }
            if (completionPersisted) {
                recordJobEvent("INFO", "completed", job.id, COMPLETED, job.downloadedBytes, job.totalBytes)
            }
            markMediaIndexDirty()
        } catch (_: InterruptedDownload) {
            // Pause/cancel/host shutdown already persisted the intended state.
        } catch (error: Exception) {
            val failed = synchronized(lock) {
                if (isCurrentAttemptLocked(job, generation)) {
                    job.status = FAILED
                    job.error = error.message?.take(300) ?: "Download failed"
                    job.speedBytesPerSecond = 0
                    persistLocked()
                    true
                } else false
            }
            if (failed) {
                recordJobEvent(
                    "ERROR", "failed", job.id, FAILED,
                    job.downloadedBytes, job.totalBytes, error.javaClass.simpleName
                )
            }
        } finally {
            response?.close()
            synchronized(lock) {
                activeCall = null
            }
            pump()
        }
    }

    private fun isCurrentAttemptLocked(job: Job, generation: Long): Boolean =
        !closed && jobs[job.id] === job && job.attemptGeneration == generation && job.status == DOWNLOADING

    /**
     * Diagnostic events deliberately omit source URLs, filenames, destination paths,
     * and exception messages. Job IDs and byte counters are sufficient for correlation.
     */
    private fun recordJobEvent(
        level: String,
        event: String,
        jobId: String,
        status: String,
        downloadedBytes: Long? = null,
        totalBytes: Long? = null,
        errorType: String? = null
    ) {
        val fields = mutableMapOf<String, Any?>(
            "job_id" to jobId,
            "status" to status
        )
        if (downloadedBytes != null) fields["downloaded_bytes"] = downloadedBytes
        if (totalBytes != null) fields["total_bytes"] = totalBytes
        if (errorType != null) fields["error_type"] = errorType
        NativeDiagnostics.record(
            level = level,
            category = "transfer",
            component = "server_downloads",
            message = "Host download $event",
            fields = fields
        )
    }

    private fun moveStagedFile(source: File, target: File) {
        val injectedMove = moveFile
        if (injectedMove != null) injectedMove(source, target)
        else java.nio.file.Files.move(source.toPath(), target.toPath())
    }

    private fun destinationDirectory(requested: String?, name: String, mime: String?): File {
        val relative = requested ?: "Downloads/PocketLink"
        val base = resolveDirectory(relative)
        if (requested != null) return base
        val category = categoryFor(name, mime)
        val folder = File(base, category)
        if (!folder.exists() && !folder.mkdirs()) throw IOException("Cannot create $category folder")
        val canonicalBase = base.canonicalFile
        val canonicalFolder = folder.canonicalFile
        if (!canonicalFolder.path.startsWith(canonicalBase.path + File.separator)) {
            throw IllegalArgumentException("Download category folder resolves outside shared storage")
        }
        if (!canonicalFolder.isDirectory) throw IOException("Cannot access $category folder")
        return canonicalFolder
    }

    private fun resolveDirectory(relative: String): File {
        if (relative.startsWith("/") || relative.split('/').any { it.isBlank() || it == "." || it == ".." } ||
            relative.any { it.code < 32 } || relative.contains('\\')) {
            throw IllegalArgumentException("Invalid destination folder")
        }
        val base = root().canonicalFile
        val target = File(base, relative).canonicalFile
        if (target != base && !target.path.startsWith(base.path + File.separator)) {
            throw IllegalArgumentException("Destination is outside shared storage")
        }
        if (target.exists() && !target.isDirectory) throw IllegalArgumentException("Destination is not a folder")
        if (!target.exists() && !target.mkdirs()) throw IOException("Cannot create destination folder")
        return target
    }

    private fun uniqueFile(directory: File, name: String): File {
        val extension = name.substringAfterLast('.', "").takeIf { it.isNotEmpty() }?.let { ".$it" } ?: ""
        val stem = if (extension.isEmpty()) name else name.dropLast(extension.length)
        var candidate = File(directory, name)
        var index = 1
        while (candidate.exists() || File("${candidate.path}.part").exists()) {
            candidate = File(directory, "$stem ($index)$extension")
            index++
        }
        return candidate
    }

    private fun load() = synchronized(lock) {
        val array = runCatching { JSONArray(preferences.getString(KEY_JOBS, "[]")) }.getOrNull() ?: JSONArray()
        for (index in 0 until array.length()) {
            val value = array.optJSONObject(index) ?: continue
            val job = runCatching {
                Job(
                    id = value.getString("id"),
                    url = value.getString("url"),
                    fileName = value.optString("file_name", "download"),
                    requestedDirectory = value.optString("requested_directory").takeIf { it.isNotBlank() },
                    requestedFileName = value.optString("requested_file_name").takeIf { it.isNotBlank() },
                    requireHttps = value.optBoolean("require_https", false),
                    destinationPath = value.optString("destination_path").takeIf { it.isNotBlank() },
                    createdAt = value.optLong("created_at"),
                    downloadedBytes = value.optLong("downloaded_bytes"),
                    totalBytes = if (value.isNull("total_bytes")) null else value.optLong("total_bytes"),
                    status = value.optString("status", PAUSED),
                    error = value.optString("error").takeIf { it.isNotBlank() }
                )
            }.getOrNull() ?: continue
            jobs[job.id] = job
        }
    }

    private fun persistMutationLocked(mutation: () -> Unit): Boolean {
        val originalJobs = LinkedHashMap(jobs)
        val snapshots = originalJobs.mapValues { (_, job) -> job.copy() }
        fun rollback() {
            jobs.clear()
            jobs.putAll(originalJobs)
            snapshots.forEach { (id, snapshot) ->
                originalJobs[id]?.let { restoreJob(it, snapshot) }
            }
        }
        try {
            mutation()
        } catch (error: Throwable) {
            rollback()
            throw error
        }
        if (persistLocked()) return true
        rollback()
        return false
    }

    private fun restoreJob(target: Job, snapshot: Job) {
        target.fileName = snapshot.fileName
        target.destinationPath = snapshot.destinationPath
        target.downloadedBytes = snapshot.downloadedBytes
        target.totalBytes = snapshot.totalBytes
        target.speedBytesPerSecond = snapshot.speedBytesPerSecond
        target.status = snapshot.status
        target.error = snapshot.error
        target.attemptGeneration = snapshot.attemptGeneration
    }

    private fun persistLocked(): Boolean {
        val snapshot = serializeLocked()
        return persistSnapshot?.invoke(snapshot)
            ?: preferences.edit().putString(KEY_JOBS, snapshot).commit()
    }

    private fun persistProgressLocked(): Boolean {
        val snapshot = serializeLocked()
        val testPersistence = persistSnapshot
        if (testPersistence != null) return testPersistence(snapshot)
        preferences.edit().putString(KEY_JOBS, snapshot).apply()
        return true
    }

    private fun serializeLocked(): String {
        val array = JSONArray()
        jobs.values.forEach { job ->
            array.put(JSONObject()
                .put("id", job.id)
                .put("url", job.url)
                .put("file_name", job.fileName)
                .put("requested_directory", job.requestedDirectory)
                .put("requested_file_name", job.requestedFileName)
                .put("require_https", job.requireHttps)
                .put("destination_path", job.destinationPath)
                .put("created_at", job.createdAt)
                .put("downloaded_bytes", job.downloadedBytes)
                .put("total_bytes", job.totalBytes ?: JSONObject.NULL)
                .put("speed_bytes_per_second", job.speedBytesPerSecond)
                .put("status", job.status)
                .put("error", job.error))
        }
        return array.toString()
    }

    private fun trimTerminalHistoryLocked(targetSize: Int) {
        while (jobs.size > targetSize) {
            val oldestTerminal = jobs.values
                .asSequence()
                .filter { it.status == COMPLETED || it.status == FAILED || it.status == CANCELLED }
                .minByOrNull { it.createdAt }
                ?: return
            jobs.remove(oldestTerminal.id)
        }
    }

    private fun jobJson(job: Job) = JSONObject()
        .put("id", job.id)
        .put("url", job.url)
        .put("file_name", job.fileName)
        .put("destination_path", job.destinationPath ?: JSONObject.NULL)
        .put("created_at", job.createdAt)
        .put("downloaded_bytes", job.downloadedBytes)
        .put("total_bytes", job.totalBytes ?: JSONObject.NULL)
        .put("speed_bytes_per_second", job.speedBytesPerSecond)
        .put("status", job.status)
        .put("error", job.error ?: JSONObject.NULL)

    override fun close() {
        val callToCancel = synchronized(lock) {
            if (closed) return
            closed = true
            jobs.values.filter { it.status == DOWNLOADING }.forEach {
                it.status = QUEUED
                it.attemptGeneration++
                it.speedBytesPerSecond = 0
            }
            persistLocked()
            activeCall
        }
        callToCancel?.cancel()
        executor.shutdownNow()
        client.dispatcher.cancelAll()
        client.connectionPool.evictAll()
    }

    private class InterruptedDownload : IOException()

    companion object {
        private const val KEY_JOBS = "jobs_v1"
        private const val MAX_REDIRECTS = 5
        private const val MAX_JOBS = 256
        private const val PROGRESS_PERSIST_INTERVAL_NANOS = 5_000_000_000L
        private const val PROGRESS_PERSIST_BYTE_INTERVAL = 8L * 1024 * 1024
        private const val QUEUED = "queued"
        private const val DOWNLOADING = "downloading"
        private const val FINALIZING = "finalizing"
        private const val PAUSED = "paused"
        private const val COMPLETED = "completed"
        private const val FAILED = "failed"
        private const val CANCELLED = "cancelled"

        private val ValidatingDns = object : Dns {
            override fun lookup(hostname: String): List<InetAddress> {
                val addresses = Dns.SYSTEM.lookup(hostname)
                if (addresses.isEmpty() || addresses.any(::isUnsafeAddress)) {
                    throw IOException("Downloads to private or local network addresses are blocked")
                }
                return addresses
            }
        }

        private fun isUnsafeAddress(address: InetAddress): Boolean {
            val host = address.hostAddress.lowercase(Locale.ROOT)
            return address.isAnyLocalAddress || address.isLoopbackAddress ||
                address.isLinkLocalAddress || address.isSiteLocalAddress ||
                address.isMulticastAddress || host.startsWith("fc") || host.startsWith("fd") ||
                (address.address.size == 4 &&
                    (address.address[0].toInt() and 0xff) == 100 &&
                    (address.address[1].toInt() and 0xff) in 64..127)
        }

        private fun validateUrl(value: String, requireHttps: Boolean = false): URI {
            val uri = try { URI(value.trim()) } catch (_: Exception) {
                throw IllegalArgumentException("Enter a valid HTTP or HTTPS URL")
            }
            val scheme = uri.scheme?.lowercase(Locale.ROOT)
            if ((scheme != "http" && scheme != "https") ||
                (requireHttps && scheme != "https") ||
                uri.host.isNullOrBlank() || uri.rawUserInfo != null) {
                throw IllegalArgumentException("Enter a valid HTTP or HTTPS URL without credentials")
            }
            val host = uri.host
            val literal = runCatching { InetAddress.getByName(host) }.getOrNull()
            if (literal != null && isUnsafeAddress(literal)) {
                throw IllegalArgumentException("Downloads to private or local network addresses are blocked")
            }
            return uri
        }

        private fun filenameFromUrl(url: String): String {
            val segment = runCatching { URI(url).rawPath.substringAfterLast('/') }.getOrNull().orEmpty()
            val decoded = runCatching { URLDecoder.decode(segment, StandardCharsets.UTF_8.name()) }.getOrNull()
            return sanitizeFilename(decoded?.takeIf { it.isNotBlank() } ?: "download")
        }

        private fun filenameFromHeaders(disposition: String?, url: String): String {
            if (!disposition.isNullOrBlank()) {
                val encoded = Regex("filename\\*\\s*=\\s*UTF-8''([^;]+)", RegexOption.IGNORE_CASE)
                    .find(disposition)?.groupValues?.getOrNull(1)
                if (encoded != null) {
                    val decoded = runCatching { URLDecoder.decode(encoded.trim().trim('"'), "UTF-8") }.getOrNull()
                    if (!decoded.isNullOrBlank()) return sanitizeFilename(decoded)
                }
                val quoted = Regex("filename\\s*=\\s*\"([^\"]+)\"", RegexOption.IGNORE_CASE)
                    .find(disposition)?.groupValues?.getOrNull(1)
                if (!quoted.isNullOrBlank()) return sanitizeFilename(quoted)
                val plain = Regex("filename\\s*=\\s*([^;]+)", RegexOption.IGNORE_CASE)
                    .find(disposition)?.groupValues?.getOrNull(1)?.trim()?.trim('"')
                if (!plain.isNullOrBlank()) return sanitizeFilename(plain)
            }
            return filenameFromUrl(url)
        }

        private fun sanitizeFilename(value: String): String {
            val safe = value.replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), "_")
                .trim().trimStart('.').take(240)
            return safe.takeIf { it.isNotBlank() && it != "." && it != ".." } ?: "download"
        }

        private fun categoryFor(name: String, mime: String?): String {
            val ext = name.substringAfterLast('.', "").lowercase(Locale.ROOT)
            val type = mime?.substringBefore(';')?.lowercase(Locale.ROOT).orEmpty()
            return when {
                ext in setOf("mp4", "mkv", "mov", "avi", "webm", "m4v", "3gp", "mpeg", "mpg", "ts", "m3u8") || type.startsWith("video/") -> "Videos"
                ext in setOf("mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "alac", "aiff", "aif", "ape", "wv", "dsf", "dff") || type.startsWith("audio/") -> "Music"
                ext in setOf("jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "avif") || type.startsWith("image/") -> "Photos"
                ext == "apk" || type == "application/vnd.android.package-archive" -> "APK"
                ext in setOf("zip", "7z", "rar", "tar", "gz", "bz2", "xz", "zst", "iso") ||
                    type in setOf("application/zip", "application/x-7z-compressed", "application/vnd.rar", "application/x-tar", "application/gzip", "application/x-bzip2", "application/x-xz") -> "Archives"
                ext in setOf("pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "odt", "ods", "odp", "csv") ||
                    type.startsWith("text/") || type.startsWith("application/pdf") ||
                    type.startsWith("application/vnd.openxmlformats-officedocument.") ||
                    type in setOf("application/msword", "application/vnd.ms-excel", "application/vnd.ms-powerpoint", "application/rtf", "application/vnd.oasis.opendocument.text", "application/vnd.oasis.opendocument.spreadsheet", "application/vnd.oasis.opendocument.presentation") -> "Documents"
                else -> "Others"
            }
        }
    }
}
