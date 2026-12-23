package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HostingModelsTest {
    @Test
    fun runtimeNamesAreCaseInsensitiveAndRejectUnknownValues() {
        assertEquals(HostingRuntime.NODE, HostingRuntime.fromWire(" Node "))
        assertEquals(HostingRuntime.STATIC, HostingRuntime.fromWire("STATIC"))
        assertEquals(null, HostingRuntime.fromWire("ruby"))
    }

    @Test
    fun slugValidationNormalizesAndRejectsReservedOrUnsafeNames() {
        assertEquals("my-app-2", HostingValidation.slug(" My-App-2 "))
        listOf("", "../app", "-app", "app-", "app_name", "api").forEach { value ->
            try {
                HostingValidation.slug(value)
                throw AssertionError("Expected invalid slug: $value")
            } catch (_: IllegalArgumentException) {
                // Expected.
            }
        }
    }

    @Test
    fun environmentValidationEnforcesNamesAndAggregateLimits() {
        assertEquals(
            mapOf("PORT" to "8080", "APP_MODE" to "production"),
            HostingValidation.environment(mapOf("PORT" to "8080", "APP_MODE" to "production"))
        )
        assertFalse(runCatching {
            HostingValidation.environment(mapOf("LD-PRELOAD" to "bad"))
        }.isSuccess)
        assertFalse(runCatching {
            HostingValidation.environment(mapOf("A" to "x".repeat(HostingValidation.MAX_ENVIRONMENT_VALUE_CHARS + 1)))
        }.isSuccess)
        assertFalse(runCatching {
            HostingValidation.environment((0..HostingValidation.MAX_ENVIRONMENT_ENTRIES).associate { "KEY_$it" to "v" })
        }.isSuccess)
    }

    @Test
    fun resourcePolicyRejectsUnboundedOrTinyLimits() {
        assertTrue(runCatching { HostingResourcePolicy.DEFAULT }.isSuccess)
        assertFalse(runCatching {
            HostingResourcePolicy(1, HostingResourcePolicy.MIN_WORKSPACE_BYTES, 600)
        }.isSuccess)
        assertFalse(runCatching {
            HostingResourcePolicy(256L * 1024 * 1024, Long.MAX_VALUE, 600)
        }.isSuccess)
        assertFalse(runCatching {
            HostingResourcePolicy(256L * 1024 * 1024, 512L * 1024 * 1024, Int.MAX_VALUE)
        }.isSuccess)
    }

    @Test
    fun workspaceSearchFindsNamesAndBoundsTraversal() {
        val root = java.nio.file.Files.createTempDirectory("pocketlink-hosting-search").toFile()
        try {
            val nested = java.io.File(root, "src/main")
            assertTrue(nested.mkdirs())
            java.io.File(root, "README.md").writeText("docs")
            java.io.File(nested, "Server.kt").writeText("class Server")
            val matches = HostingWorkspaceSearch.find(root, "server")
            assertTrue(matches.contains("Server.kt"))
            assertFalse(matches.contains("README.md"))
            assertEquals("(no matches)", HostingWorkspaceSearch.find(root, "missing"))
            repeat(105) { index ->
                java.io.File(root, "match-$index.txt").writeText("x")
            }
            val bounded = HostingWorkspaceSearch.find(root, "match-")
            assertEquals(101, bounded.lineSequence().count())
            assertTrue(bounded.contains("search limit reached"))
            assertFalse(runCatching { HostingWorkspaceSearch.find(root, "../") }.isSuccess)
            assertFalse(runCatching { HostingWorkspaceSearch.find(root, "x".repeat(129)) }.isSuccess)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun workspaceConsoleHeadAndTailAreBoundedToTwentyLines() {
        val content = (1..25).joinToString("\n") { "line-$it" }
        assertEquals((1..20).joinToString("\n") { "line-$it" }, HostingWorkspaceConsoleOutput.head(content))
        assertEquals((6..25).joinToString("\n") { "line-$it" }, HostingWorkspaceConsoleOutput.tail(content))
        assertEquals("single", HostingWorkspaceConsoleOutput.head("single"))
        assertEquals("single", HostingWorkspaceConsoleOutput.tail("single"))
    }

    @Test
    fun workspaceConsoleRejectsAbsoluteAndTraversalPaths() {
        assertEquals("src/main.kt", HostingWorkspacePathPolicy.normalizeRelativePath("src\\main.kt"))
        assertEquals(".", HostingWorkspacePathPolicy.normalizeRelativePath("."))
        listOf("../secret", "src/../../secret", "/etc/passwd", "C:\\Windows", "\\\\server\\share").forEach { path ->
            assertFalse("Expected path to be rejected: $path", runCatching {
                HostingWorkspacePathPolicy.normalizeRelativePath(path)
            }.isSuccess)
        }
        assertFalse(runCatching {
            HostingWorkspacePathPolicy.normalizeRelativePath("x".repeat(241))
        }.isSuccess)
        assertFalse(runCatching {
            HostingWorkspacePathPolicy.normalizeRelativePath("bad\u0000name")
        }.isSuccess)
    }

    @Test
    fun applicationLifecycleRejectsUnsafeTransitions() {
        assertTrue(HostingAppState.DRAFT.canTransitionTo(HostingAppState.QUEUED))
        assertTrue(HostingAppState.HEALTH_CHECK.canTransitionTo(HostingAppState.HEALTHY))
        assertTrue(HostingAppState.HEALTHY.canTransitionTo(HostingAppState.STOPPING))
        assertFalse(HostingAppState.DRAFT.canTransitionTo(HostingAppState.HEALTHY))
        assertFalse(HostingAppState.DELETED.canTransitionTo(HostingAppState.STARTING))
    }
}
