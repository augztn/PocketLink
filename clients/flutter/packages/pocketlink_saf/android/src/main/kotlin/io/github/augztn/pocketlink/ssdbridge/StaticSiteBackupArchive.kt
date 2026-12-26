package io.github.augztn.pocketlink.ssdbridge

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterOutputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Creates a portable backup of an already-installed static release.
 *
 * Backups contain only regular site files. Symlinks and special files are
 * rejected, paths are relative to the release root, and both source expansion
 * and resulting archive size are bounded.
 */
internal object StaticSiteBackupArchive {
    data class Result(val file: File, val fileCount: Int, val expandedBytes: Long)

    fun create(source: File, destination: File): Result {
        require(source.isDirectory) { "An installed static release is required" }
        val root = source.canonicalFile
        require(!Files.isSymbolicLink(source.toPath())) { "Static release root must not be a symbolic link" }
        val index = File(root, "index.html")
        require(index.isFile && !Files.isSymbolicLink(index.toPath())) {
            "Static release does not contain a regular root index.html"
        }
        require(!destination.exists()) { "Backup destination already exists" }
        val parent = destination.absoluteFile.parentFile
            ?: throw IllegalArgumentException("Backup destination has no parent directory")
        check(parent.mkdirs() || parent.isDirectory) { "Could not create backup directory" }

        var count = 0
        var bytes = 0L
        try {
            ZipOutputStream(BufferedOutputStream(BoundedOutputStream(FileOutputStream(destination), MAX_ARCHIVE_BYTES))).use { zip ->
                // The restore installer rejects extreme compression ratios. Keep backup entries
                // portable and predictable rather than compressing highly repetitive user files.
                zip.setLevel(Deflater.NO_COMPRESSION)
                Files.walk(root.toPath()).use { paths ->
                    val iterator = paths.iterator()
                    while (iterator.hasNext()) {
                        val path = iterator.next()
                        if (path == root.toPath()) continue
                        require(!Files.isSymbolicLink(path)) { "Static release contains a symbolic link" }
                        val canonical = path.toFile().canonicalFile
                        require(canonical.toPath().startsWith(root.toPath())) {
                            "Static release contains a path outside its root"
                        }
                        if (Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) continue
                        require(Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) {
                            "Static release contains a non-regular file"
                        }
                        val relative = root.toPath().relativize(path).toString().replace(File.separatorChar, '/')
                        require(relative.isNotBlank() &&
                            relative.length <= StaticSiteArchiveInstaller.MAX_PATH_CHARS &&
                            relative.indexOf(92.toChar()) < 0 && relative.indexOf(0.toChar()) < 0 &&
                            !relative.startsWith('/') &&
                            !relative.split('/').first().contains(':') &&
                            relative.split('/').none { it.isBlank() || it == "." || it == ".." }
                        ) {
                            "Static release contains a path that cannot be safely restored"
                        }
                        count++
                        require(count <= MAX_ENTRIES) { "Static release contains too many files to back up" }
                        val size = Files.size(path)
                        bytes += size
                        require(bytes <= MAX_EXPANDED_BYTES) { "Static release exceeds the backup size limit" }

                        zip.putNextEntry(ZipEntry(relative))
                        BufferedInputStream(FileInputStream(path.toFile())).use { input ->
                            val buffer = ByteArray(COPY_BUFFER_BYTES)
                            var copied = 0L
                            while (true) {
                                val read = input.read(buffer)
                                if (read < 0) break
                                copied += read
                                require(copied <= size) { "Static release changed while it was being backed up" }
                                zip.write(buffer, 0, read)
                            }
                            require(copied == size) { "Static release changed while it was being backed up" }
                        }
                        zip.closeEntry()
                        require(destination.length() <= MAX_ARCHIVE_BYTES) {
                            "Generated backup exceeds the 32 MiB archive limit"
                        }
                    }
                }
            }
            require(count > 0) { "Static release is empty" }
            require(destination.length() in 1..MAX_ARCHIVE_BYTES) {
                "Generated backup exceeds the 32 MiB archive limit"
            }
            return Result(destination, count, bytes)
        } catch (error: Exception) {
            destination.delete()
            throw error
        }
    }

    private class BoundedOutputStream(output: OutputStream, private val limit: Long) : FilterOutputStream(output) {
        private var written = 0L

        override fun write(value: Int) {
            ensureCapacity(1)
            out.write(value)
            written++
        }

        override fun write(buffer: ByteArray, offset: Int, length: Int) {
            ensureCapacity(length)
            out.write(buffer, offset, length)
            written += length
        }

        private fun ensureCapacity(length: Int) {
            require(length >= 0 && written + length <= limit) {
                "Generated backup exceeds the 32 MiB archive limit"
            }
        }
    }

    const val MAX_ARCHIVE_BYTES = 32L * 1024 * 1024
    const val MAX_EXPANDED_BYTES = 128L * 1024 * 1024
    const val MAX_ENTRIES = 2_000
    private const val COPY_BUFFER_BYTES = 32 * 1024
}
