package io.github.augztn.pocketlink.ssdbridge

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertThrows
import org.junit.Test

class HostAiModelDeletionLockTest {
    @Test
    fun refusesDeletionWhileRuntimeIsLoadingOrUnloading() {
        val lock = Any()
        var state = "loading"
        var deleted = false

        assertThrows(IllegalStateException::class.java) {
            withHostAiModelDeletionLock(lock, { state }, { null }, "model.gguf") {
                deleted = true
            }
        }
        assertFalse(deleted)

        state = "unloading"
        assertThrows(IllegalStateException::class.java) {
            withHostAiModelDeletionLock(lock, { state }, { null }, "model.gguf") {
                deleted = true
            }
        }
        assertFalse(deleted)
    }

    @Test
    fun refusesLoadedModelButAllowsDeletingAnotherModel() {
        val lock = Any()
        val state = "loaded"
        val loadedModel = "active.gguf"

        assertThrows(IllegalStateException::class.java) {
            withHostAiModelDeletionLock(lock, { state }, { loadedModel }, loadedModel) { true }
        }
        assertTrue(
            withHostAiModelDeletionLock(lock, { state }, { loadedModel }, "other.gguf") { true }
        )
    }

    @Test
    fun deletionAndLoadTransitionCannotPassEachOther() {
        val lock = Any()
        var state = "unloaded"
        val deletionEntered = CountDownLatch(1)
        val allowDeletionToFinish = CountDownLatch(1)
        val transitionFinished = CountDownLatch(1)
        val transitionStarted = AtomicBoolean(false)

        val deletion = Thread {
            withHostAiModelDeletionLock(lock, { state }, { null }, "model.gguf") {
                deletionEntered.countDown()
                check(allowDeletionToFinish.await(2, TimeUnit.SECONDS))
            }
        }
        deletion.start()
        assertTrue(deletionEntered.await(2, TimeUnit.SECONDS))

        val loadTransition = Thread {
            synchronized(lock) { state = "loading" }
            transitionStarted.set(true)
            transitionFinished.countDown()
        }
        loadTransition.start()

        try {
            assertFalse(transitionFinished.await(100, TimeUnit.MILLISECONDS))
        } finally {
            allowDeletionToFinish.countDown()
        }

        deletion.join(2_000)
        loadTransition.join(2_000)
        assertFalse(deletion.isAlive)
        assertFalse(loadTransition.isAlive)
        assertTrue(transitionStarted.get())
        assertEquals("loading", state)
    }
}
