package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

class McpClientIdentityStoreTest {
    private class MemoryPersistence : McpClientIdentityStore.Persistence {
        var value: String? = null
        override fun read(): String? = value
        override fun write(value: String) { this.value = value }
    }

    private fun store(persistence: MemoryPersistence = MemoryPersistence()) =
        McpClientIdentityStore(persistence) to persistence

    @Test fun pairingRequiresExplicitLocalApprovalAndStoresOnlyVerifier() {
        val (store, persistence) = store()
        assertNull(store.pair("ChatGPT", setOf("read"), false))
        val paired = store.pair("ChatGPT", setOf("read", "sensitive"), true)!!
        assertTrue(paired.bearerToken.startsWith("plmcp_"))
        assertEquals(paired.client, store.authenticate(paired.bearerToken))
        assertFalse(persistence.value.orEmpty().contains(paired.bearerToken))
        assertTrue(persistence.value.orEmpty().contains("token_digest"))
    }

    @Test fun rotationInvalidatesOldTokenAndRevocationInvalidatesNewToken() {
        val (store, _) = store()
        val paired = store.pair("Desktop", setOf("read"), true)!!
        assertNull(store.rotate(paired.client.id, false))
        val rotated = store.rotate(paired.client.id, true)!!
        assertNull(store.authenticate(paired.bearerToken))
        assertEquals(paired.client.id, store.authenticate(rotated)?.id)
        assertTrue(store.revoke(paired.client.id))
        assertNull(store.authenticate(rotated))
        assertFalse(store.revoke(paired.client.id))
    }

    @Test fun rejectsUnknownScopesAndMalformedTokens() {
        val (store, _) = store()
        assertNull(store.pair("Client", setOf("root"), true))
        assertNull(store.authenticate("not-a-token"))
        assertNull(store.pair("   ", setOf("read"), true))
    }

    @Test fun concurrentInstancesDoNotLosePairedClients() {
        val persistence = MemoryPersistence()
        val workers = 8
        val pairsPerWorker = 10
        val ready = CountDownLatch(workers)
        val start = CountDownLatch(1)
        val executor = Executors.newFixedThreadPool(workers)
        try {
            val futures = (0 until workers).map { worker ->
                executor.submit {
                    val store = McpClientIdentityStore(persistence)
                    ready.countDown()
                    start.await()
                    repeat(pairsPerWorker) { index ->
                        store.pair("client-$worker-$index", setOf("read"), true)
                            ?: error("Pairing unexpectedly failed")
                    }
                }
            }
            ready.await()
            start.countDown()
            futures.forEach { it.get() }
            assertEquals(workers * pairsPerWorker, McpClientIdentityStore(persistence).listClients().size)
        } finally {
            executor.shutdownNow()
        }
    }

    @Test fun pairedClientRegistryIsBoundedWithoutEvictingExistingClients() {
        val (store, _) = store()
        val paired = (0 until McpClientIdentityStore.MAX_PAIRED_CLIENTS).map { index ->
            store.pair("client-$index", setOf("read"), true)
                ?: error("Pairing $index unexpectedly failed")
        }

        assertEquals(McpClientIdentityStore.MAX_PAIRED_CLIENTS, store.listClients().size)
        assertNull(store.pair("overflow", setOf("read"), true))
        assertEquals(paired.first().client, store.authenticate(paired.first().bearerToken))
        assertEquals(
            paired.map { it.client.id }.toSet(),
            store.listClients().map { it.id }.toSet()
        )

        assertTrue(store.revoke(paired.first().client.id))
        val replacement = store.pair("replacement", setOf("read"), true)
        assertNotNull(replacement)
        assertEquals(McpClientIdentityStore.MAX_PAIRED_CLIENTS, store.listClients().size)
        assertNull(store.authenticate(paired.first().bearerToken))
        assertEquals(replacement!!.client, store.authenticate(replacement.bearerToken))
    }

    @Test fun persistsClientScopesAndIdentity() {
        val persistence = MemoryPersistence()
        val first = McpClientIdentityStore(persistence)
        val paired = first.pair("Phone", setOf("read", "sensitive"), true)!!
        val second = McpClientIdentityStore(persistence)
        assertEquals(paired.client, second.authenticate(paired.bearerToken))
        assertEquals(paired.client, second.listClients().single())
    }
}
