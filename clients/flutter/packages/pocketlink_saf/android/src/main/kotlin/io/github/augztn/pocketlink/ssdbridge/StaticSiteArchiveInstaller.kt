package io.github.augztn.pocketlink.ssdbridge

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.UUID
import java.util.zip.ZipFile

/**
 * Installs an untrusted static-site ZIP as an immutable release.
 *
 * This class never executes imported content. Callers must keep the archive in
 * app-private temporary storage and expose the returned release only after the
 * surrounding deployment state has been committed.
 */
internal class StaticSiteArchiveInstaller(
    private val hostingRoot: File
) {
    data class InstalledRelease(
        val appId: String,
        val releaseId: String,
        val directory: File,
        val fileCount: Int,
        val expandedBytes: Long
    )

    fun install(archive: File, appId: String, releaseId: String): InstalledRelease {
        require(isUuid(appId)) { "Invalid application identifier" }
        require(RELEASE_ID.matches(releaseId)) { "Invalid release identifier" }
        require(archive.isFile && archive.canRead()) { "A readable ZIP archive is required" }
        require(archive.length() in 1..MAX_ARCHIVE_BYTES) { "ZIP archive exceeds the upload limit" }

        val root = hostingRoot.canonicalFile
        val appRoot = File(root, appId).canonicalFile
        require(appRoot.path.startsWith(root.path + File.separator)) { "Invalid application storage path" }

        val releases = File(appRoot, "releases")
        val stagingRoot = File(appRoot, "staging")
        check(releases.mkdirs() || releases.isDirectory) { "Could not create release directory" }
        check(stagingRoot.mkdirs() || stagingRoot.isDirectory) { "Could not create staging directory" }

        val destination = File(releases, releaseId)
        require(!destination.exists()) { "Release already exists" }

        val staging = File(stagingRoot, releaseId)
        require(!staging.exists()) { "A staging operation already uses this release identifier" }
        check(staging.mkdirs()) { "Could not create staging workspace" }

        var extractedFiles = 0
        var expandedBytes = 0L
        val seenPaths = HashSet<String>()
        val filePaths = HashSet<String>()

        try {
            ZipFile(archive).use { zip ->
                val entries = zip.entries()
                var entryCount = 0
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    entryCount++
                    require(entryCount <= MAX_ENTRIES) { "ZIP contains too many entries" }

                    val normalized = validateEntryName(entry.name, entry.isDirectory)
                    require(seenPaths.add(normalized)) { "ZIP contains duplicate paths" }
                    val parts = normalized.split('/')
                    for (index in 1 until parts.size) {
                        val parent = parts.take(index).joinToString("/")
                        require(parent !in filePaths) { "ZIP path conflicts with a file entry" }
                    }

                    val target = File(staging, normalized).canonicalFile
                    require(target.path.startsWith(staging.canonicalPath + File.separator)) {
                        "ZIP entry escapes the release directory"
                    }

                    if (entry.isDirectory) {
                        check(target.mkdirs() || target.isDirectory) { "Could not create archive directory" }
                        continue
                    }

                    require(filePaths.none { it.startsWith("$normalized/") }) {
                        "ZIP file conflicts with an existing directory path"
                    }
                    require(entry.size <= MAX_FILE_BYTES || entry.size == -1L) {
                        "ZIP entry exceeds the per-file limit"
                    }
                    if (entry.size > 0 && entry.compressedSize >= 0) {
                        require(entry.size <= entry.compressedSize * MAX_COMPRESSION_RATIO ||
                            entry.compressedSize == 0L) { "ZIP entry compression ratio is too high" }
                        require(entry.compressedSize != 0L) { "Invalid compressed ZIP entry" }
                    }

                    val parent = target.parentFile
                    check(parent.mkdirs() || parent.isDirectory) { "Could not create archive parent directory" }
                    var entryBytes = 0L
                    zip.getInputStream(entry).use { input ->
                        BufferedInputStream(input).use { bufferedInput ->
                            FileOutputStream(target).use { fileOutput ->
                                BufferedOutputStream(fileOutput).use { output ->
                                    val buffer = ByteArray(COPY_BUFFER_BYTES)
                                    while (true) {
                                        val read = bufferedInput.read(buffer)
                                        if (read < 0) break
                                        entryBytes += read
                                        expandedBytes += read
                                        require(entryBytes <= MAX_FILE_BYTES) { "ZIP entry exceeds the per-file limit" }
                                        require(expandedBytes <= MAX_EXPANDED_BYTES) {
                                            "ZIP expands beyond the deployment limit"
                                        }
                                        output.write(buffer, 0, read)
                                    }
                                }
                            }
                        }
                    }
                    if (entry.size >= 0) require(entryBytes == entry.size) { "ZIP entry size did not match its directory record" }
                    filePaths.add(normalized)
                    extractedFiles++
                }
            }

            require(extractedFiles > 0) { "ZIP archive contains no files" }
            val index = File(staging, "index.html").canonicalFile
            require(index.path.startsWith(staging.canonicalPath + File.separator) && index.isFile) {
                "Static site archive must contain a root index.html"
            }

            Files.move(staging.toPath(), destination.toPath(), StandardCopyOption.ATOMIC_MOVE)
            return InstalledRelease(appId, releaseId, destination, extractedFiles, expandedBytes)
        } catch (error: Exception) {
            staging.deleteRecursively()
            throw error
        }
    }

    private fun validateEntryName(raw: String, directory: Boolean): String {
        require(raw.isNotEmpty() && raw.length <= MAX_PATH_CHARS) { "ZIP entry path is invalid or too long" }
        require('\u0000' !in raw && '\\' !in raw && !raw.startsWith('/')) {
            "ZIP entry contains an unsafe path"
        }
        val value = if (directory) raw.removeSuffix("/") else raw
        require(value.isNotEmpty()) { "ZIP entry path is invalid" }
        val parts = value.split('/')
        require(parts.all { it.isNotEmpty() && it != "." && it != ".." }) {
            "ZIP entry contains an unsafe path segment"
        }
        require(!parts.first().contains(':')) { "ZIP entry contains a drive-qualified path" }
        return parts.joinToString("/")
    }

    private fun isUuid(value: String): Boolean =
        value.length == 36 && runCatching { UUID.fromString(value) }.isSuccess

    companion object {
        const val MAX_ARCHIVE_BYTES = 32L * 1024 * 1024
        const val MAX_EXPANDED_BYTES = 128L * 1024 * 1024
        const val MAX_FILE_BYTES = 32L * 1024 * 1024
        const val MAX_ENTRIES = 2_000
        const val MAX_PATH_CHARS = 240
        const val MAX_COMPRESSION_RATIO = 100L
        private const val COPY_BUFFER_BYTES = 32 * 1024
        private val RELEASE_ID = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
    }
}
