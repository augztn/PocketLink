package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import java.io.File
import java.net.URLEncoder
import java.text.ParsePosition
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

internal fun webDavXmlEscape(value: String): String {
    val xmlSafe = buildString {
        var index = 0
        while (index < value.length) {
            val codePoint = value.codePointAt(index)
            val allowed = codePoint == 0x9 || codePoint == 0xA || codePoint == 0xD ||
                codePoint in 0x20..0xD7FF ||
                codePoint in 0xE000..0xFFFD ||
                codePoint in 0x10000..0x10FFFF
            if (allowed) appendCodePoint(codePoint)
            index += Character.charCount(codePoint)
        }
    }
    return xmlSafe
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&apos;")
}

internal fun webDavEntityTag(length: Long, lastModified: Long): String =
    "W/\"${length.toString(16)}-${lastModified.toString(16)}\""

internal fun webDavIsNotModified(
    session: NanoHTTPD.IHTTPSession,
    entityTag: String,
    lastModified: Long
): Boolean {
    val ifNoneMatch = session.headers["if-none-match"]
    if (ifNoneMatch != null) {
        val current = entityTag.removePrefix("W/")
        return ifNoneMatch.split(',').any { candidate ->
            val value = candidate.trim()
            value == "*" || value.removePrefix("W/") == current
        }
    }
    val ifModifiedSince = session.headers["if-modified-since"] ?: return false
    val parser = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss zzz", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("GMT")
        isLenient = false
    }
    val position = ParsePosition(0)
    val date = parser.parse(ifModifiedSince, position) ?: return false
    if (position.index != ifModifiedSince.length) return false
    return lastModified / 1_000L <= date.time / 1_000L
}

internal fun webDavNotModifiedResponse(
    entityTag: String,
    lastModified: Long
): NanoHTTPD.Response =
    NanoHTTPD.newFixedLengthResponse(
        NanoHTTPD.Response.Status.lookup(304) ?: NanoHTTPD.Response.Status.OK,
        "text/plain; charset=utf-8",
        ""
    ).apply {
        addHeader("DAV", "1")
        addHeader("ETag", entityTag)
        addHeader("Last-Modified", webDavHttpDate(lastModified))
        addHeader("Cache-Control", "private, no-cache")
    }

internal fun webDavHttpDate(timestamp: Long): String =
    SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("GMT")
    }.format(Date(timestamp))

/**
 * Read-only WebDAV view of PocketLink's existing internal shared-storage root.
 *
 * Authentication and peer filtering remain owned by NativeApiServer. This
 * adapter deliberately exposes no write methods and resolves every path through
 * InternalStorageAccess so canonical-path containment remains authoritative.
 */
