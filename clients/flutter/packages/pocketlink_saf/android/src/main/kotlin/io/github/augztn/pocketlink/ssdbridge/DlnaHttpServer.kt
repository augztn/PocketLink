package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import java.io.IOException
import java.util.UUID

internal data class DlnaBrowseResult(
    val items: List<DlnaMediaItem> = emptyList(),
    val containers: List<DlnaContainer> = emptyList(),
    val totalMatches: Int
)

/**
 * Separate LAN-only HTTP endpoint for UPnP/DLNA. It is intentionally not
 * mounted on NativeApiServer: enabling DLNA never relaxes port 8000's
 * loopback/Tailscale authentication and network policy.
 */
internal class DlnaHttpServer(
    private val port: Int = DEFAULT_PORT,
    private val udn: String,
    private val localAddress: String,
    private val browse: (DlnaBrowseRequest, String) -> DlnaBrowseResult?,
    private val serveMedia: (String, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response?
) : NanoHTTPD("0.0.0.0", port) {
    private val directory = DlnaContentDirectory()
    private val baseUrl = "http://$localAddress:$port"

    override fun serve(session: IHTTPSession): Response {
        if (!NetworkAccessPolicy.allowsLocalNetworkPeer(session.remoteIpAddress)) {
            return text(Response.Status.FORBIDDEN, "DLNA is restricted to local private networks")
        }
        return when {
            session.uri == "/dlna/device.xml" && session.method == Method.GET ->
                xml(directory.deviceDescription(baseUrl, udn, FRIENDLY_NAME))
            session.uri == "/dlna/ContentDirectory.xml" && session.method == Method.GET ->
                xml(directory.contentDirectoryScpd())
            session.uri == "/dlna/ConnectionManager.xml" && session.method == Method.GET ->
                xml(directory.connectionManagerScpd())
            session.uri == "/dlna/ContentDirectory/control" && session.method == Method.POST ->
                contentDirectoryControl(session)
            session.uri == "/dlna/ConnectionManager/control" && session.method == Method.POST ->
                connectionManagerControl(session)
            session.uri.startsWith("/media/") &&
                (session.method == Method.GET || session.method == Method.HEAD) ->
                serveMedia(session.uri.removePrefix("/media/"), session)
                    ?: text(Response.Status.NOT_FOUND, "Media item is unavailable")
            session.method == Method.OPTIONS -> options()
            else -> text(Response.Status.NOT_FOUND, "DLNA resource not found")
        }
    }

    private fun contentDirectoryControl(session: IHTTPSession): Response {
        val action = soapAction(session) ?: return text(Response.Status.BAD_REQUEST, "SOAPAction is required")
        if (action != "Browse") return soapFault(401, "Invalid Action")
        val body = readSoapBody(session) ?: return text(Response.Status.BAD_REQUEST, "Invalid SOAP request")
        val request = directory.parseBrowseRequest(body)
            ?: return soapFault(402, "Invalid Args")
        val result = browse(request, baseUrl) ?: return soapFault(701, "No Such Object")
        val responseBody = if (result.containers.isNotEmpty()) {
            directory.browseContainersSoapResponse(result.containers, result.totalMatches)
        } else {
            directory.browseSoapResponse(result.items, result.totalMatches)
        }
        return xml(responseBody).apply {
            addHeader("EXT", "")
            addHeader("Cache-Control", "no-store")
        }
    }

    private fun connectionManagerControl(session: IHTTPSession): Response {
        val action = soapAction(session) ?: return text(Response.Status.BAD_REQUEST, "SOAPAction is required")
        if (action != "GetProtocolInfo") return soapFault(401, "Invalid Action")
        return xml(directory.getProtocolInfoSoapResponse()).apply { addHeader("EXT", "") }
    }

    private fun readSoapBody(session: IHTTPSession): String? {
        val length = session.headers["content-length"]?.toLongOrNull() ?: return null
        if (length !in 1..DlnaContentDirectory.MAX_SOAP_BODY_CHARS.toLong()) return null
        val files = HashMap<String, String>()
        return try {
            session.parseBody(files)
            files["postData"]?.takeIf { it.length <= DlnaContentDirectory.MAX_SOAP_BODY_CHARS }
        } catch (_: IOException) {
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun soapAction(session: IHTTPSession): String? {
        val raw = session.headers["soapaction"]?.trim()?.trim('"') ?: return null
        return raw.substringAfterLast('#').takeIf { it.matches(Regex("[A-Za-z]{1,40}")) }
    }

    private fun soapFault(code: Int, description: String): Response {
        val body = """<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
 <s:Body><s:Fault><faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring>
  <detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>$code</errorCode><errorDescription>$description</errorDescription></UPnPError></detail>
 </s:Fault></s:Body>
</s:Envelope>"""
        return xml(body, Response.Status.BAD_REQUEST)
    }

    private fun options() = text(Response.Status.OK, "").apply {
        addHeader("Allow", "GET, HEAD, POST, OPTIONS")
        addHeader("Accept-Ranges", "bytes")
    }

    private fun xml(body: String, status: Response.Status = Response.Status.OK) =
        newFixedLengthResponse(status, "text/xml; charset=utf-8", body).apply {
            addHeader("X-Content-Type-Options", "nosniff")
            addHeader("Cache-Control", "no-store")
        }

    private fun text(status: Response.Status, body: String) =
        newFixedLengthResponse(status, "text/plain; charset=utf-8", body)
            .apply { addHeader("X-Content-Type-Options", "nosniff") }

    companion object {
        const val DEFAULT_PORT = 8200
        const val FRIENDLY_NAME = "PocketLink Media Server"
    }
}
