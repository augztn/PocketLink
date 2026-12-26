package io.github.augztn.pocketlink.ssdbridge

import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class StaticSiteDeploymentManagerTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private lateinit var registry: HostingRegistry
    private lateinit var manager: StaticSiteDeploymentManager
    private val hostingRoot get() = File(context.filesDir, "hosting")

    @Before
    fun setUp() {
        context.deleteDatabase("pocketlink_hosting.db")
        context.deleteDatabase("pocketlink_hosting_releases.db")
        hostingRoot.deleteRecursively()
        registry = HostingRegistry(context)
        manager = StaticSiteDeploymentManager(context, registry)
    }

    @After
    fun tearDown() {
        manager.close()
        registry.close()
        context.deleteDatabase("pocketlink_hosting.db")
        context.deleteDatabase("pocketlink_hosting_releases.db")
        hostingRoot.deleteRecursively()
    }

    @Test
    fun deploysZipPersistsActiveReleaseAndServesOnlyReleaseAssets() {
        val app = registry.create(
            name = "Static Demo",
            slug = "static-demo",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.ZIP
        )
        val archive = File(context.cacheDir, "hosting-${UUID.randomUUID()}.zip")
        ZipOutputStream(archive.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry("index.html"))
            zip.write("<h1>hello</h1>".toByteArray())
            zip.closeEntry()
            zip.putNextEntry(ZipEntry("assets/app.js"))
            zip.write("console.log('ok')".toByteArray())
            zip.closeEntry()
        }

        try {
            val release = manager.deploy(app.id, archive)
            assertEquals(HostingAppState.DEPLOYED, registry.get(app.id)?.state)
            assertEquals(release.id, manager.activeDirectory(app.id)?.name)
            assertEquals(1, manager.releases(app.id).size)
            val root = manager.activeDirectory(app.id)
            assertNotNull(root)
            assertEquals("<h1>hello</h1>", StaticSiteFileResolver().resolve(root!!, "/")?.readText())
            assertEquals("console.log('ok')", StaticSiteFileResolver().resolve(root, "/assets/app.js")?.readText())
            assertNull(StaticSiteFileResolver().resolve(root, "/../../private"))

            val secondArchive = File(context.cacheDir, "hosting-second-${UUID.randomUUID()}.zip")
            try {
                ZipOutputStream(secondArchive.outputStream()).use { zip ->
                    zip.putNextEntry(ZipEntry("index.html"))
                    zip.write("<h1>second</h1>".toByteArray())
                    zip.closeEntry()
                }
                val secondRelease = manager.deploy(app.id, secondArchive)
                assertEquals(secondRelease.id, manager.activeDirectory(app.id)?.name)
                assertEquals(2, manager.releases(app.id).size)
                val restored = manager.rollback(app.id, release.id)
                assertEquals(release.id, restored.id)
                assertEquals(release.id, manager.activeDirectory(app.id)?.name)
            } finally {
                secondArchive.delete()
            }

            assertTrue(registry.delete(app.id))
            manager.deleteAppData(app.id)
            assertNull(manager.activeDirectory(app.id))
        } finally {
            archive.delete()
        }
    }

    @Test
    fun failedRegistryTransitionRemovesReleaseAndDoesNotLeaveStaleActivePointer() {
        val app = registry.create(
            name = "Failed Activation",
            slug = "failed-activation",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.ZIP
        )
        registry.transition(app.id, HostingAppState.QUEUED)
        registry.transition(app.id, HostingAppState.FAILED)
        val archive = File(context.cacheDir, "hosting-failed-" + UUID.randomUUID() + ".zip")
        ZipOutputStream(archive.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry("index.html"))
            zip.write("<h1>must not activate</h1>".toByteArray())
            zip.closeEntry()
        }

        try {
            assertTrue(runCatching { manager.deploy(app.id, archive) }.isFailure)
            assertEquals(HostingAppState.FAILED, registry.get(app.id)?.state)
            assertTrue(manager.releases(app.id).isEmpty())
            assertNull(manager.activeReleaseId(app.id))
            assertNull(manager.activeDirectory(app.id))
            val appRoot = File(hostingRoot, app.id)
            assertTrue(File(appRoot, "releases").listFiles()?.isEmpty() != false)
            assertTrue(File(appRoot, "staging").listFiles()?.isEmpty() != false)
        } finally {
            archive.delete()
        }
    }

    @Test
    fun retainsAtMostFiveReleasesIncludingTheActiveRollbackTarget() {
        val app = registry.create(
            name = "Retention Demo",
            slug = "retention-demo",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.ZIP
        )
        val archive = File(context.cacheDir, "hosting-retention-${UUID.randomUUID()}.zip")
        ZipOutputStream(archive.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry("index.html"))
            zip.write("<h1>retention</h1>".toByteArray())
            zip.closeEntry()
        }
        try {
            repeat(7) { manager.deploy(app.id, archive) }
            val releases = manager.releases(app.id)
            val activeId = manager.activeDirectory(app.id)?.name
            assertEquals(5, releases.size)
            assertNotNull(activeId)
            assertTrue(releases.any { it.id == activeId })
        } finally {
            archive.delete()
        }
    }

    @Test
    fun reconciliationRemovesOnlyUnregisteredReleaseDirectories() {
        val app = registry.create(
            name = "Recovery Demo",
            slug = "recovery-demo",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.ZIP
        )
        val archive = File(context.cacheDir, "hosting-recovery-${UUID.randomUUID()}.zip")
        ZipOutputStream(archive.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry("index.html"))
            zip.write("<h1>active</h1>".toByteArray())
            zip.closeEntry()
        }
        try {
            val active = manager.deploy(app.id, archive)
            val releasesRoot = File(manager.activeDirectory(app.id)!!.parentFile, "")
            val orphan = File(releasesRoot, UUID.randomUUID().toString())
            assertTrue(orphan.mkdirs())
            File(orphan, "partial.txt").writeText("interrupted deployment")

            assertEquals(1, manager.reconcileOrphanedReleases(app.id))
            assertTrue(!orphan.exists())
            assertTrue(manager.activeDirectory(app.id)!!.isDirectory)
            assertEquals(active.id, manager.activeDirectory(app.id)!!.name)
            assertEquals(1, manager.releases(app.id).size)
        } finally {
            archive.delete()
        }
    }

    @Test
    fun acceptsGitStaticArchiveAndRejectsNonStaticApplications() {
        val gitApp = registry.create(
            name = "Git Static",
            slug = "git-static",
            runtime = HostingRuntime.STATIC,
            sourceType = HostingSourceType.GIT
        )
        val nodeApp = registry.create(
            name = "Node Zip",
            slug = "node-zip",
            runtime = HostingRuntime.NODE,
            sourceType = HostingSourceType.ZIP
        )
        val archive = File(context.cacheDir, "hosting-empty-${UUID.randomUUID()}.zip")
        ZipOutputStream(archive.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry("index.html"))
            zip.write("ok".toByteArray())
            zip.closeEntry()
        }
        try {
            val gitRelease = manager.deploy(gitApp.id, archive)
            assertEquals(gitRelease.id, manager.activeDirectory(gitApp.id)?.name)
            assertTrue(runCatching { manager.deploy(nodeApp.id, archive) }.isFailure)
        } finally {
            archive.delete()
        }
    }
}
