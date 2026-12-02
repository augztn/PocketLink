package io.github.augztn.pocketlink.ssdbridge

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile

/**
 * Reads the bounded GGUF header/metadata section without mapping or allocating
 * model tensors. The estimate is deliberately conservative: it treats the
 * model file size as a potential resident working set and adds KV-cache and
 * runtime overhead.
 */
internal object HostAiModelInspector {
    private const val MAGIC = 0x46554747L // "GGUF" as little-endian u32
    private const val MAX_METADATA_ENTRIES = 100_000L
    private const val MAX_KEY_BYTES = 4_096L
    private const val MAX_STRING_BYTES = 16L * 1024L * 1024L
    private const val MAX_ARRAY_ITEMS = 1_000_000L
    private const val RUNTIME_OVERHEAD_BYTES = 256L * 1024L * 1024L
    private const val MEMORY_HEADROOM_PERCENT = 75L

    data class Inspection(
        val version: Long,
        val tensorCount: Long,
        val metadataCount: Long,
        val architecture: String?,
        val name: String?,
        val trainedContextLength: Long?,
        val embeddingLength: Long?,
        val blockCount: Long?,
        val attentionHeadCount: Long?,
        val kvHeadCount: Long?,
        val keyLength: Long?,
        val valueLength: Long?,
        val fileBytes: Long
    ) {
        fun estimate(contextSize: Int): MemoryEstimate {
            require(contextSize in 256..4096) { "Context size must be between 256 and 4096 tokens." }
            val layers = blockCount
                ?: throw IllegalArgumentException("GGUF metadata does not include the transformer block count; safe memory preflight is unavailable.")
            val kvHeads = kvHeadCount ?: attentionHeadCount
                ?: throw IllegalArgumentException("GGUF metadata does not include the attention head count; safe memory preflight is unavailable.")
            val keyWidth = keyLength ?: embeddingLength?.let { embedding ->
                attentionHeadCount?.takeIf { it > 0L && embedding % it == 0L }?.let { embedding / it }
            } ?: throw IllegalArgumentException("GGUF metadata does not include enough dimensions to estimate the KV cache.")
            val valueWidth = valueLength ?: keyWidth
            require(layers > 0 && kvHeads > 0 && keyWidth > 0 && valueWidth > 0) {
                "GGUF contains invalid attention dimensions; safe memory preflight is unavailable."
            }
            val kvBytes = Math.multiplyExact(
                Math.multiplyExact(
                    Math.multiplyExact(
                        Math.multiplyExact(contextSize.toLong(), layers),
                        kvHeads
                    ),
                    Math.addExact(keyWidth, valueWidth)
                ),
                2L // conservative F16 K and V cache
            )
            val minimumWorkingSet = Math.addExact(
                Math.addExact(fileBytes, kvBytes),
                RUNTIME_OVERHEAD_BYTES
            )
            return MemoryEstimate(
                modelFileBytes = fileBytes,
                kvCacheBytes = kvBytes,
                runtimeOverheadBytes = RUNTIME_OVERHEAD_BYTES,
                estimatedWorkingSetBytes = minimumWorkingSet
            )
        }
    }

    data class MemoryEstimate(
        val modelFileBytes: Long,
        val kvCacheBytes: Long,
        val runtimeOverheadBytes: Long,
        val estimatedWorkingSetBytes: Long
    ) {
        fun canLoad(availableMemoryBytes: Long, lowMemory: Boolean): Boolean =
            !lowMemory && availableMemoryBytes > 0 &&
                estimatedWorkingSetBytes <= availableMemoryBytes * MEMORY_HEADROOM_PERCENT / 100L

        fun toMap(availableMemoryBytes: Long, lowMemory: Boolean): Map<String, Any> = mapOf(
            "model_file_bytes" to modelFileBytes,
            "kv_cache_bytes" to kvCacheBytes,
            "runtime_overhead_bytes" to runtimeOverheadBytes,
            "estimated_working_set_bytes" to estimatedWorkingSetBytes,
            "available_memory_bytes" to availableMemoryBytes,
            "memory_headroom_percent" to MEMORY_HEADROOM_PERCENT,
            "low_memory" to lowMemory,
            "can_load" to canLoad(availableMemoryBytes, lowMemory)
        )
    }

