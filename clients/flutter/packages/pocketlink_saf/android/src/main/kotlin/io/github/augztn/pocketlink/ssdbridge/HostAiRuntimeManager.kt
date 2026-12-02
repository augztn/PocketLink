package io.github.augztn.pocketlink.ssdbridge

import android.app.ActivityManager
import android.content.Context
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Build
import java.util.concurrent.Executors

/**
 * Serializes expensive llama.cpp lifecycle operations away from the UI thread.
 * This first lifecycle layer deliberately exposes availability and load state;
 * it does not claim that a model is suitable based on file size alone.
 */
internal object HostAiRuntimeManager {
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "PocketLink-AI-Runtime").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile private var state = "unloaded"
    @Volatile private var modelName: String? = null
    @Volatile private var lastError: String? = null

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
            "last_error" to lastError
        )
    }

    fun load(
        context: Context,
        filename: String,
        contextSize: Int,
        threads: Int,
        callback: (Map<String, Any?>?, Throwable?) -> Unit
    ) {
        executor.execute {
            try {
                check(Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()) {
                    "Enable All files access in Host → Storage before loading shared AI models."
                }
                check(NativeLlamaRuntime.isAvailable()) {
                    "The llama.cpp runtime library is not available in this build."
                }
                val file = HostAiModelStore(Environment.getExternalStorageDirectory()).resolveModel(filename)
                val memory = ActivityManager.MemoryInfo()
                (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(memory)
                check(!memory.lowMemory) {
                    "Android reports low memory. Close other apps before loading a local model."
                }
                state = "loading"
                modelName = null
                lastError = null
                val loaded = NativeLlamaRuntime.load(file.absolutePath, contextSize, threads)
                check(loaded) { "llama.cpp could not load the selected GGUF model." }
                modelName = file.name
                state = "loaded"
                callbackOnMain(callback, snapshot(context), null)
            } catch (error: Throwable) {
                state = if (NativeLlamaRuntime.isLoaded()) "loaded" else "error"
                lastError = error.message ?: "The local model could not be loaded."
                callbackOnMain(callback, null, error)
            }
        }
    }

    fun unload(callback: (Map<String, Any?>?, Throwable?) -> Unit) {
        executor.execute {
            try {
                NativeLlamaRuntime.cancel()
                NativeLlamaRuntime.unload()
                modelName = null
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

    private fun callbackOnMain(
        callback: (Map<String, Any?>?, Throwable?) -> Unit,
        value: Map<String, Any?>?,
        error: Throwable?
    ) {
        mainHandler.post { callback(value, error) }
    }
}
