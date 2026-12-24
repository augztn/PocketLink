package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.util.Collections

internal data class IndexDatabaseStats(
    val counts: Map<String, Int>,
    val sizes: Map<String, Long>
)

internal class MediaIndexDatabase(context: Context) :
    SQLiteOpenHelper(context, "pocketlink_index.db", null, 6) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE files (
                volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                type TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                resource_key TEXT NOT NULL DEFAULT '',
                identity_state TEXT NOT NULL DEFAULT 'legacy_unresolved',
                PRIMARY KEY(volume, path)
            )
        """.trimIndent())
        db.execSQL("""
            CREATE TABLE media (
                volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                category TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                title TEXT, artist TEXT, album TEXT, duration_ms INTEGER,
                metadata_scanned INTEGER NOT NULL DEFAULT 0,
                width INTEGER, height INTEGER, rotation_degrees INTEGER, orientation INTEGER,
                resource_key TEXT NOT NULL DEFAULT '',
                identity_state TEXT NOT NULL DEFAULT 'legacy_unresolved',
                PRIMARY KEY(volume, path)
            )
        """.trimIndent())
        createResourceIdentityTable(db)
        db.execSQL("CREATE INDEX files_resource_key_idx ON files(volume, resource_key)")
        db.execSQL("CREATE INDEX media_resource_key_idx ON media(volume, resource_key)")
        db.execSQL("CREATE INDEX files_name_idx ON files(name COLLATE NOCASE)")
        db.execSQL("CREATE INDEX files_modified_idx ON files(modified DESC)")
        db.execSQL("CREATE INDEX media_category_name_idx ON media(category, name COLLATE NOCASE)")
        db.execSQL("CREATE INDEX media_modified_idx ON media(category, modified DESC)")
        createScanCheckpointTable(db)
        createScanTraversalTables(db)
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 2) createScanCheckpointTable(db)
        if (oldVersion < 3) createScanTraversalTables(db)
        if (oldVersion < 4) {
            db.execSQL("ALTER TABLE media ADD COLUMN title TEXT")
            db.execSQL("ALTER TABLE media ADD COLUMN artist TEXT")
            db.execSQL("ALTER TABLE media ADD COLUMN album TEXT")
            db.execSQL("ALTER TABLE media ADD COLUMN duration_ms INTEGER")
            db.execSQL("ALTER TABLE media ADD COLUMN metadata_scanned INTEGER NOT NULL DEFAULT 0")
        }
        if (oldVersion < 5) {
            db.execSQL("ALTER TABLE media ADD COLUMN width INTEGER")
            db.execSQL("ALTER TABLE media ADD COLUMN height INTEGER")
            db.execSQL("ALTER TABLE media ADD COLUMN rotation_degrees INTEGER")
            db.execSQL("ALTER TABLE media ADD COLUMN orientation INTEGER")
        }
        if (oldVersion < 6) migrateLegacyResourceIdentities(db)
    }

    private fun createResourceIdentityTable(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS document_identity_map (
                volume TEXT NOT NULL,
                resource_key TEXT NOT NULL,
                root_fingerprint TEXT,
                provider_authority TEXT,
                root_document_id TEXT,
                provider_document_id TEXT,
                relative_path TEXT NOT NULL,
                identity_state TEXT NOT NULL,
                first_seen_at INTEGER NOT NULL,
                last_seen_at INTEGER NOT NULL,
                PRIMARY KEY(volume, resource_key)
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX IF NOT EXISTS document_identity_path_idx ON document_identity_map(volume, relative_path)")
    }

    /**
     * Assigns stable catalog keys to pre-v6 rows without claiming that a path
     * proves the underlying SAF document identity. A later provider-aware scan
     * must verify and promote these LEGACY_UNRESOLVED entries.
     */
    private fun migrateLegacyResourceIdentities(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS files (
                volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                type TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                PRIMARY KEY(volume, path)
            )
        """.trimIndent())
        addColumnIfMissing(db, "files", "resource_key", "TEXT NOT NULL DEFAULT ''")
        addColumnIfMissing(db, "files", "identity_state", "TEXT NOT NULL DEFAULT 'legacy_unresolved'")
        addColumnIfMissing(db, "media", "resource_key", "TEXT NOT NULL DEFAULT ''")
        addColumnIfMissing(db, "media", "identity_state", "TEXT NOT NULL DEFAULT 'legacy_unresolved'")
        createScanCheckpointTable(db)
        createScanTraversalTables(db)
        createResourceIdentityTable(db)
        db.execSQL("CREATE INDEX files_resource_key_idx ON files(volume, resource_key)")
        db.execSQL("CREATE INDEX media_resource_key_idx ON media(volume, resource_key)")

        val now = System.currentTimeMillis()
        val insert = db.compileStatement("""
            INSERT INTO document_identity_map(
                volume, resource_key, relative_path, identity_state, first_seen_at, last_seen_at
            ) VALUES(?,?,?,?,?,?)
        """.trimIndent())
        val updateFiles = db.compileStatement(
            "UPDATE files SET resource_key=?, identity_state='legacy_unresolved' WHERE volume=? AND path=?"
        )
        val updateMedia = db.compileStatement(
            "UPDATE media SET resource_key=?, identity_state='legacy_unresolved' WHERE volume=? AND path=?"
        )
        db.execSQL("CREATE TEMP TABLE legacy_identity_paths(volume TEXT NOT NULL, path TEXT NOT NULL, PRIMARY KEY(volume,path))")
        db.execSQL("INSERT OR IGNORE INTO legacy_identity_paths SELECT volume,path FROM files")
        db.execSQL("INSERT OR IGNORE INTO legacy_identity_paths SELECT volume,path FROM media")
        try {
            db.rawQuery(
                "SELECT volume, path FROM legacy_identity_paths ORDER BY volume, path",
                null
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    val volume = cursor.getString(0)
                    val path = cursor.getString(1)
                    val key = java.util.UUID.randomUUID().toString()
                    insert.clearBindings()
                    insert.bindString(1, volume)
                    insert.bindString(2, key)
                    insert.bindString(3, path)
                    insert.bindString(4, "legacy_unresolved")
                    insert.bindLong(5, now)
                    insert.bindLong(6, now)
                    insert.executeInsert()

                    updateFiles.clearBindings()
                    updateFiles.bindString(1, key)
                    updateFiles.bindString(2, volume)
                    updateFiles.bindString(3, path)
                    updateFiles.executeUpdateDelete()

                    updateMedia.clearBindings()
                    updateMedia.bindString(1, key)
                    updateMedia.bindString(2, volume)
                    updateMedia.bindString(3, path)
                    updateMedia.executeUpdateDelete()
                }
            }
        } finally {
            insert.close()
            updateFiles.close()
            updateMedia.close()
        }

        // Path-based traversal checkpoints cannot safely resume under the new
        // identity model. Keep indexed catalog rows, but force a fresh scan.
        db.delete("scan_checkpoints", null, null)
        db.delete("scan_pending", null, null)
        db.delete("scan_visited", null, null)
        db.execSQL("DROP TABLE legacy_identity_paths")
    }

    private fun addColumnIfMissing(db: SQLiteDatabase, table: String, column: String, definition: String) {
        val exists = db.rawQuery("PRAGMA table_info($table)", null).use { cursor ->
            val nameIndex = cursor.getColumnIndex("name")
            var found = false
            while (cursor.moveToNext()) {
                if (cursor.getString(nameIndex) == column) found = true
            }
            found
        }
        if (!exists) db.execSQL("ALTER TABLE $table ADD COLUMN $column $definition")
    }

    private fun createScanCheckpointTable(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS scan_checkpoints (
                volume TEXT PRIMARY KEY NOT NULL,
                root_id TEXT NOT NULL,
                scan_id TEXT NOT NULL,
                state TEXT NOT NULL
            )
        """.trimIndent())
    }

    @Synchronized fun resourceIdentityForPath(
        volume: String, path: String, media: Boolean = false
    ): Pair<String, String>? {
        val table = if (media) "media" else "files"
        return readableDatabase.query(
            table, arrayOf("resource_key", "identity_state"),
            "volume=? AND path=?", arrayOf(volume, path), null, null, null, "1"
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) to cursor.getString(1) else null
        }
    }

    private fun ensureUnresolvedResourceKey(db: SQLiteDatabase, volume: String, path: String): String {
        val existing = db.rawQuery(
            """SELECT resource_key FROM files WHERE volume=? AND path=?
                UNION ALL
                SELECT resource_key FROM media WHERE volume=? AND path=?
                UNION ALL
                SELECT resource_key FROM document_identity_map WHERE volume=? AND relative_path=?
                LIMIT 3""".trimIndent(),
            arrayOf(volume, path, volume, path, volume, path)
        ).use { cursor ->
            var key: String? = null
            while (cursor.moveToNext() && key == null) {
                key = cursor.getString(0)?.takeIf { it.isNotBlank() }
            }
            key
        } ?: java.util.UUID.randomUUID().toString()

        val now = System.currentTimeMillis()
        val identity = android.content.ContentValues().apply {
            put("volume", volume)
            put("resource_key", existing)
            put("relative_path", path)
            put("identity_state", "legacy_unresolved")
            put("first_seen_at", now)
            put("last_seen_at", now)
        }
        db.insertWithOnConflict(
            "document_identity_map", null, identity, SQLiteDatabase.CONFLICT_IGNORE
        )
        return existing
    }

    @Synchronized fun scanCheckpoint(volume: String): String? =
        readableDatabase.query(
            "scan_checkpoints", arrayOf("root_id", "scan_id", "state"),
            "volume=?", arrayOf(volume), null, null, null
        ).use { cursor ->
            if (!cursor.moveToFirst()) null else org.json.JSONObject()
                .put("root_id", cursor.getString(0))
                .put("scan_id", cursor.getString(1))
                .put("state", cursor.getString(2))
                .toString()
        }

    @Synchronized fun saveScanCheckpoint(volume: String, rootId: String, scanId: String, state: String) {
        // Compatibility path for persisted v2 checkpoints and test fixtures.
        val legacy = org.json.JSONObject(state)
        val db = writableDatabase
        db.beginTransaction()
        try {
            val normalized = org.json.JSONObject()
                .put("normalized", true)
                .put("complete", legacy.optBoolean("complete", true))
                .put("files_healthy", legacy.optBoolean("files_healthy", true))
                .put("media_healthy", legacy.optBoolean("media_healthy", true))
            val values = android.content.ContentValues().apply {
                put("volume", volume); put("root_id", rootId); put("scan_id", scanId)
                put("state", normalized.toString())
            }
            db.insertWithOnConflict("scan_checkpoints", null, values, SQLiteDatabase.CONFLICT_REPLACE)
            db.delete("scan_pending", "volume=?", arrayOf(volume))
            db.delete("scan_visited", "volume=?", arrayOf(volume))
            val pending = legacy.optJSONArray("pending")
            if (pending != null) {
                val statement = db.compileStatement("INSERT INTO scan_pending(volume,scan_id,path) VALUES(?,?,?)")
                try { for (i in 0 until pending.length()) {
                    statement.clearBindings(); statement.bindString(1, volume); statement.bindString(2, scanId)
                    statement.bindString(3, pending.optString(i)); statement.executeInsert()
                } } finally { statement.close() }
            }
            val visited = legacy.optJSONArray("visited")
            if (visited != null) {
                val statement = db.compileStatement("INSERT OR IGNORE INTO scan_visited(volume,scan_id,identity) VALUES(?,?,?)")
                try { for (i in 0 until visited.length()) {
                    statement.clearBindings(); statement.bindString(1, volume); statement.bindString(2, scanId)
                    statement.bindString(3, visited.optString(i)); statement.executeInsert()
                } } finally { statement.close() }
            }
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    @Synchronized fun clearScanCheckpoint(volume: String) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            db.delete("scan_checkpoints", "volume=?", arrayOf(volume))
            db.delete("scan_pending", "volume=?", arrayOf(volume))
            db.delete("scan_visited", "volume=?", arrayOf(volume))
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    @Synchronized fun hasUnscannedMusicMetadata(): Boolean =
        readableDatabase.rawQuery(
            "SELECT 1 FROM media WHERE volume='internal' AND category='music' AND metadata_scanned=0 LIMIT 1",
            null
        ).use { it.moveToFirst() }

    @Synchronized fun hasScanCheckpoints(): Boolean =
        readableDatabase.rawQuery("SELECT 1 FROM scan_checkpoints LIMIT 1", null).use { it.moveToFirst() }

    private fun createScanTraversalTables(db: SQLiteDatabase) {
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS scan_pending (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                volume TEXT NOT NULL,
                scan_id TEXT NOT NULL,
                path TEXT NOT NULL
            )
        """.trimIndent())
        db.execSQL("CREATE INDEX IF NOT EXISTS scan_pending_order_idx ON scan_pending(volume, scan_id, id DESC)")
        db.execSQL("""
            CREATE TABLE IF NOT EXISTS scan_visited (
                volume TEXT NOT NULL,
                scan_id TEXT NOT NULL,
                identity TEXT NOT NULL,
                PRIMARY KEY(volume, scan_id, identity)
            )
        """.trimIndent())
    }

    data class PendingDirectory(val id: Long, val path: String)

    @Synchronized fun beginScanCheckpoint(
        volume: String, rootId: String, scanId: String, initialPath: String = ""
    ) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val state = org.json.JSONObject()
                .put("normalized", true)
                .put("complete", true)
                .put("files_healthy", true)
                .put("media_healthy", true)
            val values = android.content.ContentValues().apply {
                put("volume", volume)
                put("root_id", rootId)
                put("scan_id", scanId)
                put("state", state.toString())
            }
            db.insertWithOnConflict("scan_checkpoints", null, values, SQLiteDatabase.CONFLICT_REPLACE)
            db.delete("scan_pending", "volume=?", arrayOf(volume))
            db.delete("scan_visited", "volume=?", arrayOf(volume))
            val pending = android.content.ContentValues().apply {
                put("volume", volume); put("scan_id", scanId); put("path", initialPath)
            }
            db.insertOrThrow("scan_pending", null, pending)
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    @Synchronized fun pendingBatch(volume: String, scanId: String, limit: Int): List<PendingDirectory> {
        val result = mutableListOf<PendingDirectory>()
        readableDatabase.query(
            "scan_pending", arrayOf("id", "path"), "volume=? AND scan_id=?",
            arrayOf(volume, scanId), null, null, "id DESC", limit.toString()
        ).use { cursor ->
            while (cursor.moveToNext()) result += PendingDirectory(cursor.getLong(0), cursor.getString(1))
        }
        return result
    }

    @Synchronized fun hasVisited(volume: String, scanId: String, identity: String): Boolean =
        readableDatabase.query(
            "scan_visited", arrayOf("identity"),
            "volume=? AND scan_id=? AND identity=?",
            arrayOf(volume, scanId, identity), null, null, null, "1"
        ).use { it.moveToFirst() }

    @Synchronized fun commitScanBatch(
        volume: String,
        scanId: String,
        consumedIds: List<Long>,
        pendingPaths: List<String>,
        visitedIdentities: Set<String>,
        complete: Boolean,
        filesHealthy: Boolean,
        mediaHealthy: Boolean
    ) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            // Stay below SQLite's bind-parameter limit on older Android releases.
            consumedIds.chunked(500).forEach { idBatch ->
                val placeholders = idBatch.joinToString(",") { "?" }
                val selectionArgs = mutableListOf(volume, scanId).apply {
                    addAll(idBatch.map { it.toString() })
                }
                db.delete("scan_pending", "volume=? AND scan_id=? AND id IN ($placeholders)",
                    selectionArgs.toTypedArray())
            }
            val pendingStatement = db.compileStatement(
                "INSERT INTO scan_pending(volume,scan_id,path) VALUES(?,?,?)"
            )
            try {
                pendingPaths.forEach { path ->
                    pendingStatement.clearBindings()
                    pendingStatement.bindString(1, volume)
                    pendingStatement.bindString(2, scanId)
                    pendingStatement.bindString(3, path)
                    pendingStatement.executeInsert()
                }
            } finally { pendingStatement.close() }
            val visitedStatement = db.compileStatement(
                "INSERT OR IGNORE INTO scan_visited(volume,scan_id,identity) VALUES(?,?,?)"
            )
            try {
                visitedIdentities.forEach { identity ->
                    visitedStatement.clearBindings()
                    visitedStatement.bindString(1, volume)
                    visitedStatement.bindString(2, scanId)
                    visitedStatement.bindString(3, identity)
                    visitedStatement.executeInsert()
                }
            } finally { visitedStatement.close() }
            val state = org.json.JSONObject()
                .put("normalized", true)
                .put("complete", complete)
                .put("files_healthy", filesHealthy)
                .put("media_healthy", mediaHealthy)
            val values = android.content.ContentValues().apply { put("state", state.toString()) }
            db.update("scan_checkpoints", values, "volume=? AND scan_id=?", arrayOf(volume, scanId))
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    @Synchronized fun checkpointHasPending(volume: String, scanId: String): Boolean =
        readableDatabase.rawQuery(
            "SELECT 1 FROM scan_pending WHERE volume=? AND scan_id=? LIMIT 1",
            arrayOf(volume, scanId)
        ).use { it.moveToFirst() }

    @Synchronized fun upsertFiles(batch: List<IndexedFile>, scanId: String) {
        if (batch.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val statement = db.compileStatement("""
                INSERT INTO files(volume,path,name,type,size,modified,mime,scan_id,resource_key,identity_state)
                VALUES(?,?,?,?,?,?,?,?,?,'legacy_unresolved')
                ON CONFLICT(volume,path) DO UPDATE SET
                    name=excluded.name, type=excluded.type, size=excluded.size,
                    modified=excluded.modified, mime=excluded.mime, scan_id=excluded.scan_id,
                    resource_key=CASE WHEN files.resource_key='' THEN excluded.resource_key ELSE files.resource_key END,
                    identity_state=CASE WHEN files.resource_key='' THEN excluded.identity_state ELSE files.identity_state END
            """.trimIndent())
            try {
                batch.forEach { item ->
                    val resourceKey = ensureUnresolvedResourceKey(db, item.volume, item.path)
                    statement.clearBindings()
                    statement.bindString(1, item.volume)
                    statement.bindString(2, item.path)
                    statement.bindString(3, item.name)
                    statement.bindString(4, item.type)
                    statement.bindLong(5, item.size)
                    statement.bindLong(6, item.modified)
                    statement.bindString(7, item.mime)
                    statement.bindString(8, scanId)
                    statement.bindString(9, resourceKey)
                    statement.executeInsert()
                }
            } finally { statement.close() }
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    @Synchronized fun upsertMedia(batch: List<IndexedFile>, scanId: String) {
        // Keep the indexed category trustworthy even when callers provide
        // stale or malformed rows. queryMedia can then use its category index
        // without repeating extension/MIME checks on every library read.
        val mediaItems = batch.filter { item ->
            item.type == "file" &&
                item.category != null &&
                MediaFileClassifier.categoryFor(item.name, item.mime) == item.category
        }
        if (batch.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            // Remove stale classifications only for paths that are no longer
            // valid media. Keeping valid rows lets the upsert update their
            // metadata without replacing the row's unresolved resource key.
            val mediaPaths = mediaItems.map { it.volume to it.path }.toHashSet()
            val deleteStatement = db.compileStatement(
                "DELETE FROM media WHERE volume=? AND path=?"
            )
            try {
                batch.filterNot { (it.volume to it.path) in mediaPaths }.forEach { item ->
                    deleteStatement.clearBindings()
                    deleteStatement.bindString(1, item.volume)
                    deleteStatement.bindString(2, item.path)
                    deleteStatement.executeUpdateDelete()
                }
            } finally { deleteStatement.close() }
            if (mediaItems.isEmpty()) {
                db.setTransactionSuccessful()
                return
            }
            val statement = db.compileStatement("""
                INSERT INTO media(volume,path,name,category,size,modified,mime,scan_id,title,artist,album,duration_ms,metadata_scanned,width,height,rotation_degrees,orientation,resource_key,identity_state)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,'legacy_unresolved')
                ON CONFLICT(volume,path) DO UPDATE SET
                    name=excluded.name, category=excluded.category, size=excluded.size,
                    modified=excluded.modified, mime=excluded.mime, scan_id=excluded.scan_id,
                    title=excluded.title, artist=excluded.artist, album=excluded.album,
                    duration_ms=excluded.duration_ms, metadata_scanned=excluded.metadata_scanned,
                    width=excluded.width, height=excluded.height,
                    rotation_degrees=excluded.rotation_degrees, orientation=excluded.orientation,
                    resource_key=CASE WHEN media.resource_key='' THEN excluded.resource_key ELSE media.resource_key END,
                    identity_state=CASE WHEN media.resource_key='' THEN excluded.identity_state ELSE media.identity_state END
            """.trimIndent())
            try {
                mediaItems.forEach { item ->
                    val resourceKey = ensureUnresolvedResourceKey(db, item.volume, item.path)
                    statement.clearBindings()
                    statement.bindString(1, item.volume)
                    statement.bindString(2, item.path)
                    statement.bindString(3, item.name)
                    statement.bindString(4, item.category!!)
                    statement.bindLong(5, item.size)
                    statement.bindLong(6, item.modified)
                    statement.bindString(7, item.mime)
                    statement.bindString(8, scanId)
                    if (item.title == null) statement.bindNull(9) else statement.bindString(9, item.title)
                    if (item.artist == null) statement.bindNull(10) else statement.bindString(10, item.artist)
                    if (item.album == null) statement.bindNull(11) else statement.bindString(11, item.album)
                    if (item.durationMs == null) statement.bindNull(12) else statement.bindLong(12, item.durationMs)
                    statement.bindLong(13, if (item.metadataScanned) 1L else 0L)
                    if (item.width == null) statement.bindNull(14) else statement.bindLong(14, item.width.toLong())
                    if (item.height == null) statement.bindNull(15) else statement.bindLong(15, item.height.toLong())
                    if (item.rotationDegrees == null) statement.bindNull(16) else statement.bindLong(16, item.rotationDegrees.toLong())
                    if (item.orientation == null) statement.bindNull(17) else statement.bindLong(17, item.orientation.toLong())
                    statement.bindString(18, resourceKey)
                    statement.executeInsert()
                }
            } finally { statement.close() }
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    @Synchronized fun finishFilesSource(volume: String, scanId: String) {
        writableDatabase.delete("files", "volume=? AND scan_id<>?", arrayOf(volume, scanId))
    }

    @Synchronized fun finishMediaSource(volume: String, scanId: String) {
        writableDatabase.delete("media", "volume=? AND scan_id<>?", arrayOf(volume, scanId))
    }

    /**
     * Commits catalog pruning after a complete, healthy scan. Catalog cleanup and
     * unresolved identity-map pruning share one transaction so a failed cleanup
     * cannot leave catalog rows and identity records out of sync.
     *
     * Provider-verified identities are retained even when absent from the current
     * catalog; only unverified legacy keys with no remaining catalog reference
     * are eligible for removal.
     */
    @Synchronized fun finishSuccessfulScan(
        volume: String,
        scanId: String,
        excludedPaths: Collection<String>
    ) {
        val exclusions = excludedPaths.distinct().filter { it.isNotBlank() }
        val db = writableDatabase
        db.beginTransaction()
        try {
            exclusions.forEach { path ->
                val selection = "volume=? AND (path=? OR substr(path,1,length(?) + 1)=? || '/')"
                val args = arrayOf(volume, path, path, path)
                db.delete("files", selection, args)
                db.delete("media", selection, args)
            }
            db.delete("files", "volume=? AND scan_id<>?", arrayOf(volume, scanId))
            db.delete("media", "volume=? AND scan_id<>?", arrayOf(volume, scanId))
            db.execSQL(
                """
                DELETE FROM document_identity_map
                WHERE volume=? AND identity_state='legacy_unresolved'
                  AND NOT EXISTS (
                    SELECT 1 FROM files
                    WHERE files.volume=document_identity_map.volume
                      AND files.resource_key=document_identity_map.resource_key
                  )
                  AND NOT EXISTS (
                    SELECT 1 FROM media
                    WHERE media.volume=document_identity_map.volume
                      AND media.resource_key=document_identity_map.resource_key
                  )
                """.trimIndent(),
                arrayOf(volume)
            )
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    /** Removes only catalog rows beneath excluded paths; original storage is never touched. */
    @Synchronized fun removeExcludedSubtrees(volume: String, paths: Collection<String>) {
        val exclusions = paths.distinct().filter { it.isNotBlank() }
        if (exclusions.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            exclusions.forEach { path ->
                val selection = "volume=? AND (path=? OR substr(path,1,length(?) + 1)=? || '/')"
                val args = arrayOf(volume, path, path, path)
                db.delete("files", selection, args)
                db.delete("media", selection, args)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized fun fileSnapshot(volume: String, paths: Collection<String>): Map<String, IndexStamp> {
        if (paths.isEmpty()) return emptyMap()
        val requested = paths.distinct()
        val placeholders = requested.joinToString(",") { "?" }
        val args = arrayOf(volume) + requested.toTypedArray()
        val result = mutableMapOf<String, IndexStamp>()
        readableDatabase.query(
            "files", arrayOf("path", "size", "modified"),
            "volume=? AND path IN ($placeholders)", args, null, null, null
        ).use { cursor ->
            while (cursor.moveToNext()) result[cursor.getString(0)] =
                IndexStamp(cursor.getLong(1), cursor.getLong(2))
        }
        return result
    }

    @Synchronized fun mediaSnapshot(volume: String, paths: Collection<String>): Map<String, IndexStamp> {
        if (paths.isEmpty()) return emptyMap()
        val requested = paths.distinct()
        val placeholders = requested.joinToString(",") { "?" }
        val args = arrayOf(volume) + requested.toTypedArray()
        val result = mutableMapOf<String, IndexStamp>()
        readableDatabase.query(
            "media", arrayOf("path", "size", "modified", "category", "metadata_scanned"),
            "volume=? AND path IN ($placeholders)", args, null, null, null
        ).use { cursor ->
            while (cursor.moveToNext()) result[cursor.getString(0)] =
                IndexStamp(cursor.getLong(1), cursor.getLong(2), cursor.getString(3), cursor.getInt(4) != 0)
        }
        return result
    }

    @Synchronized fun hasIndexedDescendants(volume: String, parentPath: String): Boolean {
        val prefix = if (parentPath.isEmpty()) "" else "$parentPath/"
        return readableDatabase.rawQuery(
            """SELECT 1 FROM files
                WHERE volume=? AND path<>? AND substr(path,1,?)=?
                UNION ALL
                SELECT 1 FROM media
                WHERE volume=? AND path<>? AND substr(path,1,?)=?
                LIMIT 1""".trimIndent(),
            arrayOf(
                volume, parentPath, prefix.length.toString(), prefix,
                volume, parentPath, prefix.length.toString(), prefix
            )
        ).use { it.moveToFirst() }
    }

    fun fileSnapshot(volume: String): Map<String, IndexStamp> {
        val result = mutableMapOf<String, IndexStamp>()
        readableDatabase.query("files", arrayOf("path", "size", "modified"),
            "volume=?", arrayOf(volume), null, null, null).use { cursor ->
            while (cursor.moveToNext()) result[cursor.getString(0)] =
                IndexStamp(cursor.getLong(1), cursor.getLong(2))
        }
        return result
    }

    fun mediaSnapshot(volume: String): Map<String, IndexStamp> {
        val result = mutableMapOf<String, IndexStamp>()
        readableDatabase.query("media", arrayOf("path", "size", "modified", "category", "metadata_scanned"),
            "volume=?", arrayOf(volume), null, null, null).use { cursor ->
            while (cursor.moveToNext()) result[cursor.getString(0)] =
                IndexStamp(cursor.getLong(1), cursor.getLong(2), cursor.getString(3), cursor.getInt(4) != 0)
        }
        return result
    }

    fun markFilesSeen(volume: String, paths: List<String>, scanId: String) =
        markSeen("files", volume, paths, scanId)

    fun markMediaSeen(volume: String, paths: List<String>, scanId: String) =
        markSeen("media", volume, paths, scanId)

    @Synchronized private fun markSeen(table: String, volume: String, paths: List<String>, scanId: String) {
        if (paths.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val statement = db.compileStatement("UPDATE $table SET scan_id=? WHERE volume=? AND path=?")
            try {
                paths.forEach { path ->
                    statement.clearBindings()
                    statement.bindString(1, scanId)
                    statement.bindString(2, volume)
                    statement.bindString(3, path)
                    statement.executeUpdateDelete()
                }
            } finally { statement.close() }
            db.setTransactionSuccessful()
        } finally { db.endTransaction() }
    }

    fun queryMedia(category: String, query: String, limit: Int, offset: Int): List<IndexedFile> {
        // The scanner assigns category only after validating extension and MIME.
        // Filtering those same columns again here forced LOWER(name)/LOWER(mime)
        // scans and prevented the category/name index from serving the default
        // library query. Keep the indexed category as the single source of truth.
        if (category !in setOf("music", "video", "photo")) return emptyList()
        val where = mutableListOf("category=?")
        val args = mutableListOf(category)
        if (query.isNotBlank()) {
            val escaped = "%" + query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
            where += """
                (name LIKE ? ESCAPE '\' OR path LIKE ? ESCAPE '\'
                 OR title LIKE ? ESCAPE '\' OR artist LIKE ? ESCAPE '\'
                 OR album LIKE ? ESCAPE '\')
            """.trimIndent()
            repeat(5) { args += escaped }
        }
        val rows = mutableListOf<IndexedFile>()
        readableDatabase.query(
            "media", arrayOf("volume","path","name","category","size","modified","mime","title","artist","album","duration_ms","metadata_scanned","width","height","rotation_degrees","orientation"),
            where.joinToString(" AND "), args.toTypedArray(), null, null,
            "name COLLATE NOCASE ASC", "$offset,$limit"
        ).use { cursor ->
            while (cursor.moveToNext()) rows += IndexedFile(
                cursor.getString(0), cursor.getString(1), cursor.getString(2), "file",
                cursor.getLong(4), cursor.getLong(5), cursor.getString(6), cursor.getString(3),
                cursor.getString(7), cursor.getString(8), cursor.getString(9),
                if (cursor.isNull(10)) null else cursor.getLong(10), cursor.getInt(11) != 0,
                if (cursor.isNull(12)) null else cursor.getInt(12),
                if (cursor.isNull(13)) null else cursor.getInt(13),
                if (cursor.isNull(14)) null else cursor.getInt(14),
                if (cursor.isNull(15)) null else cursor.getInt(15)
            )
        }
        return rows
    }

    fun countMedia(category: String, query: String): Int {
        if (category !in setOf("music", "video", "photo")) return 0
        val where = mutableListOf("category=?")
        val args = mutableListOf(category)
        if (query.isNotBlank()) {
            val escaped = "%" + query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
            where += """
                (name LIKE ? ESCAPE '\' OR path LIKE ? ESCAPE '\'
                 OR title LIKE ? ESCAPE '\' OR artist LIKE ? ESCAPE '\'
                 OR album LIKE ? ESCAPE '\')
            """.trimIndent()
            repeat(5) { args += escaped }
        }
        return readableDatabase.rawQuery(
            "SELECT COUNT(*) FROM media WHERE ${where.joinToString(" AND ")}",
            args.toTypedArray()
        ).use { cursor -> if (cursor.moveToFirst()) cursor.getInt(0) else 0 }
    }

    fun searchFiles(query: String, limit: Int, offset: Int): List<IndexedFile> {
        val rows = mutableListOf<IndexedFile>()
        val where = if (query.isBlank()) null else """name LIKE ? ESCAPE '\' OR path LIKE ? ESCAPE '\'"""
        val escaped = "%" + query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        readableDatabase.query(
            "files", arrayOf("volume","path","name","type","size","modified","mime"),
            where, if (where == null) null else arrayOf(escaped, escaped),
            null, null, "name COLLATE NOCASE ASC", "$offset,$limit"
        ).use { cursor ->
            while (cursor.moveToNext()) rows += IndexedFile(
                cursor.getString(0), cursor.getString(1), cursor.getString(2), cursor.getString(3),
                cursor.getLong(4), cursor.getLong(5), cursor.getString(6), null
            )
        }
        return rows
    }

    @Synchronized fun counts(): Map<String, Int> {
        val db = readableDatabase
        fun count(table: String): Int = db.rawQuery("SELECT COUNT(*) FROM $table", null).use {
            if (it.moveToFirst()) it.getInt(0) else 0
        }
        fun countCategory(category: String): Int =
            db.rawQuery("SELECT COUNT(*) FROM media WHERE category=?", arrayOf(category)).use {
                if (it.moveToFirst()) it.getInt(0) else 0
            }
        fun countType(type: String): Int =
            db.rawQuery("SELECT COUNT(*) FROM files WHERE type=?", arrayOf(type)).use {
                if (it.moveToFirst()) it.getInt(0) else 0
            }
        val regularFiles = countType("file")
        val mediaFiles = count("media")
        return mapOf(
            "files" to count("files"),
            "directories" to countType("directory"),
            "regular_files" to regularFiles,
            "media" to mediaFiles,
            "photo" to countCategory("photo"),
            "video" to countCategory("video"),
            "music" to countCategory("music"),
            "other" to (regularFiles - mediaFiles).coerceAtLeast(0)
        )
    }

    // Hold one monitor across both aggregate queries; every write path uses this monitor too.
    @Synchronized fun statsSnapshot(): IndexDatabaseStats = IndexDatabaseStats(
        counts = Collections.unmodifiableMap(counts()),
        sizes = Collections.unmodifiableMap(sizeTotals())
    )

    @Synchronized fun sizeTotals(): Map<String, Long> {
        val db = readableDatabase
        fun total(table: String): Long = db.rawQuery("SELECT COALESCE(SUM(size), 0) FROM $table", null).use {
            if (it.moveToFirst()) it.getLong(0) else 0L
        }
        return mapOf("indexed_bytes" to total("files"), "media_bytes" to total("media"))
    }
}
