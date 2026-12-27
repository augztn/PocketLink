package io.github.augztn.pocketlink.ssdbridge

import androidx.documentfile.provider.DocumentFile
import fi.iki.elonen.NanoHTTPD
import java.net.URLEncoder
import java.net.URLDecoder
import java.io.File
import java.io.FileInputStream
import java.io.OutputStream
import java.util.UUID
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Provider-aware WebDAV adapter for user-granted SAF volumes. Writes are opt-in and staged where
 * the provider supports same-directory rename.
 *
 * Kept on a separate URL namespace so existing /dav/ internal-storage paths
 * are unchanged and a real internal folder can never be shadowed by a virtual
 * volume directory. Host authentication and peer policy run before dispatch.
 */
internal fun hasDuplicateWebDavNames(names: List<String>): Boolean =
    names.size != names.toSet().size

internal class NativeWebDavVolumeRoutes(
    private val isEnabled: () -> Boolean,
    private val isReadEnabled: () -> Boolean = { true },
    private val resolveRoot: (String) -> DocumentFile?,
    private val fileResponse: (String, String, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response,
    private val mimeFor: (String) -> String,
    private val isWriteEnabled: () -> Boolean = { false },
    private val openOutputStream: ((DocumentFile) -> OutputStream?)? = null,
    private val markMediaIndexDirty: () -> Unit = {},
    private val mutationLock: Any = Any(),
    private val resolvedFileResponse: ((DocumentFile, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response)? = null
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
            NanoHTTPD.Method.MKCOL -> if (isWriteEnabled()) makeCollection(session) else writeDisabled()
            else -> methodNotAllowed()
        }
    }

    private fun options() = response(NanoHTTPD.Response.Status.OK, "").apply {
        addHeader("DAV", "1")
        addHeader("Allow", allowedMethods())
        addHeader("MS-Author-Via", "DAV")
    }

    private fun propfind(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val depth = session.headers["depth"]?.trim()?.lowercase(Locale.ROOT) ?: "infinity"
        if (depth !in setOf("0", "1")) {
            return response(NanoHTTPD.Response.Status.FORBIDDEN, "Only WebDAV Depth 0 and 1 are supported")
        }
        val location = parseLocation(session.uri) ?: return badRequest()
        val root = resolveRoot(location.volume) ?: return notFound()
        val target = resolveDocument(root, location.relative) ?: return notFound()
        val entries = try {
            val targetMetadata = metadata(target) ?: return notFound()
            val result = mutableListOf(targetMetadata)
            if (depth == "1" && targetMetadata.isDirectory) {
                val children = target.listFiles().asSequence()
                    .filter(::safeRead)
                    .map { child -> metadata(child) ?: throw IllegalStateException("SAF metadata unavailable") }
                    .filter { child -> !child.name.startsWith(".") }
                    .take(MAX_DIRECTORY_ENTRIES + 1)
                    .toList()
                if (hasDuplicateWebDavNames(children.map { it.name })) {
                    return response(
                        NanoHTTPD.Response.Status.lookup(409) ?: NanoHTTPD.Response.Status.BAD_REQUEST,
                        "Directory contains duplicate SAF display names; use a storage provider with unique child names"
                    )
                }
                if (children.size > MAX_DIRECTORY_ENTRIES) {
                    return response(
                        NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE,
                        "Directory contains too many entries for one WebDAV listing"
                    )
                }
                result.addAll(children.sortedBy { it.name.lowercase(Locale.ROOT) })
            }
            result
        } catch (_: Exception) {
            return response(NanoHTTPD.Response.Status.FORBIDDEN, "Storage metadata cannot be read")
        }

        val body = buildString {
            append("<?xml version=\"1.0\" encoding=\"utf-8\"?>")
            append("<D:multistatus xmlns:D=\"DAV:\">")
            entries.forEachIndexed { index, item ->
                val relative = if (index == 0) location.relative else joinPath(location.relative, item.name)
                append("<D:response><D:href>")
                append(xmlEscape(href(location.volume, relative, item.isDirectory)))
                append("</D:href><D:propstat><D:prop>")
                append("<D:displayname>").append(xmlEscape(item.name)).append("</D:displayname>")
                if (item.isDirectory) {
                    append("<D:resourcetype><D:collection/></D:resourcetype>")
                } else {
                    append("<D:resourcetype/>")
                    append("<D:getcontentlength>").append(item.length).append("</D:getcontentlength>")
                    append("<D:getcontenttype>").append(xmlEscape(item.mimeType)).append("</D:getcontenttype>")
                }
                append("<D:getlastmodified>").append(httpDate(item.lastModified)).append("</D:getlastmodified>")
                append("<D:getetag>").append(webDavEntityTag(item.length, item.lastModified)).append("</D:getetag>")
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
        val location = parseLocation(session.uri) ?: return badRequest()
        val root = resolveRoot(location.volume) ?: return notFound()
        val item = resolveDocument(root, location.relative) ?: return notFound()
        val itemMetadata = try { metadata(item) } catch (_: Exception) { null } ?: return notFound()
        if (itemMetadata.isDirectory) return methodNotAllowed()
        if (!itemMetadata.isFile) return notFound()
        val entityTag = webDavEntityTag(itemMetadata.length, itemMetadata.lastModified)
        if (webDavIsNotModified(session, entityTag, itemMetadata.lastModified)) {
            return webDavNotModifiedResponse(entityTag, itemMetadata.lastModified)
        }
        val response = try {
            resolvedFileResponse?.invoke(item, session) ?: fileResponse(location.volume, location.relative, session)
        } catch (_: Exception) {
            return notFound()
        }
        if (session.method == NanoHTTPD.Method.HEAD) response.setRequestMethod(NanoHTTPD.Method.HEAD)
        response.addHeader("DAV", "1")
        response.addHeader("ETag", entityTag)
        response.addHeader("Last-Modified", webDavHttpDate(itemMetadata.lastModified))
        return response
    }

    private fun put(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response =
        synchronized(mutationLock) { putLocked(session) }

    private fun putLocked(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val location = parseLocation(session.uri) ?: return badRequest()
        if (location.relative.isBlank()) return badRequest()
        val expectedLength = session.headers["content-length"]?.toLongOrNull()
            ?: return response(NanoHTTPD.Response.Status.lookup(411) ?: NanoHTTPD.Response.Status.BAD_REQUEST,
                "Content-Length is required for bounded SAF uploads")
        if (expectedLength < 0L || expectedLength > MAX_UPLOAD_BYTES) {
            return response(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "SAF upload exceeds the 128 MiB limit")
        }
        val root = resolveRoot(location.volume) ?: return notFound()
        val segments = location.relative.split('/')
        val name = segments.last()
        if (!validName(name)) return badRequest()
        val parent = resolveDocument(root, segments.dropLast(1).joinToString("/")) ?: return notFound()
        if (!parent.isDirectory || !parent.canWrite()) return writeForbidden()
        if (resolveDocument(root, location.relative) != null) {
            return response(NanoHTTPD.Response.Status.lookup(412) ?: NanoHTTPD.Response.Status.BAD_REQUEST,
                "SAF WebDAV does not overwrite existing files; delete the destination first")
        }
        val sinkFactory = openOutputStream ?: return writeForbidden()
        val tempPath = linkedMapOf<String, String>()
        val parsedTempFile = try {
            session.parseBody(tempPath)
            tempPath["content"]?.let(::File)?.takeIf { it.isFile }
        } catch (_: Exception) {
            null
        }
        val tempFile = parsedTempFile ?: if (expectedLength == 0L) {
            runCatching { File.createTempFile("pocketlink-webdav-empty", ".tmp") }.getOrNull()
        } else null
        if (tempFile == null) return badRequest()
        if (tempFile.length() != expectedLength) {
            runCatching { tempFile.delete() }
            return badRequest()
        }
        if (tempFile.length() > MAX_UPLOAD_BYTES) {
            runCatching { tempFile.delete() }
            return response(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "SAF upload exceeds the 128 MiB limit")
        }
        val mime = session.headers["content-type"]?.substringBefore(';')?.trim()
            ?.takeIf { it.isNotBlank() && it.length <= 128 } ?: mimeFor(name)
        val stagingName = ".pocketlink-upload-${UUID.randomUUID().toString().replace("-", "")}.tmp"
        val created = try { parent.createFile(mime, stagingName) } catch (_: Exception) { null }
            ?: return writeForbidden()
        return try {
            val output = sinkFactory(created) ?: throw IllegalStateException("SAF provider refused an output stream")
            output.use { sink ->
                FileInputStream(tempFile).use { source ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val count = source.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > MAX_UPLOAD_BYTES || total > expectedLength) {
                            throw IllegalStateException("SAF upload size changed while copying")
                        }
                        sink.write(buffer, 0, count)
                    }
                    if (total != expectedLength) throw IllegalStateException("SAF upload length changed while copying")
                }
            }
            if (!runCatching { created.renameTo(name) }.getOrDefault(false)) {
                runCatching { created.delete() }
                return response(NanoHTTPD.Response.Status.NOT_IMPLEMENTED,
                    "SAF provider does not support safe staged uploads")
            }
            markMediaIndexDirty()
            response(NanoHTTPD.Response.Status.CREATED, "").apply {
                addHeader("Location", href(location.volume, location.relative, false))
            }
        } catch (_: Exception) {
            runCatching { created.delete() }
            response(NanoHTTPD.Response.Status.lookup(507) ?: NanoHTTPD.Response.Status.INTERNAL_ERROR, "SAF provider could not complete the upload")
        } finally {
            runCatching { tempFile.delete() }
        }
    }

    private fun makeCollection(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response =
        synchronized(mutationLock) { makeCollectionLocked(session) }

    private fun makeCollectionLocked(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val location = parseLocation(session.uri) ?: return badRequest()
        if (location.relative.isBlank()) return badRequest()
        val segments = location.relative.split('/')
        val name = segments.last()
        if (!validName(name)) return badRequest()
        val root = resolveRoot(location.volume) ?: return notFound()
        val parent = resolveDocument(root, segments.dropLast(1).joinToString("/")) ?: return notFound()
        if (!parent.isDirectory || !parent.canWrite()) return writeForbidden()
        if (resolveDocument(root, location.relative) != null) {
            return response(NanoHTTPD.Response.Status.lookup(405) ?: NanoHTTPD.Response.Status.BAD_REQUEST,
                "The destination already exists")
        }
        val created = try { parent.createDirectory(name) } catch (_: Exception) { null }
            ?: return writeForbidden()
        markMediaIndexDirty()
        return response(NanoHTTPD.Response.Status.CREATED, "").apply {
            addHeader("Location", href(location.volume, location.relative, true))
        }
    }

    private fun delete(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response =
        synchronized(mutationLock) { deleteLocked(session) }

    private fun deleteLocked(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val location = parseLocation(session.uri) ?: return badRequest()
        if (location.relative.isBlank()) return badRequest()
        val root = resolveRoot(location.volume) ?: return notFound()
        val item = resolveDocument(root, location.relative) ?: return notFound()
        if (!item.canWrite()) return writeForbidden()
        return if (runCatching { item.delete() }.getOrDefault(false)) {
            markMediaIndexDirty()
            response(NanoHTTPD.Response.Status.lookup(204) ?: NanoHTTPD.Response.Status.OK, "")
        } else writeForbidden()
    }

    private fun move(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response =
        synchronized(mutationLock) { moveLocked(session) }

    private fun moveLocked(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val source = parseLocation(session.uri) ?: return badRequest()
        if (source.relative.isBlank()) return badRequest()
        val destinationHeader = session.headers["destination"] ?: return badRequest()
        val destinationUri = try { java.net.URI(destinationHeader) } catch (_: Exception) { return badRequest() }
        if (destinationUri.isAbsolute &&
            (destinationUri.scheme != "http" && destinationUri.scheme != "https")) return badRequest()
        val destination = parseLocation(destinationUri.rawPath ?: return badRequest()) ?: return badRequest()
        if (source.volume != destination.volume || destination.relative.isBlank() ||
            source.relative == destination.relative) return badRequest()
        val sourceSegments = source.relative.split('/')
        val destinationSegments = destination.relative.split('/')
        if (sourceSegments.dropLast(1) != destinationSegments.dropLast(1)) {
            return response(NanoHTTPD.Response.Status.NOT_IMPLEMENTED,
                "SAF provider MOVE is limited to renaming within the same directory")
        }
        val root = resolveRoot(source.volume) ?: return notFound()
        val item = resolveDocument(root, source.relative) ?: return notFound()
        val destinationName = destinationSegments.last()
        if (!validName(destinationName)) return badRequest()
        val parent = resolveDocument(root, sourceSegments.dropLast(1).joinToString("/")) ?: return notFound()
        if (!parent.canWrite() || !item.canWrite()) return writeForbidden()
        if (resolveDocument(root, destination.relative) != null) {
            return response(NanoHTTPD.Response.Status.lookup(412) ?: NanoHTTPD.Response.Status.BAD_REQUEST,
                "SAF WebDAV does not overwrite MOVE destinations")
        }
        if (!runCatching { item.renameTo(destinationName) }.getOrDefault(false)) {
            return response(NanoHTTPD.Response.Status.NOT_IMPLEMENTED,
                "SAF provider does not support rename operations")
        }
        markMediaIndexDirty()
        return response(NanoHTTPD.Response.Status.CREATED, "").apply {
            addHeader("Location", href(destination.volume, destination.relative, item.isDirectory))
        }
    }

    private fun validName(name: String): Boolean =
        name.isNotBlank() && name != "." && name != ".." && name.length <= 255 &&
            !name.contains('/') && !name.contains('\\') &&
            name.none { Character.isISOControl(it) }

    private fun allowedMethods(): String =
        if (isWriteEnabled()) ALLOW_WRITE else ALLOW_READ

    private fun writeDisabled() = response(
        NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED,
        "SAF WebDAV writes are disabled in Host settings"
    ).apply { addHeader("Allow", allowedMethods()) }

    private fun writeForbidden() = response(
        NanoHTTPD.Response.Status.FORBIDDEN,
        "The selected SAF provider or volume does not permit this write"
    )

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
            current = try { uniqueNamedChild(current.listFiles().toList(), segment) { it.name } } catch (_: Exception) { null } ?: return null
        }
        return current
    }

    private fun safeRead(item: DocumentFile): Boolean = try {
        item.exists() && item.canRead()
    } catch (_: Exception) {
        false
    }

    private fun metadata(item: DocumentFile): EntryMetadata? {
        if (!safeRead(item)) return null
        val name = item.name ?: return null
        val directory = item.isDirectory
        val file = item.isFile
        return EntryMetadata(
            name = name,
            isDirectory = directory,
            isFile = file,
            length = if (file) item.length() else 0L,
            mimeType = if (file) item.type?.takeIf(String::isNotBlank) ?: mimeFor(name) else "",
            lastModified = item.lastModified()
        )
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

    private fun xmlEscape(value: String): String = webDavXmlEscape(value)

    private fun writeDisabled() = response(
        NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED,
        "SAF WebDAV writes are disabled in Host settings"
    ).apply { addHeader("Allow", ALLOW) }

    private fun writeForbidden() = response(
        NanoHTTPD.Response.Status.FORBIDDEN,
        "The selected SAF provider or volume does not permit this write"
    )

    private fun readDisabled() = response(NanoHTTPD.Response.Status.FORBIDDEN, "WebDAV read access is disabled in Host settings")
    private fun badRequest() = response(NanoHTTPD.Response.Status.BAD_REQUEST, "Invalid WebDAV volume path")
    private fun notFound() = response(NanoHTTPD.Response.Status.NOT_FOUND, "Storage volume or item is unavailable")
    private fun methodNotAllowed() = response(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "WebDAV method is not supported")
        .apply { addHeader("Allow", ALLOW) }

    private fun response(status: NanoHTTPD.Response.Status, message: String) =
        NanoHTTPD.newFixedLengthResponse(status, "text/plain; charset=utf-8", message).apply {
            addHeader("DAV", "1")
            addHeader("X-Content-Type-Options", "nosniff")
        }

    private data class Location(val volume: String, val relative: String)

    private data class EntryMetadata(
        val name: String,
        val isDirectory: Boolean,
        val isFile: Boolean,
        val length: Long,
        val mimeType: String,
        val lastModified: Long
    )

    companion object {
        const val DAV_ROOT = "/dav-volumes"
        private const val ALLOW_READ = "OPTIONS, PROPFIND, GET, HEAD"
        private const val ALLOW_WRITE = "$ALLOW_READ, PUT, DELETE, MOVE, MKCOL"
        private const val MAX_UPLOAD_BYTES = 128L * 1024L * 1024L
        private const val MAX_DIRECTORY_ENTRIES = 2_000
        private val VOLUME_ID = Regex("(?:usb1|usb2|usb-[a-f0-9]{16}|usb-manual-[a-f0-9]{16})")
    }
}
