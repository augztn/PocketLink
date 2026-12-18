package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.UUID
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class DlnaHttpServerTest {
    private lateinit var server: DlnaHttpServer

    @Before
    fun setUp() {
        server = DlnaHttpServer(
            port = 0,
            udn = UUID.randomUUID().toString(),
            localAddress = "127.0.0.1",
            browse = { request, baseUrl ->
                when (request.objectId) {
                    "0" -> DlnaBrowseResult(
                        containers = listOf(DlnaContainer("music", "0", "Music", 1)),
                        totalMatches = 1
                    )
                    "music" -> DlnaBrowseResult(
                        items = listOf(
                            DlnaMediaItem(
                                id = "track1",
                                parentId = "music",
                                title = "Track & One",
                                category = "music",
                                mimeType = "audio/flac",
                                sizeBytes = 10,
                                resourceUrl = "$baseUrl/media/track1"
                            )
                        ),
                        totalMatches = 1
                    )
                    else -> null
                }
            },
            serveMedia = { id, _ ->
                if (id == "track1") {
                    NanoHTTPD.newFixedLengthResponse(
                        NanoHTTPD.Response.Status.OK,
                        "audio/flac",
                        "track-data"
                    )
                } else null
            }
        )
        server.start(5_000, false)
    }

    @After
    fun tearDown() {
        if (::server.isInitialized) server.stop()
    }

    @Test
    fun exposesDeviceDescriptionAndContentDirectoryBrowse() {
        val device = get("/dlna/device.xml")
        assertEquals(200, device.first)
        assertTrue(device.second.contains("urn:schemas-upnp-org:device:MediaServer:1"))
        assertTrue(device.second.contains("PocketLink Media Server"))

        val soap = """<?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1"><ObjectID>music</ObjectID><BrowseFlag>BrowseDirectChildren</BrowseFlag><StartingIndex>0</StartingIndex><RequestedCount>10</RequestedCount></u:Browse></s:Body></s:Envelope>"""
        val response = postBrowse(soap)
        assertEquals(200, response.first)
        assertTrue(response.second.contains("BrowseResponse"))
        val soapDocument = DocumentBuilderFactory.newInstance()
            .newDocumentBuilder()
            .parse(response.second.byteInputStream())
        val didl = soapDocument.getElementsByTagName("Result").item(0).textContent
        assertTrue(didl.contains("Track &amp; One"))
        assertTrue(didl.contains("http://127.0.0.1:0/media/track1"))
    }

    @Test
    fun streamsRequestedMediaIdAndRejectsUnknownIds() {
        val media = get("/media/track1")
        assertEquals(200, media.first)
        assertEquals("track-data", media.second)
        assertEquals(404, get("/media/not-found").first)
    }

    private fun get(path: String): Pair<Int, String> {
        val connection = URL(baseUrl() + path).openConnection() as HttpURLConnection
        connection.requestMethod = "GET"
        return read(connection)
    }

    private fun postBrowse(body: String): Pair<Int, String> {
        val connection = URL(baseUrl() + "/dlna/ContentDirectory/control")
            .openConnection() as HttpURLConnection
        connection.requestMethod = "POST"
        connection.doOutput = true
        connection.setRequestProperty("Content-Type", "text/xml; charset=utf-8")
        connection.setRequestProperty(
            "SOAPACTION",
            "\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\""
        )
        val bytes = body.toByteArray(StandardCharsets.UTF_8)
        connection.setFixedLengthStreamingMode(bytes.size)
        connection.outputStream.use { it.write(bytes) }
        return read(connection)
    }

    private fun read(connection: HttpURLConnection): Pair<Int, String> {
        val status = connection.responseCode
        val stream = if (status >= 400) connection.errorStream else connection.inputStream
        val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
        connection.disconnect()
        return status to body
    }

    private fun baseUrl() = "http://127.0.0.1:${server.listeningPort}"
}