internal class NativeWebDavRoutes(
    private val isEnabled: () -> Boolean,
    private val isReadEnabled: () -> Boolean = { true },
    private val resolveInternal: (String) -> File?,
    private val internalRoot: () -> File,
    private val fileResponse: (File, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response,
    private val mimeFor: (String) -> String
) {
    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (session.uri != DAV_ROOT && !session.uri.startsWith("$DAV_ROOT/")) return null
        if (!isEnabled()) return response(NanoHTTPD.Response.Status.NOT_FOUND, "WebDAV is disabled")

        return when (session.method) {
            NanoHTTPD.Method.OPTIONS -> options()
            NanoHTTPD.Method.PROPFIND -> if (isReadEnabled()) propfind(session) else readDisabled()
            NanoHTTPD.Method.GET, NanoHTTPD.Method.HEAD -> if (isReadEnabled()) read(session) else readDisabled()
            else -> methodNotAllowed()
        }
    }

    private fun options() = response(NanoHTTPD.Response.Status.OK, "").apply {
        addHeader("DAV", "1")
        addHeader("Allow", ALLOW)
        addHeader("MS-Author-Via", "DAV")
    }

    private fun propfind(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val depth = session.headers["depth"]?.trim()?.lowercase(Locale.ROOT) ?: "infinity"
        if (depth !in setOf("0", "1")) {
            return response(NanoHTTPD.Response.Status.FORBIDDEN, "Only WebDAV Depth 0 and 1 are supported")
        }
        val relative = relativePath(session.uri) ?: return badRequest()
        val target = resolveInternal(relative) ?: return notFound()
        if (!target.exists() || !target.canRead()) return notFound()

        val entries = mutableListOf(target)
        if (depth == "1" && target.isDirectory) {
            var listingTooLarge = false
            val children = try {
                java.nio.file.Files.newDirectoryStream(target.toPath()).use { directory ->
                    val bounded = ArrayList<File>(MAX_DIRECTORY_ENTRIES)
                    for (entry in directory) {
                        if (bounded.size == MAX_DIRECTORY_ENTRIES) {
                            listingTooLarge = true
                            break
                        }
                        bounded.add(entry.toFile())
                    }
                    bounded
                }
            } catch (_: Exception) {
                return response(
                    NanoHTTPD.Response.Status.FORBIDDEN,
                    "Directory cannot be listed"
                )
            }
            if (listingTooLarge) {
                return response(
                    NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE,
                    "Directory contains too many entries for one WebDAV listing"
                )
            }
            val root = internalRoot().canonicalFile
            children.asSequence()
                .filter { child ->
                    val rel = relativeToRoot(root, child)
                    rel != null && resolveInternal(rel) != null && child.canRead()
                }
                .sortedBy { it.name.lowercase(Locale.ROOT) }
                .forEach { entries.add(it) }
        }

        val body = buildString {
            append("<?xml version=\"1.0\" encoding=\"utf-8\"?>")
            append("<D:multistatus xmlns:D=\"DAV:\">")
            entries.forEach { item ->
                val itemRelative = relativeToRoot(internalRoot().canonicalFile, item) ?: return@forEach
                append("<D:response><D:href>")
                append(xmlEscape(href(itemRelative, item.isDirectory)))
                append("</D:href><D:propstat><D:prop>")
                append("<D:displayname>").append(xmlEscape(item.name.ifBlank { "PocketLink" })).append("</D:displayname>")
                if (item.isDirectory) {
                    append("<D:resourcetype><D:collection/></D:resourcetype>")
                } else {
                    append("<D:resourcetype/>")
                    append("<D:getcontentlength>").append(item.length()).append("</D:getcontentlength>")
                    append("<D:getcontenttype>").append(xmlEscape(mimeFor(item.name))).append("</D:getcontenttype>")
                }
                append("<D:getlastmodified>").append(httpDate(item.lastModified())).append("</D:getlastmodified>")
                append("<D:getetag>").append(webDavEntityTag(if (item.isDirectory) 0L else item.length(), item.lastModified())).append("</D:getetag>")
                append("</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")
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
        val relative = relativePath(session.uri) ?: return badRequest()
        val target = resolveInternal(relative) ?: return notFound()
        if (!target.exists() || !target.isFile || !target.canRead()) {
            return if (target.isDirectory) methodNotAllowed() else notFound()
        }
        val lastModified = target.lastModified()
        val entityTag = webDavEntityTag(target.length(), lastModified)
        if (webDavIsNotModified(session, entityTag, lastModified)) {
            return webDavNotModifiedResponse(entityTag, lastModified)
        }
        val response = fileResponse(target, session)
        if (session.method == NanoHTTPD.Method.HEAD) response.setRequestMethod(NanoHTTPD.Method.HEAD)
        response.addHeader("DAV", "1")
        response.addHeader("ETag", entityTag)
        response.addHeader("Last-Modified", webDavHttpDate(lastModified))
        return response
    }

    private fun relativePath(uri: String): String? {
        if (uri != DAV_ROOT && !uri.startsWith("$DAV_ROOT/")) return null
        val raw = uri.removePrefix(DAV_ROOT).trimStart('/')
        if (raw.isEmpty()) return ""
        // Collection hrefs conventionally end in '/'. Remove exactly one
        // terminal separator while preserving empty interior path segments.
        val path = raw.removeSuffix("/")
        if (path.isEmpty()) return ""
        val segments = try {
            path.split('/').map { segment ->
                java.net.URLDecoder.decode(segment.replace("+", "%2B"), Charsets.UTF_8.name())
            }
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (segments.any {
                it.isEmpty() || it == "." || it == ".." ||
                    it.contains('/') || it.contains('\\') ||
                    it.any { character -> Character.isISOControl(character) }
            }) return null
        return segments.joinToString("/")
    }

    private fun relativeToRoot(root: File, item: File): String? {
        val canonical = runCatching { item.canonicalFile }.getOrNull() ?: return null
        val prefix = root.path + File.separator
        if (!canonical.path.startsWith(prefix)) return if (canonical == root) "" else null
        return canonical.path.removePrefix(prefix).replace(File.separatorChar, '/')
    }

    private fun href(relative: String, directory: Boolean): String {
        val encoded = relative.split('/').filter { it.isNotEmpty() }
            .joinToString("/") { URLEncoder.encode(it, Charsets.UTF_8.name()).replace("+", "%20") }
        return buildString {
            append(DAV_ROOT).append('/')
            append(encoded)
            if (directory && !endsWith("/")) append('/')
        }
    }

    private fun httpDate(timestamp: Long): String =
        SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("GMT")
        }.format(Date(timestamp))

    private fun xmlEscape(value: String): String = webDavXmlEscape(value)

    private fun readDisabled() = response(NanoHTTPD.Response.Status.FORBIDDEN, "WebDAV read access is disabled in Host settings")
    private fun badRequest() = response(NanoHTTPD.Response.Status.BAD_REQUEST, "Invalid WebDAV path")
    private fun notFound() = response(NanoHTTPD.Response.Status.NOT_FOUND, "File or directory not found")
    private fun methodNotAllowed() = response(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "WebDAV is read-only")
        .apply { addHeader("Allow", ALLOW) }

    private fun response(status: NanoHTTPD.Response.Status, message: String) =
        NanoHTTPD.newFixedLengthResponse(status, "text/plain; charset=utf-8", message)
            .apply {
                addHeader("DAV", "1")
                addHeader("X-Content-Type-Options", "nosniff")
            }

    companion object {
        const val DAV_ROOT = "/dav"
        const val ENABLED_PREFERENCE = "webdav_enabled"
        const val READ_ENABLED_PREFERENCE = "webdav_read_enabled"
        const val WRITE_ENABLED_PREFERENCE = "webdav_write_enabled"
        private const val ALLOW = "OPTIONS, PROPFIND, GET, HEAD"
        private const val MAX_DIRECTORY_ENTRIES = 2_000
    }
}
