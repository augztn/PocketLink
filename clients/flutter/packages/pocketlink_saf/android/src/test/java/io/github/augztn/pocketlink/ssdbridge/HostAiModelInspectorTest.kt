package io.github.augztn.pocketlink.ssdbridge

import java.io.DataOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class HostAiModelInspectorTest {
    private lateinit var root: File

    @Before
    fun setUp() {
        root = Files.createTempDirectory("pocketlink-gguf-inspector").toFile()
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    @Test
    fun readsArchitectureAndAttentionMetadataWithoutLoadingTensorData() {
        val file = writeLlamaHeader()

        val inspection = HostAiModelInspector.inspect(file)

        assertEquals("llama", inspection.architecture)
        assertEquals("PocketLink test model", inspection.name)
        assertEquals(4096L, inspection.trainedContextLength)
        assertEquals(4096L, inspection.embeddingLength)
        assertEquals(32L, inspection.blockCount)
        assertEquals(32L, inspection.attentionHeadCount)
        assertEquals(8L, inspection.kvHeadCount)
        assertEquals(100L, inspection.tensorCount)
    }

    @Test
    fun estimatesKvCacheAndRejectsInsufficientOrLowMemory() {
        val estimate = HostAiModelInspector.inspect(writeLlamaHeader()).estimate(2048)

        assertEquals(256L * 1024L * 1024L, estimate.kvCacheBytes)
        assertTrue(estimate.canLoad(1024L * 1024L * 1024L, false))
        assertFalse(estimate.canLoad(256L * 1024L * 1024L, false))
        assertFalse(estimate.canLoad(1024L * 1024L * 1024L, true))
    }

    @Test
    fun rejectsTruncatedAndUnsupportedGgufHeaders() {
        val truncated = File(root, "truncated.gguf").apply {
            writeBytes(byteArrayOf(0x47, 0x47, 0x55, 0x46, 3))
        }
        assertThrows(Exception::class.java) { HostAiModelInspector.inspect(truncated) }

        val unsupported = File(root, "unsupported.gguf")
        DataOutputStream(FileOutputStream(unsupported)).use { output ->
            output.writeIntLe(0x46554747)
            output.writeIntLe(99)
            output.writeLongLe(0)
            output.writeLongLe(0)
        }
        assertThrows(Exception::class.java) { HostAiModelInspector.inspect(unsupported) }
    }

    @Test
    fun refusesMemoryEstimateWhenRequiredArchitectureDimensionsAreMissing() {
        val file = File(root, "incomplete.gguf")
        DataOutputStream(FileOutputStream(file)).use { output ->
            output.writeIntLe(0x46554747)
            output.writeIntLe(3)
            output.writeLongLe(0)
            output.writeLongLe(1)
            output.writeStringEntry("general.architecture", "llama")
        }
        val inspection = HostAiModelInspector.inspect(file)
        assertThrows(IllegalArgumentException::class.java) { inspection.estimate(1024) }
    }

    private fun writeLlamaHeader(): File {
        val file = File(root, "test.gguf")
        DataOutputStream(FileOutputStream(file)).use { output ->
            output.writeIntLe(0x46554747)
            output.writeIntLe(3)
            output.writeLongLe(100)
            output.writeLongLe(8)
            output.writeStringEntry("general.architecture", "llama")
            output.writeStringEntry("general.name", "PocketLink test model")
            output.writeUIntEntry("llama.context_length", 4096)
            output.writeUIntEntry("llama.embedding_length", 4096)
            output.writeUIntEntry("llama.block_count", 32)
            output.writeUIntEntry("llama.attention.head_count", 32)
            output.writeUIntEntry("llama.attention.head_count_kv", 8)
            output.writeUIntEntry("llama.attention.key_length", 128)
        }
        return file
    }

    private fun DataOutputStream.writeStringEntry(key: String, value: String) {
        writeString(key)
        writeIntLe(8)
        writeString(value)
    }

    private fun DataOutputStream.writeUIntEntry(key: String, value: Long) {
        writeString(key)
        writeIntLe(4)
        writeIntLe(value.toInt())
    }

    private fun DataOutputStream.writeString(value: String) {
        val bytes = value.toByteArray(Charsets.UTF_8)
        writeLongLe(bytes.size.toLong())
        write(bytes)
    }

    private fun DataOutputStream.writeIntLe(value: Int) {
        writeByte(value and 0xff)
        writeByte((value ushr 8) and 0xff)
        writeByte((value ushr 16) and 0xff)
        writeByte((value ushr 24) and 0xff)
    }

    private fun DataOutputStream.writeLongLe(value: Long) {
        writeIntLe(value.toInt())
        writeIntLe((value ushr 32).toInt())
    }
}
