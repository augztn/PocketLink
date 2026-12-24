package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.io.IOException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.util.UUID

/**
 * User-visible GGUF model directory on shared internal storage.
 *
 * Models live outside app-private storage so compatible third-party apps can
 * import the same files through Android's file picker.
 */
internal class HostAiModelStore(sharedStorageRoot: File) {
    val directory: File = File(sharedStorageRoot.canonicalFile, DIRECTORY_RELATIVE_PATH).canonicalFile

    init {
        val root = sharedStorageRoot.canonicalFile
        require(directory.path.startsWith(root.path + File.separator)) {
            "AI model directory must remain inside shared storage"
        }
    }

    fun ensureDirectory(): File {
        if (directory.exists() && !directory.isDirectory) {
            throw IOException("PocketLink AI Models path exists but is not a directory")
        }
        if (!directory.exists() && !directory.mkdirs() && !directory.isDirectory) {
            // Another concurrent import may have created the directory after
            // our exists() check. Treat that race as success, but reject a
            // conflicting non-directory path.
            throw IOException("Could not create PocketLink/AI Models in shared storage")
        }
        return directory
    }

    fun list(): JSONObject {
        val folder = ensureDirectory()
        val items = JSONArray()
        folder.listFiles()
            ?.filter { it.isFile && it.extension.equals("gguf", ignoreCase = true) }
            ?.sortedBy { it.name.lowercase() }
            ?.forEach { file ->
                val safeFile = file.canonicalFile
                if (safeFile.parentFile != folder) return@forEach
                items.put(
                    JSONObject()
                        .put("name", safeFile.name)
                        .put("size_bytes", safeFile.length())
                        .put("modified_at", safeFile.lastModified())
                        .put("valid_gguf", hasGgufMagic(safeFile))
                )
            }
        return JSONObject()
            .put("directory", DIRECTORY_RELATIVE_PATH)
            .put("items", items)
    }

    fun validateModelFileName(fileName: String): String {
        require(fileName.isNotBlank() && fileName == File(fileName).name &&
            fileName != "." && fileName != ".." &&
            fileName.matches(Regex("[A-Za-z0-9][A-Za-z0-9._ ()-]{0,179}\\.gguf", RegexOption.IGNORE_CASE)) &&
            fileName.none { it.code < 32 || it == '/' || it == '\\' }) {
            "A valid GGUF filename is required"
        }
        return fileName
    }

    /**
     * Imports a staged upload without replacing an existing model. The source
     * is never moved; callers own and clean up the temporary upload.
     */
    fun importModel(source: File, fileName: String): File {
        val safeName = validateModelFileName(fileName)
        require(source.isFile && source.canRead()) { "Uploaded model file is unavailable" }
        val folder = ensureDirectory()
        val target = File(folder, safeName).canonicalFile
        require(target.parentFile == folder) { "Model path is outside PocketLink/AI Models" }
        if (target.exists()) throw ModelAlreadyExistsException(safeName)

        val staging = File(folder, ".pocketlink-ai-${UUID.randomUUID()}.part")
        try {
            source.copyTo(staging, overwrite = false)
            require(hasGgufMagic(staging)) { "The selected file does not have GGUF file magic" }
            synchronized(importFinalizationLock) {
                // Serialize the final existence check and rename across store instances.
                // The staging copy stays outside the lock so large imports can proceed concurrently.
                if (target.exists()) throw ModelAlreadyExistsException(safeName)
                try {
                    Files.move(staging.toPath(), target.toPath())
                } catch (_: FileAlreadyExistsException) {
                    throw ModelAlreadyExistsException(safeName)
                } catch (error: IOException) {
                    if (target.exists()) throw ModelAlreadyExistsException(safeName)
                    throw IOException("Could not finalize imported GGUF model", error)
                }
            }
            return target
        } finally {
            if (staging.exists()) staging.delete()
        }
    }

    fun deleteModel(fileName: String): Boolean {
        val safeName = validateModelFileName(fileName)
        val folder = ensureDirectory()
        val file = File(folder, safeName).canonicalFile
        require(file.parentFile == folder) { "Model path is outside PocketLink/AI Models" }
        require(file.isFile) { "GGUF model file was not found" }
        if (!file.delete()) throw IOException("Could not delete the selected GGUF model")
        return true
    }

    fun resolveModel(fileName: String): File {
        validateModelFileName(fileName)
        val folder = ensureDirectory()
        val file = File(folder, fileName).canonicalFile
        require(file.parentFile == folder) { "Model path is outside PocketLink/AI Models" }
        require(file.isFile) { "GGUF model file was not found" }
        require(hasGgufMagic(file)) { "The selected file does not have GGUF file magic" }
        return file
    }

    private fun hasGgufMagic(file: File): Boolean = try {
        RandomAccessFile(file, "r").use { input ->
            input.length() >= 4 &&
                input.read() == 'G'.code &&
                input.read() == 'G'.code &&
                input.read() == 'U'.code &&
                input.read() == 'F'.code
        }
    } catch (_: Exception) {
        false
    }

    companion object {
        const val DIRECTORY_RELATIVE_PATH = "PocketLink/AI Models"

        private val importFinalizationLock = Any()
    }
}

internal class ModelAlreadyExistsException(fileName: String) : IOException("A model named '$fileName' already exists")
