package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WasmRuntimeNativeTest {
    @Test
    fun embeddedWasmerEngineExecutesWasmOnTheAndroidDevice() {
        assertTrue(
            "The Wasmer JNI library must be packaged for the emulator ABI",
            WasmRuntimeNative.isAvailable()
        )

        val addOneWat = """
            (module
              (func (export "add_one") (param i32) (result i32)
                local.get 0
                i32.const 1
                i32.add))
        """.trimIndent().toByteArray(Charsets.UTF_8)

        assertEquals(42, WasmRuntimeNative.runAddOne(addOneWat, 41))
    }

    @Test
    fun rejectsInvalidModuleWithoutCrashingTheProcess() {
        assertTrue(WasmRuntimeNative.isAvailable())
        val failure = runCatching {
            WasmRuntimeNative.runAddOne("not a wasm module".toByteArray(), 1)
        }
        assertTrue("Invalid module must fail as a managed exception", failure.isFailure)
    }
}
