package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicReference

@RunWith(AndroidJUnit4::class)
class MediaIndexDatabaseTest {
    @Test
    fun upgradesVersionFiveWithSharedUnresolvedResourceKeysAndResetsPathCheckpoints() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val legacyFile = context.getDatabasePath("pocketlink_index.db")
        legacyFile.parentFile?.mkdirs()
        val legacy = SQLiteDatabase.openOrCreateDatabase(legacyFile, null)
        try {
            legacy.execSQL("""
                CREATE TABLE files (
                    volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                    type TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                    mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                    PRIMARY KEY(volume, path)
                )
            """.trimIndent())
            legacy.execSQL("""
                CREATE TABLE media (
                    volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                    category TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                    mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                    title TEXT, artist TEXT, album TEXT, duration_ms INTEGER,
                    metadata_scanned INTEGER NOT NULL DEFAULT 0,
                    width INTEGER, height INTEGER, rotation_degrees INTEGER, orientation INTEGER,
                    PRIMARY KEY(volume, path)
                )
            """.trimIndent())
            legacy.execSQL(
                "INSERT INTO files VALUES(?,?,?,?,?,?,?,?)",
                arrayOf<Any?>("sdcard", "Music/track.mp3", "track.mp3", "file",
                    4096L, 200L, "audio/mpeg", "old-scan")
            )
            legacy.execSQL(
                "INSERT INTO media VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                arrayOf<Any?>("sdcard", "Music/track.mp3", "track.mp3", "music",
                    4096L, 200L, "audio/mpeg", "old-scan", "Title", "Artist", "Album",
                    12000L, 1, null, null, null, null)
            )
            legacy.execSQL("""
                CREATE TABLE scan_checkpoints (
                    volume TEXT PRIMARY KEY NOT NULL,
                    root_id TEXT NOT NULL,
                    scan_id TEXT NOT NULL,
                    state TEXT NOT NULL
                )
            """.trimIndent())
            legacy.execSQL("""
                CREATE TABLE scan_pending (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    volume TEXT NOT NULL, scan_id TEXT NOT NULL, path TEXT NOT NULL
                )
            """.trimIndent())
            legacy.execSQL("""
                CREATE TABLE scan_visited (
                    volume TEXT NOT NULL, scan_id TEXT NOT NULL, identity TEXT NOT NULL,
                    PRIMARY KEY(volume, scan_id, identity)
                )
            """.trimIndent())
            legacy.execSQL(
                "INSERT INTO scan_checkpoints VALUES(?,?,?,?)",
                arrayOf<Any?>("sdcard", "old-root", "old-scan", "{}")
            )
            legacy.execSQL(
                "INSERT INTO scan_pending(volume,scan_id,path) VALUES(?,?,?)",
                arrayOf<Any?>("sdcard", "old-scan", "Music")
            )
            legacy.execSQL(
                "INSERT INTO scan_visited VALUES(?,?,?)",
                arrayOf<Any?>("sdcard", "old-scan", "old-document")
            )
            legacy.execSQL("PRAGMA user_version=5")
        } finally {
            legacy.close()
        }

        val database = MediaIndexDatabase(context)
        try {
            val fileIdentity = database.resourceIdentityForPath("sdcard", "Music/track.mp3")
            val mediaIdentity = database.resourceIdentityForPath("sdcard", "Music/track.mp3", media = true)
            assertTrue(fileIdentity != null)
            assertEquals(fileIdentity?.first, mediaIdentity?.first)
            assertTrue(!fileIdentity?.first.isNullOrBlank())
            assertEquals("legacy_unresolved", fileIdentity?.second)

            val migratedRow = database.queryMedia("music", "", 10, 0).single()
            database.upsertFiles(
                listOf(IndexedFile("sdcard", "Music/track.mp3", "track.mp3", "file",
                    8192L, 300L, "audio/mpeg", "music")),
                "new-scan"
            )
            database.upsertMedia(
                listOf(migratedRow.copy(size = 8192L, modified = 300L)),
                "new-scan"
            )
            assertEquals(fileIdentity?.first,
                database.resourceIdentityForPath("sdcard", "Music/track.mp3")?.first)
            assertEquals(mediaIdentity?.first,
                database.resourceIdentityForPath("sdcard", "Music/track.mp3", media = true)?.first)
            assertEquals("legacy_unresolved",
                database.resourceIdentityForPath("sdcard", "Music/track.mp3")?.second)
            assertEquals(1, database.counts()["files"])
            assertEquals(1, database.counts()["media"])
            assertTrue(database.scanCheckpoint("sdcard") == null)
            assertEquals("Title", database.queryMedia("music", "", 10, 0).single().title)
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun newCatalogRowsReceiveSharedUnresolvedResourceKeysAndKeepThemAcrossScans() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val item = IndexedFile(
                "internal", "Music/new-track.mp3", "new-track.mp3", "file",
                1024L, 100L, "audio/mpeg", "music"
            )
            database.upsertFiles(listOf(item), "scan-a")
            database.upsertMedia(listOf(item), "scan-a")

            val fileIdentity = database.resourceIdentityForPath(
                "internal", "Music/new-track.mp3"
            )
            val mediaIdentity = database.resourceIdentityForPath(
                "internal", "Music/new-track.mp3", media = true
            )
            assertTrue(!fileIdentity?.first.isNullOrBlank())
            assertEquals(fileIdentity?.first, mediaIdentity?.first)
            assertEquals("legacy_unresolved", fileIdentity?.second)
            assertEquals("legacy_unresolved", mediaIdentity?.second)

            database.upsertFiles(listOf(item.copy(size = 2048L, modified = 200L)), "scan-b")
            database.upsertMedia(listOf(item.copy(size = 2048L, modified = 200L)), "scan-b")
            assertEquals(fileIdentity?.first,
                database.resourceIdentityForPath("internal", "Music/new-track.mp3")?.first)
            assertEquals(mediaIdentity?.first,
                database.resourceIdentityForPath("internal", "Music/new-track.mp3", media = true)?.first)
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun upgradesVersionFourAndRoundTripsVideoAndPhotoMetadata() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val legacyFile = context.getDatabasePath("pocketlink_index.db")
        legacyFile.parentFile?.mkdirs()
        val legacy = SQLiteDatabase.openOrCreateDatabase(legacyFile, null)
        try {
            legacy.execSQL("""
                CREATE TABLE media (
                    volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                    category TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                    mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                    title TEXT, artist TEXT, album TEXT, duration_ms INTEGER,
                    metadata_scanned INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY(volume, path)
                )
            """.trimIndent())
            legacy.execSQL(
                "INSERT INTO media VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                arrayOf<Any?>("internal", "Videos/clip.mp4", "clip.mp4", "video",
                    4096L, 200L, "video/mp4", "old-scan", null, null, null, 12500L, 1)
            )
            legacy.execSQL("PRAGMA user_version=4")
        } finally {
            legacy.close()
        }

        val database = MediaIndexDatabase(context)
        try {
            val migrated = database.queryMedia("video", "", 10, 0).single()
            assertEquals("clip.mp4", migrated.name)
            assertEquals(12500L, migrated.durationMs)
            assertTrue(migrated.width == null)
            database.upsertMedia(
                listOf(migrated.copy(
                    width = 1920,
                    height = 1080,
                    rotationDegrees = 90,
                    orientation = 6
                )),
                "metadata-refresh"
            )
            val restored = database.queryMedia("video", "", 10, 0).single()
            assertEquals(1920, restored.width)
            assertEquals(1080, restored.height)
            assertEquals(90, restored.rotationDegrees)
            assertEquals(6, restored.orientation)
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }


    @Test
    fun upgradesVersionThreeMediaRowsWithoutDiscardingIndexedFiles() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val legacyFile = context.getDatabasePath("pocketlink_index.db")
        legacyFile.parentFile?.mkdirs()
        val legacy = SQLiteDatabase.openOrCreateDatabase(legacyFile, null)
        try {
            legacy.execSQL("""
                CREATE TABLE media (
                    volume TEXT NOT NULL, path TEXT NOT NULL, name TEXT NOT NULL,
                    category TEXT NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL,
                    mime TEXT NOT NULL, scan_id TEXT NOT NULL,
                    PRIMARY KEY(volume, path)
                )
            """.trimIndent())
            legacy.execSQL(
                "INSERT INTO media VALUES(?,?,?,?,?,?,?,?)",
                arrayOf<Any?>("internal", "Music/legacy.mp3", "legacy.mp3", "music",
                    2048L, 100L, "audio/mpeg", "old-scan")
            )
            legacy.execSQL("PRAGMA user_version=3")
        } finally {
            legacy.close()
        }

        val database = MediaIndexDatabase(context)
        try {
            val migrated = database.queryMedia("music", "", 10, 0).single()
            assertEquals("legacy.mp3", migrated.name)
            assertEquals(2048L, migrated.size)
            assertTrue(!migrated.metadataScanned)
            assertTrue(database.hasUnscannedMusicMetadata())
            database.upsertMedia(
                listOf(migrated.copy(title = "Recovered Title", metadataScanned = true)),
                "metadata-refresh"
            )
            assertTrue(!database.hasUnscannedMusicMetadata())
            assertEquals("Recovered Title", database.queryMedia("music", "", 10, 0).single().title)
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun pathSnapshotsLoadOnlyRequestedRowsAndDetectDescendantsInSql() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val entries = (0 until 2_000).map { index ->
                IndexedFile(
                    "internal",
                    "Library/track-$index.mp3",
                    "track-$index.mp3",
                    "file",
                    index.toLong(),
                    index.toLong(),
                    "audio/mpeg",
                    "music"
                )
            }
            database.upsertFiles(entries, "scan")
            database.upsertMedia(entries, "scan")

            val requested = listOf("Library/track-17.mp3", "Library/track-999.mp3")
            val files = database.fileSnapshot("internal", requested)
            val media = database.mediaSnapshot("internal", requested)

            assertEquals(2, files.size)
            assertEquals(2, media.size)
            assertEquals(17L, files["Library/track-17.mp3"]?.size)
            assertEquals("music", media["Library/track-999.mp3"]?.category)
            assertTrue(database.hasIndexedDescendants("internal", "Library"))
            assertTrue(database.hasIndexedDescendants("internal", ""))
            assertTrue(!database.hasIndexedDescendants("internal", "Missing"))
            assertTrue(!database.hasIndexedDescendants("internal", "Library/track-17.mp3"))
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun statsSnapshotIsStableAndReadOnlyAcrossSubsequentWrites() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val snapshot = database.statsSnapshot()
            database.upsertFiles(
                listOf(IndexedFile("internal", "note.txt", "note.txt", "file", 42L, 1L,
                    "text/plain", null)),
                "scan"
            )

            assertEquals(0, snapshot.counts["files"])
            assertEquals(0L, snapshot.sizes["indexed_bytes"])
            assertEquals(1, database.statsSnapshot().counts["files"])
            assertEquals(42L, database.statsSnapshot().sizes["indexed_bytes"])

            try {
                @Suppress("UNCHECKED_CAST")
                (snapshot.counts as MutableMap<String, Int>)["files"] = 99
                throw AssertionError("Stats snapshot counts must be immutable")
            } catch (_: UnsupportedOperationException) {
                // Expected: callers cannot mutate a published snapshot.
            }
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun aggregateStatsNeverMixCountsAndBytesDuringConcurrentWrites() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        val start = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val writer = Thread {
            try {
                start.await()
                repeat(40) { index ->
                    database.upsertFiles(
                        listOf(IndexedFile("internal", "file-$index.txt", "file-$index.txt",
                            "file", 42L, index.toLong(), "text/plain", null)),
                        "scan"
                    )
                }
            } catch (error: Throwable) {
                failure.compareAndSet(null, error)
            }
        }
        val reader = Thread {
            try {
                start.await()
                repeat(80) {
                    val snapshot = database.statsSnapshot()
                    val expectedBytes = (snapshot.counts["files"] ?: 0).toLong() * 42L
                    assertEquals(expectedBytes, snapshot.sizes["indexed_bytes"])
                }
            } catch (error: Throwable) {
                failure.compareAndSet(null, error)
            }
        }

        try {
            writer.start()
            reader.start()
            start.countDown()
            writer.join()
            reader.join()
            failure.get()?.let { throw AssertionError("Concurrent stats snapshot failed", it) }
            assertEquals(40, database.statsSnapshot().counts["files"])
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun fileAndMediaIndexesPersistAndCanBePrunedIndependently() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val entries = listOf(
                IndexedFile(
                    "internal", "Music/song.mp3", "song.mp3", "file", 1234L, 100L,
                    "audio/mpeg", "music", "Embedded Title", "Embedded Artist",
                    "Embedded Album", 187000L, true
                ),
                IndexedFile("internal", "Pictures/photo.jpg", "photo.jpg", "file", 2345L, 200L, "image/jpeg", "photo"),
                IndexedFile("internal", "Documents", "Documents", "directory", 0L, 300L, "application/octet-stream", null)
            )
            database.upsertFiles(entries, "scan-a")
            database.upsertMedia(entries, "scan-a")

            assertEquals(3, database.counts()["files"])
            assertEquals(1, database.counts()["directories"])
            assertEquals(2, database.counts()["regular_files"])
            assertEquals(2, database.counts()["media"])
            val indexedSong = database.queryMedia("music", "", 20, 0).single()
            assertEquals("song.mp3", indexedSong.name)
            assertEquals("Embedded Title", indexedSong.title)
            assertEquals("Embedded Artist", indexedSong.artist)
            assertEquals("Embedded Album", indexedSong.album)
            assertEquals(187000L, indexedSong.durationMs)
            assertTrue(indexedSong.metadataScanned)
            assertEquals("Embedded Title", database.queryMedia("music", "Embedded Title", 20, 0).single().title)
            assertEquals("Embedded Artist", database.queryMedia("music", "Embedded Artist", 20, 0).single().artist)
            assertEquals("Embedded Album", database.queryMedia("music", "Embedded Album", 20, 0).single().album)
            assertEquals(1, database.countMedia("music", "Embedded Title"))
            assertEquals(1, database.countMedia("music", "Embedded Artist"))
            assertEquals(1, database.countMedia("music", "Embedded Album"))
            assertEquals(0, database.countMedia("music", "not-present"))
            assertEquals(1, database.countMedia("music", ""))
            assertTrue(database.queryMedia("music", "not-present", 20, 0).isEmpty())
            assertEquals("photo.jpg", database.queryMedia("photo", "", 20, 0).single().name)
            assertTrue(database.searchFiles("Documents", 20, 0).any { it.type == "directory" })

            database.finishMediaSource("internal", "scan-b")
            assertEquals(3, database.counts()["files"])
            assertEquals(0, database.counts()["media"])
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun rescanningAPathRemovesStaleMediaClassification() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val original = IndexedFile(
                "internal", "Library/item.mp3", "item.mp3", "file",
                1234L, 100L, "audio/mpeg", "music"
            )
            database.upsertFiles(listOf(original), "scan-a")
            database.upsertMedia(listOf(original), "scan-a")
            assertEquals(1, database.counts()["media"])

            // The same path now contains an unsupported regular file. The
            // file catalog must remain, but its old music row must disappear.
            val replacement = IndexedFile(
                "internal", "Library/item.mp3", "item.mp3", "file",
                256L, 200L, "text/plain", null
            )
            database.upsertFiles(listOf(replacement), "scan-b")
            database.upsertMedia(listOf(replacement), "scan-b")

            assertEquals(1, database.counts()["regular_files"])
            assertEquals(0, database.counts()["media"])
            assertTrue(database.queryMedia("music", "", 20, 0).isEmpty())
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun excludedSubtreesRemoveOnlyCatalogRowsAndPreserveSiblingEntries() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val entries = listOf(
                IndexedFile("internal", "Music/keep.mp3", "keep.mp3", "file", 100L, 1L, "audio/mpeg", "music"),
                IndexedFile("internal", "Music/Private/secret.mp3", "secret.mp3", "file", 200L, 2L, "audio/mpeg", "music"),
                IndexedFile("internal", "Music/Private/Nested/hidden.flac", "hidden.flac", "file", 300L, 3L, "audio/flac", "music"),
                IndexedFile("internal", "Music/Private", "Private", "directory", 0L, 4L, "application/octet-stream", null),
                IndexedFile("internal", "Music/Privateer/not-excluded.mp3", "not-excluded.mp3", "file", 400L, 5L, "audio/mpeg", "music")
            )
            database.upsertFiles(entries, "scan")
            database.upsertMedia(entries, "scan")

            database.removeExcludedSubtrees("internal", listOf("Music/Private"))

            val remaining = database.searchFiles("", 50, 0).map { it.path }.toSet()
            assertTrue("Music/keep.mp3" in remaining)
            assertTrue("Music/Privateer/not-excluded.mp3" in remaining)
            assertTrue(remaining.none { it == "Music/Private" || it.startsWith("Music/Private/") })
            assertEquals(2, database.countMedia("music", ""))
        } finally {
            database.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun successfulScanCleanupPrunesOnlyOrphanedUnresolvedIdentities() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val entries = listOf(
                IndexedFile("internal", "Music/keep.mp3", "keep.mp3", "file", 100L, 1L, "audio/mpeg", "music"),
                IndexedFile("internal", "Music/stale.mp3", "stale.mp3", "file", 200L, 2L, "audio/mpeg", "music"),
                IndexedFile("internal", "Music/Private/secret.mp3", "secret.mp3", "file", 300L, 3L, "audio/mpeg", "music"),
                IndexedFile("internal", "Music/Privateer/sibling.mp3", "sibling.mp3", "file", 400L, 4L, "audio/mpeg", "music")
            )
            database.upsertFiles(entries, "scan-current")
            database.upsertMedia(entries, "scan-current")
            database.markFilesSeen("internal", listOf("Music/stale.mp3"), "scan-old")
            database.markMediaSeen("internal", listOf("Music/stale.mp3"), "scan-old")
        } finally {
            database.close()
        }

        val raw = context.openOrCreateDatabase("pocketlink_index.db", Context.MODE_PRIVATE, null)
        try {
            val now = System.currentTimeMillis()
            raw.execSQL(
                """INSERT INTO document_identity_map(
                    volume,resource_key,relative_path,identity_state,first_seen_at,last_seen_at
                ) VALUES(?,?,?,?,?,?)""",
                arrayOf<Any?>("internal", "orphan-unresolved", "Music/gone.mp3", "legacy_unresolved", now, now)
            )
            raw.execSQL(
                """INSERT INTO document_identity_map(
                    volume,resource_key,provider_authority,provider_document_id,
                    relative_path,identity_state,first_seen_at,last_seen_at
                ) VALUES(?,?,?,?,?,?,?,?)""",
                arrayOf<Any?>("internal", "verified-orphan", "com.example.provider",
                    "document-123", "Music/moved.mp3", "provider_verified", now, now)
            )
        } finally {
            raw.close()
        }

        val cleanup = MediaIndexDatabase(context)
        try {
            cleanup.finishSuccessfulScan("internal", "scan-current", listOf("Music/Private"))
            assertEquals(2, cleanup.counts()["files"])
            assertEquals(2, cleanup.counts()["media"])
            assertTrue(cleanup.searchFiles("stale.mp3", 10, 0).isEmpty())
        } finally {
            cleanup.close()
        }

        val verify = context.openOrCreateDatabase("pocketlink_index.db", Context.MODE_PRIVATE, null)
        try {
            val identities = mutableMapOf<String, String>()
            verify.rawQuery(
                "SELECT resource_key,identity_state FROM document_identity_map WHERE volume='internal'",
                null
            ).use { cursor ->
                while (cursor.moveToNext()) identities[cursor.getString(0)] = cursor.getString(1)
            }
            assertTrue("orphan-unresolved" !in identities)
            assertEquals("provider_verified", identities["verified-orphan"])
            assertTrue(identities.values.all { it == "legacy_unresolved" || it == "provider_verified" })
            assertEquals(3, identities.size)
        } finally {
            verify.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

    @Test
    fun successfulScanCleanupRollsBackCatalogPruningWhenIdentityCleanupFails() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.deleteDatabase("pocketlink_index.db")
        val database = MediaIndexDatabase(context)
        try {
            val entry = IndexedFile(
                "internal", "Music/keep.mp3", "keep.mp3", "file",
                100L, 1L, "audio/mpeg", "music"
            )
            database.upsertFiles(listOf(entry), "scan-current")
            database.upsertMedia(listOf(entry), "scan-current")
        } finally {
            database.close()
        }

        val raw = context.openOrCreateDatabase("pocketlink_index.db", Context.MODE_PRIVATE, null)
        try {
            raw.execSQL(
                """CREATE TRIGGER reject_identity_prune
                    BEFORE DELETE ON document_identity_map
                    BEGIN SELECT RAISE(ABORT, 'injected identity cleanup failure'); END"""
            )
        } finally {
            raw.close()
        }

        val cleanup = MediaIndexDatabase(context)
        try {
            var failed = false
            try {
                cleanup.finishSuccessfulScan("internal", "different-scan", emptyList())
            } catch (_: android.database.sqlite.SQLiteException) {
                failed = true
            }
            assertTrue("Injected identity cleanup failure should abort the transaction", failed)
            assertEquals(1, cleanup.counts()["files"])
            assertEquals(1, cleanup.counts()["media"])
        } finally {
            cleanup.close()
        }

        val verify = context.openOrCreateDatabase("pocketlink_index.db", Context.MODE_PRIVATE, null)
        try {
            assertEquals(1, verify.rawQuery(
                "SELECT COUNT(*) FROM document_identity_map WHERE volume='internal'",
                null
            ).use { cursor -> cursor.moveToFirst(); cursor.getInt(0) })
        } finally {
            verify.close()
            context.deleteDatabase("pocketlink_index.db")
        }
    }

}
