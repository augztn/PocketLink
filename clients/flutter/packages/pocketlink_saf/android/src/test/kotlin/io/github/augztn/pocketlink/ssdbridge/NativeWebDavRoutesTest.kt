package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.lang.reflect.Proxy
import java.nio.file.Files

class NativeWebDavRoutesTest {
    @Test
    fun disabledWebDavDoesNotExposeFiles() {
        val root = Files.createTempDirectory("pocketlink-webdav").toFile()
        try {
            File(root, "private.txt").writeText("secret")
            val routes = routes(root, enabled = false)

            val response = routes.serve(session("/dav/private.txt", NanoHTTPD.Method.GET))

            assertEquals(404, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun propfindListsDirectoryAndEscapesXmlNames() {
        val root = Files.createTempDirectory("pocketlink-webdav").toFile()
        try {
            File(root, "A&B.txt").writeText("hello")
            val routes = routes(root, enabled = true)

            val response = routes.serve(
                session("/dav/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            ) ?: error("WebDAV route did not handle PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(body.contains("A&amp;B.txt"))
            assertTrue(body.contains("<D:collection/>"))
            assertTrue(Regex("""<D:getetag>W/"[0-9a-f]+-[0-9a-f]+"</D:getetag>""").containsMatchIn(body))
            assertFalse(body.contains("hello"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun collectionPathAcceptsOneTrailingSlashButRejectsDuplicateSeparators() {
        val root = Files.createTempDirectory("pocketlink-webdav-collection").toFile()
        try {
            val music = File(root, "Music").apply { check(mkdirs()) }
            File(music, "track.flac").writeText("audio")
            val routes = routes(root, enabled = true)

            val response = routes.serve(
                session("/dav/Music/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            ) ?: error("WebDAV route did not handle collection PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(body.contains("/dav/Music/"))
            assertTrue(body.contains("track.flac"))
            assertEquals(
                400,
                routes.serve(
                    session("/dav/Music//", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
                )?.status?.requestStatus
            )
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun readMethodsAreForbiddenWhenReadPermissionIsDisabled() {
        val root = Files.createTempDirectory("pocketlink-webdav-read-disabled").toFile()
        try {
            File(root, "private.txt").writeText("secret")
            val routes = routes(root, enabled = true, readEnabled = false)
            assertEquals(403, routes.serve(session("/dav/private.txt", NanoHTTPD.Method.GET))?.status?.requestStatus)
            assertEquals(403, routes.serve(session("/dav/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1")))?.status?.requestStatus)
            assertEquals(200, routes.serve(session("/dav/", NanoHTTPD.Method.OPTIONS))?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun matchingIfNoneMatchReturnsNotModifiedWithoutStreamingFile() {
        val root = Files.createTempDirectory("pocketlink-webdav-etag").toFile()
        try {
            val file = File(root, "track.flac").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val tag = webDavEntityTag(file.length(), file.lastModified())
            val routes = routes(root, enabled = true)
            val response = routes.serve(
                session("/dav/track.flac", NanoHTTPD.Method.GET, mapOf("if-none-match" to tag))
            ) ?: error("WebDAV route did not handle conditional GET")
            assertEquals(304, response.status.requestStatus)
            assertEquals(0, response.data.readBytes().size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun matchingIfModifiedSinceReturnsNotModified() {
        val root = Files.createTempDirectory("pocketlink-webdav-modified-since").toFile()
        try {
            val file = File(root, "track.flac").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val routes = routes(root, enabled = true)
            val response = routes.serve(
                session(
                    "/dav/track.flac",
                    NanoHTTPD.Method.GET,
                    mapOf("if-modified-since" to webDavHttpDate(file.lastModified() + 5_000L))
                )
            ) ?: error("WebDAV route did not handle conditional GET")
            assertEquals(304, response.status.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun ifNoneMatchTakesPrecedenceOverIfModifiedSince() {
        val root = Files.createTempDirectory("pocketlink-webdav-validator").toFile()
        try {
            File(root, "track.flac").writeBytes(byteArrayOf(1, 2, 3, 4))
            val routes = routes(root, enabled = true)
            val response = routes.serve(
                session(
                    "/dav/track.flac",
                    NanoHTTPD.Method.GET,
                    mapOf(
                        "if-none-match" to "W/\"stale\"",
                        "if-modified-since" to "Wed, 21 Oct 2099 07:28:00 GMT"
                    )
                )
            ) ?: error("WebDAV route did not handle conditional GET")
            assertEquals(200, response.status.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun writeMethodsReturnMethodNotAllowedWhenWritePermissionIsDisabled() {
        val root = Files.createTempDirectory("pocketlink-webdav").toFile()
        try {
            val routes = routes(root, enabled = true)
            val response = routes.serve(session("/dav/new.txt", NanoHTTPD.Method.PUT))

            assertEquals(405, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun getStreamsOriginalFileContents() {
        val root = Files.createTempDirectory("pocketlink-webdav").toFile()
        try {
            File(root, "track.flac").writeBytes(byteArrayOf(0, 1, 2, 3, 4))
            val routes = routes(root, enabled = true)
            val response = routes.serve(session("/dav/track.flac", NanoHTTPD.Method.GET))
                ?: error("WebDAV route did not handle GET")

            assertEquals(200, response.status.requestStatus)
            assertTrue(response.data.readBytes().contentEquals(byteArrayOf(0, 1, 2, 3, 4)))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun encodedFileNamesResolveForPlaybackWithoutChangingLiteralPlus() {
        val root = Files.createTempDirectory("pocketlink-webdav-encoded").toFile()
        try {
            val name = "Artist + Live #1 & More.flac"
            File(root, name).writeText("audio bytes")
            val routes = routes(root, enabled = true)
            val response = routes.serve(
                session("/dav/Artist%20%2B%20Live%20%231%20%26%20More.flac", NanoHTTPD.Method.GET)
            ) ?: error("WebDAV route did not handle encoded GET")

            assertEquals(200, response.status.requestStatus)
            assertEquals("audio bytes", response.data.bufferedReader().use { it.readText() })
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun encodedPathSeparatorsAndTraversalRemainRejected() {
        val root = Files.createTempDirectory("pocketlink-webdav-encoded-traversal").toFile()
        try {
            val routes = routes(root, enabled = true)
            assertEquals(
                400,
                routes.serve(session("/dav/%2e%2e/outside.txt", NanoHTTPD.Method.GET))?.status?.requestStatus
            )
            assertEquals(
                400,
                routes.serve(session("/dav/sub%2Foutside.txt", NanoHTTPD.Method.GET))?.status?.requestStatus
            )
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun directoryListingStopsAtTheConfiguredEntryLimit() {
        val root = Files.createTempDirectory("pocketlink-webdav-large").toFile()
        try {
            repeat(2_001) { index ->
                check(File(root, "entry-$index.txt").createNewFile())
            }
            val routes = routes(root, enabled = true)

            val response = routes.serve(
                session("/dav/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            )

            assertEquals(413, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun parentTraversalIsRejected() {
        val root = Files.createTempDirectory("pocketlink-webdav").toFile()
        try {
            val routes = routes(root, enabled = true)
            val response = routes.serve(session("/dav/../outside.txt", NanoHTTPD.Method.GET))

            assertEquals(400, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun depthZeroReturnsOnlyTheRequestedResource() {
        val root = Files.createTempDirectory("pocketlink-webdav-depth-zero").toFile()
        try {
            File(root, "child.txt").writeText("child")
            val routes = routes(root, enabled = true)
            val response = routes.serve(
                session("/dav/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "0"))
            ) ?: error("WebDAV route did not handle Depth 0 PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(body.contains("<D:href>/dav/</D:href>"))
            assertFalse(body.contains("child.txt"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun missingDepthIsRejectedAsFiniteDepthPolicyRequires() {
        val root = Files.createTempDirectory("pocketlink-webdav-missing-depth").toFile()
        try {
            val routes = routes(root, enabled = true)
            val response = routes.serve(session("/dav/", NanoHTTPD.Method.PROPFIND))
            assertEquals(403, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun depthInfinityIsRejected() {
        val root = Files.createTempDirectory("pocketlink-webdav").toFile()
        try {
            val routes = routes(root, enabled = true)
            val response = routes.serve(
                session("/dav/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "infinity"))
            )

            assertEquals(403, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun writeMethodsReturnMethodNotAllowedByDefault() {
        val root = Files.createTempDirectory("pocketlink-webdav-write-default").toFile()
        try {
            val routes = routes(root, enabled = true)
            assertEquals(405, routes.serve(session("/dav/new.txt", NanoHTTPD.Method.PUT))?.status?.requestStatus)
            assertEquals(405, routes.serve(session("/dav/new.txt", NanoHTTPD.Method.DELETE))?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun mkcolCreatesOnlyMissingCollectionsWhenWriteEnabled() {
        val root = Files.createTempDirectory("pocketlink-webdav-mkcol").toFile()
        try {
            val routes = routes(root, enabled = true, writeEnabled = true)
            val request = extensionMethodSession("/dav/Uploads/", "MKCOL")
            val response = routes.serve(request) ?: error("MKCOL was not handled")
            assertEquals(201, response.status.requestStatus)
            assertTrue(File(root, "Uploads").isDirectory)
            assertEquals(405, routes.serve(extensionMethodSession("/dav/Uploads/", "MKCOL"))?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun moveRenamesFilesWithinTheSameRootAndHonorsOverwriteFalse() {
        val root = Files.createTempDirectory("pocketlink-webdav-move").toFile()
        try {
            File(root, "before.flac").writeText("audio")
            val routes = routes(root, enabled = true, writeEnabled = true)
            val renamed = routes.serve(session(
                "/dav/before.flac",
                NanoHTTPD.Method.MOVE,
                mapOf("destination" to "/dav/after.flac")
            )) ?: error("MOVE was not handled")
            assertEquals(201, renamed.status.requestStatus)
            assertFalse(File(root, "before.flac").exists())
            assertEquals("audio", File(root, "after.flac").readText())

            File(root, "existing.flac").writeText("keep")
            val conflict = routes.serve(session(
                "/dav/after.flac",
                NanoHTTPD.Method.MOVE,
                mapOf("destination" to "/dav/existing.flac", "overwrite" to "F")
            )) ?: error("MOVE overwrite guard was not handled")
            assertEquals(412, conflict.status.requestStatus)
            assertEquals("audio", File(root, "after.flac").readText())
            assertEquals("keep", File(root, "existing.flac").readText())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun moveRejectsIdenticalSourceAndDestination() {
        val root = Files.createTempDirectory("pocketlink-webdav-move-identical").toFile()
        try {
            File(root, "track.flac").writeText("audio")
            val routes = routes(root, enabled = true, writeEnabled = true)
            val response = routes.serve(session(
                "/dav/track.flac",
                NanoHTTPD.Method.MOVE,
                mapOf("destination" to "/dav/track.flac")
            )) ?: error("MOVE was not handled")
            assertEquals(409, response.status.requestStatus)
            assertEquals("audio", File(root, "track.flac").readText())
        } finally {
            root.deleteRecursively()
        }
    }
    @Test
    fun moveRejectsExternalDestinationAndCollectionSelfNesting() {
        val root = Files.createTempDirectory("pocketlink-webdav-move-guard").toFile()
        try {
            val folder = File(root, "Folder").apply { check(mkdir()) }
            File(folder, "track.txt").writeText("audio")
            val routes = routes(root, enabled = true, writeEnabled = true)
            val external = routes.serve(session(
                "/dav/Folder/track.txt",
                NanoHTTPD.Method.MOVE,
                mapOf("destination" to "http://attacker.example/dav/stolen.txt", "host" to "127.0.0.1:8000")
            ))
            assertEquals(403, external?.status?.requestStatus)
            val nested = routes.serve(session(
                "/dav/Folder/",
                NanoHTTPD.Method.MOVE,
                mapOf("destination" to "/dav/Folder/Child/")
            ))
            assertEquals(409, nested?.status?.requestStatus)
            assertTrue(File(folder, "track.txt").exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun deleteRemovesFilesAndEmptyCollectionsButProtectsRootAndNonEmptyCollections() {
        val root = Files.createTempDirectory("pocketlink-webdav-delete").toFile()
        try {
            val folder = File(root, "Uploads").apply { check(mkdir()) }
            File(folder, "keep.txt").writeText("keep")
            File(root, "remove.txt").writeText("remove")
            val routes = routes(root, enabled = true, writeEnabled = true)
            assertEquals(403, routes.serve(session("/dav/", NanoHTTPD.Method.DELETE))?.status?.requestStatus)
            assertEquals(409, routes.serve(session("/dav/Uploads/", NanoHTTPD.Method.DELETE))?.status?.requestStatus)
            assertEquals(204, routes.serve(session("/dav/remove.txt", NanoHTTPD.Method.DELETE))?.status?.requestStatus)
            File(folder, "keep.txt").delete()
            assertEquals(204, routes.serve(session("/dav/Uploads/", NanoHTTPD.Method.DELETE))?.status?.requestStatus)
            assertFalse(File(root, "remove.txt").exists())
            assertFalse(folder.exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun putCreatesAndAtomicallyReplacesFilesWhenWriteEnabled() {
        val root = Files.createTempDirectory("pocketlink-webdav-put").toFile()
        try {
            val routes = routes(root, enabled = true, writeEnabled = true)
            val created = routes.serve(session("/dav/track.flac", NanoHTTPD.Method.PUT,
                mapOf("content-length" to "5"), byteArrayOf(1, 2, 3, 4, 5))) ?: error("PUT was not handled")
            assertEquals(204, created.status.requestStatus)
            assertTrue(File(root, "track.flac").readBytes().contentEquals(byteArrayOf(1, 2, 3, 4, 5)))
            val replaced = routes.serve(session("/dav/track.flac", NanoHTTPD.Method.PUT,
                mapOf("content-length" to "2"), byteArrayOf(8, 9))) ?: error("PUT replacement was not handled")
            assertEquals(204, replaced.status.requestStatus)
            assertTrue(File(root, "track.flac").readBytes().contentEquals(byteArrayOf(8, 9)))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun putRejectsOversizedAndMismatchedBodiesWithoutChangingExistingFile() {
        val root = Files.createTempDirectory("pocketlink-webdav-put-limit").toFile()
        try {
            val file = File(root, "track.flac").apply { writeText("original") }
            val routes = routes(root, enabled = true, writeEnabled = true)
            val tooLarge = routes.serve(session("/dav/track.flac", NanoHTTPD.Method.PUT,
                mapOf("content-length" to "134217729"), byteArrayOf()))
            assertEquals(413, tooLarge?.status?.requestStatus)
            val shortBody = routes.serve(session("/dav/track.flac", NanoHTTPD.Method.PUT,
                mapOf("content-length" to "20"), byteArrayOf(1, 2)))
            assertEquals(400, shortBody?.status?.requestStatus)
            assertEquals("original", file.readText())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun safVolumeWebDavRejectsEveryWriteMethodWithoutResolvingStorage() {
        var resolveCalls = 0
        val routes = NativeWebDavVolumeRoutes(
            isEnabled = { true },
            isReadEnabled = { true },
            resolveRoot = { resolveCalls += 1; null },
            fileResponse = { _, _, _ -> error("Read response must not be invoked for writes") },
            mimeFor = { "application/octet-stream" }
        )

        for (method in listOf("PUT", "MKCOL", "DELETE", "MOVE", "COPY")) {
            val response = routes.serve(
                session("/dav-volumes/usb1/file.txt", NanoHTTPD.Method.valueOf(method))
            )
            assertEquals("$method must remain read-only for SAF volumes", 405, response?.status?.requestStatus)
        }
        assertEquals("Rejected write methods must not resolve or touch a SAF document", 0, resolveCalls)
    }

    @Test
    fun safVolumeWebDavOptionsRemainsAvailableWhenReadAccessIsDisabled() {
        val routes = NativeWebDavVolumeRoutes(
            isEnabled = { true },
            isReadEnabled = { false },
            resolveRoot = { error("OPTIONS must not resolve a volume") },
            fileResponse = { _, _, _ -> error("OPTIONS must not stream a file") },
            mimeFor = { "application/octet-stream" }
        )

        assertEquals(
            200,
            routes.serve(session("/dav-volumes/usb1/", NanoHTTPD.Method.OPTIONS))?.status?.requestStatus
        )
    }

    @Test
    fun safVolumeWebDavRejectsEncodedTraversalBeforeResolvingVolume() {
        var resolveCalls = 0
        val routes = NativeWebDavVolumeRoutes(
            isEnabled = { true },
            resolveRoot = { resolveCalls += 1; null },
            fileResponse = { _, _, _ -> error("Invalid paths must not stream") },
            mimeFor = { "application/octet-stream" }
        )

        assertEquals(
            400,
            routes.serve(session("/dav-volumes/usb1/%2e%2e/private.txt", NanoHTTPD.Method.GET))?.status?.requestStatus
        )
        assertEquals(0, resolveCalls)
    }

    private fun routes(root: File, enabled: Boolean, readEnabled: Boolean = true, writeEnabled: Boolean = false): NativeWebDavRoutes {
        val canonicalRoot = root.canonicalFile
        return NativeWebDavRoutes(
            isEnabled = { enabled },
            isReadEnabled = { readEnabled },
            isWriteEnabled = { writeEnabled },
            resolveInternal = { relative ->
                if (relative.isBlank()) canonicalRoot
                else {
                    val target = File(canonicalRoot, relative).canonicalFile
                    target.takeIf {
                        it.path.startsWith(canonicalRoot.path + File.separator)
                    }
                }
            },
            internalRoot = { canonicalRoot },
            fileResponse = { file, _ ->
                NanoHTTPD.newFixedLengthResponse(
                    NanoHTTPD.Response.Status.OK,
                    "application/octet-stream",
                    file.readText()
                )
            },
            mimeFor = { "application/octet-stream" }
        )
    }

    private fun extensionMethodSession(uri: String, methodName: String): NanoHTTPD.IHTTPSession =
        session(uri, NanoHTTPD.Method.valueOf(methodName))

    private fun session(
        uri: String,
        httpMethod: NanoHTTPD.Method,
        headers: Map<String, String> = emptyMap(),
        body: ByteArray = byteArrayOf()
    ): NanoHTTPD.IHTTPSession =
        Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java)
        ) { _, method, _ ->
            when (method.name) {
                "getUri" -> uri
                "getMethod" -> httpMethod
                "getHeaders" -> headers
                "getInputStream" -> java.io.ByteArrayInputStream(body)
                "getRemoteIpAddress" -> "127.0.0.1"
                "toString" -> "WebDavTestSession($uri)"
                else -> null
            }
        } as NanoHTTPD.IHTTPSession
}
