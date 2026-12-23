package io.github.augztn.pocketlink.ssdbridge

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import java.util.zip.ZipFile

/**
 * Stages a checksum-pinned runtime archive in app-private storage.
 *
 * Android 10+ blocks direct exec() of files in an app's writable home directory
 * for apps targeting API 29+. This staging directory is therefore not an
 * executable runtime location. A platform-specific launcher must package native
 * code in the APK or use an embedded runtime before a pack can become available.
 * The pack specification must come from PocketLink's trusted, versioned catalog.
 * This installer never executes archive contents or marks a runtime available.
 */
internal class HostingRuntimePackInstaller(private val runtimeRoot: File) {
    data class PackSpec(
        val id: String,
        val runtime: HostingRuntime,
        val version: String,
        val abi: String,
        val sha256: String,
        val maxArchiveBytes: Long,
        val maxExpandedBytes: Long,
        val entrypoint: String
    ) {
        init {
            require(runtime != HostingRuntime.STATIC) { "Static sites do not use runtime packs" }
            require(ID.matches(id)) { "Invalid runtime pack identifier" }
            require(VERSION.matches(version)) { "Invalid runtime version" }
            require(abi in SUPPORTED_ABIS) { "Unsupported runtime ABI" }
            require(SHA256.matches(sha256)) { "A pinned SHA-256 digest is required" }
            require(maxArchiveBytes in 1..MAX_PACK_ARCHIVE_BYTES) { "Invalid runtime archive limit" }
            require(maxExpandedBytes in 1..MAX_PACK_EXPANDED_BYTES) { "Invalid runtime expansion limit" }
            validateRuntimePackRelativePath(entrypoint)
        }
    }

    data class InstalledPack(
        val id: String,
        val runtime: HostingRuntime,
        val version: String,
        val abi: String,
        val directory: File,
        val entrypoint: File,
        val expandedBytes: Long
    )

    fun install(archive: File, spec: PackSpec, deviceAbi: String): InstalledPack {
        require(deviceAbi == spec.abi) { "Runtime pack does not match this device ABI" }
        require(archive.isFile && archive.canRead()) { "A readable runtime archive is required" }
        require(archive.length() in 1..spec.maxArchiveBytes) { "Runtime archive exceeds its size limit" }
        require(sha256(archive).equals(spec.sha256, ignoreCase = true)) {
            "Runtime archive checksum verification failed"
        }

        val root = runtimeRoot.canonicalFile
        check(root.mkdirs() || root.isDirectory) { "Could not create runtime storage" }
        val destination = File(root, spec.id).canonicalFile
        require(destination.parentFile == root && !destination.exists()) {
            "Runtime pack destination already exists or is invalid"
        }
        val staging = File(root, ".staging-${UUID.randomUUID()}").canonicalFile
        require(staging.parentFile == root && staging.mkdirs()) {
            "Could not create runtime staging directory"
        }

        var expandedBytes = 0L
        val seen = HashSet<String>()
        val files = HashSet<String>()
        try {
            ZipFile(archive).use { zip ->
                val entries = zip.entries()
                var count = 0
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    require(++count <= MAX_ENTRIES) { "Runtime archive contains too many entries" }
                    val relative = validateRuntimePackRelativePath(entry.name.removeSuffix("/"))
                    require(seen.add(relative)) { "Runtime archive contains duplicate paths" }
                    val parts = relative.split('/')
                    for (index in 1 until parts.size) {
                        require(parts.take(index).joinToString("/") !in files) {
                            "Runtime archive contains conflicting file paths"
                        }
                    }
                    val target = File(staging, relative).canonicalFile
                    require(target.path.startsWith(staging.path + File.separator)) {
                        "Runtime archive entry escapes its destination"
                    }
                    if (entry.isDirectory) {
                        check(target.mkdirs() || target.isDirectory) { "Could not create runtime directory" }
                        continue
                    }
                    require(files.none { it.startsWith("$relative/") }) {
                        "Runtime archive contains conflicting file paths"
                    }
                    require(entry.size <= MAX_FILE_BYTES || entry.size == -1L) {
                        "Runtime archive entry exceeds its size limit"
                    }
                    val parent = target.parentFile
                    check(parent.mkdirs() || parent.isDirectory) { "Could not create runtime directory" }
                    var entryBytes = 0L
                    zip.getInputStream(entry).use { input ->
                        BufferedInputStream(input).use { buffered ->
                            FileOutputStream(target).use { stream ->
                                BufferedOutputStream(stream).use { output ->
                                    val buffer = ByteArray(COPY_BUFFER_BYTES)
                                    while (true) {
                                        val read = buffered.read(buffer)
                                        if (read < 0) break
                                        entryBytes += read
                                        expandedBytes += read
                                        require(entryBytes <= MAX_FILE_BYTES) {
                                            "Runtime archive entry exceeds its size limit"
                                        }
                                        require(expandedBytes <= spec.maxExpandedBytes) {
                                            "Runtime archive expands beyond its size limit"
                                        }
                                        output.write(buffer, 0, read)
                                    }
                                }
                            }
                        }
                    }
                    if (entry.size >= 0) require(entryBytes == entry.size) {
                        "Runtime archive entry size does not match its directory record"
                    }
                    files.add(relative)
                }
            }

            val executable = File(staging, spec.entrypoint).canonicalFile
            require(executable.path.startsWith(staging.path + File.separator) && executable.isFile) {
                "Runtime archive does not contain its declared entrypoint"
            }
            // Do not chmod an app-private staged file and imply it is runnable.
            // Android's target-SDK W^X policy blocks direct exec() from this location.
            java.nio.file.Files.move(
                staging.toPath(),
                destination.toPath(),
                java.nio.file.StandardCopyOption.ATOMIC_MOVE
            )
            val installedEntrypoint = File(destination, spec.entrypoint).canonicalFile
            return InstalledPack(
                spec.id, spec.runtime, spec.version, spec.abi,
                destination, installedEntrypoint, expandedBytes
            )
        } catch (error: Exception) {
            staging.deleteRecursively()
            throw error
        }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(COPY_BUFFER_BYTES)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 0xff) }
    }

    companion object {
        const val MAX_PACK_ARCHIVE_BYTES = 128L * 1024 * 1024
        const val MAX_PACK_EXPANDED_BYTES = 512L * 1024 * 1024
        private const val MAX_FILE_BYTES = 128L * 1024 * 1024
        private const val MAX_ENTRIES = 10_000
                private const val COPY_BUFFER_BYTES = 32 * 1024
        private val ID = Regex("^[a-z0-9][a-z0-9._-]{0,95}$")
        private val VERSION = Regex("^[A-Za-z0-9][A-Za-z0-9.+_-]{0,63}$")
        private val SHA256 = Regex("^[A-Fa-f0-9]{64}$")
        private val SUPPORTED_ABIS = setOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
    }
}

private fun validateRuntimePackRelativePath(value: String): String {
    require(value.isNotEmpty() && value.length <= 512) {
        "Runtime archive path is invalid or too long"
    }
    require('\u0000' !in value && '\\' !in value && !value.startsWith('/')) {
        "Runtime archive contains an unsafe path"
    }
    val parts = value.split('/')
    require(parts.all { it.isNotEmpty() && it != "." && it != ".." }) {
        "Runtime archive contains an unsafe path segment"
    }
    require(!parts.first().contains(':')) { "Runtime archive contains a drive-qualified path" }
    return parts.joinToString("/")
}
