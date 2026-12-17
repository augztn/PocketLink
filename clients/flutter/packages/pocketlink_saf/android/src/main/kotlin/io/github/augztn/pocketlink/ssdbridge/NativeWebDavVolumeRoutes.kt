package io.github.augztn.pocketlink.ssdbridge

import androidx.documentfile.provider.DocumentFile
import fi.iki.elonen.NanoHTTPD
import java.net.URLEncoder
import java.net.URLDecoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Read-only WebDAV adapter for user-granted SAF volumes.
 *
 * Kept on a separate URL namespace so existing /dav/ internal-storage paths
 * are unchanged and a real internal folder can never be shadowed by a virtual
 * volume directory. Host authentication and peer policy run before dispatch.
 */
internal class NativeWebDavVolumeRoutes(
    private val isEnabled: () -> Boolean,
    private val resolveRoot: (String) -> DocumentFile?,
    private val fileResponse: (String, String, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response,
    private val mimeFor: (String) -> String
) {
    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (session.uri != DAV_ROOT && !session.uri.startsWith("$DAV_ROOT/")) return null
        if (!isEnabled()) return response(NanoHTTPD.Response.Status.NOT_FOUND, "WebDAV is disabled")

        return when (session.method) {
            NanoHTTPD.Method.OPTIONS -> options()
            NanoHTTPD.Method.PROPFIND -> propfind(session)
            NanoHTTPD.Method.GET, NanoHTTPD.Method.HEAD -> read(session)
            else -> methodNotAllowed()
        }
    }

    private fun options() = response(NanoHTTPD.Response.Status.OK, "").apply {
        addHeader("DAV", "1")
        addHeader("Allow", ALLOW)
        addHeader("MS-Author-Via", "DAV")
    }

    private fun propfind(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val depth = session.headers["depth"]?.trim()?.lowercase(Locale.ROOT) ?: "1"
        if (depth !in setOf("0", "1")) {
            return response(NanoHTTPD.Response.Status.FORBIDDEN, "Only WebDAV Depth 0 and 1 are supported")
        }
        val location = parseLocation(session.uri) ?: return badRequest()
        val root = resolveRoot(location.volume) ?: return notFound()
        val target = resolveDocument(root, location.relative) ?: return notFound()
        if (!safeRead(target)) return notFound()

        val entries = mutableListOf(target)
        if (depth == "1" && target.isDirectory) {
            val children = try {
                target.listFiles().asSequence()
                    .filter { child -> safeRead(child) && !child.name.orEmpty().startsWith(".") }
                    .take(MAX_DIRECTORY_ENTRIES + 1)
                    .toList()
            } catch (_: Exception) {
                return response(NanoHTTPD.Response.Status.FORBIDDEN, "Storage directory cannot be listed")
            }
            if (children.size > MAX_DIRECTORY_ENTRIES) {
                return response(
                    NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE,
                    "Directory contains too many entries for one WebDAV listing"
                )
            }
            entries.addAll(children.sortedBy { it.name.orEmpty().lowercase(Locale.ROOT) })
        }

        val body = buildString {
            append("<?xml version=\"1.0\" encoding=\"utf-8\"?>")
            append("<D:multistatus xmlns:D=\"DAV:\">")
            entries.forEachIndexed { index, item ->
                val relative = if (index == 0) location.relative else joinPath(location.relative, item.name.orEmpty())
                append("<D:response><D:href>")
                append(xmlEscape(href(location.volume, relative, item.isDirectory)))
                append("</D:href><D:propstat><D:prop>")
                append("<D:displayname>").append(xmlEscape(item.name ?: location.volume)).append("</D:displayname>")
                if (item.isDirectory) {
                    append("<D:resourcetype><D:collection/></D:resourcetype>")
                } else {
                    append("<D:resourcetype/>")
                    append("<D:getcontentlength>").append(item.length()).append("</D:getcontentlength>")
                    append("<D:getcontenttype>").append(xmlEscape(item.type?.takeIf { it.isNotBlank() } ?: mimeFor(item.name.orEmpty()))).append("</D:getcontenttype>")
                }
                append("<D:getlastmodified>").append(httpDate(item.lastModified())).append("</D:getlastmodified>")
                append("</D:prop></D:propstat></D:response>")
            }
            append("</D:multistatus>")
        }
        return NanoHTTPD.newFixedLengthResponse(
            NanoHTTPD.Response.Status.lookup(207) ?: NanoHTTPD.Response.Status.OK,
            "application/xml; charset=utf-8",
            body
        ).apply {
            addHeader("DAV", "1")
            addHeader("Cache-Control", "no-store")
        }
    }

    private fun read(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val location = parseLocation(session.uri) ?: return badRequest()
        val root = resolveRoot(location.volume) ?: return notFound()
        val item = resolveDocument(root, location.relative) ?: return notFound()
        if (!safeRead(item)) return notFound()
        if (item.isDirectory) return methodNotAllowed()
        if (!item.isFile) return notFound()
        val response = try {
            fileResponse(location.volume, location.relative, session)
        } catch (_: Exception) {
            return notFound()
        }
        if (session.method == NanoHTTPD.Method.HEAD) response.setRequestMethod(NanoHTTPD.Method.HEAD)
        response.addHeader("DAV", "1")
        return response
    }

    private fun parseLocation(uri: String): Location? {
        if (uri != DAV_ROOT && !uri.startsWith("$DAV_ROOT/")) return null
        val parts = uri.removePrefix("$DAV_ROOT/").trimEnd('/').split('/')
        if (parts.isEmpty()) return null
        val volume = parts.first()
        if (!VOLUME_ID.matches(volume)) return null
        val pathParts = try {
            parts.drop(1).map { segment ->
                URLDecoder.decode(segment.replace("+", "%2B"), Charsets.UTF_8.name())
            }
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (pathParts.any {
                it.isEmpty() || it == "." || it == ".." ||
                    it.contains('/') || it.contains('\\') || it.any { character -> Character.isISOControl(character) }
            }) return null
        return Location(volume, pathParts.joinToString("/"))
    }

    private fun resolveDocument(root: DocumentFile, relative: String): DocumentFile? {
        var current = root
        if (relative.isBlank()) return current
        for (segment in relative.split('/')) {
            if (segment.isBlank() || segment == "." || segment == ".." || segment.contains('\\')) return null
            current = try { current.findFile(segment) } catch (_: Exception) { null } ?: return null
        }
        return current
    }

    private fun safeRead(item: DocumentFile): Boolean = try {
        item.exists() && item.canRead()
    } catch (_: Exception) {
        false
    }

    private fun joinPath(parent: String, name: String): String =
        if (parent.isBlank()) name else "$parent/$name"

    private fun href(volume: String, relative: String, directory: Boolean): String {
        val encoded = relative.split('/').filter(String::isNotEmpty)
            .joinToString("/") { URLEncoder.encode(it, Charsets.UTF_8.name()).replace("+", "%20") }
        return buildString {
            append(DAV_ROOT).append('/').append(volume)
            if (encoded.isNotEmpty()) append('/').append(encoded)
            if (directory && !endsWith("/")) append('/')
        }
    }

    private fun httpDate(timestamp: Long): String =
        SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("GMT")
        }.format(Date(timestamp))

    private fun xmlEscape(value: String): String = value
        .replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        .replace("\"", "&quot;").replace("'", "&apos;")

    private fun badRequest() = response(NanoHTTPD.Response.Status.BAD_REQUEST, "Invalid WebDAV volume path")
    private fun notFound() = response(NanoHTTPD.Response.Status.NOT_FOUND, "Storage volume or item is unavailable")
    private fun methodNotAllowed() = response(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "WebDAV is read-only")
        .apply { addHeader("Allow", ALLOW) }

    private fun response(status: NanoHTTPD.Response.Status, message: String) =
        NanoHTTPD.newFixedLengthResponse(status, "text/plain; charset=utf-8", message).apply {
            addHeader("DAV", "1")
            addHeader("X-Content-Type-Options", "nosniff")
        }

    private data class Location(val volume: String, val relative: String)

    companion object {
        const val DAV_ROOT = "/dav-volumes"
        private const val ALLOW = "OPTIONS, PROPFIND, GET, HEAD"
        private const val MAX_DIRECTORY_ENTRIES = 2_000
        private val VOLUME_ID = Regex("(?:usb1|usb2|usb-[a-f0-9]{16}|usb-manual-[a-f0-9]{16})")
    }
}
