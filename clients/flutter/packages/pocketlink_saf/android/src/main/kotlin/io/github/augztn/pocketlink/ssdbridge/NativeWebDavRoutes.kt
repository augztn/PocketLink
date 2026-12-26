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
 * WebDAV view of PocketLink's existing internal shared-storage root.
 *
 * Writes are opt-in and limited to bounded PUT, MKCOL and DELETE operations.
 * Authentication and peer filtering remain owned by NativeApiServer. Every
 * path is resolved through InternalStorageAccess so canonical-path containment
 * remains authoritative.
 */
internal class NativeWebDavRoutes(
    private val isEnabled: () -> Boolean,
    private val isReadEnabled: () -> Boolean = { true },
    private val isWriteEnabled: () -> Boolean = { false },
    private val resolveInternal: (String) -> File?,
    private val internalRoot: () -> File,
    private val fileResponse: (File, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response,
    private val mimeFor: (String) -> String,
    private val markMediaIndexDirty: () -> Unit = {},
    private val mutationLock: Any = Any()
) {
    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (session.uri != DAV_ROOT && !session.uri.startsWith("$DAV_ROOT/")) return null
        if (!isEnabled()) return response(NanoHTTPD.Response.Status.NOT_FOUND, "WebDAV is disabled")

        return when (session.method) {
            NanoHTTPD.Method.OPTIONS -> options()
            NanoHTTPD.Method.PROPFIND -> if (isReadEnabled()) propfind(session) else readDisabled()
            NanoHTTPD.Method.GET, NanoHTTPD.Method.HEAD -> if (isReadEnabled()) read(session) else readDisabled()
            NanoHTTPD.Method.PUT -> if (isWriteEnabled()) put(session) else writeDisabled()
            NanoHTTPD.Method.DELETE -> if (isWriteEnabled()) delete(session) else writeDisabled()
            NanoHTTPD.Method.MOVE -> if (isWriteEnabled()) move(session) else writeDisabled()
            else -> when (session.method.name) {
                "MKCOL" -> if (isWriteEnabled()) makeCollection(session) else writeDisabled()
                else -> methodNotAllowed()
            }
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


    /** Bounded, atomic WebDAV upload. */
    private fun put(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response = synchronized(mutationLock) {
        val relative = relativePath(session.uri) ?: return@synchronized badRequest()
        if (relative.isBlank()) return@synchronized badRequest()
        val length = session.headers["content-length"]?.toLongOrNull()
            ?: return@synchronized response(NanoHTTPD.Response.Status.lookup(411) ?: NanoHTTPD.Response.Status.BAD_REQUEST, "Content-Length is required")
        if (length < 0 || length > MAX_UPLOAD_BYTES) {
            return@synchronized response(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "WebDAV upload exceeds the configured limit")
        }
        val target = resolveInternal(relative) ?: return@synchronized notFound()
        val parent = target.parentFile ?: return@synchronized badRequest()
        val parentPath = relative.substringBeforeLast('/', "")
        val safeParent = resolveInternal(parentPath)
        if (safeParent == null || safeParent.canonicalFile != parent.canonicalFile || !parent.isDirectory) {
            return@synchronized notFound()
        }
        if (target.exists() && !target.isFile) {
            return@synchronized response(NanoHTTPD.Response.Status.lookup(409) ?: NanoHTTPD.Response.Status.BAD_REQUEST, "A directory already exists at this path")
        }
        val ifNoneMatch = session.headers["if-none-match"]
        if (target.exists() && ifNoneMatch?.trim() == "*") {
            return@synchronized response(NanoHTTPD.Response.Status.lookup(412) ?: NanoHTTPD.Response.Status.BAD_REQUEST, "If-None-Match precondition failed")
        }
        val ifMatch = session.headers["if-match"]
        if (ifMatch != null && (!target.isFile || ifMatch != webDavEntityTag(target.length(), target.lastModified()))) {
            return@synchronized response(NanoHTTPD.Response.Status.lookup(412) ?: NanoHTTPD.Response.Status.BAD_REQUEST, "If-Match precondition failed")
        }
        val staging = File(parent, ".pocketlink-webdav-${java.util.UUID.randomUUID()}.part")
        try {
            java.io.FileOutputStream(staging).use { output ->
                val input = session.inputStream
                val buffer = ByteArray(COPY_BUFFER_BYTES)
                var remaining = length
                while (remaining > 0) {
                    val count = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                    if (count < 0) return@synchronized response(NanoHTTPD.Response.Status.BAD_REQUEST, "Upload body ended before Content-Length")
                    output.write(buffer, 0, count)
                    remaining -= count
                }
                output.fd.sync()
            }
            try {
                if (target.exists()) {
                    java.nio.file.Files.move(staging.toPath(), target.toPath(),
                        java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                } else {
                    java.nio.file.Files.move(staging.toPath(), target.toPath(),
                        java.nio.file.StandardCopyOption.ATOMIC_MOVE)
                }
            } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
                if (target.exists()) {
                    java.nio.file.Files.move(staging.toPath(), target.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                } else {
                    java.nio.file.Files.move(staging.toPath(), target.toPath())
                }
            }
            markMediaIndexDirty()
            response(NanoHTTPD.Response.Status.NO_CONTENT, "").apply {
                addHeader("DAV", "1")
                addHeader("ETag", webDavEntityTag(target.length(), target.lastModified()))
            }
        } catch (_: Exception) {
            response(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not store WebDAV upload")
        } finally {
            staging.delete()
        }
    }

    private fun makeCollection(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response = synchronized(mutationLock) {
        val relative = relativePath(session.uri) ?: return@synchronized badRequest()
        if (relative.isBlank()) return@synchronized response(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Cannot create the storage root")
        val parentPath = relative.substringBeforeLast('/', "")
        val name = relative.substringAfterLast('/')
        if (name.isBlank()) return@synchronized badRequest()
        val parent = resolveInternal(parentPath) ?: return@synchronized notFound()
        if (!parent.isDirectory || !parent.canWrite()) return@synchronized notFound()
        val target = File(parent, name)
        if (target.exists()) return@synchronized response(NanoHTTPD.Response.Status.lookup(405) ?: NanoHTTPD.Response.Status.BAD_REQUEST, "Collection already exists")
        if (!target.mkdir()) return@synchronized response(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not create collection")
        markMediaIndexDirty()
        response(NanoHTTPD.Response.Status.CREATED, "").apply { addHeader("DAV", "1") }
    }

    private fun delete(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response = synchronized(mutationLock) {
        val relative = relativePath(session.uri) ?: return@synchronized badRequest()
        if (relative.isBlank()) return@synchronized response(NanoHTTPD.Response.Status.FORBIDDEN, "Cannot delete the storage root")
        val target = resolveInternal(relative) ?: return@synchronized notFound()
        if (!target.exists()) return@synchronized notFound()
        if (target.isDirectory && target.list()?.isNotEmpty() == true) {
            return@synchronized response(NanoHTTPD.Response.Status.lookup(409) ?: NanoHTTPD.Response.Status.BAD_REQUEST, "Collection is not empty")
        }
        if (!target.delete()) return@synchronized response(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not delete item")
        markMediaIndexDirty()
        response(NanoHTTPD.Response.Status.NO_CONTENT, "").apply { addHeader("DAV", "1") }
    }

    /** Move/rename within the same WebDAV root; never crosses a storage volume. */
    private fun move(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response = synchronized(mutationLock) {
        val sourceRelative = relativePath(session.uri) ?: return@synchronized badRequest()
        if (sourceRelative.isBlank()) {
            return@synchronized response(NanoHTTPD.Response.Status.FORBIDDEN, "Cannot move the storage root")
        }
        val destinationHeader = session.headers["destination"]
            ?: return@synchronized badRequest()
        val destinationUri = try {
            java.net.URI(destinationHeader)
        } catch (_: java.net.URISyntaxException) {
            return@synchronized badRequest()
        }
        if (destinationUri.rawQuery != null || destinationUri.rawFragment != null ||
            destinationUri.rawUserInfo != null) return@synchronized badRequest()
        if (destinationUri.isAbsolute) {
            val host = session.headers["host"] ?: return@synchronized badRequest()
            if (destinationUri.scheme?.lowercase(Locale.ROOT) !in setOf("http", "https") ||
                destinationUri.rawAuthority?.equals(host, ignoreCase = true) != true) {
                return@synchronized response(NanoHTTPD.Response.Status.FORBIDDEN, "MOVE destination must use this WebDAV server")
            }
        } else if (destinationUri.rawAuthority != null || !destinationUri.rawPath.startsWith("/")) {
            return@synchronized badRequest()
        }
        val destinationPath = destinationUri.rawPath ?: return@synchronized badRequest()
        val destinationRelative = relativePath(destinationPath) ?: return@synchronized badRequest()
        if (destinationRelative.isBlank()) return@synchronized badRequest()
        if (destinationRelative == sourceRelative) {
            return@synchronized response(NanoHTTPD.Response.Status.CONFLICT, "MOVE source and destination are identical")
        }
        val source = resolveInternal(sourceRelative) ?: return@synchronized notFound()
        if (!source.exists()) return@synchronized notFound()
        val destination = resolveInternal(destinationRelative) ?: return@synchronized notFound()
        val destinationParentRelative = destinationRelative.substringBeforeLast('/', "")
        val destinationParent = resolveInternal(destinationParentRelative) ?: return@synchronized notFound()
        val actualParent = destination.parentFile ?: return@synchronized badRequest()
        if (!destinationParent.isDirectory || !destinationParent.canWrite() ||
            destinationParent.canonicalFile != actualParent.canonicalFile) {
            return@synchronized notFound()
        }
        val canonicalSource = source.canonicalFile
        val canonicalDestination = destination.canonicalFile
        if (canonicalSource == canonicalDestination) {
            return@synchronized response(NanoHTTPD.Response.Status.CONFLICT, "MOVE source and destination are identical")
        }
        if (source.isDirectory && canonicalDestination.path.startsWith(canonicalSource.path + File.separator)) {
            return@synchronized response(NanoHTTPD.Response.Status.CONFLICT, "Cannot move a collection into itself")
        }
        val overwrite = session.headers["overwrite"]?.trim()?.equals("F", ignoreCase = true) != true
        val destinationExists = destination.exists()
        if (destinationExists && (!overwrite || source.isDirectory || destination.isDirectory)) {
            return@synchronized response(
                NanoHTTPD.Response.Status.PRECONDITION_FAILED,
                "MOVE destination already exists or cannot be safely overwritten"
            )
        }
        try {
            val options = if (destinationExists) {
                arrayOf(
                    java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                    java.nio.file.StandardCopyOption.REPLACE_EXISTING
                )
            } else {
                arrayOf(java.nio.file.StandardCopyOption.ATOMIC_MOVE)
            }
            try {
                java.nio.file.Files.move(source.toPath(), destination.toPath(), *options)
            } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
                if (destinationExists) {
                    java.nio.file.Files.move(source.toPath(), destination.toPath(),
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING)
                } else {
                    java.nio.file.Files.move(source.toPath(), destination.toPath())
                }
            }
            markMediaIndexDirty()
            response(
                if (destinationExists) NanoHTTPD.Response.Status.NO_CONTENT else NanoHTTPD.Response.Status.CREATED,
                ""
            ).apply { addHeader("DAV", "1") }
        } catch (_: Exception) {
            response(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not move WebDAV resource")
        }
    }

    private fun writeDisabled() = response(
        NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED,
        "WebDAV is read-only; enable write access in Host settings to modify resources"
    ).apply { addHeader("Allow", READ_ONLY_ALLOW) }

    private fun notFound() = response(NanoHTTPD.Response.Status.NOT_FOUND, "File or directory not found")
    private fun readDisabled() = response(NanoHTTPD.Response.Status.FORBIDDEN, "WebDAV read access is disabled in Host settings")
    private fun badRequest() = response(NanoHTTPD.Response.Status.BAD_REQUEST, "Invalid WebDAV path")
    private fun methodNotAllowed() = response(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "WebDAV method is not allowed for this resource")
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
        private const val ALLOW = "OPTIONS, PROPFIND, GET, HEAD, PUT, DELETE, MKCOL, MOVE"
        private const val READ_ONLY_ALLOW = "OPTIONS, PROPFIND, GET, HEAD"
        private const val MAX_DIRECTORY_ENTRIES = 2_000
        private const val MAX_UPLOAD_BYTES = 128L * 1024L * 1024L
        private const val COPY_BUFFER_BYTES = 64 * 1024
    }
}
