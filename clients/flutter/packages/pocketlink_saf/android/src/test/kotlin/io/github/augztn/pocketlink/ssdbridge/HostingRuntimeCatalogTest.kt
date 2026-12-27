package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HostingRuntimeCatalogTest {
    @Test
    fun onlyStaticRuntimeIsAdvertisedAsAvailableOnAndroid() {
        assertEquals(HostingRuntime.entries.toSet(), HostingRuntimeCatalog.all.map { it.runtime }.toSet())
        assertTrue(HostingRuntimeCatalog.get(HostingRuntime.STATIC).available)
        assertNull(HostingRuntimeCatalog.get(HostingRuntime.STATIC).reason)

        listOf(HostingRuntime.NODE, HostingRuntime.PYTHON, HostingRuntime.GO, HostingRuntime.PHP)
            .forEach { runtime ->
                val availability = HostingRuntimeCatalog.get(runtime)
                assertFalse("$runtime must not be advertised as executable", availability.available)
                assertNotNull(availability.reason)
                assertTrue(availability.reason!!.contains("not implemented"))
            }
    }

    @Test
    fun rejectsCreationRequestsForRuntimesThatAreNotExecutable() {
        HostingRuntimeCatalog.requireAvailable(HostingRuntime.STATIC)

        listOf(HostingRuntime.NODE, HostingRuntime.PYTHON, HostingRuntime.GO, HostingRuntime.PHP)
            .forEach { runtime ->
                val failure = runCatching {
                    HostingRuntimeCatalog.requireAvailable(runtime)
                }.exceptionOrNull()
                assertTrue("$runtime should be rejected", failure is IllegalArgumentException)
                assertTrue(
                    failure?.message.orEmpty().contains("not implemented")
                )
            }
    }

    @Test
    fun catalogDoesNotTreatStagedRuntimePacksAsRunnable() {
        val dynamic = HostingRuntimeCatalog.all.filter { it.runtime != HostingRuntime.STATIC }
        assertEquals(4, dynamic.size)
        assertTrue(dynamic.none { it.available })
    }
}
