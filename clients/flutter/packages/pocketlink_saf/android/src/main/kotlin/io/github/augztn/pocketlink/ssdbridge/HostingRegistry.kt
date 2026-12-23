package io.github.augztn.pocketlink.ssdbridge

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.util.UUID

internal enum class HostingSourceType(val wireValue: String) {
    GIT("git"),
    ZIP("zip"),
    LOCAL("local");

    companion object {
        fun fromWire(value: String): HostingSourceType? =
            values().firstOrNull { it.wireValue == value.trim().lowercase() }
    }
}

internal data class HostingAppRecord(
    val id: String,
    val name: String,
    val slug: String,
    val runtime: HostingRuntime,
    val workloadType: HostingWorkload,
    val sourceType: HostingSourceType,
    val sourceLabel: String?,
    val state: HostingAppState,
    val createdAt: Long,
    val updatedAt: Long
)

internal class HostingRegistry(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DATABASE_NAME, null, DATABASE_VERSION) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE applications (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                slug TEXT NOT NULL COLLATE NOCASE UNIQUE,
                runtime TEXT NOT NULL,
                source_type TEXT NOT NULL,
                workload_type TEXT NOT NULL DEFAULT 'web',
                source_label TEXT,
                state TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            )
            """.trimIndent()
        )
        db.execSQL("CREATE INDEX applications_updated_idx ON applications(updated_at DESC)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // Hosting schema migrations are additive. Never drop application records.
        if (oldVersion < 2) {
            db.execSQL("ALTER TABLE applications ADD COLUMN workload_type TEXT NOT NULL DEFAULT 'web'")
        }
    }

    @Synchronized
    fun create(
        name: String,
        slug: String,
        runtime: HostingRuntime,
        sourceType: HostingSourceType,
        workloadType: HostingWorkload = HostingWorkload.WEB,
        sourceLabel: String? = null,
        now: Long = System.currentTimeMillis()
    ): HostingAppRecord {
        val cleanName = name.trim()
        require(cleanName.isNotEmpty() && cleanName.length <= MAX_NAME_LENGTH) {
            "Application name must contain 1–64 characters"
        }
        val cleanSlug = HostingValidation.slug(slug)
        val cleanSourceLabel = sourceLabel?.trim()?.takeIf { it.isNotEmpty() }
        require(cleanSourceLabel == null || cleanSourceLabel.length <= MAX_SOURCE_LABEL_LENGTH) {
            "Source label is too long"
        }
        require(cleanSourceLabel == null || !containsEmbeddedCredentials(cleanSourceLabel)) {
            "Source labels must not contain embedded credentials"
        }

        val record = HostingAppRecord(
            id = UUID.randomUUID().toString(),
            name = cleanName,
            slug = cleanSlug,
            runtime = runtime,
            workloadType = workloadType,
            sourceType = sourceType,
            sourceLabel = cleanSourceLabel,
            state = HostingAppState.DRAFT,
            createdAt = now,
            updatedAt = now
        )
        val values = record.toContentValues()
        writableDatabase.insertOrThrow(TABLE_APPLICATIONS, null, values)
        return record
    }

    @Synchronized
    fun get(id: String): HostingAppRecord? {
        if (!isValidId(id)) return null
        return readableDatabase.query(
            TABLE_APPLICATIONS,
            COLUMNS,
            "id=?",
            arrayOf(id),
            null,
            null,
            null,
            "1"
        ).use { cursor -> if (cursor.moveToFirst()) cursor.toRecord() else null }
    }

    @Synchronized
    fun getBySlug(slug: String): HostingAppRecord? {
        val normalized = runCatching { HostingValidation.slug(slug) }.getOrNull() ?: return null
        return readableDatabase.query(
            TABLE_APPLICATIONS,
            COLUMNS,
            "slug=?",
            arrayOf(normalized),
            null,
            null,
            null,
            "1"
        ).use { cursor -> if (cursor.moveToFirst()) cursor.toRecord() else null }
    }

    @Synchronized
    fun list(limit: Int = DEFAULT_LIST_LIMIT): List<HostingAppRecord> {
        val boundedLimit = limit.coerceIn(1, MAX_LIST_LIMIT)
        return readableDatabase.query(
            TABLE_APPLICATIONS,
            COLUMNS,
            null,
            null,
            null,
            null,
            "updated_at DESC, id ASC",
            boundedLimit.toString()
        ).use { cursor ->
            buildList {
                while (cursor.moveToNext()) add(cursor.toRecord())
            }
        }
    }

    @Synchronized
    fun transition(id: String, next: HostingAppState, now: Long = System.currentTimeMillis()): HostingAppRecord? {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val current = get(id) ?: return null
            require(current.state.canTransitionTo(next)) {
                "Invalid application state transition: ${current.state.wireValue} -> ${next.wireValue}"
            }
            val changed = db.update(
                TABLE_APPLICATIONS,
                ContentValues().apply {
                    put("state", next.wireValue)
                    put("updated_at", now)
                },
                "id=? AND state=?",
                arrayOf(id, current.state.wireValue)
            )
            check(changed == 1) { "Application state changed concurrently" }
            db.setTransactionSuccessful()
            return current.copy(state = next, updatedAt = now)
        } finally {
            db.endTransaction()
        }
    }

    @Synchronized
    fun delete(id: String): Boolean {
        val current = get(id) ?: return false
        require(current.state in setOf(
            HostingAppState.DRAFT,
            HostingAppState.DEPLOYED,
            HostingAppState.STOPPED,
            HostingAppState.FAILED,
            HostingAppState.DELETED
        )) {
            "Stop the application before deleting it"
        }
        return writableDatabase.delete(TABLE_APPLICATIONS, "id=?", arrayOf(id)) == 1
    }

    private fun HostingAppRecord.toContentValues() = ContentValues().apply {
        put("id", id)
        put("name", name)
        put("slug", slug)
        put("runtime", runtime.wireValue)
        put("source_type", sourceType.wireValue)
        put("workload_type", workloadType.wireValue)
        put("source_label", sourceLabel)
        put("state", state.wireValue)
        put("created_at", createdAt)
        put("updated_at", updatedAt)
    }

    private fun android.database.Cursor.toRecord(): HostingAppRecord {
        val runtime = HostingRuntime.fromWire(getString(getColumnIndexOrThrow("runtime")))
            ?: error("Stored hosting runtime is invalid")
        val sourceType = HostingSourceType.fromWire(getString(getColumnIndexOrThrow("source_type")))
            ?: error("Stored hosting source type is invalid")
        val workloadType = HostingWorkload.fromWire(getString(getColumnIndexOrThrow("workload_type")))
            ?: error("Stored hosting workload type is invalid")
        val state = HostingAppState.values().firstOrNull {
            it.wireValue == getString(getColumnIndexOrThrow("state"))
        } ?: error("Stored hosting state is invalid")
        return HostingAppRecord(
            id = getString(getColumnIndexOrThrow("id")),
            name = getString(getColumnIndexOrThrow("name")),
            slug = getString(getColumnIndexOrThrow("slug")),
            runtime = runtime,
            workloadType = workloadType,
            sourceType = sourceType,
            sourceLabel = getString(getColumnIndexOrThrow("source_label")),
            state = state,
            createdAt = getLong(getColumnIndexOrThrow("created_at")),
            updatedAt = getLong(getColumnIndexOrThrow("updated_at"))
        )
    }

    private fun isValidId(id: String): Boolean =
        id.length == 36 && runCatching { UUID.fromString(id) }.isSuccess

    private fun containsEmbeddedCredentials(value: String): Boolean =
        value.contains('@') || value.contains('?') || value.contains('#')

    companion object {
        private const val DATABASE_NAME = "pocketlink_hosting.db"
        private const val DATABASE_VERSION = 2
        private const val TABLE_APPLICATIONS = "applications"
        private const val MAX_NAME_LENGTH = 64
        private const val MAX_SOURCE_LABEL_LENGTH = 512
        private const val DEFAULT_LIST_LIMIT = 50
        private const val MAX_LIST_LIMIT = 100
        private val COLUMNS = arrayOf(
            "id", "name", "slug", "runtime", "source_type", "workload_type",
            "source_label", "state", "created_at", "updated_at"
        )
    }
}
