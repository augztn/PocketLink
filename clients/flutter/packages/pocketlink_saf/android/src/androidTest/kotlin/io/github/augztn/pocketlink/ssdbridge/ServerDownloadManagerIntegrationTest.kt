package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import okhttp3.Dns
import okhttp3.OkHttpClient
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.BufferedOutputStream
import java.io.BufferedReader
import java.io.Closeable
import java.io.File
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class ServerDownloadManagerIntegrationTest {
    @Test
    fun pauseAndResumeUsesRangeAndPreservesOriginalBytes() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(96 * 1024) { (it % 251).toByte() }
        ControlledHttpServer(payload).use { server ->
            val manager = manager(context, root, server)
            manager.start()
            try {
                val queued = manager.enqueue(server.url, "Downloads/test", "payload.bin")
                val id = queued.getString("id")
                assertTrue("The first response did not start", server.firstChunkSent.await(5, TimeUnit.SECONDS))
                val destination = awaitDestination(manager, id)
                awaitCondition("Partial file was not written") {
                    File("$destination.part").length() >= 1024
                }

                manager.pause(id)
                awaitStatus(manager, id, "paused")
                server.releaseFirstResponse()
                manager.resume(id)
                awaitStatus(manager, id, "completed")

                assertArrayEquals(payload, File(destination).readBytes())
                assertTrue(
                    "Resume request did not include a byte range: ${server.ranges}",
                    server.ranges.any { it?.startsWith("bytes=") == true }
                )
            } finally {
                manager.close()
            }
        }
    }

    @Test
    fun hostRestartRecoversActiveJobAndResumesPartialFile() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(128 * 1024) { ((it * 7) % 253).toByte() }
        ControlledHttpServer(payload).use { server ->
            val firstManager = manager(context, root, server)
            firstManager.start()
            val queued = firstManager.enqueue(server.url, "Downloads/recovery", "recovered.bin")
            val id = queued.getString("id")
            assertTrue("The first response did not start", server.firstChunkSent.await(5, TimeUnit.SECONDS))
            val destination = awaitDestination(firstManager, id)
            awaitCondition("Partial file was not written") {
                File("$destination.part").length() >= 1024
            }

            // Closing the host manager persists the active job as queued and cancels
            // its HTTP call, exactly as a foreground-service shutdown should.
            firstManager.close()
            server.releaseFirstResponse()

            val restartedManager = manager(context, root, server)
            restartedManager.start()
            try {
                awaitStatus(restartedManager, id, "completed")
                assertArrayEquals(payload, File(destination).readBytes())
                assertTrue(
                    "Recovered job did not resume with a Range request: ${server.ranges}",
                    server.ranges.any { it?.startsWith("bytes=") == true }
                )
            } finally {
                restartedManager.close()
            }
        }
    }

    @Test
    fun cancellationDoesNotFinalizePartialDownload() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(64 * 1024) { (it % 239).toByte() }
        ControlledHttpServer(payload).use { server ->
            val manager = manager(context, root, server)
            manager.start()
            try {
                val queued = manager.enqueue(server.url, "Downloads/cancel", "cancelled.bin")
                val id = queued.getString("id")
                assertTrue("The first response did not start", server.firstChunkSent.await(5, TimeUnit.SECONDS))
                val destination = awaitDestination(manager, id)
                awaitCondition("Partial file was not written") {
                    File("$destination.part").length() >= 1024
                }

                manager.cancel(id)
                awaitStatus(manager, id, "cancelled")
                server.releaseFirstResponse()
                Thread.sleep(150)

                assertTrue("Cancelled download was incorrectly finalized", !File(destination).exists())
                assertEquals("cancelled", findJob(manager, id).getString("status"))
            } finally {
                manager.close()
            }
        }
    }

    private fun manager(context: Context, root: File, server: ControlledHttpServer) =
        ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            httpClient = OkHttpClient.Builder()
                .dns(Dns { listOf(InetAddress.getByName("127.0.0.1")) })
                .followRedirects(false)
                .followSslRedirects(false)
                .connectTimeout(3, TimeUnit.SECONDS)
                .readTimeout(10, TimeUnit.SECONDS)
                .build()
        )

    private fun isolatedContext(): Context {
        val app = ApplicationProvider.getApplicationContext<Context>()
        val namespace = "download-test-${UUID.randomUUID()}"
        return object : ContextWrapper(app) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                app.getSharedPreferences("$namespace-$name", mode)
        }
    }

    private fun testRoot(context: Context): File =
        File(context.cacheDir, "download-queue-${UUID.randomUUID()}").apply { check(mkdirs()) }

    private fun awaitDestination(manager: ServerDownloadManager, id: String): String {
        var destination: String? = null
        awaitCondition("Download destination was not assigned") {
            destination = findJob(manager, id).optString("destination_path").takeIf { it.isNotBlank() && it != "null" }
            destination != null
        }
        return requireNotNull(destination)
    }

    private fun awaitStatus(manager: ServerDownloadManager, id: String, expected: String) {
        awaitCondition("Job $id did not reach $expected; current job: ${findJob(manager, id)}") {
            findJob(manager, id).optString("status") == expected
        }
    }

    private fun findJob(manager: ServerDownloadManager, id: String): JSONObject {
        val items = manager.list().getJSONArray("items")
        for (index in 0 until items.length()) {
            val item = items.getJSONObject(index)
            if (item.optString("id") == id) return item
        }
        throw AssertionError("Download job $id disappeared from the queue")
    }

    private fun awaitCondition(message: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12)
        while (System.nanoTime() < deadline) {
            if (condition()) return
            Thread.sleep(25)
        }
        assertTrue(message, condition())
    }

    /**
     * Minimal loopback HTTP origin. Tests inject a DNS mapping for this reserved
     * hostname so production SSRF checks remain enabled for real host downloads.
     */
    private class ControlledHttpServer(private val payload: ByteArray) : Closeable {
        private val socket = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        private val closed = java.util.concurrent.atomic.AtomicBoolean(false)
        private val requestIndex = java.util.concurrent.atomic.AtomicInteger(0)
        private val releaseFirst = CountDownLatch(1)
        val firstChunkSent = CountDownLatch(1)
        val ranges = CopyOnWriteArrayList<String?>()
        val url: String = "http://pocketlink.test:${socket.localPort}/payload.bin"

        private val worker = Thread({
            while (!closed.get()) {
                val client = try { socket.accept() } catch (_: Exception) { break }
                try {
                    serve(client)
                } catch (_: Exception) {
                    // A cancelled client closes its socket while the test server is
                    // deliberately holding the first response open.
                } finally {
                    runCatching { client.close() }
                }
            }
        }, "PocketLink-download-test-http").apply {
            isDaemon = true
            start()
        }

        private fun serve(client: Socket) {
            val reader = BufferedReader(InputStreamReader(client.getInputStream(), StandardCharsets.ISO_8859_1))
            reader.readLine() ?: return
            var range: String? = null
            while (true) {
                val line = reader.readLine() ?: return
                if (line.isEmpty()) break
                if (line.startsWith("Range:", ignoreCase = true)) range = line.substringAfter(':').trim()
            }
            ranges += range
            val requestNumber = requestIndex.getAndIncrement()
            val start = range?.substringAfter("bytes=")?.substringBefore('-')?.toIntOrNull() ?: 0
            if (start !in 0..payload.size) return
            val partial = start > 0
            val length = payload.size - start
            val output = BufferedOutputStream(client.getOutputStream())
            val status = if (partial) "206 Partial Content" else "200 OK"
            output.write(
                buildString {
                    append("HTTP/1.1 $status\r\n")
                    append("Content-Type: application/octet-stream\r\n")
                    append("Accept-Ranges: bytes\r\n")
                    append("Content-Length: $length\r\n")
                    if (partial) append("Content-Range: bytes $start-${payload.size - 1}/${payload.size}\r\n")
                    append("Connection: close\r\n\r\n")
                }.toByteArray(StandardCharsets.ISO_8859_1)
            )
            if (requestNumber == 0 && start == 0) {
                val firstLength = minOf(1024, length)
                output.write(payload, start, firstLength)
                output.flush()
                firstChunkSent.countDown()
                releaseFirst.await(10, TimeUnit.SECONDS)
                output.write(payload, firstLength, length - firstLength)
            } else {
                output.write(payload, start, length)
            }
            output.flush()
        }

        fun releaseFirstResponse() {
            releaseFirst.countDown()
        }

        override fun close() {
            if (closed.compareAndSet(false, true)) {
                releaseFirst.countDown()
                runCatching { socket.close() }
                runCatching { worker.join(1_000) }
            }
        }
    }
}
