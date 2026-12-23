package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import java.io.File
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import org.junit.Test

class GitHubStaticSiteSourceTest {
    private val source = GitHubStaticSiteSource()
    @Test
    fun acceptsOnlyPublicGitHubRepositoryUrls() {
        assertEquals(
            GitHubStaticSiteSource.Repository("octocat", "hello-world"),
            source.parseRepositoryUrl("https://github.com/octocat/hello-world")
        )
        assertEquals(
            GitHubStaticSiteSource.Repository("octocat", "hello-world"),
            source.parseRepositoryUrl("https://github.com/octocat/hello-world.git/")
        )
        listOf(
            "http://github.com/octocat/repo",
            "https://github.com.evil.example/octocat/repo",
            "https://user:pass@github.com/octocat/repo",
            "https://github.com:8443/octocat/repo",
            "https://github.com/octocat/repo?token=x",
            "https://github.com/octocat/repo#readme",
            "https://github.com/octocat/repo/tree/main",
            "https://example.com/octocat/repo"
        ).forEach { value ->
            assertFalse(value, runCatching { source.parseRepositoryUrl(value) }.isSuccess)
        }
    }

    @Test
    fun branchValidationAllowsNestedBranchesAndRejectsTraversal() {
        assertEquals("feature/site", source.validateBranch(" feature/site "))
        listOf(
            "", "../main", "main/../secret", "main//other", "/main", "main/",
            "x".repeat(129), "main.lock", ".hidden", "feature/.hidden",
            "feature/name.", "feature/name.lock", "feature/name with spaces",
            "feature/name~test", "feature/name^test", "feature/name:test",
            "feature/name?test", "feature/name*test", "feature/name[test"
        )
            .forEach { value ->
                assertFalse(value, runCatching { source.validateBranch(value) }.isSuccess)
            }
    }
    @Test
    fun normalizesSingleRepositoryRootAndPreservesSiteFiles() {
        val directory = Files.createTempDirectory("pocketlink-github-normalize").toFile()
        val sourceZip = File(directory, "source.zip")
        ZipOutputStream(sourceZip.outputStream()).use { zip ->
            zip.putNextEntry(ZipEntry("octocat-site-main/"))
            zip.closeEntry()
            zip.putNextEntry(ZipEntry("octocat-site-main/index.html"))
            zip.write("<h1>site</h1>".toByteArray())
            zip.closeEntry()
            zip.putNextEntry(ZipEntry("octocat-site-main/assets/app.js"))
            zip.write("console.log('ok')".toByteArray())
            zip.closeEntry()
        }
        val normalized = File(directory, "normalized.zip")

        source.normalizeArchive(sourceZip, normalized)

        ZipFile(normalized).use { zip ->
            assertTrue(zip.getEntry("index.html") != null)
            assertTrue(zip.getEntry("assets/app.js") != null)
            assertFalse(zip.getEntry("octocat-site-main/index.html") != null)
        }
        directory.deleteRecursively()
    }

    @Test
    fun rejectsFileDirectoryConflictsAndMultipleRepositoryRoots() {
        val cases = listOf(
            listOf("repo/index.html" to "ok", "repo/assets" to "file", "repo/assets/app.js" to "child"),
            listOf("repo/index.html" to "ok", "repo/assets/app.js" to "child", "repo/assets" to "file"),
            listOf("repo/index.html" to "ok", "other/app.js" to "unexpected root")
        )
        cases.forEach { entries ->
            val directory = Files.createTempDirectory("pocketlink-github-conflict").toFile()
            val sourceZip = File(directory, "source.zip")
            ZipOutputStream(sourceZip.outputStream()).use { zip ->
                entries.forEach { (name, content) ->
                    zip.putNextEntry(ZipEntry(name))
                    zip.write(content.toByteArray())
                    zip.closeEntry()
                }
            }
            val normalized = File(directory, "normalized.zip")
            assertTrue(
                "Expected rejection for entries: ${entries.map { it.first }}",
                runCatching { source.normalizeArchive(sourceZip, normalized) }.isFailure
            )
            directory.deleteRecursively()
        }
    }

    @Test
    fun rejectsTraversalAndBackslashPathsDuringNormalization() {
        listOf("repo/../escape.txt", "repo/assets\\\\escape.js", "repo//empty.js").forEach { unsafe ->
            val directory = Files.createTempDirectory("pocketlink-github-unsafe").toFile()
            val sourceZip = File(directory, "source.zip")
            ZipOutputStream(sourceZip.outputStream()).use { zip ->
                zip.putNextEntry(ZipEntry("repo/index.html"))
                zip.write("ok".toByteArray())
                zip.closeEntry()
                zip.putNextEntry(ZipEntry(unsafe))
                zip.write("bad".toByteArray())
                zip.closeEntry()
            }
            assertTrue(
                "Expected rejection for $unsafe",
                runCatching {
                    source.normalizeArchive(sourceZip, File(directory, "normalized.zip"))
                }.isFailure
            )
            directory.deleteRecursively()
        }
    }

}
