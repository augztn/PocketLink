package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.Source
import okio.Timeout
import okio.buffer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.fail
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

@RunWith(AndroidJUnit4::class)
class ServerDownloadManagerIntegrationTest {
    @Test
    fun queueRejectsAdditionalJobsWhenAllCapacityIsNonTerminal() {
        val context = isolatedContext()
        val root = testRoot(context)
        val snapshots = CopyOnWriteArrayList<String>()
        val manager = ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            persistSnapshot = { snapshots.add(it); true }
        )
        try {
            repeat(256) { index ->
                manager.enqueue(
                    "https://pocketlink.test/queued-$index.bin",
                    "Downloads/queue",
                    "queued-$index.bin"
                )
            }
            try {
                manager.enqueue(
                    "https://pocketlink.test/overflow.bin",
                    "Downloads/queue",
                    "overflow.bin"
                )
                fail("A full queue containing only non-terminal jobs must reject admission")
            } catch (expected: IllegalStateException) {
                assertTrue(expected.message.orEmpty().contains("queue is full"))
            }
            assertEquals(256, manager.list().getJSONArray("items").length())
        } finally {
            manager.close()
        }
    }

    @Test
    fun enqueuePrunesOldestTerminalHistoryWithoutDeletingDownloadedFile() {
        val context = isolatedContext()
        val root = testRoot(context)
        val retainedFile = File(root, "Downloads/history/oldest.bin")
        check(retainedFile.parentFile?.mkdirs() == true)
        val originalBytes = byteArrayOf(1, 2, 3, 4)
        retainedFile.writeBytes(originalBytes)
        val persistedJobs = JSONArray()
        repeat(256) { index ->
            val id = "history-$index"
            persistedJobs.put(
                JSONObject()
                    .put("id", id)
                    .put("url", "https://pocketlink.test/history-$index.bin")
                    .put("file_name", if (index == 0) "oldest.bin" else "history-$index.bin")
                    .put("destination_path", if (index == 0) retainedFile.canonicalPath else JSONObject.NULL)
                    .put("created_at", index.toLong())
                    .put("downloaded_bytes", 4)
                    .put("total_bytes", 4)
                    .put("speed_bytes_per_second", 0)
                    .put("status", "completed")
                    .put("error", JSONObject.NULL)
            )
        }
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", persistedJobs.toString())
            .commit())
        val manager = manager(context, root, ControlledCallFactory(ByteArray(0)))
        try {
            manager.enqueue(
                "https://pocketlink.test/new-history.bin",
                "Downloads/queue",
                "new-history.bin"
            )
            val items = manager.list().getJSONArray("items")
            assertEquals(256, items.length())
            assertTrue((0 until items.length()).none {
                items.getJSONObject(it).getString("id") == "history-0"
            })
            assertTrue((0 until items.length()).any {
                items.getJSONObject(it).getString("id") == "history-1"
            })
            assertArrayEquals(originalBytes, retainedFile.readBytes())
        } finally {
            manager.close()
        }
    }

    @Test
    fun pauseAndResumeUsesRangeAndPreservesOriginalBytes() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(96 * 1024) { (it % 251).toByte() }
        val transport = ControlledCallFactory(payload)
        val manager = manager(context, root, transport)
        manager.start()
        try {
            val id = manager.enqueue("https://pocketlink.test/payload.bin", "Downloads/test", "payload.bin")
                .getString("id")
            assertTrue("The first response did not start", transport.firstChunkSent.await(5, TimeUnit.SECONDS))
            val destination = awaitDestination(manager, id)
            awaitCondition("Partial file was not written") { File("$destination.part").length() >= 1024 }

            manager.pause(id)
            awaitStatus(manager, id, "paused")
            manager.resume(id)
            awaitStatus(manager, id, "completed")

            assertArrayEquals(payload, File(destination).readBytes())
            assertTrue(
                "Resume request did not include a byte range: ${transport.rangeHeaders}",
                transport.rangeHeaders.any { it?.startsWith("bytes=") == true }
            )
        } finally {
            manager.close()
        }
    }

    @Test
    fun enqueueRollsBackWhenQueuePersistenceFails() {
        val context = isolatedContext()
        val root = testRoot(context)
        val manager = ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            persistSnapshot = { false }
        )
        try {
            try {
                manager.enqueue("https://pocketlink.test/persist-failure.bin", "Downloads/test", "failure.bin")
                fail("Enqueue must fail when its queue snapshot cannot be persisted")
            } catch (_: IllegalStateException) {
                // Expected: the failed transaction must not publish the new job.
            }
            assertEquals(0, manager.list().getJSONArray("items").length())
        } finally {
            manager.close()
        }
    }

    @Test
    fun pauseRestoresPreviousJobStateWhenQueuePersistenceFails() {
        val context = isolatedContext()
        val root = testRoot(context)
        val initial = manager(context, root, ControlledCallFactory(ByteArray(0)))
        val id = try {
            initial.enqueue("https://pocketlink.test/pause-failure.bin", "Downloads/test", "pause.bin")
                .getString("id")
        } finally {
            initial.close()
        }
        val manager = ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            persistSnapshot = { false }
        )
        try {
            try {
                manager.pause(id)
                fail("Pause must fail when its queue snapshot cannot be persisted")
            } catch (_: IllegalStateException) {
                // Expected: the original queued state must be restored.
            }
            assertEquals("queued", findJob(manager, id).getString("status"))
        } finally {
            manager.close()
        }
    }

    @Test
    fun removeKeepsJobWhenQueuePersistenceFails() {
        val context = isolatedContext()
        val root = testRoot(context)
        val initial = manager(context, root, ControlledCallFactory(ByteArray(0)))
        val id = try {
            initial.enqueue("https://pocketlink.test/remove-failure.bin", "Downloads/test", "keep.bin")
                .getString("id")
        } finally {
            initial.close()
        }
        val manager = ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            persistSnapshot = { false }
        )
        try {
            assertFalse(manager.remove(id, deleteFile = true))
            assertEquals(id, findJob(manager, id).getString("id"))
        } finally {
            manager.close()
        }
    }

    @Test
    fun pauseBeforeCallRegistrationPreventsStaleRequestFromExecuting() {
        val context = isolatedContext()
        val root = testRoot(context)
        val transport = CallRegistrationGate()
        val manager = manager(context, root, transport)
        manager.start()
        try {
            val id = manager.enqueue(
                "https://pocketlink.test/registration-race.bin", "Downloads/test", "registration.bin"
            ).getString("id")
            assertTrue("Worker did not reach call creation", transport.callCreated.await(5, TimeUnit.SECONDS))

            manager.pause(id)
            transport.allowRegistration.countDown()

            awaitStatus(manager, id, "paused")
            assertEquals("A stale attempt executed after pause", 0, transport.executeCount.get())
        } finally {
            transport.allowRegistration.countDown()
            manager.close()
        }
    }

    @Test
    fun rapidPauseResumeDoesNotLetCancelledAttemptFailTheNewAttempt() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(96 * 1024) { (it % 251).toByte() }
        val transport = ControlledCallFactory(payload)
        val manager = manager(context, root, transport)
        manager.start()
        try {
            val id = manager.enqueue("https://pocketlink.test/rapid-resume.bin", "Downloads/test", "rapid.bin")
                .getString("id")
            assertTrue("The first response did not start", transport.firstChunkSent.await(5, TimeUnit.SECONDS))
            val destination = awaitDestination(manager, id)
            awaitCondition("Partial file was not written") { File("$destination.part").length() >= 1024 }

            manager.pause(id)
            manager.resume(id)
            awaitStatus(manager, id, "completed")

            assertArrayEquals(payload, File(destination).readBytes())
            assertTrue("A resumed attempt was not started", transport.rangeHeaders.size >= 2)
        } finally {
            manager.close()
        }
    }

    @Test
    fun startupReconcilesPersistedProgressWithActualPartialFileLength() {
        val context = isolatedContext()
        val root = testRoot(context)
        val destination = File(root, "Downloads/recovery/progress.bin")
        check(destination.parentFile?.mkdirs() == true)
        File("${destination.path}.part").writeBytes(ByteArray(4096) { (it % 251).toByte() })
        val id = UUID.randomUUID().toString()
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/progress.bin")
            .put("file_name", "progress.bin")
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", "progress.bin")
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", 512)
            .put("total_bytes", 16 * 1024)
            .put("speed_bytes_per_second", 0)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit())

        val transport = CallRegistrationGate()
        val manager = manager(context, root, transport)
        manager.start()
        try {
            assertTrue("Recovered worker did not reach call creation", transport.callCreated.await(5, TimeUnit.SECONDS))
            assertEquals(4096L, findJob(manager, id).getLong("downloaded_bytes"))
        } finally {
            transport.allowRegistration.countDown()
            manager.close()
        }
    }

    @Test
    fun hostRestartRecoversPersistedDownloadingJobAndResumesPartialFile() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(128 * 1024) { ((it * 7) % 253).toByte() }
        val destination = File(root, "Downloads/recovery/recovered.bin")
        check(destination.parentFile?.mkdirs() == true)
        val partialBytes = 4096
        File("${destination.path}.part").outputStream().use { it.write(payload, 0, partialBytes) }
        val id = UUID.randomUUID().toString()

        // This is the durable state left by an abrupt process death: the job is
        // still marked downloading and its staging file contains the first bytes.
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/recovery.bin")
            .put("file_name", "recovered.bin")
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", "recovered.bin")
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", partialBytes)
            .put("total_bytes", payload.size)
            .put("speed_bytes_per_second", 1024)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit()

        val transport = ControlledCallFactory(payload)
        val manager = manager(context, root, transport)
        manager.start()
        try {
            awaitStatus(manager, id, "completed")
            assertArrayEquals(payload, destination.readBytes())
            assertTrue(
                "Recovered job did not resume from the persisted offset: ${transport.rangeHeaders}",
                transport.rangeHeaders.any { it == "bytes=$partialBytes-" }
            )
        } finally {
            manager.close()
        }
    }


    @Test
    fun categorizedDownloadRejectsSymlinkOutsideStorageRoot() {
        val context = isolatedContext()
        val root = testRoot(context)
        val categoryRoot = File(root, "Downloads/PocketLink")
        check(categoryRoot.mkdirs())
        val outside = File(root.parentFile, "download-outside-${UUID.randomUUID()}")
        check(outside.mkdirs())
        Files.createSymbolicLink(File(categoryRoot, "Videos").toPath(), outside.toPath())

        val manager = manager(
            context,
            root,
            ControlledCallFactory(ByteArray(4096) { (it % 181).toByte() }, holdFirstResponse = false)
        )
        manager.start()
        try {
            val id = manager.enqueue(
                "https://pocketlink.test/escape.mp4",
                null,
                null
            ).getString("id")
            awaitStatus(manager, id, "failed")
            assertTrue(
                "Symlink escape was not rejected",
                findJob(manager, id).optString("error").contains("outside shared storage")
            )
            assertEquals("The external directory must remain untouched", 0, outside.listFiles()?.size ?: 0)
        } finally {
            manager.close()
            outside.delete()
        }
    }

    @Test
    fun downloadingJobWithCompleteStagingFileFinalizesWithoutAnotherHttpRequest() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(16 * 1024) { (it % 197).toByte() }
        val destination = File(root, "Downloads/recovery/complete-before-journal.bin")
        check(destination.parentFile?.mkdirs() == true)
        File("${destination.path}.part").writeBytes(payload)
        val id = UUID.randomUUID().toString()
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/complete-before-journal.bin")
            .put("file_name", destination.name)
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", destination.name)
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", payload.size - 1)
            .put("total_bytes", payload.size)
            .put("speed_bytes_per_second", 0)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit())

        val transport = ControlledCallFactory(payload, holdFirstResponse = false)
        val manager = manager(context, root, transport)
        manager.start()
        try {
            awaitStatus(manager, id, "completed")
            assertArrayEquals(payload, destination.readBytes())
            assertFalse(File("${destination.path}.part").exists())
            assertTrue(
                "A complete staging file should be finalized without a redundant Range request: ${transport.rangeHeaders}",
                transport.rangeHeaders.isEmpty()
            )
        } finally {
            manager.close()
        }
    }

    @Test
    fun downloadingJobWithAmbiguousDestinationAndStagingFilesFailsSafely() {
        val context = isolatedContext()
        val root = testRoot(context)
        val destination = File(root, "Downloads/recovery/ambiguous-downloading.bin")
        check(destination.parentFile?.mkdirs() == true)
        val existingBytes = ByteArray(16 * 1024) { (it % 181).toByte() }
        val stagedBytes = ByteArray(16 * 1024) { (it % 179).toByte() }
        destination.writeBytes(existingBytes)
        File("${destination.path}.part").writeBytes(stagedBytes)
        val id = UUID.randomUUID().toString()
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/ambiguous-downloading.bin")
            .put("file_name", destination.name)
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", destination.name)
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", stagedBytes.size)
            .put("total_bytes", stagedBytes.size)
            .put("speed_bytes_per_second", 0)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit())

        val transport = ControlledCallFactory(stagedBytes, holdFirstResponse = false)
        val manager = manager(context, root, transport)
        manager.start()
        try {
            awaitStatus(manager, id, "failed")
            assertArrayEquals(existingBytes, destination.readBytes())
            assertArrayEquals(stagedBytes, File("${destination.path}.part").readBytes())
            assertTrue("Ambiguous recovery must not issue another HTTP request", transport.rangeHeaders.isEmpty())
        } finally {
            manager.close()
        }
    }

    @Test
    fun startupDoesNotRenameCompleteStagingFileWhenJournalCommitFails() {
        val context = isolatedContext()
        val root = testRoot(context)
        val destination = File(root, "Downloads/recovery/journal-failure.bin")
        check(destination.parentFile?.mkdirs() == true)
        val payload = ByteArray(8192) { (it % 191).toByte() }
        val partial = File("${destination.path}.part")
        partial.writeBytes(payload)
        val id = UUID.randomUUID().toString()
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/journal-failure.bin")
            .put("file_name", destination.name)
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", destination.name)
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", payload.size)
            .put("total_bytes", payload.size)
            .put("speed_bytes_per_second", 0)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit())

        val manager = ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            callFactory = ControlledCallFactory(payload, holdFirstResponse = false),
            persistSnapshot = { false }
        )
        try {
            manager.start()
            assertTrue("The staging file must remain until FINALIZING is durable", partial.isFile)
            assertFalse("The destination must not be created before the journal commit", destination.exists())
            assertEquals("downloading", findJob(manager, id).getString("status"))
        } finally {
            manager.close()
        }
    }

    @Test
    fun startupReconcilesTargetWhenCompletionCommitFailsAfterDurableFinalizingJournal() {
        val context = isolatedContext()
        val root = testRoot(context)
        val destination = File(root, "Downloads/recovery/completion-commit-failure.bin")
        check(destination.parentFile?.mkdirs() == true)
        val payload = ByteArray(8192) { (it % 193).toByte() }
        val partial = File("${destination.path}.part")
        partial.writeBytes(payload)
        val id = UUID.randomUUID().toString()
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/completion-commit-failure.bin")
            .put("file_name", destination.name)
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", destination.name)
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", payload.size)
            .put("total_bytes", payload.size)
            .put("speed_bytes_per_second", 0)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        val preferences = context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
        check(preferences.edit().putString("jobs_v1", JSONArray().put(persistedJob).toString()).commit())

        val manager = ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            callFactory = ControlledCallFactory(payload, holdFirstResponse = false),
            persistSnapshot = { snapshot ->
                val status = JSONArray(snapshot).getJSONObject(0).getString("status")
                if (status == "completed") false
                else preferences.edit().putString("jobs_v1", snapshot).commit()
            }
        )
        try {
            manager.start()
            assertTrue("The final target should exist after the rename", destination.isFile)
            assertFalse("The staging file should have been renamed", partial.exists())
            assertEquals("finalizing", findJob(manager, id).getString("status"))
        } finally {
            manager.close()
        }

        val recovered = manager(context, root, ControlledCallFactory(payload, holdFirstResponse = false))
        recovered.start()
        try {
            awaitStatus(recovered, id, "completed")
            assertArrayEquals(payload, destination.readBytes())
            assertFalse(partial.exists())
        } finally {
            recovered.close()
        }
    }

    @Test
    fun finalizingJobWithRenamedTargetRecoversAsCompleted() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(16 * 1024) { (it % 223).toByte() }
        val destination = File(root, "Downloads/recovery/finalized.bin")
        check(destination.parentFile?.mkdirs() == true)
        destination.writeBytes(payload)
        val id = UUID.randomUUID().toString()
        writePersistedFinalizingJob(context, id, destination, payload.size.toLong())

        val manager = manager(context, root, ControlledCallFactory(payload, holdFirstResponse = false))
        manager.start()
        try {
            awaitStatus(manager, id, "completed")
            assertArrayEquals(payload, destination.readBytes())
            assertFalse(File("${destination.path}.part").exists())
        } finally {
            manager.close()
        }
    }

    @Test
    fun finalizingJobWithCompleteStagingFileFinishesRenameDuringRecovery() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(16 * 1024) { (it % 211).toByte() }
        val destination = File(root, "Downloads/recovery/staged.bin")
        check(destination.parentFile?.mkdirs() == true)
        File("${destination.path}.part").writeBytes(payload)
        val id = UUID.randomUUID().toString()
        writePersistedFinalizingJob(context, id, destination, payload.size.toLong())

        val manager = manager(context, root, ControlledCallFactory(payload, holdFirstResponse = false))
        manager.start()
        try {
            awaitStatus(manager, id, "completed")
            assertArrayEquals(payload, destination.readBytes())
            assertFalse(File("${destination.path}.part").exists())
        } finally {
            manager.close()
        }
    }



    @Test
    fun finalizationCollisionFailsActiveJobAndPreservesBothFiles() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(16 * 1024) { (it % 179).toByte() }
        val collisionBytes = ByteArray(16 * 1024) { (it % 173).toByte() }
        val manager = manager(
            context,
            root,
            ControlledCallFactory(payload, holdFirstResponse = false),
            moveFile = { source, target ->
                target.writeBytes(collisionBytes)
                Files.move(source.toPath(), target.toPath())
            }
        )
        manager.start()
        try {
            val id = manager.enqueue(
                "https://pocketlink.test/finalization-collision.bin",
                "Downloads/recovery",
                "finalization-collision.bin"
            ).getString("id")
            awaitStatus(manager, id, "failed")
            val destination = awaitDestination(manager, id)
            assertArrayEquals(collisionBytes, File(destination).readBytes())
            assertArrayEquals(payload, File("$destination.part").readBytes())
        } finally {
            manager.close()
        }
    }

    @Test
    fun finalizationDoesNotOverwriteDestinationCreatedDuringMove() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(16 * 1024) { (it % 197).toByte() }
        val collisionBytes = ByteArray(16 * 1024) { (it % 193).toByte() }
        val destination = File(root, "Downloads/recovery/collision.bin")
        check(destination.parentFile?.mkdirs() == true)
        File("${destination.path}.part").writeBytes(payload)
        val id = UUID.randomUUID().toString()
        writePersistedFinalizingJob(context, id, destination, payload.size.toLong())

        val manager = manager(
            context,
            root,
            ControlledCallFactory(payload, holdFirstResponse = false),
            moveFile = { source, target ->
                target.writeBytes(collisionBytes)
                Files.move(source.toPath(), target.toPath())
            }
        )
        manager.start()
        try {
            awaitStatus(manager, id, "failed")
            assertArrayEquals("The concurrently created destination was overwritten", collisionBytes, destination.readBytes())
            assertArrayEquals("The staged download was not preserved", payload, File("${destination.path}.part").readBytes())
        } finally {
            manager.close()
        }
    }

    @Test
    fun ambiguousFinalizingFilesArePreservedAndJobFailsSafely() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(16 * 1024) { (it % 199).toByte() }
        val destination = File(root, "Downloads/recovery/ambiguous.bin")
        check(destination.parentFile?.mkdirs() == true)
        val targetBytes = payload.copyOf(4096)
        destination.writeBytes(targetBytes)
        val partBytes = payload.copyOf(8192)
        File("${destination.path}.part").writeBytes(partBytes)
        val id = UUID.randomUUID().toString()
        writePersistedFinalizingJob(context, id, destination, payload.size.toLong())

        val manager = manager(context, root, ControlledCallFactory(payload, holdFirstResponse = false))
        manager.start()
        try {
            awaitStatus(manager, id, "failed")
            assertArrayEquals(targetBytes, destination.readBytes())
            assertArrayEquals(partBytes, File("${destination.path}.part").readBytes())
        } finally {
            manager.close()
        }
    }

    @Test
    fun incompleteExistingDestinationIsNotRecoveredAsCompleted() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(64 * 1024) { (it % 227).toByte() }
        val destination = File(root, "Downloads/recovery/existing.bin")
        check(destination.parentFile?.mkdirs() == true)
        val existingBytes = payload.copyOf(8192)
        destination.writeBytes(existingBytes)
        val id = UUID.randomUUID().toString()

        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/existing.bin")
            .put("file_name", "existing.bin")
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", "existing.bin")
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", 4096)
            .put("total_bytes", payload.size)
            .put("speed_bytes_per_second", 0)
            .put("status", "downloading")
            .put("error", JSONObject.NULL)
        context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit()

        val manager = manager(context, root, ControlledCallFactory(payload, holdFirstResponse = false))
        manager.start()
        try {
            awaitStatus(manager, id, "failed")
            assertArrayEquals(existingBytes, destination.readBytes())
            assertTrue(
                "Incomplete existing destination was incorrectly reported as completed",
                findJob(manager, id).optString("status") != "completed"
            )
        } finally {
            manager.close()
        }
    }

    @Test
    fun truncatedResponseIsFailedAndPartialFileIsNotFinalized() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(64 * 1024) { (it % 241).toByte() }
        val transport = ControlledCallFactory(
            payload = payload,
            truncateAfterBytes = 4096,
            holdFirstResponse = false
        )
        val manager = manager(context, root, transport)
        manager.start()
        try {
            val id = manager.enqueue(
                "https://pocketlink.test/truncated.bin", "Downloads/truncated", "truncated.bin"
            ).getString("id")
            awaitStatus(manager, id, "failed")
            val destination = awaitDestination(manager, id)
            assertTrue("Truncated download was incorrectly finalized", !File(destination).exists())
            assertEquals(4096L, File("$destination.part").length())
            assertTrue(findJob(manager, id).optString("error").contains("expected file size"))
        } finally {
            manager.close()
        }
    }

    @Test
    fun invalidResumeRangePreservesExistingPartialFile() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(32 * 1024) { (it % 229).toByte() }
        val destination = File(root, "Downloads/range/resume.bin")
        check(destination.parentFile?.mkdirs() == true)
        val partialBytes = payload.copyOf(4096)
        File("${destination.path}.part").writeBytes(partialBytes)
        val id = UUID.randomUUID().toString()
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/resume-invalid-range.bin")
            .put("file_name", "resume.bin")
            .put("requested_directory", "Downloads/range")
            .put("requested_file_name", "resume.bin")
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", partialBytes.size)
            .put("total_bytes", payload.size)
            .put("speed_bytes_per_second", 0)
            .put("status", "queued")
            .put("error", JSONObject.NULL)
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit())

        val transport = ControlledCallFactory(
            payload = payload,
            holdFirstResponse = false,
            forcePartialResponseAtZero = true,
            omitContentRange = true
        )
        val manager = manager(context, root, transport)
        manager.start()
        try {
            awaitStatus(manager, id, "failed")
            assertArrayEquals(
                "An invalid range response must not delete previously downloaded bytes",
                partialBytes,
                File("${destination.path}.part").readBytes()
            )
            assertFalse(destination.exists())
        } finally {
            manager.close()
        }
    }
    @Test
    fun partialResponseWithoutValidContentRangeIsRejected() {
        val context = isolatedContext()
        val root = testRoot(context)
        val payload = ByteArray(32 * 1024) { (it % 233).toByte() }
        val transport = ControlledCallFactory(
            payload = payload,
            holdFirstResponse = false,
            forcePartialResponseAtZero = true,
            omitContentRange = true
        )
        val manager = manager(context, root, transport)
        manager.start()
        try {
            val id = manager.enqueue(
                "https://pocketlink.test/invalid-range.bin", "Downloads/range", "invalid-range.bin"
            ).getString("id")
            awaitStatus(manager, id, "failed")
            val destination = awaitDestination(manager, id)
            assertTrue("Invalid partial response was incorrectly finalized", !File(destination).exists())
            assertTrue(
                findJob(manager, id).optString("error").contains("invalid partial content range")
            )
        } finally {
            manager.close()
        }
    }

    @Test
    fun cancellationDoesNotFinalizePartialDownload() {
        val context = isolatedContext()
        val root = testRoot(context)
        val transport = ControlledCallFactory(ByteArray(64 * 1024) { (it % 239).toByte() })
        val manager = manager(context, root, transport)
        manager.start()
        try {
            val id = manager.enqueue(
                "https://pocketlink.test/cancel.bin", "Downloads/cancel", "cancelled.bin"
            ).getString("id")
            assertTrue("The first response did not start", transport.firstChunkSent.await(5, TimeUnit.SECONDS))
            val destination = awaitDestination(manager, id)
            awaitCondition("Partial file was not written") { File("$destination.part").length() >= 1024 }

            manager.cancel(id)
            awaitStatus(manager, id, "cancelled")
            Thread.sleep(100)

            assertTrue("Cancelled download was incorrectly finalized", !File(destination).exists())
            assertEquals("cancelled", findJob(manager, id).getString("status"))
        } finally {
            manager.close()
        }
    }

    private fun writePersistedFinalizingJob(
        context: Context,
        id: String,
        destination: File,
        totalBytes: Long
    ) {
        val persistedJob = JSONObject()
            .put("id", id)
            .put("url", "https://pocketlink.test/finalizing.bin")
            .put("file_name", destination.name)
            .put("requested_directory", "Downloads/recovery")
            .put("requested_file_name", destination.name)
            .put("destination_path", destination.canonicalPath)
            .put("created_at", System.currentTimeMillis())
            .put("downloaded_bytes", totalBytes)
            .put("total_bytes", totalBytes)
            .put("speed_bytes_per_second", 0)
            .put("status", "finalizing")
            .put("error", JSONObject.NULL)
        check(context.getSharedPreferences("server-downloads", Context.MODE_PRIVATE)
            .edit()
            .putString("jobs_v1", JSONArray().put(persistedJob).toString())
            .commit())
    }

    private fun manager(
        context: Context,
        root: File,
        transport: Call.Factory,
        moveFile: ((File, File) -> Unit)? = null
    ) =
        ServerDownloadManager(
            context = context,
            root = { root },
            markMediaIndexDirty = {},
            callFactory = transport,
            moveFile = moveFile
        )

    private fun isolatedContext(): Context {
        val app = ApplicationProvider.getApplicationContext<Context>()
        val namespace = "download-test-${UUID.randomUUID()}"
        return object : ContextWrapper(app) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                app.getSharedPreferences("$namespace-$name", mode)
        }
    }

    private fun testRoot(context: Context): File =
        File(context.cacheDir, "download-queue-${UUID.randomUUID()}").apply { check(mkdirs()) }

    private fun awaitDestination(manager: ServerDownloadManager, id: String): String {
        var destination: String? = null
        awaitCondition("Download destination was not assigned") {
            destination = findJob(manager, id).optString("destination_path")
                .takeIf { it.isNotBlank() && it != "null" }
            destination != null
        }
        return requireNotNull(destination)
    }

    private fun awaitStatus(manager: ServerDownloadManager, id: String, expected: String) {
        awaitCondition("Job $id did not reach $expected; current job: ${findJob(manager, id)}") {
            findJob(manager, id).optString("status") == expected
        }
    }

    private fun findJob(manager: ServerDownloadManager, id: String): JSONObject {
        val items = manager.list().getJSONArray("items")
        for (index in 0 until items.length()) {
            val item = items.getJSONObject(index)
            if (item.optString("id") == id) return item
        }
        throw AssertionError("Download job $id disappeared from the queue")
    }

    private fun awaitCondition(message: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12)
        while (System.nanoTime() < deadline) {
            if (condition()) return
            Thread.sleep(25)
        }
        assertTrue(message, condition())
    }

    /**
     * Deterministic fake HTTP transport. It records Range headers and can hold
     * the first response after 1 KiB so pause, cancel and host shutdown are
     * exercised without depending on emulator networking or cleartext policy.
     */
    private class CallRegistrationGate : Call.Factory {
        val callCreated = CountDownLatch(1)
        val allowRegistration = CountDownLatch(1)
        val executeCount = AtomicInteger(0)

        override fun newCall(request: Request): Call {
            callCreated.countDown()
            check(allowRegistration.await(5, TimeUnit.SECONDS)) { "Call registration gate timed out" }
            val delegate = OkHttpClient().newCall(request)
            return object : Call by delegate {
                override fun execute(): Response {
                    executeCount.incrementAndGet()
                    return delegate.execute()
                }
            }
        }
    }

    private class ControlledCallFactory(
        private val payload: ByteArray,
        private val truncateAfterBytes: Int = payload.size,
        private val holdFirstResponse: Boolean = true,
        private val forcePartialResponseAtZero: Boolean = false,
        private val omitContentRange: Boolean = false
    ) : Call.Factory {
        private val requestCount = AtomicInteger(0)
        val firstChunkSent = CountDownLatch(1)
        val rangeHeaders = CopyOnWriteArrayList<String?>()

        override fun newCall(request: Request): Call {
            val index = requestCount.getAndIncrement()
            val range = request.header("Range")
            rangeHeaders.add(range)
            val start = range?.substringAfter("bytes=")?.substringBefore('-')?.toIntOrNull() ?: 0
            return ControlledCall(
                request = request,
                payload = payload,
                start = start,
                pauseAfterFirstChunk = holdFirstResponse && index == 0 && start == 0,
                endAt = minOf(payload.size, truncateAfterBytes),
                firstChunkSent = firstChunkSent,
                forcePartialResponseAtZero = forcePartialResponseAtZero,
                omitContentRange = omitContentRange
            )
        }
    }

    private class ControlledCall(
        private val request: Request,
        private val payload: ByteArray,
        private val start: Int,
        private val pauseAfterFirstChunk: Boolean,
        private val endAt: Int,
        private val firstChunkSent: CountDownLatch,
        private val forcePartialResponseAtZero: Boolean,
        private val omitContentRange: Boolean
    ) : Call by OkHttpClient().newCall(request) {
        private val cancelled = AtomicBoolean(false)
        private val releaseBody = CountDownLatch(1)
        @Volatile private var executed = false

        override fun request(): Request = request

        override fun execute(): Response {
            if (cancelled.get()) throw IOException("Canceled")
            executed = true
            val partial = start > 0 || forcePartialResponseAtZero
            val body = ControlledResponseBody(
                payload = payload,
                start = start,
                pauseAfterFirstChunk = pauseAfterFirstChunk,
                endAt = endAt,
                isCancelled = { cancelled.get() },
                releaseBody = releaseBody,
                firstChunkSent = firstChunkSent
            )
            val builder = Response.Builder()
                .request(request)
                .protocol(Protocol.HTTP_1_1)
                .code(if (partial) 206 else 200)
                .message(if (partial) "Partial Content" else "OK")
                .header("Accept-Ranges", "bytes")
                .header("Content-Length", (payload.size - start).toString())
            if (partial && !omitContentRange) {
                builder.header("Content-Range", "bytes $start-${payload.size - 1}/${payload.size}")
            }
            return builder.body(body).build()
        }

        override fun enqueue(responseCallback: Callback) {
            responseCallback.onFailure(this, IOException("Asynchronous execution is not used by this test"))
        }

        override fun cancel() {
            cancelled.set(true)
            releaseBody.countDown()
        }

        override fun isExecuted(): Boolean = executed
        override fun isCanceled(): Boolean = cancelled.get()
        override fun timeout(): Timeout = Timeout.NONE
        override fun clone(): Call = ControlledCall(
            request, payload, start, pauseAfterFirstChunk, endAt, firstChunkSent,
            forcePartialResponseAtZero, omitContentRange
        )
    }

    private class ControlledResponseBody(
        payload: ByteArray,
        start: Int,
        pauseAfterFirstChunk: Boolean,
        endAt: Int,
        isCancelled: () -> Boolean,
        releaseBody: CountDownLatch,
        firstChunkSent: CountDownLatch
    ) : ResponseBody() {
        private val mediaType = "application/octet-stream".toMediaType()
        private val length = (payload.size - start).toLong()
        private val buffered: BufferedSource

        init {
            var offset = start
            var firstChunkDelivered = false
            val source = object : Source {
                override fun read(sink: Buffer, byteCount: Long): Long {
                    if (isCancelled()) {
                        Thread.sleep(100)
                        throw IOException("Canceled")
                    }
                    if (offset >= endAt) return -1
                    if (pauseAfterFirstChunk && firstChunkDelivered) {
                        if (!releaseBody.await(10, TimeUnit.SECONDS)) {
                            throw IOException("Test response timed out")
                        }
                        if (isCancelled()) {
                            Thread.sleep(100)
                            throw IOException("Canceled")
                        }
                    }
                    val count = minOf(
                        byteCount.toInt(),
                        endAt - offset,
                        if (pauseAfterFirstChunk && !firstChunkDelivered) 1024 else Int.MAX_VALUE
                    )
                    sink.write(payload, offset, count)
                    offset += count
                    if (pauseAfterFirstChunk && !firstChunkDelivered) {
                        firstChunkDelivered = true
                        firstChunkSent.countDown()
                    }
                    return count.toLong()
                }

                override fun timeout(): Timeout = Timeout.NONE
                override fun close() = Unit
            }
            buffered = source.buffer()
        }

        override fun contentType() = mediaType
        override fun contentLength() = length
        override fun source(): BufferedSource = buffered
    }
}
