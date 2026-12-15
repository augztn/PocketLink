package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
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
