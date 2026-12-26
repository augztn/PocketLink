package io.github.augztn.pocketlink.ssdbridge

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.File
import java.util.UUID

internal data class HostingReleaseRecord(
    val id: String,
    val appId: String,
    val directory: String,
    val fileCount: Int,
    val expandedBytes: Long,
    val createdAt: Long
)

internal class HostingReleaseStore(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DATABASE_NAME, null, DATABASE_VERSION) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE releases (
                id TEXT PRIMARY KEY NOT NULL,
                app_id TEXT NOT NULL,
                directory TEXT NOT NULL,
                file_count INTEGER NOT NULL,
                expanded_bytes INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                UNIQUE(app_id, id)
            )
            """.trimIndent()
        )
        db.execSQL("CREATE INDEX releases_app_created_idx ON releases(app_id, created_at DESC)")
        db.execSQL(
            """
            CREATE TABLE active_releases (
                app_id TEXT PRIMARY KEY NOT NULL,
                release_id TEXT NOT NULL,
                activated_at INTEGER NOT NULL,
                FOREIGN KEY(app_id, release_id) REFERENCES releases(app_id, id)
            )
            """.trimIndent()
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit

    @Synchronized
    fun activate(record: HostingReleaseRecord) {
        require(isUuid(record.appId) && isUuid(record.id))
        val db = writableDatabase
        db.beginTransaction()
        try {
            db.insertOrThrow("releases", null, ContentValues().apply {
                put("id", record.id)
                put("app_id", record.appId)
                put("directory", record.directory)
                put("file_count", record.fileCount)
                put("expanded_bytes", record.expandedBytes)
                put("created_at", record.createdAt)
            })
            db.insertWithOnConflict(
                "active_releases",
                null,
                ContentValues().apply {
                    put("app_id", record.appId)
                    put("release_id", record.id)
                    put("activated_at", System.currentTimeMillis())
                },
                SQLiteDatabase.CONFLICT_REPLACE
            )
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun rollbackActivation(
        appId: String,
        releaseId: String,
        previousReleaseId: String?
    ) {
        require(isUuid(appId) && isUuid(releaseId))
        require(previousReleaseId == null || isUuid(previousReleaseId))
        val db = writableDatabase
        db.beginTransaction()
        try {
            val activeId = db.rawQuery(
                "SELECT release_id FROM active_releases WHERE app_id=?",
                arrayOf(appId)
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
            if (activeId == releaseId) {
                if (previousReleaseId != null) {
                    val previousExists = db.rawQuery(
                        "SELECT 1 FROM releases WHERE app_id=? AND id=?",
                        arrayOf(appId, previousReleaseId)
                    ).use { it.moveToFirst() }
                    if (previousExists) {
                        db.insertWithOnConflict(
                            "active_releases",
                            null,
                            ContentValues().apply {
                                put("app_id", appId)
                                put("release_id", previousReleaseId)
                                put("activated_at", System.currentTimeMillis())
                            },
                            SQLiteDatabase.CONFLICT_REPLACE
                        )
                    } else {
                        db.delete("active_releases", "app_id=?", arrayOf(appId))
                    }
                } else {
                    db.delete("active_releases", "app_id=?", arrayOf(appId))
                }
            }
            db.delete("releases", "app_id=? AND id=?", arrayOf(appId, releaseId))
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun active(appId: String): HostingReleaseRecord? = queryRelease(
        "SELECT r.id, r.app_id, r.directory, r.file_count, r.expanded_bytes, r.created_at " +
            "FROM releases r JOIN active_releases a ON a.app_id=r.app_id AND a.release_id=r.id WHERE r.app_id=?",
        arrayOf(appId)
    )

    @Synchronized
    fun get(appId: String, releaseId: String): HostingReleaseRecord? {
        if (!isUuid(appId) || !isUuid(releaseId)) return null
        return queryRelease(
            "SELECT id, app_id, directory, file_count, expanded_bytes, created_at FROM releases WHERE app_id=? AND id=?",
            arrayOf(appId, releaseId)
        )
    }

    @Synchronized
    fun activateExisting(appId: String, releaseId: String): HostingReleaseRecord? {
        val record = get(appId, releaseId) ?: return null
        val db = writableDatabase
        db.beginTransaction()
        try {
            db.insertWithOnConflict(
                "active_releases",
                null,
                ContentValues().apply {
                    put("app_id", appId)
                    put("release_id", releaseId)
                    put("activated_at", System.currentTimeMillis())
                },
                SQLiteDatabase.CONFLICT_REPLACE
            )
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        return record
    }

    @Synchronized
    fun prune(appId: String, maxRetained: Int): List<HostingReleaseRecord> {
        require(isUuid(appId))
        require(maxRetained in 1..50)
        val db = writableDatabase
        db.beginTransaction()
        try {
            val records = db.rawQuery(
                "SELECT id, app_id, directory, file_count, expanded_bytes, created_at " +
                    "FROM releases WHERE app_id=? ORDER BY created_at DESC, id DESC",
                arrayOf(appId)
            ).use { cursor ->
                buildList {
                    while (cursor.moveToNext()) add(cursor.toRelease())
                }
            }
            val activeId = db.rawQuery(
                "SELECT release_id FROM active_releases WHERE app_id=?",
                arrayOf(appId)
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
            val retained = records.take(maxRetained).mapTo(mutableListOf()) { it.id }
            if (activeId != null && activeId !in retained && records.any { it.id == activeId }) {
                if (retained.isNotEmpty()) retained.removeAt(retained.lastIndex)
                retained.add(activeId)
            }
            val retainedIds = retained.toSet()
            val removed = records.filterNot { it.id in retainedIds }
            removed.forEach { record ->
                db.delete("releases", "app_id=? AND id=?", arrayOf(appId, record.id))
            }
            db.setTransactionSuccessful()
            return removed
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun deleteApp(appId: String) {
        require(isUuid(appId))
        val db = writableDatabase
        db.beginTransaction()
        try {
            db.delete("active_releases", "app_id=?", arrayOf(appId))
            db.delete("releases", "app_id=?", arrayOf(appId))
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun list(appId: String, limit: Int = 20): List<HostingReleaseRecord> {
        require(isUuid(appId))
        return readableDatabase.rawQuery(
            "SELECT id, app_id, directory, file_count, expanded_bytes, created_at FROM releases " +
                "WHERE app_id=? ORDER BY created_at DESC LIMIT ?",
            arrayOf(appId, limit.coerceIn(1, 50).toString())
        ).use { cursor ->
            buildList {
                while (cursor.moveToNext()) add(cursor.toRelease())
            }
        }
    }

    private fun queryRelease(sql: String, args: Array<String>): HostingReleaseRecord? =
        readableDatabase.rawQuery(sql, args).use { cursor ->
            if (cursor.moveToFirst()) cursor.toRelease() else null
        }

    private fun android.database.Cursor.toRelease() = HostingReleaseRecord(
        id = getString(0),
        appId = getString(1),
        directory = getString(2),
        fileCount = getInt(3),
        expandedBytes = getLong(4),
        createdAt = getLong(5)
    )

    private fun isUuid(value: String): Boolean =
        value.length == 36 && runCatching { UUID.fromString(value) }.isSuccess

    companion object {
        private const val DATABASE_NAME = "pocketlink_hosting_releases.db"
        private const val DATABASE_VERSION = 1
    }
}

/** ZIP deployment and active static-release lookup; imported files are never executed. */
internal class StaticSiteDeploymentManager(
    private val context: Context,
    private val appRegistry: HostingRegistry
) {
    private val releaseStore = HostingReleaseStore(context)
    private val installer = StaticSiteArchiveInstaller(File(context.filesDir, "hosting"))

    fun deploy(appId: String, archive: File): HostingReleaseRecord {
        val app = appRegistry.get(appId) ?: throw IllegalArgumentException("Application not found")
        require(app.runtime == HostingRuntime.STATIC) {
            "ZIP static deployments require the static runtime"
        }
        require(app.sourceType == HostingSourceType.ZIP || app.sourceType == HostingSourceType.GIT) {
            "This application is not configured for static archive deployments"
        }
        val releaseId = UUID.randomUUID().toString()
        val installed = installer.install(archive, appId, releaseId)
        val record = HostingReleaseRecord(
            id = installed.releaseId,
            appId = installed.appId,
            directory = installed.directory.absolutePath,
            fileCount = installed.fileCount,
            expandedBytes = installed.expandedBytes,
            createdAt = System.currentTimeMillis()
        )
        val previousActiveReleaseId = releaseStore.active(appId)?.id
        try {
            releaseStore.activate(record)
            appRegistry.transition(appId, HostingAppState.DEPLOYED)
                ?: error("Application disappeared during deployment")
        } catch (error: Exception) {
            runCatching {
                releaseStore.rollbackActivation(appId, record.id, previousActiveReleaseId)
            }.onFailure(error::addSuppressed)
            installed.directory.deleteRecursively()
            throw error
        }
        // Retention cleanup is post-activation maintenance. It must never delete
        // the newly active release if pruning itself encounters an I/O/database error.
        runCatching {
            pruneOldReleases(appId)
            reconcileOrphanedReleases(appId)
        }
        return record
    }

    /**
     * Removes abandoned UUID release directories that have no registry record.
     * Only direct, canonical children of this app's releases directory are eligible.
     */
    internal fun reconcileOrphanedReleases(appId: String): Int {
        require(appRegistry.get(appId) != null) { "Application not found" }
        val hostingRoot = File(context.filesDir, "hosting").canonicalFile
        val appRoot = File(hostingRoot, appId).canonicalFile
        require(appRoot.parentFile == hostingRoot && appRoot.name == appId)
        val releasesRoot = File(appRoot, "releases").canonicalFile
        require(releasesRoot.parentFile == appRoot && releasesRoot.name == "releases")
        if (!releasesRoot.isDirectory) return 0

        val registeredPaths = releaseStore.list(appId, 50)
            .mapNotNull { release ->
                val directory = File(release.directory).canonicalFile
                directory.takeIf {
                    it.parentFile == releasesRoot && it.name == release.id
                }?.path
            }.toSet()

        var removed = 0
        releasesRoot.listFiles()?.forEach { candidate ->
            val directory = candidate.canonicalFile
            val isReleaseId = directory.name.length == 36 &&
                runCatching { UUID.fromString(directory.name) }.isSuccess
            if (directory.parentFile == releasesRoot && directory.isDirectory &&
                isReleaseId && directory.path !in registeredPaths &&
                directory.deleteRecursively()
            ) {
                removed += 1
            }
        }
        return removed
    }

    private fun pruneOldReleases(appId: String) {
        val root = File(File(context.filesDir, "hosting"), appId).canonicalFile
        val releasesRoot = File(root, "releases").canonicalFile
        releaseStore.prune(appId, MAX_RETAINED_RELEASES).forEach { release ->
            val directory = File(release.directory).canonicalFile
            if (directory.parentFile == releasesRoot && directory.name == release.id) {
                directory.deleteRecursively()
            }
        }
    }

    fun createBackup(appId: String, destinationDirectory: File): StaticSiteBackupArchive.Result {
        val app = appRegistry.get(appId) ?: throw IllegalArgumentException("Application not found")
        require(app.runtime == HostingRuntime.STATIC) {
            "Only static applications can be backed up on Android"
        }
        val active = activeDirectory(appId)
            ?: throw IllegalStateException("The application has no available active static release")
        val destinationRoot = destinationDirectory.canonicalFile
        check(destinationRoot.mkdirs() || destinationRoot.isDirectory) {
            "Could not create backup output directory"
        }
        val destination = File(destinationRoot, "pocketlink-${app.slug}-${UUID.randomUUID()}.zip")
        return StaticSiteBackupArchive.create(active, destination)
    }

    fun activeDirectory(appId: String): File? {
        val app = appRegistry.get(appId) ?: return null
        if (app.runtime != HostingRuntime.STATIC) return null
        val release = releaseStore.active(appId) ?: return null
        val directory = File(release.directory).canonicalFile
        // The installer stores releases below filesDir/hosting/<appId>/releases.
        val expectedParent = File(File(directory, "../..").canonicalFile, "")
        if (!directory.isDirectory || directory.name != release.id ||
            expectedParent.name != appId || !directory.path.startsWith(expectedParent.canonicalPath + File.separator)
        ) return null
        return directory
    }

    fun releases(appId: String): List<HostingReleaseRecord> =
        if (appRegistry.get(appId) == null) emptyList() else releaseStore.list(appId)

    fun activeReleaseId(appId: String): String? = releaseStore.active(appId)?.id

    fun rollback(appId: String, releaseId: String): HostingReleaseRecord {
        val app = appRegistry.get(appId) ?: throw IllegalArgumentException("Application not found")
        require(app.runtime == HostingRuntime.STATIC && app.state == HostingAppState.DEPLOYED) {
            "Only deployed static applications can be rolled back"
        }
        val release = releaseStore.get(appId, releaseId)
            ?: throw IllegalArgumentException("Deployment release not found")
        val appRoot = File(File(context.filesDir, "hosting"), appId).canonicalFile
        val directory = File(release.directory).canonicalFile
        require(directory.isDirectory && directory.name == release.id &&
            directory.path.startsWith(appRoot.path + File.separator)
        ) { "Deployment release is unavailable or outside its application directory" }
        require(File(directory, "index.html").isFile) { "Deployment release is incomplete" }
        val activated = releaseStore.activateExisting(appId, releaseId)
            ?: throw IllegalStateException("Deployment release could not be activated")
        appRegistry.transition(appId, HostingAppState.DEPLOYED)
        return activated
    }

    fun deleteAppData(appId: String) {
        releaseStore.deleteApp(appId)
        val root = File(context.filesDir, "hosting").canonicalFile
        val appRoot = File(root, appId).canonicalFile
        require(appRoot.path.startsWith(root.path + File.separator))
        appRoot.deleteRecursively()
    }

    fun close() = releaseStore.close()

    companion object {
        private const val MAX_RETAINED_RELEASES = 5
    }
}
