package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import androidx.test.ext.junit.runners.AndroidJUnit4

@RunWith(AndroidJUnit4::class)
class ExternalStorageAccessRegressionTest {
    @Test
    fun uniqueNamedChildRejectsDuplicateDisplayNames() {
        assertEquals("only", uniqueNamedChild(listOf("only", "other"), "only") { it })
        assertNull(uniqueNamedChild(listOf("first", "second"), "duplicate") { "duplicate" })
        assertNull(uniqueNamedChild(listOf("first", "second"), "missing") { it })
    }

    @Test
    fun persistedSafRootDoesNotFallBackToAnotherFilesystemRoot() {
        assertFalse(shouldUseFilesystemRootFallback("content://provider/tree/primary%3A"))
        assertFalse(shouldUseFilesystemRootFallback(""))
        assertTrue(shouldUseFilesystemRootFallback(null))
    }
}
