package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test

class DlnaContentDirectoryTest {
    private val directory = DlnaContentDirectory()

    @Test fun parsesBoundedBrowseRequest() {
        val xml = """<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1"><ObjectID>music</ObjectID><BrowseFlag>BrowseDirectChildren</BrowseFlag><StartingIndex>10</StartingIndex><RequestedCount>999</RequestedCount></u:Browse></s:Body></s:Envelope>"""
        val request = directory.parseBrowseRequest(xml)
        assertNotNull(request)
        assertEquals("music", request?.objectId)
        assertEquals(10, request?.startingIndex)
        assertEquals(DlnaContentDirectory.MAX_PAGE_SIZE, request?.requestedCount)
    }

    @Test fun rejectsDoctypeAndInvalidBrowseFlags() {
        val xxe = """<!DOCTYPE x [<!ENTITY ext SYSTEM "file:///etc/passwd">]><Browse><ObjectID>&ext;</ObjectID><BrowseFlag>BrowseMetadata</BrowseFlag></Browse>"""
        assertNull(directory.parseBrowseRequest(xxe))
        val invalid = """<Browse><ObjectID>0</ObjectID><BrowseFlag>BrowseAll</BrowseFlag></Browse>"""
        assertNull(directory.parseBrowseRequest(invalid))
    }

    @Test fun emitsEscapedDIDLWithAudioMetadataAndByteStreamUrl() {
        val item = DlnaMediaItem(
            id = "music-track-1",
            parentId = "music",
            title = "A&B <Live>",
            category = "music",
            mimeType = "audio/flac",
            sizeBytes = 1234,
            resourceUrl = "http://192.168.1.20:8200/media/music-track-1",
            durationMs = 65_432,
            artist = "Artist & Co",
            album = "Album"
        )
        val didl = directory.didl(listOf(item))
        assertTrue(didl.contains("A&amp;B &lt;Live&gt;"))
        assertTrue(didl.contains("<upnp:artist>Artist &amp; Co</upnp:artist>"))
        assertTrue(didl.contains("duration=\"00:01:05.432\""))
        assertTrue(didl.contains("http://192.168.1.20:8200/media/music-track-1"))
    }

    @Test fun rootContainersAreEmittedAsRestrictedDIDLCollections() {
        val xml = directory.didlContainers(listOf(DlnaContainer("music", "0", "Music & Audio", 42)))
        assertTrue(xml.contains("id=\"music\" parentID=\"0\""))
        assertTrue(xml.contains("childCount=\"42\""))
        assertTrue(xml.contains("Music &amp; Audio"))
        assertTrue(xml.contains("object.container.storageFolder"))
    }

    @Test fun soapResponseEmbedsEscapedDIDLAndCounts() {
        val response = directory.browseSoapResponse(emptyList(), 12)
        assertTrue(response.contains("&lt;DIDL-Lite"))
        assertTrue(response.contains("<NumberReturned>0</NumberReturned>"))
        assertTrue(response.contains("<TotalMatches>12</TotalMatches>"))
    }
    @Test fun advertisesGenericHttpGetForAllIndexedOriginalMediaTypes() {
        val response = directory.getProtocolInfoSoapResponse()
        assertTrue(response.contains("<Source>http-get:*:*:*</Source>"))
        assertTrue(response.contains("<Sink></Sink>"))
    }

}
