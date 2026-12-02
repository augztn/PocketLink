package io.github.augztn.pocketlink.ssdbridge

/**
 * JNI boundary for the Host-owned GGUF inference runtime.
 *
 * Call load/generate/unload from a worker thread. Generation invokes TokenCallback
 * on that same worker thread; callers must marshal UI or HTTP writes as needed.
 */
internal object NativeLlamaRuntime {
    fun interface TokenCallback {
        fun onToken(token: String)
    }

    private val libraryLoaded: Boolean = try {
        System.loadLibrary("pocketlink_llama")
        true
    } catch (error: UnsatisfiedLinkError) {
        NativeDiagnostics.record(
            level = "WARN",
            category = "ai",
            component = "llama_runtime",
            message = "Native GGUF runtime library is unavailable",
            fields = mapOf("error_type" to error.javaClass.simpleName)
        )
        false
    } catch (error: SecurityException) {
        NativeDiagnostics.record(
            level = "ERROR",
            category = "ai",
            component = "llama_runtime",
            message = "Native GGUF runtime could not be loaded",
            fields = mapOf("error_type" to error.javaClass.simpleName)
        )
        false
    }

    fun isAvailable(): Boolean = libraryLoaded

    fun isLoaded(): Boolean = libraryLoaded && nativeIsLoaded()

    fun load(modelPath: String, contextSize: Int = 1024, threads: Int = 2): Boolean {
        check(libraryLoaded) { "The native GGUF runtime is not included in this build." }
        require(modelPath.isNotBlank()) { "A GGUF model path is required." }
        require(contextSize in MIN_CONTEXT..MAX_CONTEXT) {
            "Context size must be between $MIN_CONTEXT and $MAX_CONTEXT tokens."
        }
        require(threads in 1..MAX_THREADS) {
            "CPU thread count must be between 1 and $MAX_THREADS."
        }
        return nativeLoad(modelPath, contextSize, threads)
    }

    data class ChatMessage(val role: String, val content: String)

    fun formatChat(messages: List<ChatMessage>): String {
        check(libraryLoaded) { "The native GGUF runtime is not included in this build." }
        require(messages.isNotEmpty() && messages.size <= 64) { "Between 1 and 64 chat messages are required." }
        require(messages.all { it.role in setOf("system", "user", "assistant") && it.content.length <= MAX_PROMPT_CHARACTERS }) {
            "Chat messages contain an unsupported role or oversized content."
        }
        return nativeFormatChat(
            messages.map { it.role }.toTypedArray(),
            messages.map { it.content }.toTypedArray()
        )
    }

    fun generate(prompt: String, maxTokens: Int = 256, onToken: TokenCallback): String {
        check(libraryLoaded) { "The native GGUF runtime is not included in this build." }
        require(prompt.isNotBlank()) { "A non-empty prompt is required." }
        require(prompt.length <= MAX_PROMPT_CHARACTERS) { "The prompt is too long." }
        require(maxTokens in 1..MAX_OUTPUT_TOKENS) {
            "Maximum output tokens must be between 1 and $MAX_OUTPUT_TOKENS."
        }
        return nativeGenerate(prompt, maxTokens, onToken)
    }

    fun cancel() {
        if (libraryLoaded) nativeCancel()
    }

    fun unload(): Boolean = libraryLoaded && nativeUnload()

    private external fun nativeLoad(modelPath: String, contextSize: Int, threads: Int): Boolean
    private external fun nativeGenerate(prompt: String, maxTokens: Int, callback: TokenCallback): String
    private external fun nativeFormatChat(roles: Array<String>, contents: Array<String>): String
    private external fun nativeCancel()
    private external fun nativeUnload(): Boolean
    private external fun nativeIsLoaded(): Boolean

    private const val MIN_CONTEXT = 256
    private const val MAX_CONTEXT = 4096
    private const val MAX_THREADS = 8
    private const val MAX_OUTPUT_TOKENS = 2048
    private const val MAX_PROMPT_CHARACTERS = 32_768
}
