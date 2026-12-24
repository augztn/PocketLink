package io.github.augztn.pocketlink.ssdbridge

import java.io.File
import java.nio.file.Files
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StaticSiteArchiveInstallerTest {
    @Test
    fun installsValidSiteIntoImmutableReleaseDirectory() {
        val root = Files.createTempDirectory("pocketlink-hosting").toFile()
        val archive = zip(root, "index.html" to "<h1>hello</h1>", "assets/app.js" to "console.log(1)")
        val appId = UUID.randomUUID().toString()

        val result = StaticSiteArchiveInstaller(root).install(archive, appId, "release-1")

        assertTrue(File(result.directory, "index.html").isFile)
        assertEquals(2, result.fileCount)
        assertEquals("<h1>hello</h1>".length.toLong() + "console.log(1)".length, result.expandedBytes)
        assertFalse(File(root, "$appId/staging/release-1").exists())
        assertTrue(runCatching {
            StaticSiteArchiveInstaller(root).install(archive, appId, "release-1")
        }.isFailure)
        root.deleteRecursively()
    }

    @Test
    fun rejectsTraversalAbsoluteAndWindowsStylePaths() {
        listOf("../escape.txt", "/absolute.txt", "assets/../../escape.txt", "assets\\escape.txt", "C:/escape.txt")
            .forEachIndexed { index, unsafe ->
                val root = Files.createTempDirectory("pocketlink-hosting-unsafe").toFile()
                val archive = zip(root, "index.html" to "ok", unsafe to "bad")
                assertFalse(
                    "Expected rejection for $unsafe",
                    runCatching {
                        StaticSiteArchiveInstaller(root).install(
                            archive,
                            UUID.randomUUID().toString(),
                            "release-$index"
                        )
                    }.isSuccess
                )
                assertFalse(File(root.parentFile, "escape.txt").exists())
                root.deleteRecursively()
            }
    }

    @Test
    fun rejectsMissingRootIndexAndUnsafeNormalizedPaths() {
        val root = Files.createTempDirectory("pocketlink-hosting-invalid").toFile()
        val missingIndex = zip(root, "public/index.html" to "nested only")
        assertTrue(runCatching {
            StaticSiteArchiveInstaller(root).install(missingIndex, UUID.randomUUID().toString(), "missing-index")
        }.isFailure)

        val unsafe = zip(root, "index.html" to "ok", "./index.html" to "duplicate normalized path")
        assertTrue(runCatching {
            StaticSiteArchiveInstaller(root).install(unsafe, UUID.randomUUID().toString(), "unsafe-path")
        }.isFailure)
        root.deleteRecursively()
    }

    @Test
    fun rejectsInvalidIdentifiersAndOversizedArchive() {
        val root = Files.createTempDirectory("pocketlink-hosting-bounds").toFile()
        val archive = zip(root, "index.html" to "ok")
        val installer = StaticSiteArchiveInstaller(root)
        assertTrue(runCatching { installer.install(archive, "../app", "release") }.isFailure)
        assertTrue(runCatching { installer.install(archive, UUID.randomUUID().toString(), "../release") }.isFailure)

        val oversized = File(root, "oversized.zip")
        oversized.writeBytes(ByteArray((StaticSiteArchiveInstaller.MAX_ARCHIVE_BYTES + 1).toInt()))
        assertTrue(runCatching {
            installer.install(oversized, UUID.randomUUID().toString(), "oversized")
        }.isFailure)
        root.deleteRecursively()
    }

    private fun zip(root: File, vararg entries: Pair<String, String>): File {
        val archive = File(root, "site.zip")
        ZipOutputStream(archive.outputStream()).use { output ->
            entries.forEach { (name, content) ->
                output.putNextEntry(ZipEntry(name))
                output.write(content.toByteArray())
                output.closeEntry()
            }
        }
        return archive
    }
}