    fun inspect(file: File): Inspection {
        require(file.isFile && file.canRead()) { "GGUF model file is unavailable." }
        RandomAccessFile(file, "r").use { input ->
            val fileLength = input.length()
            if (fileLength < 24L) throw IOException("GGUF header is truncated.")
            if (input.readUnsignedIntLe() != MAGIC) throw IOException("The selected file does not have GGUF file magic.")
            val version = input.readUnsignedIntLe()
            if (version !in 2L..3L) throw IOException("Unsupported GGUF version: $version.")
            val tensorCount = input.readLongLe()
            val metadataCount = input.readLongLe()
            if (tensorCount < 0L || metadataCount < 0L || metadataCount > MAX_METADATA_ENTRIES) {
                throw IOException("GGUF header contains invalid counts.")
            }

            val metadata = HashMap<String, Any?>()
            repeat(metadataCount.toInt()) {
                val key = input.readUtf8(MAX_KEY_BYTES, "metadata key")
                    ?: throw IOException("GGUF metadata key is missing.")
                val type = input.readUnsignedIntLe()
                val capture = isRelevantKey(key)
                val value = input.readValue(type, capture)
                if (capture) metadata[key] = value
            }

            val architecture = metadata["general.architecture"] as? String
            val prefix = architecture?.let { "$it." }
            fun number(suffix: String): Long? = prefix?.let { metadata[it + suffix] as? Long }
            return Inspection(
                version = version,
                tensorCount = tensorCount,
                metadataCount = metadataCount,
                architecture = architecture,
                name = metadata["general.name"] as? String,
                trainedContextLength = number("context_length"),
                embeddingLength = number("embedding_length"),
                blockCount = number("block_count"),
                attentionHeadCount = number("attention.head_count"),
                kvHeadCount = number("attention.head_count_kv"),
                keyLength = number("attention.key_length"),
                valueLength = number("attention.value_length"),
                fileBytes = fileLength
            )
        }
    }

    private fun isRelevantKey(key: String): Boolean =
        key == "general.architecture" || key == "general.name" ||
            key.endsWith(".context_length") || key.endsWith(".embedding_length") ||
            key.endsWith(".block_count") || key.endsWith(".attention.head_count") ||
            key.endsWith(".attention.head_count_kv") || key.endsWith(".attention.key_length") ||
            key.endsWith(".attention.value_length")

    private fun RandomAccessFile.readValue(type: Long, capture: Boolean): Any? {
        return when (type) {
            0L -> readUnsignedByte().toLong()
            1L -> readByte().toLong()
            2L -> readUnsignedShortLe().toLong()
            3L -> readShortLe().toLong()
            4L -> readUnsignedIntLe()
            5L -> readIntLe().toLong()
            6L -> readIntLe().let { java.lang.Float.intBitsToFloat(it).toDouble() }
            7L -> readUnsignedByte() != 0
            8L -> readUtf8(MAX_STRING_BYTES, "metadata string", capture)
            9L -> {
                val elementType = readUnsignedIntLe()
                val count = readLongLe()
                if (count < 0 || count > MAX_ARRAY_ITEMS) throw IOException("GGUF metadata array is too large.")
                skipArray(elementType, count)
                null
            }
            10L -> readLongLe()
            11L -> readLongLe()
            12L -> java.lang.Double.longBitsToDouble(readLongLe())
            else -> throw IOException("GGUF metadata contains an unsupported value type: $type.")
        }
    }

    private fun RandomAccessFile.skipArray(type: Long, count: Long) {
        val elementBytes = when (type) {
            0L, 1L, 7L -> 1L
            2L, 3L -> 2L
            4L, 5L, 6L -> 4L
            10L, 11L, 12L -> 8L
            8L -> 0L
            else -> throw IOException("GGUF metadata contains an unsupported array type: $type.")
        }
        if (type == 8L) {
            repeat(count.toInt()) { skipString(MAX_STRING_BYTES, "metadata array string") }
        } else {
            skipChecked(Math.multiplyExact(elementBytes, count))
        }
    }

    private fun RandomAccessFile.readUtf8(maxBytes: Long, label: String, capture: Boolean = true): String? {
        val length = readLongLe()
        if (length < 0 || length > maxBytes) throw IOException("GGUF $label length is invalid.")
        ensureAvailable(length)
        if (!capture) {
            seek(filePointer + length)
            return null
        }
        val bytes = ByteArray(length.toInt())
        readFully(bytes)
        return bytes.toString(Charsets.UTF_8)
    }

    private fun RandomAccessFile.skipString(maxBytes: Long, label: String) {
        val length = readLongLe()
        if (length < 0 || length > maxBytes) throw IOException("GGUF $label length is invalid.")
        skipChecked(length)
    }

    private fun RandomAccessFile.skipChecked(bytes: Long) {
        if (bytes < 0) throw IOException("GGUF metadata offset is invalid.")
        ensureAvailable(bytes)
        seek(filePointer + bytes)
    }

    private fun RandomAccessFile.ensureAvailable(bytes: Long) {
        if (bytes > length() - filePointer) throw IOException("GGUF metadata is truncated.")
    }

    private fun RandomAccessFile.readUnsignedShortLe(): Int {
        val a = read()
        val b = read()
        if (a < 0 || b < 0) throw IOException("GGUF metadata is truncated.")
        return a or (b shl 8)
    }
    private fun RandomAccessFile.readShortLe(): Short = readUnsignedShortLe().toShort()
    private fun RandomAccessFile.readUnsignedIntLe(): Long = readIntLe().toLong() and 0xffffffffL
    private fun RandomAccessFile.readIntLe(): Int {
        val a = read()
        val b = read()
        val c = read()
        val d = read()
        if (a < 0 || b < 0 || c < 0 || d < 0) throw IOException("GGUF metadata is truncated.")
        return a or (b shl 8) or (c shl 16) or (d shl 24)
    }
    private fun RandomAccessFile.readLongLe(): Long {
        val low = readUnsignedIntLe()
        val high = readUnsignedIntLe()
        return low or (high shl 32)
    }
}
