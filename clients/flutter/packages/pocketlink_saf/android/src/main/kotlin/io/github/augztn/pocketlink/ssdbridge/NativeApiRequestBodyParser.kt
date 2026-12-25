package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import org.json.JSONObject
import java.io.File

/**
 * Reads multipart file uploads and JSON mutation payloads from NanoHTTPD sessions.
 *
 * Keep request-body parsing in one place so storage operations share identical
 * handling for POST, PUT, and PATCH requests.
 */
internal class NativeApiRequestBodyParser {
    fun multipartFile(session: NanoHTTPD.IHTTPSession): Pair<String, File>? {
        val files = HashMap<String, String>()
        try {
            session.parseBody(files)
        } catch (error: Exception) {
            // NanoHTTPD may have extracted one or more parts before parsing failed.
            // The parser owns these files because no upload operation receives them.
            files.values.forEach { path -> runCatching { File(path).delete() } }
            throw error
        }
        val tempPath = files["file"] ?: files["content"]
        if (tempPath == null) {
            files.values.distinct().forEach { path -> runCatching { File(path).delete() } }
            return null
        }
        // NanoHTTPD extracts every multipart file part, not just the field we
        // consume. Delete all unselected parts so extra/unknown fields cannot
        // accumulate temporary files on the host.
        files.values.asSequence().filter { it != tempPath }.distinct().forEach { path ->
            runCatching { File(path).delete() }
        }
        val tempFile = File(tempPath)
        val name = session.parameters["file"]?.firstOrNull()
            ?: session.parameters["filename"]?.firstOrNull()
            ?: run {
                // NanoHTTPD has already extracted the upload to a temporary file.
                // If the multipart request omitted its filename, no caller receives
                // this file and the parser owns cleanup.
                tempFile.delete()
                return null
            }
        return name to tempFile
    }

    fun jsonBody(
        session: NanoHTTPD.IHTTPSession,
        maxBytes: Long = MAX_JSON_BODY_BYTES
    ): JSONObject? {
        // Reject oversized or indeterminate bodies before NanoHTTPD parses them.
        // parseBody() may stage the complete request in temporary storage, so a
        // post-parse size check alone does not bound parser and disk usage.
        val contentLength = session.headers["content-length"]?.toLongOrNull()
            ?: return null
        if (contentLength <= 0 || contentLength > maxBytes || contentLength > Int.MAX_VALUE) {
            return null
        }

        val raw = if (session.method == NanoHTTPD.Method.PATCH) {
            // NanoHTTPD's parseBody consumes PATCH payloads but only exposes parsed
            // content for POST and PUT. Read the already-bounded JSON body directly.
            val bytes = ByteArray(contentLength.toInt())
            var offset = 0
            while (offset < bytes.size) {
                val count = session.inputStream.read(bytes, offset, bytes.size - offset)
                if (count < 0) return null
                offset += count
            }
            bytes.toString(Charsets.UTF_8)
        } else {
            val files = HashMap<String, String>()
            try {
                session.parseBody(files)
                // NanoHTTPD exposes ordinary JSON POST bodies directly as "postData".
                // Treating that value as a temp-file path throws before URL validation.
                files["postData"]
                    ?: files["content"]?.let { File(it).readText() }
                    ?: return null
            } finally {
                // "content" and other parsed file parts are temporary files;
                // "postData" is the in-memory request body, not a filesystem path.
                files.filterKeys { it != "postData" }.values.distinct().forEach { path ->
                    runCatching { File(path).delete() }
                }
            }
        }
        if (raw.toByteArray(Charsets.UTF_8).size.toLong() > maxBytes) return null
        return try { JSONObject(raw) } catch (_: Exception) { null }
    }

    private companion object {
        const val MAX_JSON_BODY_BYTES = 1024L * 1024L
    }
}
