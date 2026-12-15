package io.github.augztn.pocketlink.ssdbridge

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class HostAiModelStoreTest {
    private lateinit var root: File
    private lateinit var store: HostAiModelStore

    @Before
    fun setUp() {
        root = Files.createTempDirectory("pocketlink-model-store").toFile()
        store = HostAiModelStore(root)
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    @Test
    fun createsTheUserVisiblePocketLinkModelFolder() {
        val directory = store.ensureDirectory()

        assertEquals("PocketLink/AI Models", directory.relativeTo(root).invariantSeparatorsPath)
        assertTrue(directory.isDirectory)
    }

    @Test
    fun listsGgufFilesAndMarksInvalidFiles() {
        val directory = store.ensureDirectory()
        File(directory, "valid.gguf").writeBytes(byteArrayOf(0x47, 0x47, 0x55, 0x46))
        File(directory, "invalid.gguf").writeText("not a model")
        File(directory, "notes.txt").writeText("ignore")

        val items = store.list().getJSONArray("items")

        assertEquals(2, items.length())
        val valid = (0 until items.length()).map { items.getJSONObject(it) }
            .single { it.getString("name") == "valid.gguf" }
        val invalid = (0 until items.length()).map { items.getJSONObject(it) }
            .single { it.getString("name") == "invalid.gguf" }
        assertTrue(valid.getBoolean("valid_gguf"))
        assertFalse(invalid.getBoolean("valid_gguf"))
    }

    @Test
    fun resolvesOnlyValidGgufFilesInsideTheModelFolder() {
        val file = File(store.ensureDirectory(), "local.gguf")
        file.writeBytes(byteArrayOf(0x47, 0x47, 0x55, 0x46))

        assertEquals(file.canonicalFile, store.resolveModel("local.gguf"))
        assertThrows(IllegalArgumentException::class.java) {
            store.resolveModel("../outside.gguf")
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.resolveModel("missing.gguf")
        }
    }
    @Test
    fun importsValidGgufWithoutMovingTheSourceAndRejectsDuplicates() {
        val source = File(root, "download.gguf")
        val bytes = byteArrayOf(0x47, 0x47, 0x55, 0x46, 1, 2, 3)
        source.writeBytes(bytes)

        val imported = store.importModel(source, "portable.gguf")

        assertTrue(source.exists())
        assertEquals(bytes.toList(), imported.readBytes().toList())
        assertThrows(ModelAlreadyExistsException::class.java) {
            store.importModel(source, "portable.gguf")
        }
        assertEquals(1, store.list().getJSONArray("items").length())
        assertTrue(store.directory.listFiles()!!.none { it.name.endsWith(".part") })
    }

    @Test
    fun rejectsNonGgufImportsAndCleansStagingFiles() {
        val source = File(root, "invalid.gguf")
        source.writeText("not GGUF")

        assertThrows(IllegalArgumentException::class.java) {
            store.importModel(source, "invalid.gguf")
        }
        assertFalse(File(store.ensureDirectory(), "invalid.gguf").exists())
        assertTrue(store.directory.listFiles()!!.none { it.name.endsWith(".part") })
    }


    @Test
    fun deletesOnlyTheRequestedModelFile() {
        val directory = store.ensureDirectory()
        val duplicate = File(directory, "model (1).gguf")
        val original = File(directory, "model.gguf")
        duplicate.writeText("invalid but removable")
        original.writeText("keep")

        assertTrue(store.deleteModel("model (1).gguf"))
        assertFalse(duplicate.exists())
        assertTrue(original.exists())
    }

    @Test
    fun rejectsTraversalAndMissingModelDeletion() {
        assertThrows(IllegalArgumentException::class.java) {
            store.deleteModel("../outside.gguf")
        }
        assertThrows(IllegalArgumentException::class.java) {
            store.deleteModel("missing.gguf")
        }
    }


    @Test
    fun concurrentImportsNeverReplaceAnExistingModel() {
        val firstSource = File(root, "first.gguf").apply {
            writeBytes(byteArrayOf(0x47, 0x47, 0x55, 0x46, 1))
        }
        val secondSource = File(root, "second.gguf").apply {
            writeBytes(byteArrayOf(0x47, 0x47, 0x55, 0x46, 2))
        }
        val firstStore = HostAiModelStore(root)
        val secondStore = HostAiModelStore(root)
        val ready = java.util.concurrent.CountDownLatch(2)
        val startGate = java.util.concurrent.CountDownLatch(1)
        val successes = java.util.concurrent.atomic.AtomicInteger()
        val duplicates = java.util.concurrent.atomic.AtomicInteger()
        val failures = java.util.Collections.synchronizedList(mutableListOf<Throwable>())

        val workers = listOf(firstStore to firstSource, secondStore to secondSource).map { (candidate, source) ->
            Thread {
                ready.countDown()
                startGate.await()
                try {
                    candidate.importModel(source, "shared.gguf")
                    successes.incrementAndGet()
                } catch (_: ModelAlreadyExistsException) {
                    duplicates.incrementAndGet()
                } catch (error: Throwable) {
                    failures.add(error)
                }
            }.apply { start() }
        }
        ready.await()
        startGate.countDown()
        workers.forEach { it.join() }

        assertTrue("Unexpected import failures: $failures", failures.isEmpty())
        assertEquals(1, successes.get())
        assertEquals(1, duplicates.get())
        val stored = File(store.directory, "shared.gguf").readBytes()
        assertTrue(stored.contentEquals(firstSource.readBytes()) || stored.contentEquals(secondSource.readBytes()))
        assertTrue(store.directory.listFiles()!!.none { it.name.endsWith(".part") })
    }

}
