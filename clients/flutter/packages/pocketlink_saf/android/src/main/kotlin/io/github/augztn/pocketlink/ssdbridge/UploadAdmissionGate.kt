package io.github.augztn.pocketlink.ssdbridge

import java.util.concurrent.Semaphore

/** Bounds concurrent multipart parsing and upload staging without imposing a file-size cap. */
internal class UploadAdmissionGate(maxConcurrentUploads: Int) {
    private val permits = Semaphore(maxConcurrentUploads.also {
        require(it > 0) { "maxConcurrentUploads must be positive" }
    }, true)

    fun tryAcquire(): Boolean = permits.tryAcquire()

    fun release() {
        permits.release()
    }
}
