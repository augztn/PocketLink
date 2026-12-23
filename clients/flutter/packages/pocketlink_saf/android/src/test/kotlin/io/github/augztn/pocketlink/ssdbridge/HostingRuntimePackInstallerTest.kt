package io.github.augztn.pocketlink.ssdbridge

import java.io.File
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class HostingRuntimePackInstallerTest {
    @Test
    fun stagesChecksumPinnedPackWithoutGrantingExecutionPermission() {
        val root = kotlin.io.path.createTempDirectory("hosting-runtime-").toFile()
        val archive = File(root, "go-pack.zip")
        try {
            writeArchive(archive, "bin/go", "verified-runtime")
            val spec = spec(archive)
            val installed = HostingRuntimePackInstaller(File(root, "packs"))
                .install(archive, spec, "arm64-v8a")

            assertEquals("go", installed.runtime.wireValue)
            assertEquals("1.24.1", installed.version)
            assertEquals("arm64-v8a", installed.abi)
            assertTrue(installed.entrypoint.isFile)
            assertFalse(installed.entrypoint.canExecute())
            assertEquals("verified-runtime", installed.entrypoint.readText())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun rejectsChecksumMismatchAndAbiMismatchBeforeExtraction() {
        val root = kotlin.io.path.createTempDirectory("hosting-runtime-").toFile()
        val archive = File(root, "go-pack.zip")
        try {
            writeArchive(archive, "bin/go", "verified-runtime")
            val installer = HostingRuntimePackInstaller(File(root, "packs"))
            val wrongDigest = spec(archive).copy(sha256 = "0".repeat(64))
            assertThrows(IllegalArgumentException::class.java) {
                installer.install(archive, wrongDigest, "arm64-v8a")
            }
            assertThrows(IllegalArgumentException::class.java) {
                installer.install(archive, spec(archive), "x86_64")
            }
            assertFalse(File(root, "packs").exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun rejectsTraversalAndCleansStagingDirectory() {
        val root = kotlin.io.path.createTempDirectory("hosting-runtime-").toFile()
        val archive = File(root, "unsafe.zip")
        try {
            ZipOutputStream(archive.outputStream()).use { zip ->
                zip.putNextEntry(ZipEntry("../escape"))
                zip.write("bad".toByteArray())
                zip.closeEntry()
                zip.putNextEntry(ZipEntry("bin/go"))
                zip.write("verified-runtime".toByteArray())
                zip.closeEntry()
            }
            val spec = spec(archive)
            val packs = File(root, "packs")
            assertThrows(IllegalArgumentException::class.java) {
                HostingRuntimePackInstaller(packs).install(archive, spec, "arm64-v8a")
            }
            assertTrue(packs.listFiles().orEmpty().isEmpty())
            assertFalse(File(root, "escape").exists())
        } finally {
            root.deleteRecursively()
        }
    }

    private fun spec(archive: File) = HostingRuntimePackInstaller.PackSpec(
        id = "go-1.24.1-arm64-v8a",
        runtime = HostingRuntime.GO,
        version = "1.24.1",
        abi = "arm64-v8a",
        sha256 = archive.sha256(),
        maxArchiveBytes = 8L * 1024 * 1024,
        maxExpandedBytes = 16L * 1024 * 1024,
        entrypoint = "bin/go"
    )

    private fun writeArchive(file: File, name: String, value: String) {
        ZipOutputStream(file.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry(name))
            zip.write(value.toByteArray())
            zip.closeEntry()
        }
    }

    private fun File.sha256(): String {
        val digest = MessageDigest.getInstance("SHA-256")
        inputStream().buffered().use { input ->
            val buffer = ByteArray(8192)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }
}
