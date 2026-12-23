package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
        listOf("", "../main", "main/../secret", "main//other", "/main", "main/", "x".repeat(129), "main.lock")
            .forEach { value ->
                assertFalse(value, runCatching { source.validateBranch(value) }.isSuccess)
            }
    }
}
