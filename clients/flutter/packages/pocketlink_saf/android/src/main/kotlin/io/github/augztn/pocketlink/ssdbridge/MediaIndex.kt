package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import androidx.exifinterface.media.ExifInterface
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal data class IndexedFile(
    val volume: String,
    val path: String,
    val name: String,
    val type: String,
    val size: Long,
    val modified: Long,
    val mime: String,
    val category: String?,
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val durationMs: Long? = null,
    val metadataScanned: Boolean = false,
    val width: Int? = null,
    val height: Int? = null,
    val rotationDegrees: Int? = null,
    val orientation: Int? = null
)

internal data class IndexStamp(
    val size: Long,
    val modified: Long,
    val category: String? = null,
    val metadataScanned: Boolean = false
)

internal data class SkippedIndexItem(val volume: String, val path: String, val reason: String)

/** True when a previously indexed descendant would be lost by accepting an empty listing. */
internal fun hasIndexedDescendants(indexedPaths: Set<String>, parentPath: String): Boolean {
    val prefix = if (parentPath.isEmpty()) "" else "$parentPath/"
    return indexedPaths.any { it.startsWith(prefix) && it != parentPath }
}

internal class MediaIndexScanner(
    context: Context,
    private val internalRoot: () -> File,
    private val externalRoots: () -> List<Pair<String, DocumentFile>>,
    private val maxDirectoriesPerBatch: Int = MAX_DIRECTORIES_PER_BATCH
) {
    init {
        require(maxDirectoriesPerBatch > 0) { "Directory batch size must be positive" }
    }
    private val appContext = context.applicationContext
    private val database = MediaIndexDatabase(appContext)
    private val reportPrefs = context.applicationContext.getSharedPreferences("media-index-report", Context.MODE_PRIVATE)

    private fun readSourceConfig(): org.json.JSONObject = try {
        org.json.JSONObject(reportPrefs.getString("source_config", "{}") ?: "{}")
    } catch (_: Exception) {
        org.json.JSONObject()
    }

    private fun sourceConfig(volume: String): org.json.JSONObject =
        readSourceConfig().optJSONObject(volume)?.let { org.json.JSONObject(it.toString()) }
            ?: org.json.JSONObject().put("enabled", true).put("excluded_paths", org.json.JSONArray())

    private fun sourceEnabled(volume: String): Boolean = sourceConfig(volume).optBoolean("enabled", true)

    private fun excludedPaths(volume: String): List<String> {
        val values = sourceConfig(volume).optJSONArray("excluded_paths") ?: return emptyList()
        return (0 until values.length()).mapNotNull { values.optString(it).takeIf { path -> path.isNotBlank() } }
    }

    private fun isExcludedPath(path: String, exclusions: List<String>): Boolean =
        exclusions.any { excluded -> path == excluded || path.startsWith("$excluded/") }

    private fun normalizeSourcePath(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.startsWith("/") || trimmed.length > 2048 || trimmed.any { it.code == 92 }) return null
        val path = trimmed.trimEnd('/')
        if (path.isEmpty()) return null
        val segments = path.split('/')
        if (segments.any { it.isBlank() || it == "." || it == ".." }) return null
        return segments.joinToString("/")
    }

    /** Persistent source inventory and per-source indexing policy. */
    @Synchronized fun sources(): org.json.JSONObject {
        val available = try { externalRoots().map { it.first }.toSet() } catch (_: Exception) { emptySet() }
        val known = linkedSetOf("internal").apply {
            addAll(available)
            addAll(snapshotVolumeReports().map { it.optString("volume") }.filter(String::isNotBlank))
            addAll(readSourceConfig().keys().asSequence().toList())
        }
        val reports = snapshotVolumeReports().associateBy { it.optString("volume") }
        val items = org.json.JSONArray()
        known.sorted().forEach { volume ->
            val config = sourceConfig(volume)
            val enabled = config.optBoolean("enabled", true)
            val isAvailable = volume == "internal" || volume in available
            val report = reports[volume]
            val state = when {
                !enabled -> "disabled"
                !isAvailable -> "unavailable"
                report != null -> report.optString("state", "ready")
                else -> "ready"
            }
            items.put(org.json.JSONObject()
                .put("volume", volume)
                .put("enabled", enabled)
                .put("available", isAvailable)
                .put("state", state)
                .put("excluded_paths", config.optJSONArray("excluded_paths") ?: org.json.JSONArray())
                .put("last_scanned_at", report?.optLong("completed_at") ?: 0L)
                .put("error", report?.optString("error") ?: ""))
        }
        return org.json.JSONObject().put("sources", items)
    }

    @Synchronized fun configureSource(
        volume: String,
        enabled: Boolean? = null,
        excludedPath: String? = null,
        excluded: Boolean? = null
    ): org.json.JSONObject {
        require(volume == "internal" || volume == "usb1" || volume == "usb2" ||
            Regex("usb-(?:[a-f0-9]{16}|manual-[a-f0-9]{16})").matches(volume)) {
            "Unknown media source"
        }
        require((excludedPath == null) == (excluded == null)) {
            "An excluded path and its enabled state must be supplied together"
        }
        val root = readSourceConfig()
        val config = sourceConfig(volume)
        if (enabled != null) config.put("enabled", enabled)
        if (excludedPath != null && excluded != null) {
            val normalized = normalizeSourcePath(excludedPath)
                ?: throw IllegalArgumentException("Excluded path must be a safe relative folder path")
            val current = config.optJSONArray("excluded_paths") ?: org.json.JSONArray()
            val paths = (0 until current.length()).map { current.optString(it) }.toMutableSet()
            if (excluded) {
                require(paths.size < 100 || normalized in paths) { "A source can have at most 100 excluded folders" }
                paths.add(normalized)
            } else {
                paths.remove(normalized)
            }
            config.put("excluded_paths", org.json.JSONArray().also { array ->
                paths.sorted().forEach { path -> array.put(path) }
            })
        }
        root.put(volume, config)
        reportPrefs.edit().putString("source_config", root.toString()).apply()
        dirty.set(true)
        requestScan(force = true, trigger = "source-settings")
        return sources()
    }
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "PocketLink-MediaIndex").apply { isDaemon = true }
    }
    private val running = AtomicBoolean(false)
    private val dirty = AtomicBoolean(false)
    private val closeRequested = AtomicBoolean(false)
    private val databaseClosed = AtomicBoolean(false)
    @Volatile private var started = false
    @Volatile private var lastAttemptStartedAt = reportPrefs.getLong(
        "last_attempt_started_at", readScanHistory().optJSONObject(0)?.optLong("started_at") ?: 0L
    )
    @Volatile private var lastAttemptFinishedAt = reportPrefs.getLong(
        "last_attempt_finished_at", readScanHistory().optJSONObject(0)?.optLong("completed_at") ?: 0L
    )
    @Volatile private var lastSuccessfulAt = reportPrefs.getLong(
        "last_successful_at",
        (0 until readScanHistory().length()).mapNotNull { index ->
            readScanHistory().optJSONObject(index)?.takeIf { it.optString("state") == "complete" }
                ?.optLong("completed_at")?.takeIf { it > 0L }
        }.maxOrNull() ?: 0L
    )
    @Volatile private var scanned = readScanHistory().optJSONObject(0)?.optInt("scanned") ?: 0
    @Volatile private var scannedDirectories = 0
    @Volatile private var unchanged = 0
    @Volatile private var skipped = readScanHistory().optJSONObject(0)?.optInt("skipped") ?: 0
    @Volatile private var state = if (lastAttemptStartedAt > lastAttemptFinishedAt) "interrupted" else
        (readScanHistory().optJSONObject(0)?.optString("state") ?: "idle")
    @Volatile private var lastError: String? = readScanHistory().optJSONObject(0)?.optString("last_error")?.takeIf { it.isNotBlank() }
    @Volatile private var lastCompletedAt: Long = readScanHistory().optJSONObject(0)?.optLong("completed_at") ?: 0L
    @Volatile private var lastScanStartedAt: Long = reportPrefs.getLong(
        "last_attempt_started_at", readScanHistory().optJSONObject(0)?.optLong("started_at") ?: 0L
    )
    @Volatile private var scanRunId: String = reportPrefs.getString(
        "last_attempt_run_id", readScanHistory().optJSONObject(0)?.optString("run_id").orEmpty()
    ) ?: ""
    @Volatile private var scanTrigger: String = reportPrefs.getString("last_attempt_trigger", "automatic") ?: "automatic"
    @Volatile private var queuedTrigger: String? = null
    @Volatile private var lastScanTrigger: String = reportPrefs.getString("last_trigger", "automatic") ?: "automatic"
    @Volatile private var newFiles = readScanHistory().optJSONObject(0)?.optInt("new_files") ?: 0
    @Volatile private var updatedFiles = readScanHistory().optJSONObject(0)?.optInt("updated_files") ?: 0
    @Volatile private var scannedBytes = readScanHistory().optJSONObject(0)?.optLong("scanned_bytes") ?: 0L
    private val disconnectedVolumes = java.util.Collections.newSetFromMap(
        java.util.concurrent.ConcurrentHashMap<String, Boolean>()
    ).apply {
        addAll(reportPrefs.getStringSet("disconnected_volumes", emptySet()) ?: emptySet())
    }
    private val volumeReports = java.util.concurrent.ConcurrentHashMap<String, org.json.JSONObject>().apply {
        val previous = readScanHistory().optJSONObject(0)?.optJSONArray("volumes")
        if (previous != null) for (index in 0 until previous.length()) {
            val item = previous.optJSONObject(index) ?: continue
            put(item.optString("volume"), org.json.JSONObject(item.toString()))
        }
    }
    @Volatile private var currentSource: String? = null
    @Volatile private var currentPath: String? = null
    private val skippedItems = mutableListOf<SkippedIndexItem>().apply {
        val previous = readScanHistory().optJSONObject(0)?.optJSONArray("skipped_items")
        if (previous != null) for (index in 0 until previous.length()) {
            val item = previous.optJSONObject(index) ?: continue
            add(SkippedIndexItem(item.optString("volume"), item.optString("path"), item.optString("reason")))
        }
    }

    private val scanScheduler by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        MediaIndexScanScheduler(
            preferences = reportPrefs,
            isScanning = { state == "scanning" },
            isRunning = { running.get() },
            lastScanStartedAt = { lastScanStartedAt },
            lastCompletedAt = { lastCompletedAt },
            lastAttemptStartedAt = { lastAttemptStartedAt },
            requestScan = { force, trigger -> requestScan(force, trigger) }
        )
    }

    init {
        disconnectedVolumes.forEach { volume ->
            volumeReports[volume]?.let { previous ->
                volumeReports[volume] = org.json.JSONObject(previous.toString())
                    .put("state", "unavailable")
                    .put("stale", true)
                    .put("error", "Storage volume disconnected; indexed content is retained")
            }
        }
        if (disconnectedVolumes.isNotEmpty() && volumeReports.isNotEmpty() && state != "interrupted") {
            state = "partial"
            lastError = "External storage disconnected; its indexed content is retained but may be stale."
        }
    }

    private fun recordSkipped(volume: String, path: String, reason: String) {
        synchronized(skippedItems) {
            if (skippedItems.size < MAX_REPORTED_SKIPPED_ITEMS) {
                skippedItems += SkippedIndexItem(volume, path, reason)
            }
        }
    }

    fun markDirty() {
        dirty.set(true)
    }

    fun ensureStarted() {
        if (closeRequested.get()) return
        if (!started) {
            started = true
            if (database.hasScanCheckpoints()) {
                // Resume an interrupted volume traversal even when routine startup scans are disabled.
                requestScan(force = true, trigger = scanTrigger)
            } else if (database.hasUnscannedMusicMetadata()) {
                // Upgrade legacy media rows once even when routine automatic
                // scanning is disabled; unchanged files are not re-written.
                requestScan(force = true, trigger = "metadata-upgrade")
            } else if (scanScheduler.automaticScanningEnabled() && scanScheduler.scanOnStartupEnabled()) {
                requestScan(force = true, trigger = "automatic")
            } else {
                scanScheduler.ensureScheduleAnchor()
            }
        } else if (automaticScanningEnabled() && dirty.get() && !running.get()) {
            requestScan(force = true, trigger = "automatic")
        }
    }

    fun automaticScanningEnabled(): Boolean =
        scanScheduler.automaticScanningEnabled()

    fun scanIntervalMinutes(): Int = scanScheduler.scanIntervalMinutes()

    fun configureAutomaticScanning(
        enabled: Boolean,
        intervalMinutes: Int,
        scanOnStartup: Boolean = scanScheduler.scanOnStartupEnabled(),
        scanOnStorageChange: Boolean = scanScheduler.scanOnStorageChangeEnabled()
    ): org.json.JSONObject = scanScheduler.configure(
        enabled, intervalMinutes, scanOnStartup, scanOnStorageChange
    )

    fun automaticSettings(): org.json.JSONObject = scanScheduler.settings()

    fun maybeRunScheduledScan() = scanScheduler.maybeRunScheduledScan()

    fun runScheduledScanCheck() = maybeRunScheduledScan()

    fun onStorageChanged(connected: Boolean, volumeId: String? = null) {
        if (!connected) {
            // Never traverse a possibly detached SAF tree: some providers report
            // an empty directory on removal, which could otherwise prune valid rows.
            val externalIds = if (volumeId != null && volumeReports.containsKey(volumeId)) {
                mutableSetOf(volumeId)
            } else {
                snapshotVolumeReports().map { it.optString("volume") }
                    .filter { it.isNotBlank() && it != "internal" }.toMutableSet()
            }
            currentSource?.takeIf { it != "internal" }?.let { externalIds.add(it) }
            synchronized(this) {
                disconnectedVolumes.addAll(externalIds)
                reportPrefs.edit().putStringSet("disconnected_volumes", disconnectedVolumes.toSet()).apply()
            }
            externalIds.forEach { id ->
                volumeReports[id]?.let { previous ->
                    volumeReports[id] = org.json.JSONObject(previous.toString())
                        .put("state", "unavailable")
                        .put("stale", true)
                        .put("error", "Storage volume disconnected; indexed content is retained")
                }
            }
            if (externalIds.isNotEmpty()) {
                state = "partial"
                lastError = "External storage disconnected; its indexed content is retained but may be stale."
            }
            dirty.set(true)
            return
        }
        synchronized(this) {
            if (volumeId == null) disconnectedVolumes.clear() else disconnectedVolumes.remove(volumeId)
            reportPrefs.edit().putStringSet("disconnected_volumes", disconnectedVolumes.toSet()).apply()
        }
        val reconnectingIds = if (volumeId == null) snapshotVolumeReports().map { it.optString("volume") } else listOf(volumeId)
        reconnectingIds.forEach { id ->
            volumeReports[id]?.let { previous ->
                if (previous.optString("volume") != "internal" && previous.optString("state") == "unavailable") {
                    volumeReports[id] = org.json.JSONObject(previous.toString())
                        .put("state", "stale").put("stale", true)
                }
            }
        }
        dirty.set(true)
        if (database.hasScanCheckpoints()) {
            // A disconnected volume keeps its last safe checkpoint and resumes on reconnection.
            requestScan(force = true, trigger = scanTrigger)
        } else if (scanScheduler.automaticScanningEnabled() && scanScheduler.scanOnStorageChangeEnabled()) {
            requestScan(force = true, trigger = "automatic")
        }
    }

    fun retryFailedScan() {
        // requestScan coalesces a retry if the previous scan is still unwinding.
        // Do not drop the retry during the small window after state becomes partial
        // but before the worker clears its running flag.
        requestScan(force = true, trigger = "manual")
    }

    @Synchronized
    fun requestScan(force: Boolean, trigger: String = "manual") {
        if (closeRequested.get()) return
        if (running.get()) {
            // Coalesce refreshes and mutations into one follow-up pass.
            if (force) {
                dirty.set(true)
                queuedTrigger = trigger
            }
            return
        }
        if (started && !force && state == "complete") return
        started = true
        lastScanStartedAt = System.currentTimeMillis()
        lastAttemptStartedAt = lastScanStartedAt
        scanTrigger = trigger
        scanRunId = UUID.randomUUID().toString()
        reportPrefs.edit()
            .putLong("last_attempt_started_at", lastAttemptStartedAt)
            .putString("last_attempt_trigger", scanTrigger)
            .putString("last_attempt_run_id", scanRunId)
            .apply()
        newFiles = 0
        updatedFiles = 0
        scannedBytes = 0L
        dirty.set(false)
        running.set(true)
        state = "scanning"
        scanned = 0
        scannedDirectories = 0
        unchanged = 0
        skipped = 0
        currentSource = null
        currentPath = null
        synchronized(skippedItems) { skippedItems.clear() }
        lastError = null
        executor.execute {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND)
            try {
                val sources = mutableListOf<Pair<String, Any>>()
                if (sourceEnabled("internal")) sources += "internal" to internalRoot()
                externalRoots()
                    .filterNot { (id, _) -> id in disconnectedVolumes || volumeReports[id]?.optString("state") == "unavailable" || !sourceEnabled(id) }
                    .forEach { (id, root) -> sources += id to root }
                val previousVolumes = snapshotVolumeReports()
                val activeVolumeIds = sources.map { it.first }.toSet()
                volumeReports.clear()
                previousVolumes.filter { it.optString("volume") !in activeVolumeIds }.forEach { previous ->
                    val volume = previous.optString("volume")
                    val disabled = !sourceEnabled(volume)
                    volumeReports[volume] = org.json.JSONObject()
                        .put("volume", volume)
                        .put("state", if (disabled) "disabled" else "unavailable")
                        .put("stale", true)
                        .put("last_scanned_at", previous.optLong("completed_at"))
                        .put("error", if (disabled) "Indexing disabled; existing catalog entries are retained"
                            else "Storage volume is disconnected or no longer accessible")
                }
                var incompleteVolume = false
                sources.forEach { (id, root) ->
                    currentSource = id
                    val skippedBefore = skipped
                    val scannedBefore = scanned
                    val startedAt = System.currentTimeMillis()
                    volumeReports[id] = org.json.JSONObject()
                        .put("volume", id).put("state", "scanning").put("started_at", startedAt)
                    try {
                        val sourceComplete = scanSource(id, root)
                        if (closeRequested.get()) return@execute
                        if (!sourceComplete) incompleteVolume = true
                        volumeReports[id] = org.json.JSONObject()
                            .put("volume", id)
                            .put("state", when {
                                id in disconnectedVolumes -> "unavailable"
                                sourceComplete -> "complete"
                                else -> "partial"
                            })
                            .put("stale", id in disconnectedVolumes)
                            .put("started_at", startedAt)
                            .put("completed_at", System.currentTimeMillis())
                            .put("scanned", scanned - scannedBefore)
                            .put("skipped", skipped - skippedBefore)
                            .also { report ->
                                if (id in disconnectedVolumes) {
                                    report.put("error", "Storage disconnected during scan; previous index retained")
                                }
                            }
                    } catch (error: Exception) {
                        if (closeRequested.get()) return@execute
                        volumeReports[id] = org.json.JSONObject()
                            .put("volume", id)
                            .put("state", if (id in disconnectedVolumes) "unavailable" else "failed")
                            .put("stale", id in disconnectedVolumes)
                            .put("started_at", startedAt).put("completed_at", System.currentTimeMillis())
                            .put("error", if (id in disconnectedVolumes) "Storage disconnected during scan; previous index retained" else error.message ?: "Storage source could not be indexed")
                        skipped++
                        recordSkipped(id, "", error.message ?: "Storage source could not be indexed")
                        lastError = error.message ?: "One storage source could not be indexed"
                    } finally {
                        currentSource = null
                        currentPath = null
                    }
                }
                val unavailableVolumes = snapshotVolumeReports().any { it.optString("state") == "unavailable" }
                if (database.hasScanCheckpoints()) incompleteVolume = true
                if (lastError == null && skipped > 0) lastError = "Some files or folders could not be indexed."
                if (lastError == null && incompleteVolume) lastError = "One or more storage volumes could not be fully indexed; previous entries were retained."
                if (lastError == null && unavailableVolumes) {
                    lastError = "One or more previously indexed storage volumes are disconnected; their indexed content may be stale."
                }
                state = if (lastError == null && skipped == 0 && !unavailableVolumes && !incompleteVolume) "complete" else "partial"
                lastCompletedAt = System.currentTimeMillis()
                lastAttemptFinishedAt = lastCompletedAt
                reportPrefs.edit().putLong("last_attempt_finished_at", lastAttemptFinishedAt).apply()
                if (state == "complete") {
                    lastSuccessfulAt = lastCompletedAt
                    reportPrefs.edit().putLong("last_successful_at", lastSuccessfulAt).apply()
                }
                persistScanReport()
            } catch (error: Exception) {
                if (!closeRequested.get()) {
                    state = "failed"
                    lastError = error.message ?: "Index scan failed"
                    lastCompletedAt = System.currentTimeMillis()
                    lastAttemptFinishedAt = lastCompletedAt
                    reportPrefs.edit().putLong("last_attempt_finished_at", lastAttemptFinishedAt).apply()
                    persistScanReport()
                }
                currentSource = null
                currentPath = null
            } finally {
                val nextTrigger = synchronized(this) {
                    running.set(false)
                    val shouldRescan = !closeRequested.get() && dirty.getAndSet(false)
                    val trigger = queuedTrigger ?: scanTrigger
                    queuedTrigger = null
                    shouldRescan to trigger
                }
                if (nextTrigger.first && !closeRequested.get()) {
                    requestScan(force = true, trigger = nextTrigger.second)
                }
                if (closeRequested.get()) closeDatabase()
            }
        }
    }

    private fun ensureScanActive() {
        if (closeRequested.get() || Thread.currentThread().isInterrupted) {
            throw InterruptedException("Media index scan cancelled during host shutdown")
        }
    }

    private fun ensureVolumeConnected(volume: String) {
        if (volume in disconnectedVolumes) {
            throw IllegalStateException("Storage volume disconnected during scan; checkpoint retained")
        }
    }

    private data class EmbeddedMediaMetadata(
        val title: String? = null,
        val artist: String? = null,
        val album: String? = null,
        val durationMs: Long? = null,
        val width: Int? = null,
        val height: Int? = null,
        val rotationDegrees: Int? = null,
        val orientation: Int? = null,
        val scanned: Boolean
    )

    private fun openMetadataStream(source: Any): InputStream? = when (source) {
        is File -> FileInputStream(source)
        is DocumentFile -> appContext.contentResolver.openInputStream(source.uri)
        else -> null
    }

    /**
     * Extract metadata without decoding full-resolution image pixels. Permission
     * failures remain retryable; unsupported or malformed files are marked attempted.
     */
    private fun extractMediaMetadata(source: Any?, category: String): EmbeddedMediaMetadata {
        if (source == null) return EmbeddedMediaMetadata(scanned = false)
        return try {
            when (category) {
                "music", "video" -> {
                    val retriever = MediaMetadataRetriever()
                    try {
                        when (source) {
                            is File -> retriever.setDataSource(source.absolutePath)
                            is DocumentFile -> retriever.setDataSource(appContext, source.uri)
                            else -> return EmbeddedMediaMetadata(scanned = false)
                        }
                        fun value(key: Int): String? = retriever.extractMetadata(key)
                            ?.trim()?.takeIf { it.isNotEmpty() }
                        if (category == "music") {
                            EmbeddedMediaMetadata(
                                title = value(MediaMetadataRetriever.METADATA_KEY_TITLE),
                                artist = value(MediaMetadataRetriever.METADATA_KEY_ARTIST),
                                album = value(MediaMetadataRetriever.METADATA_KEY_ALBUM),
                                durationMs = value(MediaMetadataRetriever.METADATA_KEY_DURATION)
                                    ?.toLongOrNull()?.takeIf { it > 0L },
                                scanned = true
                            )
                        } else {
                            EmbeddedMediaMetadata(
                                durationMs = value(MediaMetadataRetriever.METADATA_KEY_DURATION)
                                    ?.toLongOrNull()?.takeIf { it > 0L },
                                width = value(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                                    ?.toIntOrNull()?.takeIf { it > 0 },
                                height = value(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                                    ?.toIntOrNull()?.takeIf { it > 0 },
                                rotationDegrees = value(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                                    ?.toIntOrNull()?.let { ((it % 360) + 360) % 360 },
                                scanned = true
                            )
                        }
                    } finally {
                        try { retriever.release() } catch (_: Exception) { }
                    }
                }
                "photo" -> {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    openMetadataStream(source)?.use { BitmapFactory.decodeStream(it, null, bounds) }
                    val exif = try {
                        openMetadataStream(source)?.use { ExifInterface(it) }
                    } catch (error: SecurityException) {
                        throw error
                    } catch (_: Exception) {
                        null
                    }
                    val orientation = exif?.getAttributeInt(
                        ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_UNDEFINED
                    )?.takeIf { it != ExifInterface.ORIENTATION_UNDEFINED }
                    val rotation = when (orientation) {
                        ExifInterface.ORIENTATION_ROTATE_90 -> 90
                        ExifInterface.ORIENTATION_ROTATE_180 -> 180
                        ExifInterface.ORIENTATION_ROTATE_270 -> 270
                        ExifInterface.ORIENTATION_TRANSPOSE -> 90
                        ExifInterface.ORIENTATION_TRANSVERSE -> 270
                        else -> 0
                    }
                    EmbeddedMediaMetadata(
                        width = bounds.outWidth.takeIf { it > 0 },
                        height = bounds.outHeight.takeIf { it > 0 },
                        rotationDegrees = rotation,
                        orientation = orientation,
                        scanned = true
                    )
                }
                else -> EmbeddedMediaMetadata(scanned = true)
            }
        } catch (_: SecurityException) {
            EmbeddedMediaMetadata(scanned = false)
        } catch (_: Exception) {
            EmbeddedMediaMetadata(scanned = true)
        }
    }

    private fun scanSource(volume: String, root: Any): Boolean {
        ensureScanActive()
        val rootId = when (root) {
            is File -> root.canonicalPath
            is DocumentFile -> root.uri.toString()
            else -> throw IllegalArgumentException("Unsupported storage source")
        }
        val saved = database.scanCheckpoint(volume)?.let { org.json.JSONObject(it) }
        val savedState = saved?.optString("state")?.let { encoded ->
            runCatching { org.json.JSONObject(encoded) }.getOrNull()
        }
        val resume = saved != null &&
            saved.optString("root_id") == rootId &&
            saved.optString("scan_id").isNotBlank() &&
            savedState != null &&
            (savedState.optBoolean("normalized", false) ||
                (savedState.has("pending") && savedState.has("visited")))
        val scanId = if (resume) saved!!.optString("scan_id") else UUID.randomUUID().toString()
        var complete = savedState?.optBoolean("complete", true) ?: true
        var filesHealthy = savedState?.optBoolean("files_healthy", true) ?: true
        var mediaHealthy = savedState?.optBoolean("media_healthy", true) ?: true
        if (resume && savedState?.optBoolean("normalized", false) != true) {
            // Convert an existing JSON checkpoint once; subsequent updates touch only changed rows.
            database.saveScanCheckpoint(volume, rootId, scanId, savedState.toString())
        } else if (!resume) {
            database.beginScanCheckpoint(volume, rootId, scanId)
        }

        // Compare only the current bounded write batch with SQLite. Loading every
        // indexed path into maps makes memory usage grow with the entire volume.
        val pendingIndexItems = ArrayList<IndexedFile>(200)
        val batch = ArrayList<IndexedFile>(200)
        val unchangedFiles = ArrayList<String>(200)
        val unchangedMedia = ArrayList<String>(200)
        val metadataSources = HashMap<String, Any>(200)
        fun processPendingIndexItems() {
            if (pendingIndexItems.isEmpty()) return
            val paths = pendingIndexItems.map { it.path }
            val fileSnapshot = database.fileSnapshot(volume, paths)
            val mediaSnapshot = database.mediaSnapshot(volume, paths)
            pendingIndexItems.forEach { item ->
                val previousFile = fileSnapshot[item.path]
                val previousMedia = mediaSnapshot[item.path]
                val fileUnchanged = previousFile != null &&
                    previousFile.size == item.size &&
                    (if (item.modified <= 0L) previousFile.modified <= 0L else previousFile.modified == item.modified)
                if (item.type == "file") {
                    if (previousFile == null) newFiles++
                    else if (!fileUnchanged) updatedFiles++
                }
                val mediaUnchanged = when {
                    item.category == null -> previousMedia == null
                    previousMedia == null -> false
                    previousMedia.size != item.size || previousMedia.category != item.category -> false
                    item.modified <= 0L -> previousMedia.modified <= 0L
                    else -> previousMedia.modified == item.modified
                }
                val metadataNeedsRefresh = item.category != null &&
                    (!mediaUnchanged || previousMedia?.metadataScanned != true)
                scannedBytes += item.size
                scanned++
                if (fileUnchanged && mediaUnchanged && !metadataNeedsRefresh) {
                    unchanged++
                    unchangedFiles += item.path
                    if (item.category != null) unchangedMedia += item.path
                } else {
                    val indexedItem = if (metadataNeedsRefresh) {
                        val metadata = extractMediaMetadata(metadataSources[item.path], item.category.orEmpty())
                        item.copy(
                            title = metadata.title,
                            artist = metadata.artist,
                            album = metadata.album,
                            durationMs = metadata.durationMs,
                            metadataScanned = metadata.scanned,
                            width = metadata.width,
                            height = metadata.height,
                            rotationDegrees = metadata.rotationDegrees,
                            orientation = metadata.orientation
                        )
                    } else item
                    batch += indexedItem
                }
            }
            pendingIndexItems.clear()
            metadataSources.clear()
        }
        fun flush() {
            processPendingIndexItems()
            val snapshot = batch.toList()
            if (snapshot.isNotEmpty()) {
                try { database.upsertFiles(snapshot, scanId) } catch (error: Exception) {
                    filesHealthy = false
                    skipped++
                    recordSkipped(volume, "", error.message ?: "File index update failed")
                    lastError = error.message ?: "File index update failed"
                }
                try { database.upsertMedia(snapshot, scanId) } catch (error: Exception) {
                    mediaHealthy = false
                    skipped++
                    recordSkipped(volume, "", error.message ?: "Media index update failed")
                    lastError = error.message ?: "Media index update failed"
                }
            }
            try { database.markFilesSeen(volume, unchangedFiles.toList(), scanId) } catch (error: Exception) {
                filesHealthy = false
                skipped++
                recordSkipped(volume, "", error.message ?: "File index update failed")
                lastError = error.message ?: "File index update failed"
            }
            try { database.markMediaSeen(volume, unchangedMedia.toList(), scanId) } catch (error: Exception) {
                mediaHealthy = false
                skipped++
                recordSkipped(volume, "", error.message ?: "Media index update failed")
                lastError = error.message ?: "Media index update failed"
            }
            batch.clear()
            unchangedFiles.clear()
            unchangedMedia.clear()
        }
        fun add(
            path: String, name: String, directory: Boolean, size: Long, modified: Long,
            mime: String, source: Any? = null
        ) {
            val safeSize = size.coerceAtLeast(0L)
            val safeModified = modified.coerceAtLeast(0L)
            val category = if (directory) null else MediaFileClassifier.categoryFor(name, mime)
            pendingIndexItems += IndexedFile(volume, path, name, if (directory) "directory" else "file",
                safeSize, safeModified, mime, category)
            if (category != null && source != null) metadataSources[path] = source
            if (pendingIndexItems.size >= 200) flush()
        }

        if (root is File) {
            val internalRoot = root.canonicalFile
            if (!internalRoot.exists() || !internalRoot.isDirectory || !internalRoot.canRead()) {
                throw IllegalStateException("Internal storage is unavailable or unreadable")
            }
        }
        if (root is DocumentFile && (!root.exists() || !root.isDirectory || !root.canRead())) {
            throw IllegalStateException("Storage volume is disconnected, unavailable, or unreadable")
        }

        fun resolveDocumentDirectory(relativePath: String): DocumentFile? {
            var current = root as DocumentFile
            if (relativePath.isEmpty()) return current
            for (segment in relativePath.split('/')) {
                val child = uniqueNamedChild(current.listFiles().toList(), segment) { it.name } ?: return null
                if (!child.isDirectory) return null
                current = child
            }
            return current
        }

        val excluded = excludedPaths(volume)
        var deferredDirectories = false
        while (true) {
            ensureScanActive()
            ensureVolumeConnected(volume)
            val pendingBatch = database.pendingBatch(volume, scanId, maxDirectoriesPerBatch)
            if (pendingBatch.isEmpty()) break
            val consumedIds = pendingBatch.map { it.id }
            val pendingPaths = mutableListOf<String>()
            val deferredIds = mutableSetOf<Long>()
            val visitedThisBatch = mutableSetOf<String>()
            for (pendingItem in pendingBatch) {
                ensureScanActive()
                ensureVolumeConnected(volume)
                val relativePath = pendingItem.path
                currentPath = relativePath
                if (isExcludedPath(relativePath, excluded)) continue
                val identity: String
                val children: Array<out Any>
                when (root) {
                    is File -> {
                        val baseDirectory = root.canonicalFile
                        val directory = if (relativePath.isEmpty()) baseDirectory else File(baseDirectory, relativePath).canonicalFile
                        if (!(directory.path == baseDirectory.path || directory.path.startsWith(baseDirectory.path + File.separator))) {
                            complete = false
                            skipped++
                            recordSkipped(volume, relativePath, "Directory path could not be safely resolved")
                            continue
                        }
                        // A directory removed after its parent was listed is a normal
                        // deletion; an existing but unreadable directory is retryable.
                        if (!directory.exists() || !directory.isDirectory) continue
                        if (!directory.canRead()) {
                            deferredDirectories = true
                            deferredIds.add(pendingItem.id)
                            skipped++
                            recordSkipped(volume, relativePath, "Folder could not be read; queued for retry")
                            continue
                        }
                        identity = directory.path
                        if (database.hasVisited(volume, scanId, identity) || identity in visitedThisBatch) continue
                        val listedChildren: Array<out Any>? = try {
                            directory.listFiles()?.toList()?.toTypedArray()
                        } catch (_: Exception) {
                            null
                        }
                        if (listedChildren == null) {
                            deferredDirectories = true
                            deferredIds.add(pendingItem.id)
                            skipped++
                            recordSkipped(volume, relativePath, "Folder listing failed; queued for retry")
                            continue
                        }
                        children = listedChildren
                    }
                    is DocumentFile -> {
                        val directory = try { resolveDocumentDirectory(relativePath) } catch (_: Exception) { null }
                        if (directory == null || !directory.exists() || !directory.isDirectory || !directory.canRead()) {
                            deferredDirectories = true
                            deferredIds.add(pendingItem.id)
                            skipped++
                            recordSkipped(volume, relativePath, "Folder could not be read or resolved; queued for retry")
                            continue
                        }
                        identity = directory.uri.toString()
                        if (database.hasVisited(volume, scanId, identity) || identity in visitedThisBatch) continue
                        val listedChildren: Array<out Any>? = try {
                            directory.listFiles().toList().toTypedArray()
                        } catch (_: Exception) {
                            null
                        }
                        if (listedChildren == null) {
                            deferredDirectories = true
                            deferredIds.add(pendingItem.id)
                            skipped++
                            recordSkipped(volume, relativePath, "Folder listing failed; queued for retry")
                            continue
                        }
                        children = listedChildren
                        if (children.isEmpty() && database.hasIndexedDescendants(volume, relativePath)) {
                            deferredDirectories = true
                            deferredIds.add(pendingItem.id)
                            skipped++
                            recordSkipped(volume, relativePath, "Storage provider returned an empty listing; previous entries were retained and the folder was queued for retry")
                            continue
                        }
                    }
                    else -> throw IllegalArgumentException("Unsupported storage source")
                }
                visitedThisBatch.add(identity)
                scannedDirectories++
                val ambiguousSafNames = if (root is DocumentFile) {
                    children.filterIsInstance<DocumentFile>()
                        .mapNotNull { it.name }
                        .groupingBy { it }
                        .eachCount()
                        .filterValues { it > 1 }
                        .keys
                } else emptySet()
                if (ambiguousSafNames.isNotEmpty()) {
                    complete = false
                    ambiguousSafNames.forEach { duplicateName ->
                        skipped++
                        recordSkipped(
                            volume,
                            if (relativePath.isEmpty()) duplicateName else "$relativePath/$duplicateName",
                            "Storage provider returned duplicate display names; entries were skipped because path-based indexing cannot distinguish them"
                        )
                    }
                }
                children.forEach { child ->
                    if (root is DocumentFile && child is DocumentFile &&
                        child.name?.let { it in ambiguousSafNames } == true
                    ) return@forEach
                    ensureScanActive()
                    ensureVolumeConnected(volume)
                    when (child) {
                        is File -> {
                            // The lambda boundary loses the smart-cast for the heterogeneous root.
                            // File children are only produced by a File root.
                            val baseDirectory = (root as File).canonicalFile
                            val canonical = try { child.canonicalFile } catch (_: Exception) { null }
                            if (canonical == null || !(canonical.path == baseDirectory.path ||
                                    canonical.path.startsWith(baseDirectory.path + File.separator))) {
                                complete = false
                                skipped++
                                recordSkipped(volume, child.name, "Path could not be safely resolved")
                                return@forEach
                            }
                            val childPath = canonical.relativeTo(baseDirectory).invariantSeparatorsPath
                            if (isExcludedPath(childPath, excluded)) return@forEach
                            add(childPath, child.name, child.isDirectory, if (child.isFile) child.length() else 0L,
                                child.lastModified(), MediaFileClassifier.mimeForName(child.name), canonical)
                            if (child.isDirectory) pendingPaths.add(childPath)
                        }
                        is DocumentFile -> {
                            val name = child.name ?: run {
                                complete = false
                                skipped++
                                recordSkipped(volume, relativePath, "Storage provider returned an item without a name")
                                return@forEach
                            }
                            val childPath = if (relativePath.isEmpty()) name else "$relativePath/$name"
                            if (isExcludedPath(childPath, excluded)) return@forEach
                            add(childPath, name, child.isDirectory, if (child.isFile) child.length() else 0L,
                                child.lastModified(), child.type ?: MediaFileClassifier.mimeForName(name), child)
                            if (child.isDirectory) pendingPaths.add(childPath)
                        }
                    }
                }
            }
            ensureScanActive()
            flush()
            // Queue consumption, discovered directories, visited identities and health flags
            // commit atomically. A crash before commit safely replays this batch.
            database.commitScanBatch(
                volume, scanId, consumedIds.filterNot { it in deferredIds }, pendingPaths, visitedThisBatch,
                complete, filesHealthy, mediaHealthy
            )
            // Leave failed directory rows in the durable queue. Retry on the next
            // explicit/scheduled scan instead of dropping them or spinning here.
            if (deferredIds.isNotEmpty()) break
        }

        ensureScanActive()
        ensureVolumeConnected(volume)
        flush()
        synchronized(this) {
            ensureScanActive()
            ensureVolumeConnected(volume)
            if (complete && filesHealthy && mediaHealthy && !deferredDirectories) {
                database.removeExcludedSubtrees(volume, excluded)
                database.finishFilesSource(volume, scanId)
                ensureScanActive()
                ensureVolumeConnected(volume)
                database.finishMediaSource(volume, scanId)
            }
            if (!deferredDirectories) database.clearScanCheckpoint(volume)
        }
        return complete && filesHealthy && mediaHealthy && !deferredDirectories && volume !in disconnectedVolumes
    }

    /**
     * Snapshot through ConcurrentHashMap.forEach: collection iterators can race
     * between hasNext() and next() when a volume is removed concurrently.
     */
    private fun snapshotVolumeReports(): List<org.json.JSONObject> {
        val snapshot = mutableListOf<org.json.JSONObject>()
        volumeReports.forEach { _, report ->
            snapshot += org.json.JSONObject(report.toString())
        }
        return snapshot
    }

    fun status(includeDatabaseStats: Boolean = true): org.json.JSONObject {
        // Media page responses need scan progress, not whole-database aggregates.
        // Keep full counts and byte totals for the dedicated diagnostics endpoint.
        val stats = if (includeDatabaseStats) database.statsSnapshot() else null
        val counts = stats?.counts.orEmpty()
        val sizes = stats?.sizes.orEmpty()
        val history = readScanHistory()
        val result = org.json.JSONObject()
            .put("state", state)
            .put("last_attempt_started_at", lastAttemptStartedAt)
            .put("last_attempt_finished_at", lastAttemptFinishedAt)
            .put("last_successful_at", lastSuccessfulAt)
            .put("timezone_id", java.util.TimeZone.getDefault().id)
            .put("timezone_offset_minutes", java.util.TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 60_000)
            .put("scanned", scanned)
            .put("scanned_directories", scannedDirectories)
            .put("unchanged_count", unchanged)
            .put("indexed_count", (scanned - unchanged).coerceAtLeast(0))
            .put("skipped", skipped)
            .put("last_completed_at", lastCompletedAt)
            .put("last_scan_started_at", lastScanStartedAt)
            .put("scan_trigger", if (state == "scanning" || state == "interrupted") scanTrigger else lastScanTrigger)
            .put("scan_run_id", scanRunId)
            .put("new_files", newFiles)
            .put("updated_files", updatedFiles)
            .put("scanned_bytes", scannedBytes)
            .put("volumes", org.json.JSONArray().also { items ->
                snapshotVolumeReports().sortedBy { it.optString("volume") }
                    .forEach { items.put(org.json.JSONObject(it.toString())) }
            })
            .put("scan_history", history)
            .put("elapsed_ms", when (state) {
                "scanning" -> System.currentTimeMillis() - lastScanStartedAt
                "interrupted" -> (System.currentTimeMillis() - lastAttemptStartedAt).coerceAtLeast(0L)
                else -> (lastCompletedAt - lastScanStartedAt).coerceAtLeast(0L)
            })
            .put("current_source", currentSource)
            .put("current_path", currentPath)
            .put("last_error", if (state == "interrupted") {
                "The host restarted before the previous scan finished. A saved checkpoint will resume automatically; if none exists, run a new scan to reconcile the index."
            } else lastError)
            .put("skipped_items", org.json.JSONArray().also { items ->
                synchronized(skippedItems) {
                    skippedItems.forEach { item ->
                        items.put(org.json.JSONObject()
                            .put("volume", item.volume)
                            .put("path", item.path)
                            .put("reason", item.reason))
                    }
                }
            })
            .put("automatic_scanning", automaticSettings())
            .put("last_automatic_scan_at", run {
                (0 until history.length()).mapNotNull { index ->
                    history.optJSONObject(index)?.takeIf { it.optString("trigger") == "automatic" }
                        ?.optLong("completed_at")?.takeIf { it > 0L }
                }.firstOrNull() ?: 0L
            })
            .put("last_manual_scan_at", run {
                (0 until history.length()).mapNotNull { index ->
                    history.optJSONObject(index)?.takeIf { it.optString("trigger") == "manual" }
                        ?.optLong("completed_at")?.takeIf { it > 0L }
                }.firstOrNull() ?: 0L
            })
            .put("duration_average_ms", run {
                val durations = (0 until history.length()).mapNotNull { index ->
                    history.optJSONObject(index)?.takeIf { it.optString("state") == "complete" }
                        ?.optLong("duration_ms")?.takeIf { it > 0L }
                }
                if (durations.isEmpty()) 0L else durations.average().toLong()
            })
            .put("duration_trend_percent", run {
                val completed = (0 until history.length()).mapNotNull { index ->
                    history.optJSONObject(index)?.takeIf { it.optString("state") == "complete" }
                        ?.optLong("duration_ms")?.takeIf { it > 0L }
                }
                if (completed.size < 2) 0 else {
                    val baseline = completed.drop(1).take(5).average()
                    if (baseline <= 0.0) 0 else (((completed.first() - baseline) / baseline) * 100.0).toInt()
                }
            })

        if (stats != null) {
            result.put("file_count", counts["files"] ?: 0)
                .put("directory_count", counts["directories"] ?: 0)
                .put("regular_file_count", counts["regular_files"] ?: 0)
                .put("media_count", counts["media"] ?: 0)
                .put("photo_count", counts["photo"] ?: 0)
                .put("video_count", counts["video"] ?: 0)
                .put("music_count", counts["music"] ?: 0)
                .put("other_file_count", counts["other"] ?: 0)
                .put("indexed_bytes", sizes["indexed_bytes"] ?: 0L)
                .put("media_bytes", sizes["media_bytes"] ?: 0L)
        }
        return result
    }

    private fun readScanHistory(): org.json.JSONArray = try {
        org.json.JSONArray(reportPrefs.getString("scan_history", "[]"))
    } catch (_: Exception) { org.json.JSONArray() }

    private fun persistScanReport() {
        lastScanTrigger = scanTrigger
        reportPrefs.edit().putString("last_trigger", lastScanTrigger).apply()
        val history = readScanHistory()
        val record = org.json.JSONObject()
            .put("run_id", scanRunId)
            .put("started_at", lastScanStartedAt)
            .put("completed_at", lastCompletedAt)
            .put("timezone_id", java.util.TimeZone.getDefault().id)
            .put("timezone_offset_minutes", java.util.TimeZone.getDefault().getOffset(lastCompletedAt) / 60_000)
            .put("duration_ms", (lastCompletedAt - lastScanStartedAt).coerceAtLeast(0L))
            .put("trigger", lastScanTrigger)
            .put("state", state)
            .put("scanned", scanned)
            .put("skipped", skipped)
            .put("new_files", newFiles)
            .put("updated_files", updatedFiles)
            .put("scanned_bytes", scannedBytes)
            .put("last_error", lastError)
            .put("volumes", org.json.JSONArray().also { items ->
                snapshotVolumeReports().sortedBy { it.optString("volume") }
                    .forEach { items.put(org.json.JSONObject(it.toString())) }
            })
            .put("skipped_items", org.json.JSONArray().also { items ->
                synchronized(skippedItems) {
                    skippedItems.forEach { item ->
                        items.put(org.json.JSONObject().put("volume", item.volume).put("path", item.path).put("reason", item.reason))
                    }
                }
            })
        val next = org.json.JSONArray().put(record)
        for (index in 0 until minOf(history.length(), 19)) {
            next.put(history.getJSONObject(index))
        }
        reportPrefs.edit()
            .putString("scan_history", next.toString())
            .putLong("last_attempt_started_at", lastAttemptStartedAt)
            .putLong("last_attempt_finished_at", lastAttemptFinishedAt)
            .putLong("last_successful_at", lastSuccessfulAt)
            .apply()
    }

    fun media(category: String, query: String, limit: Int, offset: Int) =
        database.queryMedia(category, query, limit, offset)

    fun mediaCount(category: String, query: String) =
        database.countMedia(category, query)

    fun files(query: String, limit: Int, offset: Int) =
        database.searchFiles(query, limit, offset)

    /** Stop accepting scans and close SQLite only after the worker has exited. */
    fun close() {
        val pendingTasks = synchronized(this) {
            if (!closeRequested.compareAndSet(false, true)) return
            dirty.set(false)
            queuedTrigger = null
            executor.shutdownNow()
        }
        // A queued scan never started, so no worker can run its finally block.
        // An active scan closes the database itself when its cancellation check exits.
        if (pendingTasks.isNotEmpty() || !running.get()) closeDatabase()
    }

    private fun closeDatabase() {
        if (databaseClosed.compareAndSet(false, true)) database.close()
    }

    companion object {
        private const val MAX_DIRECTORIES_PER_BATCH = 10_000
        private const val MAX_REPORTED_SKIPPED_ITEMS = 100

    }
}
