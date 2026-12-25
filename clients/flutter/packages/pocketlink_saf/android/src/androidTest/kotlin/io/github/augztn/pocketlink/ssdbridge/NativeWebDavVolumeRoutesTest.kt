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
class NativeWebDavVolumeRoutesTest {
    @Test
    fun duplicateDisplayNamesAreRejectedForWebDavListings() {
        assertTrue(hasDuplicateWebDavNames(listOf("track.flac", "track.flac")))
        assertTrue(!hasDuplicateWebDavNames(listOf("one.flac", "two.flac")))
    }

    @Test
    fun propfindListsSafChildrenAndEscapesXml() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf").toFile()
        try {
            File(root, "A&B.flac").writeBytes(byteArrayOf(1, 2, 3))
            val response = routes(root).serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            ) ?: error("SAF WebDAV route did not handle PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(body.contains("A&amp;B.flac"))
            assertTrue(body.contains("/dav-volumes/usb1/A%26B.flac"))
            assertTrue(body.contains("<D:getcontentlength>3</D:getcontentlength>"))
            assertTrue(body.contains("<D:status>HTTP/1.1 200 OK</D:status>"))
            assertTrue(Regex("""<D:getetag>W/"[0-9a-f]+-[0-9a-f]+"</D:getetag>""").containsMatchIn(body))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun getStreamsOriginalSafFileBytes() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf").toFile()
        try {
            File(root, "track.flac").writeBytes(byteArrayOf(0, 1, 2, 255.toByte()))
            val response = routes(root).serve(
                session("/dav-volumes/usb1/track.flac", NanoHTTPD.Method.GET)
            ) ?: error("SAF WebDAV route did not handle GET")

            assertEquals(200, response.status.requestStatus)
            assertTrue(response.data.readBytes().contentEquals(byteArrayOf(0, 1, 2, 255.toByte())))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun getDecodesPercentEncodedSafNames() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf").toFile()
        try {
            File(root, "A&B.flac").writeBytes(byteArrayOf(7, 8, 9))
            val response = routes(root).serve(
                session("/dav-volumes/usb1/A%26B.flac", NanoHTTPD.Method.GET)
            ) ?: error("SAF WebDAV route did not handle encoded GET")

            assertEquals(200, response.status.requestStatus)
            assertTrue(response.data.readBytes().contentEquals(byteArrayOf(7, 8, 9)))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun matchingIfNoneMatchReturnsNotModifiedForSafFile() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf-etag").toFile()
        try {
            val file = File(root, "track.flac").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val document = DocumentFile.fromFile(file)
            val tag = webDavEntityTag(document.length(), document.lastModified())
            val response = routes(root).serve(
                session(
                    "/dav-volumes/usb1/track.flac",
                    NanoHTTPD.Method.GET,
                    mapOf("if-none-match" to tag)
                )
            ) ?: error("SAF WebDAV route did not handle conditional GET")
            assertEquals(304, response.status.requestStatus)
            assertEquals(0, response.data.readBytes().size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun depthZeroReturnsOnlyTheRequestedSafResource() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf-depth-zero").toFile()
        try {
            File(root, "child.flac").writeBytes(byteArrayOf(1, 2, 3))
            val response = routes(root).serve(
                session(
                    "/dav-volumes/usb1/",
                    NanoHTTPD.Method.PROPFIND,
                    mapOf("depth" to "0")
                )
            ) ?: error("SAF WebDAV route did not handle Depth 0 PROPFIND")
            val body = response.data.bufferedReader().use { it.readText() }

            assertEquals(207, response.status.requestStatus)
            assertTrue(body.contains("/dav-volumes/usb1/"))
            assertTrue(!body.contains("child.flac"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun missingDepthIsRejectedAsFiniteDepthPolicyRequires() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf-missing-depth").toFile()
        try {
            val response = routes(root).serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND)
            )
            assertEquals(403, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun unavailableVolumeReturnsNotFound() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf").toFile()
        try {
            val response = routes(root, available = false).serve(
                session("/dav-volumes/usb1/", NanoHTTPD.Method.PROPFIND, mapOf("depth" to "1"))
            )
            assertEquals(404, response?.status?.requestStatus)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun traversalAndWriteMethodsAreRejected() {
        val root = Files.createTempDirectory("pocketlink-webdav-saf").toFile()
        try {
            val routes = routes(root)
            assertEquals(
                400,
                routes.serve(session("/dav-volumes/usb1/../private.txt", NanoHTTPD.Method.GET))
                    ?.status?.requestStatus
            )
            assertEquals(
                405,
                routes.serve(session("/dav-volumes/usb1/new.txt", NanoHTTPD.Method.PUT))
                    ?.status?.requestStatus
            )
        } finally {
            root.deleteRecursively()
        }
    }

    private fun routes(root: File, available: Boolean = true) = NativeWebDavVolumeRoutes(
        isEnabled = { true },
        resolveRoot = { id ->
            if (available && id == "usb1") DocumentFile.fromFile(root) else null
        },
        fileResponse = { _, relative, _ ->
            val file = if (relative.isBlank()) root else File(root, relative)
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
                "toString" -> "WebDavSafTestSession($uri)"
                else -> null
            }
        } as NanoHTTPD.IHTTPSession
}
