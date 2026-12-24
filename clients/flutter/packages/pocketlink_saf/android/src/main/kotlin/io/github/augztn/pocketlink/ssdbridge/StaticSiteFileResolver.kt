package io.github.augztn.pocketlink.ssdbridge

import java.io.File

/**
 * Resolves read-only static assets inside one immutable release.
 *
 * The caller must select the active release from trusted deployment metadata
 * and apply the normal Host authentication/network policy before serving.
 */
internal class StaticSiteFileResolver {
    fun resolve(releaseDirectory: File, requestPath: String): File? {
        if (!releaseDirectory.isDirectory) return null
        if (requestPath.length > MAX_REQUEST_PATH_CHARS || requestPath.startsWith("//") || '\u0000' in requestPath || '\\' in requestPath) {
            return null
        }

        val decodedPath = requestPath.substringBefore('?').substringBefore('#')
        if (decodedPath.split('/').any { it == "." || it == ".." }) return null
        val relative = decodedPath.trimStart('/').ifEmpty { "index.html" }
        if (relative.split('/').any { it.isEmpty() }) return null

        val root = releaseDirectory.canonicalFile
        val candidate = File(root, relative).canonicalFile
        if (!candidate.path.startsWith(root.path + File.separator)) return null
        if (!candidate.isFile || !candidate.canRead()) return null
        return candidate
    }

    fun mimeType(file: File): String = MIME_TYPES[file.extension.lowercase()]
        ?: "application/octet-stream"

    companion object {
        const val MAX_REQUEST_PATH_CHARS = 2_048
        private val MIME_TYPES = mapOf(
            "html" to "text/html; charset=utf-8",
            "htm" to "text/html; charset=utf-8",
            "css" to "text/css; charset=utf-8",
            "js" to "text/javascript; charset=utf-8",
            "mjs" to "text/javascript; charset=utf-8",
            "json" to "application/json; charset=utf-8",
            "svg" to "image/svg+xml",
            "txt" to "text/plain; charset=utf-8",
            "xml" to "application/xml; charset=utf-8",
            "png" to "image/png",
            "jpg" to "image/jpeg",
            "jpeg" to "image/jpeg",
            "gif" to "image/gif",
            "webp" to "image/webp",
            "ico" to "image/x-icon",
            "woff" to "font/woff",
            "woff2" to "font/woff2",
            "ttf" to "font/ttf",
            "otf" to "font/otf",
            "mp4" to "video/mp4",
            "webm" to "video/webm",
            "mp3" to "audio/mpeg",
            "ogg" to "audio/ogg"
        )
    }
}
