package io.github.augztn.pocketlink.ssdbridge

import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element

internal data class DlnaMediaItem(
    val id: String,
    val parentId: String,
    val title: String,
    val category: String,
    val mimeType: String,
    val sizeBytes: Long,
    val resourceUrl: String,
    val durationMs: Long? = null,
    val artist: String? = null,
    val album: String? = null
)

internal data class DlnaContainer(
    val id: String,
    val parentId: String,
    val title: String,
    val childCount: Int
)

internal data class DlnaBrowseRequest(
    val objectId: String,
    val browseFlag: String,
    val startingIndex: Int,
    val requestedCount: Int
)

/**
 * UPnP ContentDirectory XML contract. Network transport and media resolution
 * are deliberately supplied by the host service so this class stays pure JVM
 * and independently testable.
 */
internal class DlnaContentDirectory {
    fun parseBrowseRequest(xml: String): DlnaBrowseRequest? {
        if (xml.length > MAX_SOAP_BODY_CHARS) return null
        return try {
            val factory = DocumentBuilderFactory.newInstance().apply {
                isNamespaceAware = false
                runCatching { isXIncludeAware = false }
                setExpandEntityReferences(false)
                setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
                setFeature("http://xml.org/sax/features/external-general-entities", false)
                setFeature("http://xml.org/sax/features/external-parameter-entities", false)
                runCatching { setFeature("http://javax.xml.XMLConstants/feature/secure-processing", true) }
            }
            val document = factory.newDocumentBuilder().parse(xml.byteInputStream())
            val browse = (0 until document.getElementsByTagName("*").length)
                .asSequence()
                .mapNotNull { document.getElementsByTagName("*").item(it) as? Element }
                .firstOrNull { it.tagName.substringAfter(':') == "Browse" } ?: return null
            val objectId = browse.childText("ObjectID")?.takeIf { it.length <= MAX_OBJECT_ID_CHARS } ?: return null
            val flag = browse.childText("BrowseFlag") ?: return null
            if (flag !in setOf("BrowseMetadata", "BrowseDirectChildren")) return null
            val start = browse.childText("StartingIndex")?.toIntOrNull() ?: 0
            val count = browse.childText("RequestedCount")?.toIntOrNull() ?: DEFAULT_PAGE_SIZE
            if (start < 0 || count < 0) return null
            DlnaBrowseRequest(
                objectId = objectId,
                browseFlag = flag,
                startingIndex = start,
                requestedCount = count.coerceAtMost(MAX_PAGE_SIZE)
            )
        } catch (_: Exception) {
            null
        }
    }

    fun deviceDescription(baseUrl: String, udn: String, friendlyName: String): String {
        val safeBase = baseUrl.trimEnd('/')
        return """<?xml version="1.0" encoding="utf-8"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
 <specVersion><major>1</major><minor>0</minor></specVersion>
 <URLBase>${xml(safeBase)}/</URLBase>
 <device>
  <deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType>
  <friendlyName>${xml(friendlyName)}</friendlyName>
  <manufacturer>PocketLink</manufacturer>
  <manufacturerURL>https://github.com/augztn/PocketLink</manufacturerURL>
  <modelDescription>PocketLink Android Media Server</modelDescription>
  <modelName>PocketLink</modelName>
  <modelNumber>1</modelNumber>
  <UDN>uuid:${xml(udn)}</UDN>
  <serviceList>
   <service><serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType><serviceId>urn:upnp-org:serviceId:ContentDirectory</serviceId><SCPDURL>/dlna/ContentDirectory.xml</SCPDURL><controlURL>/dlna/ContentDirectory/control</controlURL><eventSubURL>/dlna/ContentDirectory/event</eventSubURL></service>
   <service><serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType><serviceId>urn:upnp-org:serviceId:ConnectionManager</serviceId><SCPDURL>/dlna/ConnectionManager.xml</SCPDURL><controlURL>/dlna/ConnectionManager/control</controlURL><eventSubURL>/dlna/ConnectionManager/event</eventSubURL></service>
  </serviceList>
 </device>
</root>"""
    }

    fun contentDirectoryScpd(): String = """<?xml version="1.0" encoding="utf-8"?>
<scpd xmlns="urn:schemas-upnp-org:service-1-0">
 <specVersion><major>1</major><minor>0</minor></specVersion>
 <actionList><action><name>Browse</name><argumentList>
  <argument><name>ObjectID</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_ObjectID</relatedStateVariable></argument>
  <argument><name>BrowseFlag</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_BrowseFlag</relatedStateVariable></argument>
  <argument><name>Filter</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Filter</relatedStateVariable></argument>
  <argument><name>StartingIndex</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Index</relatedStateVariable></argument>
  <argument><name>RequestedCount</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
  <argument><name>SortCriteria</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_SortCriteria</relatedStateVariable></argument>
  <argument><name>Result</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Result</relatedStateVariable></argument>
  <argument><name>NumberReturned</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
  <argument><name>TotalMatches</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
  <argument><name>UpdateID</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_UpdateID</relatedStateVariable></argument>
 </argumentList></action></actionList>
 <serviceStateTable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_ObjectID</name><dataType>string</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_BrowseFlag</name><dataType>string</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_Filter</name><dataType>string</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_Index</name><dataType>ui4</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_Count</name><dataType>ui4</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_SortCriteria</name><dataType>string</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_Result</name><dataType>string</dataType></stateVariable>
  <stateVariable sendEvents="no"><name>A_ARG_TYPE_UpdateID</name><dataType>ui4</dataType></stateVariable>
 </serviceStateTable>
</scpd>"""

