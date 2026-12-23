package io.github.augztn.pocketlink.ssdbridge

import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertEquals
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
