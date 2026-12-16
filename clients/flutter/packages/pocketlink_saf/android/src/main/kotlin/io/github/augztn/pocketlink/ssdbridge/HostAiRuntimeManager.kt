package io.github.augztn.pocketlink.ssdbridge

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors

/** Serializes expensive llama.cpp lifecycle operations away from the UI thread. */
internal object HostAiRuntimeManager {
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "PocketLink-AI-Runtime").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val generationGate = SingleFlightGate()

    @Volatile private var state = "unloaded"
    @Volatile private var modelName: String? = null
    @Volatile private var lastError: String? = null
    @Volatile private var memoryEstimate: Map<String, Any?>? = null
    @Volatile private var modelMetadata: Map<String, Any?>? = null

    fun snapshot(context: Context): Map<String, Any?> {
        val memory = ActivityManager.MemoryInfo()
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(memory)
        return mapOf(
            "available" to NativeLlamaRuntime.isAvailable(),
            "loaded" to (state == "loaded" && NativeLlamaRuntime.isLoaded()),
            "state" to state,
            "model" to modelName,
            "available_memory_bytes" to memory.availMem,
            "low_memory" to memory.lowMemory,
            "memory_estimate" to memoryEstimate,
            "model_metadata" to modelMetadata,
            "last_error" to lastError
        )
    }

    fun load(context: Context, filename: String, contextSize: Int, threads: Int,
             callback: (Map<String, Any?>?, Throwable?) -> Unit) {
        synchronized(this) {
            if (state == "loading" || state == "unloading") {
                callbackOnMain(callback, null, IllegalStateException(
                    "The Host AI runtime is already changing state. Retry when the current operation finishes."
                ))
                return
            }
            // Publish the lifecycle transition before queuing any disk inspection. The
            // model inventory uses this state to prevent deleting a file being loaded.
            state = "loading"
            lastError = null
            executor.execute {
            try {
                check(state == "loading") { "The Host model load was cancelled." }
                check(Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()) {
                    "Enable All files access in Host → Storage before loading shared AI models."
                }
                check(NativeLlamaRuntime.isAvailable()) {
                    "The llama.cpp runtime library is not available in this build."
                }
                val file = HostAiModelStore(Environment.getExternalStorageDirectory()).resolveModel(filename)
                val inspection = HostAiModelInspector.inspect(file)
                val estimate = inspection.estimate(contextSize)
                val memory = ActivityManager.MemoryInfo()
                (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(memory)
                memoryEstimate = estimate.toMap(memory.availMem, memory.lowMemory)
                modelMetadata = mapOf(
                    "name" to (inspection.name ?: file.name),
                    "architecture" to inspection.architecture,
                    "gguf_version" to inspection.version,
                    "tensor_count" to inspection.tensorCount,
                    "trained_context_length" to inspection.trainedContextLength,
                    "embedding_length" to inspection.embeddingLength,
                    "block_count" to inspection.blockCount,
                    "attention_head_count" to inspection.attentionHeadCount,
                    "kv_head_count" to inspection.kvHeadCount
                )
                check(estimate.canLoad(memory.availMem, memory.lowMemory)) {
                    val reason = if (memory.lowMemory) {
                        "Android reports low memory. Close other apps before loading a local model."
                    } else {
                        "Estimated model working set is ${estimate.estimatedWorkingSetBytes} bytes, but only ${memory.availMem} bytes are currently available. Choose a smaller GGUF quantization or close other apps."
                    }
                    reason
                }
                check(state == "loading") { "The Host model load was cancelled." }
                modelName = null
                check(NativeLlamaRuntime.load(file.absolutePath, contextSize, threads)) {
                    "llama.cpp could not load the selected GGUF model."
                }
                check(state == "loading") { "The Host model load was cancelled." }
                val loadCompleted = synchronized(this) {
                    if (state == "loading") {
                        modelName = file.name
                        state = "loaded"
                        true
                    } else {
                        false
                    }
                }
                check(loadCompleted) { "The Host model load was cancelled." }
                callbackOnMain(callback, snapshot(context), null)
            } catch (error: Throwable) {
                synchronized(this) {
                    // An unload request owns the state transition once it has been queued.
                    if (state != "unloading") {
                        state = if (runCatching { NativeLlamaRuntime.isLoaded() }.getOrDefault(false)) "loaded" else "error"
                        lastError = error.message ?: "The local model could not be loaded."
                    }
                }
                callbackOnMain(callback, null, error)
            }
            }
        }
    }

    /** Runs model deletion under the same lock used by load/unload transitions. */
    fun <T> deleteModelIfUnused(filename: String, delete: () -> T): T =
        withHostAiModelDeletionLock(this, { state }, { modelName }, filename, delete)

    fun generate(
        messages: List<NativeLlamaRuntime.ChatMessage>,
        maxTokens: Int,
        onToken: (String) -> Unit,
        callback: (String?, Throwable?) -> Unit
    ): Boolean {
        // llama.cpp inference is single-session. Reject overlapping requests rather
        // than allowing the single-thread executor's unbounded queue to grow.
        if (!generationGate.tryAcquire()) return false
        try {
            executor.execute {
                var output: String? = null
                var failure: Throwable? = null
                try {
                    check(state == "loaded" && NativeLlamaRuntime.isLoaded()) {
                        "Load a GGUF model on the Host before starting a chat."
                    }
                    val prompt = NativeLlamaRuntime.formatChat(messages)
                    check(state == "loaded") { "The Host model is unloading; retry after it finishes." }
                    output = NativeLlamaRuntime.generate(prompt, maxTokens) { token -> onToken(token) }
                } catch (error: Throwable) {
                    failure = error
                } finally {
                    generationGate.release()
                }
                callback(output, failure)
            }
        } catch (error: Throwable) {
            generationGate.release()
            callback(null, error)
        }
        return true
    }

    fun unload(callback: (Map<String, Any?>?, Throwable?) -> Unit) {
        // Keep state publication and queue insertion under the same monitor as
        // load(), so load/unload enqueue order cannot diverge from lifecycle state.
        synchronized(this) {
            state = "unloading"
            NativeLlamaRuntime.cancel()
            executor.execute {
                try {
                    NativeLlamaRuntime.unload()
                    modelName = null
                    memoryEstimate = null
                    modelMetadata = null
                    state = "unloaded"
                    lastError = null
                    callbackOnMain(callback, mapOf(
                        "available" to NativeLlamaRuntime.isAvailable(),
                        "loaded" to false,
                        "state" to state,
                        "model" to null,
                        "last_error" to null
                    ), null)
                } catch (error: Throwable) {
                    state = "error"
                    lastError = error.message ?: "The local model could not be unloaded."
                    callbackOnMain(callback, null, error)
                }
            }
        }
    }

    private fun callbackOnMain(callback: (Map<String, Any?>?, Throwable?) -> Unit,
                               value: Map<String, Any?>?, error: Throwable?) {
        mainHandler.post { callback(value, error) }
    }
}


/**
 * Makes the runtime-state check and model-file deletion atomic relative to
 * load/unload state transitions guarded by the same lifecycle monitor.
 */
internal fun <T> withHostAiModelDeletionLock(
    lifecycleLock: Any,
    state: () -> String,
    modelName: () -> String?,
    filename: String,
    delete: () -> T
): T = synchronized(lifecycleLock) {
    val currentState = state()
    check(currentState != "loading" && currentState != "unloading") {
        "Wait for the runtime to finish before deleting a model."
    }
    check(!(currentState == "loaded" && modelName() == filename)) {
        "Unload this model before deleting it."
    }
    delete()
}
