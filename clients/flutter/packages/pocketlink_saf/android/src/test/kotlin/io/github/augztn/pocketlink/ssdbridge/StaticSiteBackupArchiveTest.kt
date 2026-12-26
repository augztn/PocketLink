package io.github.augztn.pocketlink.ssdbridge

import java.io.File
import java.util.zip.ZipFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertThrows
import org.junit.Test

class StaticSiteBackupArchiveTest {
    @Test
    fun createsPortableArchiveWithRelativePathsAndExactAccounting() {
        val root = kotlin.io.path.createTempDirectory("pocketlink-backup-").toFile()
        try {
            val release = File(root, "release")
            assertTrue(File(release, "assets").mkdirs())
            File(release, "index.html").writeText("<h1>PocketLink</h1>")
            File(release, "assets/app.js").writeText("console.log('ok')")
            val destination = File(root, "backup.zip")

            val result = StaticSiteBackupArchive.create(release, destination)

            assertTrue(destination.isFile)
            assertEquals(2, result.fileCount)
            assertEquals(
                File(release, "index.html").length() + File(release, "assets/app.js").length(),
                result.expandedBytes
            )
            ZipFile(destination).use { zip ->
                assertEquals("<h1>PocketLink</h1>", zip.getInputStream(zip.getEntry("index.html")).bufferedReader().readText())
                assertEquals("console.log('ok')", zip.getInputStream(zip.getEntry("assets/app.js")).bufferedReader().readText())
                assertEquals(null, zip.getEntry("../index.html"))
            }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun generatedBackupCanBeRestoredByTheProductionArchiveInstaller() {
        val root = kotlin.io.path.createTempDirectory("pocketlink-backup-").toFile()
        try {
            val release = File(root, "release")
            assertTrue(release.mkdirs())
            File(release, "index.html").writeText("A".repeat(96 * 1024))
            val backup = File(root, "backup.zip")
            val appId = "123e4567-e89b-12d3-a456-426614174001"
            val releaseId = "123e4567-e89b-12d3-a456-426614174002"

            val result = StaticSiteBackupArchive.create(release, backup)
            val restored = StaticSiteArchiveInstaller(File(root, "hosting"))
                .install(backup, appId, releaseId)

            assertEquals(1, result.fileCount)
            assertEquals("A".repeat(96 * 1024), File(restored.directory, "index.html").readText())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun rejectsMissingIndexAndRemovesPartialArchive() {
        val root = kotlin.io.path.createTempDirectory("pocketlink-backup-").toFile()
        try {
            val release = File(root, "release")
            assertTrue(release.mkdirs())
            File(release, "readme.txt").writeText("not a site")
            val destination = File(root, "backup.zip")

            assertThrows(IllegalArgumentException::class.java) {
                StaticSiteBackupArchive.create(release, destination)
            }
            assertFalse(destination.exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun rejectsPathsThatTheRestoreInstallerCannotRepresent() {
        val root = kotlin.io.path.createTempDirectory("pocketlink-backup-").toFile()
        try {
            val release = File(root, "release")
            assertTrue(release.mkdirs())
            File(release, "index.html").writeText("index")
            File(release, "bad\\\\name.txt").writeText("not portable")
            val destination = File(root, "backup.zip")

            assertThrows(IllegalArgumentException::class.java) {
                StaticSiteBackupArchive.create(release, destination)
            }
            assertFalse(destination.exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun rejectsSymbolicLinksAndRemovesPartialArchive() {
        val root = kotlin.io.path.createTempDirectory("pocketlink-backup-").toFile()
        try {
            val release = File(root, "release")
            assertTrue(release.mkdirs())
            File(release, "index.html").writeText("index")
            val outside = File(root, "outside.txt")
            outside.writeText("outside")
            java.nio.file.Files.createSymbolicLink(
                File(release, "leak.txt").toPath(),
                outside.toPath()
            )
            val destination = File(root, "backup.zip")

            assertThrows(IllegalArgumentException::class.java) {
                StaticSiteBackupArchive.create(release, destination)
            }
            assertFalse(destination.exists())
        } finally {
            root.deleteRecursively()
        }
    }
}
