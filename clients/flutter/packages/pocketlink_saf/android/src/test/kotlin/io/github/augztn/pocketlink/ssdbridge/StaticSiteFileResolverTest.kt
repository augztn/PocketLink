package io.github.augztn.pocketlink.ssdbridge

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StaticSiteFileResolverTest {
    @Test
    fun resolvesRootAndNestedAssetsWithoutLeavingRelease() {
        val root = Files.createTempDirectory("hosting-static-release").toFile()
        File(root, "index.html").writeText("home")
        File(root, "assets").mkdir()
        File(root, "assets/app.js").writeText("app")
        val resolver = StaticSiteFileResolver()

        assertEquals("home", resolver.resolve(root, "/")?.readText())
        assertEquals("app", resolver.resolve(root, "/assets/app.js")?.readText())
        assertNull(resolver.resolve(root, "/missing.js"))
        root.deleteRecursively()
    }

    @Test
    fun rejectsTraversalBackslashesAndMalformedPaths() {
        val root = Files.createTempDirectory("hosting-static-paths").toFile()
        File(root, "index.html").writeText("home")
        File(root, "double").writeText("must not be reached")
        val resolver = StaticSiteFileResolver()

        listOf("../secret", "/%2e%2e/secret", "/a/../secret", "/assets\\secret", "//double").forEach {
            assertNull("Expected rejection for $it", resolver.resolve(root, it))
        }
        assertNull(resolver.resolve(root, "x".repeat(StaticSiteFileResolver.MAX_REQUEST_PATH_CHARS + 1)))
        root.deleteRecursively()
    }

    @Test
    fun rejectsSymlinksThatEscapeReleaseDirectory() {
        val parent = Files.createTempDirectory("hosting-static-symlink").toFile()
        val root = File(parent, "release").apply { mkdir() }
        val outside = File(parent, "secret.txt").apply { writeText("secret") }
        val link = File(root, "secret.txt")
        val created = runCatching {
            Files.createSymbolicLink(link.toPath(), outside.toPath())
        }.isSuccess
        if (created) {
            assertNull(StaticSiteFileResolver().resolve(root, "/secret.txt"))
        }
        assertFalse(StaticSiteFileResolver().resolve(root, "/secret.txt") == outside)
        parent.deleteRecursively()
    }

    @Test
    fun mapsCommonWebAssetsAndDefaultsToBinary() {
        val resolver = StaticSiteFileResolver()
        assertEquals("text/html; charset=utf-8", resolver.mimeType(File("index.html")))
        assertEquals("text/javascript; charset=utf-8", resolver.mimeType(File("app.mjs")))
        assertEquals("application/octet-stream", resolver.mimeType(File("payload.unknown")))
    }
}