    fun connectionManagerScpd(): String = """<?xml version="1.0" encoding="utf-8"?>
<scpd xmlns="urn:schemas-upnp-org:service-1-0">
 <specVersion><major>1</major><minor>0</minor></specVersion>
 <actionList><action><name>GetProtocolInfo</name><argumentList>
  <argument><name>Source</name><direction>out</direction><relatedStateVariable>SourceProtocolInfo</relatedStateVariable></argument>
  <argument><name>Sink</name><direction>out</direction><relatedStateVariable>SinkProtocolInfo</relatedStateVariable></argument>
 </argumentList></action></actionList>
 <serviceStateTable>
  <stateVariable sendEvents="yes"><name>SourceProtocolInfo</name><dataType>string</dataType></stateVariable>
  <stateVariable sendEvents="yes"><name>SinkProtocolInfo</name><dataType>string</dataType></stateVariable>
 </serviceStateTable>
</scpd>"""

    fun browseSoapResponse(items: List<DlnaMediaItem>, totalMatches: Int): String =
        soapBrowseResponse(didl(items), items.size, totalMatches)

    fun browseContainersSoapResponse(containers: List<DlnaContainer>, totalMatches: Int): String =
        soapBrowseResponse(didlContainers(containers), containers.size, totalMatches)

    private fun soapBrowseResponse(result: String, numberReturned: Int, totalMatches: Int): String =
        """<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
 <s:Body><u:BrowseResponse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
  <Result>${xml(result)}</Result>
  <NumberReturned>${numberReturned}</NumberReturned>
  <TotalMatches>${totalMatches.coerceAtLeast(numberReturned)}</TotalMatches>
  <UpdateID>1</UpdateID>
 </u:BrowseResponse></s:Body>
</s:Envelope>"""

    fun getProtocolInfoSoapResponse(): String = """<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
 <s:Body><u:GetProtocolInfoResponse xmlns:u="urn:schemas-upnp-org:service:ConnectionManager:1">
  <Source>http-get:*:audio/mpeg:*,http-get:*:audio/flac:*,http-get:*:video/mp4:*,http-get:*:video/mpeg:*,http-get:*:image/jpeg:*</Source>
  <Sink></Sink>
 </u:GetProtocolInfoResponse></s:Body>
</s:Envelope>"""

    fun didl(items: List<DlnaMediaItem>): String = buildString {
        append("""<?xml version="1.0" encoding="utf-8"?><DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">""")
        items.forEach { item ->
            val category = item.category.lowercase(Locale.ROOT)
            val className = when (category) {
                "music" -> "object.item.audioItem.musicTrack"
                "video" -> "object.item.videoItem"
                "photo" -> "object.item.imageItem.photo"
                else -> "object.item"
            }
            append("<item id=\"").append(xml(item.id)).append("\" parentID=\"")
                .append(xml(item.parentId)).append("\" restricted=\"1\">")
            append("<dc:title>").append(xml(item.title)).append("</dc:title>")
            append("<upnp:class>").append(className).append("</upnp:class>")
            item.artist?.takeIf(String::isNotBlank)?.let {
                append("<upnp:artist>").append(xml(it)).append("</upnp:artist>")
            }
            item.album?.takeIf(String::isNotBlank)?.let {
                append("<upnp:album>").append(xml(it)).append("</upnp:album>")
            }
            append("<res protocolInfo=\"http-get:*:")
                .append(xml(item.mimeType.substringBefore(';').ifBlank { "application/octet-stream" }))
                .append(":*\" size=\"").append(item.sizeBytes.coerceAtLeast(0L)).append("\"")
            item.durationMs?.takeIf { it > 0L }?.let {
                append(" duration=\"").append(formatDuration(it)).append("\"")
            }
            append(">").append(xml(item.resourceUrl)).append("</res></item>")
        }
        append("</DIDL-Lite>")
    }

    fun didlContainers(containers: List<DlnaContainer>): String = buildString {
        append("""<?xml version="1.0" encoding="utf-8"?><DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">""")
        containers.forEach { container ->
            append("<container id=\"").append(xml(container.id)).append("\" parentID=\"")
                .append(xml(container.parentId)).append("\" restricted=\"1\" childCount=\"")
                .append(container.childCount.coerceAtLeast(0)).append("\">")
            append("<dc:title>").append(xml(container.title)).append("</dc:title>")
            append("<upnp:class>object.container.storageFolder</upnp:class></container>")
        }
        append("</DIDL-Lite>")
    }

    private fun Element.childText(name: String): String? =
        (0 until getElementsByTagName("*").length)
            .asSequence()
            .mapNotNull { getElementsByTagName("*").item(it) as? Element }
            .firstOrNull { it.tagName.substringAfter(':') == name }
            ?.textContent?.trim()

    private fun formatDuration(durationMs: Long): String {
        val totalSeconds = durationMs / 1_000L
        val hours = totalSeconds / 3_600L
        val minutes = (totalSeconds % 3_600L) / 60L
        val seconds = totalSeconds % 60L
        val millis = durationMs % 1_000L
        return String.format(Locale.ROOT, "%02d:%02d:%02d.%03d", hours, minutes, seconds, millis)
    }

    private fun xml(value: String): String = value
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&apos;")

    companion object {
        const val DEFAULT_PAGE_SIZE = 100
        const val MAX_PAGE_SIZE = 500
        const val MAX_SOAP_BODY_CHARS = 64 * 1024
        private const val MAX_OBJECT_ID_CHARS = 256
    }
}
