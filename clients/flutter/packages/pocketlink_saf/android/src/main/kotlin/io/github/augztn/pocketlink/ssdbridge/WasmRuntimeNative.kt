package io.github.augztn.pocketlink.ssdbridge

/**
 * Internal smoke-test bridge for the embedded Wasmer engine.
 *
 * This is deliberately not connected to application deployment or the runtime
 * catalog. General WASI workloads require metering, memory/time limits,
 * filesystem isolation, and a reviewed networking model before activation.
 */
internal object WasmRuntimeNative {
    private const val MAX_SMOKE_MODULE_BYTES = 4 * 1024 * 1024

    private val loaded: Boolean = runCatching {
        System.loadLibrary("pocketlink_wasm_runtime")
    }.isSuccess

    fun isAvailable(): Boolean = loaded

    fun runAddOne(module: ByteArray, value: Int): Int {
        check(loaded) { "The embedded WebAssembly engine is not packaged for this ABI" }
        require(module.isNotEmpty() && module.size <= MAX_SMOKE_MODULE_BYTES) {
            "WASM smoke module size is outside the permitted range"
        }
        return nativeRunAddOne(module, value)
    }

    private external fun nativeRunAddOne(module: ByteArray, value: Int): Int
}
