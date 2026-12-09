package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import fi.iki.elonen.NanoHTTPD
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/** Authenticated remote controls for the Host-local GGUF runtime. */
internal class HostAiRuntimeApiRoutes(
    private val context: Context,
    private val json: (JSONObject) -> NanoHTTPD.Response,
    private val bad: (String) -> NanoHTTPD.Response,
    private val error: (NanoHTTPD.Response.Status, String) -> NanoHTTPD.Response,
    private val parseJsonBody: (NanoHTTPD.IHTTPSession) -> JSONObject?
) {
    private val settings by lazy {
        context.getSharedPreferences("host-ai-runtime", Context.MODE_PRIVATE)
    }

    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (!session.uri.startsWith("/api/ai/runtime")) return null
        if (session.uri == "/api/ai/runtime" && session.method == NanoHTTPD.Method.GET) {
            return json(JSONObject(HostAiRuntimeManager.snapshot(context))
                .put("settings", runtimeSettings()))
                .apply { addHeader("Cache-Control", "no-store") }
        }
        if (session.uri == "/api/ai/runtime/settings" && session.method == NanoHTTPD.Method.PUT) {
            val body = parseJsonBody(session) ?: return bad("A JSON runtime settings body is required")
            val contextSize = body.optInt("context_size", -1)
            val threads = body.optInt("threads", -1)
            val maxThreads = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
            if (contextSize !in listOf(512, 1024, 2048, 4096) || threads !in 1..maxThreads) {
                return bad("Choose a supported context length and a CPU thread count within this Host's available processors.")
            }
            val saved = settings.edit().putInt("context_size", contextSize)
                .putInt("threads", threads).commit()
            if (!saved) return error(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not persist Local AI runtime settings.")
            return json(runtimeSettings())
        }
        if (session.uri == "/api/ai/runtime/load" && session.method == NanoHTTPD.Method.POST) {
            val body = parseJsonBody(session) ?: return bad("A JSON model load request is required")
            val filename = body.optString("filename").trim()
            val contextSize = body.optInt("context_size", runtimeSettings().optInt("context_size"))
            val threads = body.optInt("threads", runtimeSettings().optInt("threads"))
            val maxThreads = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
            if (filename.isBlank() || !filename.endsWith(".gguf", ignoreCase = true)) {
                return bad("Select a GGUF filename from the Host model inventory.")
            }
            if (contextSize !in listOf(512, 1024, 2048, 4096) || threads !in 1..maxThreads) {
                return bad("Invalid runtime context length or CPU thread count.")
            }
            return awaitRuntime { callback -> HostAiRuntimeManager.load(context, filename, contextSize, threads, callback) }
        }
        if (session.uri == "/api/ai/runtime/unload" && session.method == NanoHTTPD.Method.POST) {
            return awaitRuntime { callback -> HostAiRuntimeManager.unload(callback) }
        }
        return error(NanoHTTPD.Response.Status.NOT_FOUND, "AI runtime operation not found")
    }

    private fun runtimeSettings(): JSONObject {
        val storedContext = settings.getInt("context_size", 1024)
        val contextSize = listOf(512, 1024, 2048, 4096).filter { it <= storedContext }.maxOrNull() ?: 512
        val maxThreads = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
        val threads = settings.getInt("threads", 2).coerceIn(1, maxThreads)
        return JSONObject().put("context_size", contextSize).put("threads", threads).put("max_threads", maxThreads)
    }

    private fun awaitRuntime(
        start: ((Map<String, Any?>?, Throwable?) -> Unit) -> Unit
    ): NanoHTTPD.Response {
        val latch = CountDownLatch(1)
        val value = AtomicReference<Map<String, Any?>?>()
        val failure = AtomicReference<Throwable?>()
        start { result, throwable ->
            value.set(result)
            failure.set(throwable)
            latch.countDown()
        }
        if (!latch.await(180, TimeUnit.SECONDS)) {
            return error(NanoHTTPD.Response.Status.SERVICE_UNAVAILABLE, "The Host AI runtime operation timed out.")
        }
        val problem = failure.get()
        if (problem != null) {
            return error(NanoHTTPD.Response.Status.CONFLICT, problem.message ?: "The Host AI runtime operation failed.")
        }
        return json(JSONObject(value.get() ?: HostAiRuntimeManager.snapshot(context)))
            .apply { addHeader("Cache-Control", "no-store") }
    }
}
