package io.github.augztn.pocketlink.ssdbridge

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class HostingRegistryTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var registry: HostingRegistry

    @Before
    fun setUp() {
        context.deleteDatabase("pocketlink_hosting.db")
        registry = HostingRegistry(context)
    }

    @After
    fun tearDown() {
        registry.close()
        context.deleteDatabase("pocketlink_hosting.db")
    }

    @Test
    fun encryptsHostingSecretsAndNeverReturnsPlaintextInTheNameList() {
        val appId = "123e4567-e89b-12d3-a456-426614174001"
        val appDirectory = java.io.File(context.noBackupFilesDir, "hosting-secrets/$appId")
        appDirectory.deleteRecursively()
        try {
            val store = HostingSecretStore(context)
            store.put(appId, "BOT_TOKEN", "test-secret-value")
            assertEquals(listOf("BOT_TOKEN"), store.names(appId))
            assertEquals("test-secret-value", store.value(appId, "BOT_TOKEN"))

            val encryptedFile = java.io.File(appDirectory, "secrets.enc")
            val ciphertext = encryptedFile.readBytes().toString(Charsets.ISO_8859_1)
            assertFalse(ciphertext.contains("test-secret-value"))

            val reopened = HostingSecretStore(context)
            assertEquals("test-secret-value", reopened.value(appId, "BOT_TOKEN"))
            assertTrue(reopened.remove(appId, "BOT_TOKEN"))
            assertEquals(emptyList<String>(), reopened.names(appId))
            assertFalse(runCatching { reopened.put(appId, "BAD-KEY", "value") }.isSuccess)
        } finally {
            appDirectory.deleteRecursively()
        }
    }

    @Test
    fun persistsApplicationAndEnforcesLifecycleBeforeDeletion() {
        val created = registry.create(
            name = "Demo App",
            slug = "Demo-App",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.LOCAL,
            sourceLabel = "local import",
            now = 100L
        )
        assertEquals("demo-app", created.slug)
        assertEquals(HostingAppState.DRAFT, created.state)
        assertNotNull(registry.get(created.id))

        val reopened = HostingRegistry(context)
        try {
            assertEquals(created, reopened.get(created.id))
        } finally {
            reopened.close()
        }

        registry.transition(created.id, HostingAppState.QUEUED)
        registry.transition(created.id, HostingAppState.ACQUIRING)
        registry.transition(created.id, HostingAppState.BUILDING)
        registry.transition(created.id, HostingAppState.BUILT)
        registry.transition(created.id, HostingAppState.STARTING)
        registry.transition(created.id, HostingAppState.HEALTH_CHECK)
        registry.transition(created.id, HostingAppState.HEALTHY)

        assertTrue(runCatching { registry.delete(created.id) }.isFailure)

        registry.transition(created.id, HostingAppState.STOPPING)
        registry.transition(created.id, HostingAppState.STOPPED)
        assertTrue(registry.delete(created.id))
        assertEquals(null, registry.get(created.id))
    }

    @Test
    fun persistsTelegramBotWorkloadWithoutImplyingRuntimeAvailability() {
        val created = registry.create(
            name = "Telegram Assistant",
            slug = "telegram-assistant",
            runtime = HostingRuntime.PYTHON,
            sourceType = HostingSourceType.GIT,
            workloadType = HostingWorkload.TELEGRAM_BOT,
            sourceLabel = "private bot repository"
        )
        assertEquals(HostingWorkload.TELEGRAM_BOT, created.workloadType)
        assertEquals(HostingWorkload.TELEGRAM_BOT, registry.get(created.id)?.workloadType)
        assertEquals(HostingAppState.DRAFT, registry.get(created.id)?.state)
    }

    @Test
    fun upgradesExistingRegistryRowsToWebWorkloadWithoutDataLoss() {
        val databaseFile = context.getDatabasePath("pocketlink_hosting.db")
        databaseFile.parentFile?.mkdirs()
        SQLiteDatabase.openOrCreateDatabase(databaseFile, null).use { db ->
            db.execSQL(
                """
                CREATE TABLE applications (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    slug TEXT NOT NULL COLLATE NOCASE UNIQUE,
                    runtime TEXT NOT NULL,
                    source_type TEXT NOT NULL,
                    source_label TEXT,
                    state TEXT NOT NULL,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                )
                """.trimIndent()
            )
            db.execSQL("CREATE INDEX applications_updated_idx ON applications(updated_at DESC)")
            db.insertOrThrow("applications", null, ContentValues().apply {
                put("id", "123e4567-e89b-12d3-a456-426614174000")
                put("name", "Existing site")
                put("slug", "existing-site")
                put("runtime", "static")
                put("source_type", "local")
                put("state", "draft")
                put("created_at", 10L)
                put("updated_at", 10L)
            })
            db.version = 1
        }

        registry = HostingRegistry(context)
        val existing = registry.get("123e4567-e89b-12d3-a456-426614174000")
        assertNotNull(existing)
        assertEquals("Existing site", existing?.name)
        assertEquals(HostingWorkload.WEB, existing?.workloadType)
    }

    @Test
    fun rejectsDuplicateSlugsAndCredentialBearingSourceLabels() {
        registry.create(
            name = "First",
            slug = "same-name",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.LOCAL
        )
        assertTrue(runCatching {
            registry.create(
                name = "Second",
                slug = "SAME-NAME",
                runtime = HostingRuntime.STATIC,
                sourceType = HostingSourceType.LOCAL
            )
        }.isFailure)
        assertTrue(runCatching {
            registry.create(
                name = "Credential leak",
                slug = "credential-leak",
                runtime = HostingRuntime.NODE,
                sourceType = HostingSourceType.GIT,
                sourceLabel = "https://user:token@example.invalid/repo.git"
            )
        }.isFailure)
    }
}
