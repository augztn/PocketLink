package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.lang.reflect.Proxy

class NativeApiRequestBodyParserTest {
    @Test
    fun oversizedPostIsRejectedBeforeNanoHttpdParsesBody() {
        var parseBodyCalled = false
        val session = session(
            headers = mapOf("content-length" to "1025"),
            onParseBody = { parseBodyCalled = true }
        )

        val result = NativeApiRequestBodyParser().jsonBody(session, maxBytes = 1024)

        assertNull(result)
        assertFalse("Oversized JSON must be rejected before parseBody()", parseBodyCalled)
    }

    @Test
    fun missingOrInvalidContentLengthIsRejectedBeforeParsing() {
        listOf(emptyMap(), mapOf("content-length" to "not-a-number")).forEach { headers ->
            var parseBodyCalled = false
            val result = NativeApiRequestBodyParser().jsonBody(
                session(headers = headers, onParseBody = { parseBodyCalled = true }),
                maxBytes = 1024
            )
            assertNull(result)
            assertFalse("Invalid Content-Length must not reach parseBody()", parseBodyCalled)
        }
    }

    @Test
    fun jsonBodyDeletesNanoHttpdContentTemporaryFileAfterReading() {
        val tempFile = java.io.File.createTempFile("pocketlink-json-body", ".tmp")
        tempFile.writeText("""{"enabled":true}""")
        val handler = java.lang.reflect.InvocationHandler { _, method, args ->
            when (method.name) {
                "getMethod" -> NanoHTTPD.Method.POST
                "getHeaders" -> mapOf("content-length" to tempFile.length().toString())
                "getInputStream" -> ByteArrayInputStream(ByteArray(0))
                "parseBody" -> {
                    @Suppress("UNCHECKED_CAST")
                    (args?.getOrNull(0) as? MutableMap<String, String>)
                        ?.put("content", tempFile.absolutePath)
                    null
                }
                "toString" -> "NativeApiRequestBodyParserJsonTempFileTestSession"
                "hashCode" -> System.identityHashCode(this)
                "equals" -> false
                else -> null
            }
        }
        val session = Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java),
            handler
        ) as NanoHTTPD.IHTTPSession

        val result = NativeApiRequestBodyParser().jsonBody(session)

        assertEquals(true, result?.getBoolean("enabled"))
        assertFalse("JSON parser temp files must be deleted after reading", tempFile.exists())
    }

    @Test
    fun multipartWithoutFilenameDeletesExtractedTemporaryFile() {
        val tempFile = java.io.File.createTempFile("pocketlink-upload", ".tmp")
        tempFile.writeText("uploaded payload")
        val handler = java.lang.reflect.InvocationHandler { _, method, args ->
            when (method.name) {
                "getParameters" -> emptyMap<String, List<String>>()
                "parseBody" -> {
                    @Suppress("UNCHECKED_CAST")
                    (args?.getOrNull(0) as? MutableMap<String, String>)
                        ?.put("file", tempFile.absolutePath)
                    null
                }
                "toString" -> "NativeApiRequestBodyParserMultipartTestSession"
                "hashCode" -> System.identityHashCode(this)
                "equals" -> false
                else -> null
            }
        }
        val session = Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java),
            handler
        ) as NanoHTTPD.IHTTPSession

        val result = NativeApiRequestBodyParser().multipartFile(session)

        assertNull(result)
        assertFalse("Unclaimed multipart temp files must be deleted", tempFile.exists())
    }

    @Test
    fun multipartWithUnknownFileFieldDeletesExtractedTemporaryFile() {
        val tempFile = java.io.File.createTempFile("pocketlink-upload-unknown", ".tmp")
        tempFile.writeText("unclaimed payload")
        val handler = java.lang.reflect.InvocationHandler { _, method, args ->
            when (method.name) {
                "getParameters" -> emptyMap<String, List<String>>()
                "parseBody" -> {
                    @Suppress("UNCHECKED_CAST")
                    (args?.getOrNull(0) as? MutableMap<String, String>)
                        ?.put("unexpected", tempFile.absolutePath)
                    null
                }
                "toString" -> "NativeApiRequestBodyParserUnknownMultipartTestSession"
                "hashCode" -> System.identityHashCode(this)
                "equals" -> false
                else -> null
            }
        }
        val session = Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java),
            handler
        ) as NanoHTTPD.IHTTPSession

        assertNull(NativeApiRequestBodyParser().multipartFile(session))
        assertFalse("Unknown multipart fields must not leave temporary files", tempFile.exists())
    }

    @Test
    fun multipartWithMultipleFileFieldsDeletesEveryUnselectedTemporaryFile() {
        val selected = java.io.File.createTempFile("pocketlink-upload-selected", ".tmp")
        val extra = java.io.File.createTempFile("pocketlink-upload-extra", ".tmp")
        selected.writeText("selected")
        extra.writeText("unselected")
        val handler = java.lang.reflect.InvocationHandler { _, method, args ->
            when (method.name) {
                "getParameters" -> mapOf("file" to listOf("track.flac"))
                "parseBody" -> {
                    @Suppress("UNCHECKED_CAST")
                    val files = args?.getOrNull(0) as? MutableMap<String, String>
                    files?.put("file", selected.absolutePath)
                    files?.put("content", extra.absolutePath)
                    null
                }
                "toString" -> "NativeApiRequestBodyParserMultipleMultipartTestSession"
                "hashCode" -> System.identityHashCode(this)
                "equals" -> false
                else -> null
            }
        }
        val session = Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java),
            handler
        ) as NanoHTTPD.IHTTPSession

        val result = NativeApiRequestBodyParser().multipartFile(session)
        assertEquals(selected.absolutePath, result?.second?.absolutePath)
        assertTrue("The selected upload must remain available to its caller", selected.exists())
        assertFalse("Unselected multipart files must be deleted", extra.exists())
        selected.delete()
    }

    @Test
    fun multipartParseFailureDeletesAnyExtractedTemporaryFiles() {
        val tempFile = java.io.File.createTempFile("pocketlink-upload", ".tmp")
        tempFile.writeText("partial upload")
        val handler = java.lang.reflect.InvocationHandler { _, method, args ->
            when (method.name) {
                "parseBody" -> {
                    @Suppress("UNCHECKED_CAST")
                    (args?.getOrNull(0) as? MutableMap<String, String>)
                        ?.put("file", tempFile.absolutePath)
                    throw java.io.IOException("simulated multipart parse failure")
                }
                "toString" -> "NativeApiRequestBodyParserFailedMultipartTestSession"
                "hashCode" -> System.identityHashCode(this)
                "equals" -> false
                else -> null
            }
        }
        val session = Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java),
            handler
        ) as NanoHTTPD.IHTTPSession

        assertThrows(java.io.IOException::class.java) {
            NativeApiRequestBodyParser().multipartFile(session)
        }
        assertFalse("Temporary files from failed multipart parsing must be deleted", tempFile.exists())
    }

    private fun session(
        headers: Map<String, String>,
        onParseBody: () -> Unit
    ): NanoHTTPD.IHTTPSession {
        val handler = java.lang.reflect.InvocationHandler { _, method, args ->
            when (method.name) {
                "getMethod" -> NanoHTTPD.Method.POST
                "getHeaders" -> headers
                "getInputStream" -> ByteArrayInputStream(ByteArray(0))
                "parseBody" -> {
                    onParseBody()
                    @Suppress("UNCHECKED_CAST")
                    (args?.getOrNull(0) as? MutableMap<String, String>)?.put("postData", "{}")
                    null
                }
                "toString" -> "NativeApiRequestBodyParserTestSession"
                "hashCode" -> System.identityHashCode(this)
                "equals" -> false
                else -> null
            }
        }
        return Proxy.newProxyInstance(
            NanoHTTPD.IHTTPSession::class.java.classLoader,
            arrayOf(NanoHTTPD.IHTTPSession::class.java),
            handler
        ) as NanoHTTPD.IHTTPSession
    }
}
