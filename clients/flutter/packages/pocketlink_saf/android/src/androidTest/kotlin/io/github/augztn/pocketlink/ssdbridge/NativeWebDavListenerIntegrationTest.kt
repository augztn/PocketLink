package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class NativeWebDavListenerIntegrationTest {
    @Test
    fun dedicatedListenerEnforcesAuthenticationReadOnlyAccessAndDisableLifecycle() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val preferenceName = "webdav-listener-test-${UUID.randomUUID()}"
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("$preferenceName-$name", mode)
        }
        val credentials = ServerCredentials(context)
        val password = "webdav-listener-test-password"
        credentials.setPassword(password)
        val root = File(appContext.cacheDir, "webdav-listener-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        File(root, "fixture.txt").writeText("PocketLink WebDAV fixture")
        val server = NativeApiServer(context, credentials, 0, internalRootOverride = root)
        val authorization = "Basic " + Base64.encodeToString(
            "${credentials.username()}:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP
        )

        try {
            val disabled = server.webDavServerStatus()
            assertEquals(false, disabled["enabled"])
            assertEquals(false, disabled["running"])

            val enabled = server.setWebDavEnabled(true)
            assertEquals(true, enabled["enabled"])
            assertEquals(true, enabled["running"])
            assertEquals(8081, enabled["port"])

            val unauthenticated = request(8081, "/dav/fixture.txt")
            assertEquals("Dedicated WebDAV must require Host credentials", 401, unauthenticated.status)

            val read = request(8081, "/dav/fixture.txt", authorization)
            assertEquals(200, read.status)
            assertEquals("PocketLink WebDAV fixture", read.body)
            val range = request(
                8081,
                "/dav/fixture.txt",
                authorization,
                extraHeaders = mapOf("Range" to "bytes=0-7")
            )
            assertEquals(206, range.status)
            assertEquals("bytes 0-7/25", range.headers["content-range"])
            assertEquals("bytes", range.headers["accept-ranges"])
            assertEquals("PocketLi", range.body)
            assertEquals("nosniff", read.headers["x-content-type-options"])
            assertEquals("private, no-store", read.headers["cache-control"])

            val options = request(8081, "/dav/", authorization, method = "OPTIONS")
            assertEquals(200, options.status)
            assertEquals("1", options.headers["dav"])
            assertTrue(options.headers["allow"]?.contains("PROPFIND") == true)

            val listing = request(
                8081,
                "/dav/",
                authorization,
                method = "PROPFIND",
                extraHeaders = mapOf("Depth" to "1")
            )
            assertEquals(207, listing.status)
            assertTrue(listing.body.contains("fixture.txt"))
            assertTrue(listing.body.contains("PocketLink WebDAV fixture").not())

            val head = request(8081, "/dav/fixture.txt", authorization, method = "HEAD")
            assertEquals(200, head.status)
            assertTrue("HEAD must not return a response body", head.body.isEmpty())
            assertEquals("1", head.headers["dav"])

            val write = request(
                8081,
                "/dav/fixture.txt",
                authorization,
                method = "PUT",
                body = "must not be written".toByteArray(Charsets.UTF_8)
            )
            assertEquals("WebDAV must remain read-only", 405, write.status)
            assertEquals("PocketLink WebDAV fixture", File(root, "fixture.txt").readText())

            val disabledAgain = server.setWebDavEnabled(false)
            assertEquals(false, disabledAgain["enabled"])
            assertEquals(false, disabledAgain["running"])
            assertFalse("Dedicated WebDAV port must close when disabled", canConnect(8081))
        } finally {
            server.closeWebDavServer()
            server.setWebDavEnabled(false)
            root.deleteRecursively()
        }
    }

    @Test
    fun existingApiListenerKeepsAuthenticatedWebDavRoute() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val preferenceName = "webdav-api-test-${UUID.randomUUID()}"
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("$preferenceName-$name", mode)
        }
        val credentials = ServerCredentials(context)
        val password = "webdav-api-test-password"
        credentials.setPassword(password)
        val root = File(appContext.cacheDir, "webdav-api-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        File(root, "fixture.txt").writeText("Existing API listener fixture")
        val server = NativeApiServer(context, credentials, 0, internalRootOverride = root)
        val authorization = "Basic " + Base64.encodeToString(
            "${credentials.username()}:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP
        )
        // Exercise the existing API listener without starting a second fixed-port
        // WebDAV listener; instrumentation may execute test methods concurrently.
        assertTrue(
            context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
                .edit()
                .putBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, true)
                .commit()
        )

        try {
            server.start()
            val apiPort = server.listeningPort
            assertTrue("Existing API listener must start on its assigned port", apiPort > 0)

            val unauthenticated = request(apiPort, "/dav/fixture.txt")
            assertEquals(401, unauthenticated.status)
            val unauthenticatedListing = request(apiPort, "/dav/", method = "PROPFIND")
            assertEquals(401, unauthenticatedListing.status)

            val options = request(apiPort, "/dav/", authorization, method = "OPTIONS")
            assertEquals(200, options.status)
            assertEquals("1", options.headers["dav"])
            assertTrue(options.headers["allow"]?.contains("PROPFIND") == true)

            val read = request(apiPort, "/dav/fixture.txt", authorization)
            assertEquals(200, read.status)
            assertEquals("Existing API listener fixture", read.body)
            val range = request(
                apiPort,
                "/dav/fixture.txt",
                authorization,
                extraHeaders = mapOf("Range" to "bytes=0-7")
            )
            assertEquals(206, range.status)
            assertEquals("bytes 0-7/29", range.headers["content-range"])
            assertEquals("bytes", range.headers["accept-ranges"])
            assertEquals("Existing", range.body)

            val head = request(apiPort, "/dav/fixture.txt", authorization, method = "HEAD")
            assertEquals(200, head.status)
            assertTrue("HEAD must not return a response body", head.body.isEmpty())

            val write = request(
                apiPort,
                "/dav/fixture.txt",
                authorization,
                method = "PUT",
                body = "must not be written".toByteArray(Charsets.UTF_8)
            )
            assertEquals(405, write.status)
            assertEquals("Existing API listener fixture", File(root, "fixture.txt").readText())

            val listing = request(
                apiPort,
                "/dav/",
                authorization,
                method = "PROPFIND",
                extraHeaders = mapOf("Depth" to "1")
            )
            assertEquals(207, listing.status)
            assertTrue(listing.body.contains("fixture.txt"))

            val disabled = server.setWebDavEnabled(false)
            assertEquals(false, disabled["enabled"])
            val disabledDav = request(apiPort, "/dav/fixture.txt", authorization)
            assertEquals(404, disabledDav.status)
            val apiStillResponds = request(apiPort, "/api/network-sharing/webdav", authorization)
            assertEquals(200, apiStillResponds.status)
            assertTrue(apiStillResponds.body.contains("\"enabled\":false"))
        } finally {
            server.closeWebDavServer()
            server.stop()
            root.deleteRecursively()
        }
    }

    private data class HttpResult(
        val status: Int,
        val headers: Map<String, String>,
        val body: String
    )

    private fun request(
        port: Int,
        path: String,
        authorization: String? = null,
        method: String = "GET",
        body: ByteArray = byteArrayOf(),
        extraHeaders: Map<String, String> = emptyMap()
    ): HttpResult {
        return Socket().use { socket ->
            socket.connect(InetSocketAddress("127.0.0.1", port), 5_000)
            socket.soTimeout = 10_000
            val output = socket.getOutputStream()
            val requestHeaders = buildString {
                append("$method $path HTTP/1.1\r\n")
                append("Host: 127.0.0.1:$port\r\n")
                append("Connection: close\r\n")
                if (authorization != null) append("Authorization: $authorization\r\n")
                extraHeaders.forEach { (name, value) -> append("$name: $value\r\n") }
                if (body.isNotEmpty()) {
                    append("Content-Length: ${body.size}\r\n")
                    append("Content-Type: application/octet-stream\r\n")
                }
                append("\r\n")
            }
            output.write(requestHeaders.toByteArray(Charsets.US_ASCII))
            if (body.isNotEmpty()) output.write(body)
            output.flush()

            val input = socket.getInputStream().buffered()
            fun readLine(): String {
                val bytes = ArrayList<Byte>()
                while (true) {
                    val value = input.read()
                    if (value == -1 || value == 10) break
                    if (value != 13) bytes.add(value.toByte())
                }
                return bytes.toByteArray().toString(Charsets.US_ASCII)
            }

            val statusLine = readLine()
            val status = statusLine.split(" ").getOrNull(1)?.toIntOrNull()
                ?: error("Invalid WebDAV response: $statusLine")
            val responseHeaders = mutableMapOf<String, String>()
            while (true) {
                val line = readLine()
                if (line.isEmpty()) break
                val separator = line.indexOf(':')
                if (separator > 0) {
                    responseHeaders[line.substring(0, separator).trim().lowercase()] =
                        line.substring(separator + 1).trim()
                }
            }
            val length = responseHeaders["content-length"]?.toIntOrNull() ?: 0
            val responseBody = ByteArray(if (method == "HEAD") 0 else length)
            var offset = 0
            while (offset < responseBody.size) {
                val count = input.read(responseBody, offset, responseBody.size - offset)
                if (count < 0) error("WebDAV response ended before Content-Length bytes arrived")
                offset += count
            }
            HttpResult(status, responseHeaders, responseBody.toString(Charsets.UTF_8))
        }
    }

    private fun canConnect(port: Int): Boolean =
        runCatching {
            Socket().use { it.connect(InetSocketAddress("127.0.0.1", port), 500) }
        }.isSuccess
}
