package io.github.augztn.pocketlink.ssdbridge

import androidx.documentfile.provider.DocumentFile
import fi.iki.elonen.NanoHTTPD
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.io.File
import java.lang.reflect.Proxy
import java.nio.file.Files

@RunWith(AndroidJUnit4::class)
class NativeWebDavVolumeRoutesRegressionTest {
    @Test
    fun depthZeroReturnsOnlyTargetAndDepthInfinityIsRejected() {
        val root = Files.createTempDirectory("pocketlink-webdav-depth").toFile()
        try {
            File(root, "visible.txt").writeText("payload")
            val routes = routes(root)
            val depthZero = routes.serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "0"))
            ) ?: error("SAF WebDAV route did not handle Depth 0")
            val depthZeroBody = depthZero.data.bufferedReader().use { it.readText() }
            assertEquals(207, depthZero.status.requestStatus)
            assertTrue(depthZeroBody.contains("usb1/"))
            assertTrue(!depthZeroBody.contains("visible.txt"))

            val infinity = routes.serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "infinity"))
            )
            assertEquals(403, infinity?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun disabledUnknownAndRevokedVolumesFailClosed() {
        val root = Files.createTempDirectory("pocketlink-webdav-volume").toFile()
        try {
            assertEquals(
                404,
                routes(root, enabled = false).serve(
                    session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "0"))
                )?.status?.requestStatus
            )
            assertEquals(
                400,
                routes(root).serve(
                    session("/dav-volumes/not-a-volume/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "0"))
                )?.status?.requestStatus
            )
            assertEquals(
                404,
                routes(root, available = false).serve(
                    session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "0"))
                )?.status?.requestStatus
            )

            // A persisted tree grant can disappear between discovery and request.
            // A DocumentFile backed by a deleted root models that unavailable grant.
            root.deleteRecursively()
            assertEquals(
                404,
                routes(root).serve(
                    session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "0"))
                )?.status?.requestStatus
            )
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun encodedTraversalSeparatorsAndBackslashesAreRejected() {
        val root = Files.createTempDirectory("pocketlink-webdav-path").toFile()
        try {
            val routes = routes(root)
            listOf(
                "/dav-volumes/usb1/%2e%2e/private.txt",
                "/dav-volumes/usb1/folder%2Fprivate.txt",
                "/dav-volumes/usb1/folder%5Cprivate.txt"
            ).forEach { path ->
                assertEquals(
                    "Unsafe path must be rejected: $path",
                    400,
                    routes.serve(session(path, NanoHTTPD.Method.GET))?.status?.requestStatus
                )
            }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun rangeHeaderIsForwardedToOriginalFileStreamer() {
        val root = Files.createTempDirectory("pocketlink-webdav-range").toFile()
        try {
            File(root, "track.flac").writeBytes(byteArrayOf(0, 1, 2, 3, 4, 5))
            var observedRange: String? = null
            val routes = routes(root) { _, request ->
                observedRange = request.headers["range"]
            }
            val response = routes.serve(
                session(
                    "/dav-volumes/usb1/track.flac",
                    NanoHTTPD.Method.GET,
                    mapOf("range" to "bytes=2-4")
                )
            ) ?: error("SAF WebDAV route did not handle ranged GET")

            assertEquals(200, response.status.requestStatus)
            assertEquals("bytes=2-4", observedRange)
            assertTrue(response.data.readBytes().contentEquals(byteArrayOf(0, 1, 2, 3, 4, 5)))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun streamerFailureAfterMetadataLookupReturnsNotFound() {
        val root = Files.createTempDirectory("pocketlink-webdav-stream-error").toFile()
        try {
            File(root, "track.flac").writeText("payload")
            val routes = NativeWebDavVolumeRoutes(
                isEnabled = { true },
                resolveRoot = { DocumentFile.fromFile(root) },
                fileResponse = { _, _, _ -> throw SecurityException("SAF grant revoked") },
                mimeFor = { "application/octet-stream" }
            )
            val response = routes.serve(
                session("/dav-volumes/usb1/track.flac", NanoHTTPD.Method.GET)
            )
            assertEquals(404, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun configuredResolvedStreamerReceivesTheExactDocumentResolvedByWebDav() {
        val root = Files.createTempDirectory("pocketlink-webdav-resolved").toFile()
        try {
            File(root, "track.flac").writeText("payload")
            var resolvedUri: String? = null
            var streamedUri: String? = null
            val routes = NativeWebDavVolumeRoutes(
                isEnabled = { true },
                resolveRoot = { DocumentFile.fromFile(root) },
                fileResponse = { _, _, _ -> error("Legacy path streamer must not be used") },
                mimeFor = { "application/octet-stream" },
                resolvedFileResponse = { document, _ ->
                    streamedUri = document.uri.toString()
                    NanoHTTPD.newFixedLengthResponse(
                        NanoHTTPD.Response.Status.OK,
                        "application/octet-stream",
                        "payload"
                    )
                }
            )
            resolvedUri = DocumentFile.fromFile(File(root, "track.flac")).uri.toString()

            val response = routes.serve(
                session("/dav-volumes/usb1/track.flac", NanoHTTPD.Method.GET)
            )

            assertEquals(200, response?.status?.requestStatus)
            assertEquals(resolvedUri, streamedUri)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun invalidXmlControlCharactersAreRemovedFromSafDisplayNames() {
        val root = Files.createTempDirectory("pocketlink-webdav-xml").toFile()
        try {
            File(root, "bad\u0001name.txt").writeText("payload")
            val response = routes(root).serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            ) ?: error("SAF WebDAV route did not handle PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(!body.contains('\u0001'))
            assertTrue(body.contains("badname.txt"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun hiddenChildrenAreNotExposedInDirectoryListing() {
        val root = Files.createTempDirectory("pocketlink-webdav-hidden").toFile()
        try {
            File(root, "visible.txt").writeText("visible")
            File(root, ".private.txt").writeText("private")
            val response = routes(root).serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            ) ?: error("SAF WebDAV route did not handle PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(body.contains("visible.txt"))
            assertTrue(!body.contains(".private.txt"))
            assertTrue(!body.contains("private"))
        } finally {
            root.deleteRecursively()
        }
    }

    private fun routes(
        root: File,
        enabled: Boolean = true,
        available: Boolean = true,
        onFileRequest: (String, NanoHTTPD.IHTTPSession) -> Unit = { _, _ -> }
    ) = NativeWebDavVolumeRoutes(
        isEnabled = { enabled },
        resolveRoot = { id ->
            if (available && id == "usb1") DocumentFile.fromFile(root) else null
        },
        fileResponse = { _, relative, request ->
            onFileRequest(relative, request)
            val file = if (relative.isBlank()) root else File(root, relative)
            if (!file.isFile || !file.canRead()) throw SecurityException("SAF file unavailable")
            NanoHTTPD.newFixedLengthResponse(
                NanoHTTPD.Response.Status.OK,
                "application/octet-stream",
                file.readBytes().inputStream(),
                file.length()
            )
        },
        mimeFor = { "application/octet-stream" }
    )

    private fun session(
        uri: String,
        httpMethod: NanoHTTPD.Method,
        headers: Map<String, String> = emptyMap()
    ): NanoHTTPD.IHTTPSession =
        Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java)
        ) { _, method, _ ->
            when (method.name) {
                "getUri" -> uri
                "getMethod" -> httpMethod
                "getHeaders" -> headers
                "getRemoteIpAddress" -> "127.0.0.1"
                "toString" -> "WebDavSafRegressionSession($uri)"
                else -> null
            }
        } as NanoHTTPD.IHTTPSession
}
