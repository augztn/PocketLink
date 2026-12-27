package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ExternalVolumeIdentityTest {
    @Test fun prefersUuidAndNormalizesCase() {
        assertEquals("uuid:abcd-1234", externalVolumeIdentity("ABCD-1234", "/storage/ABCD-1234", "USB"))
    }
    @Test fun usesMountPathWhenUuidIsUnavailable() {
        assertEquals("path:/storage/1234-5678", externalVolumeIdentity(null, "/storage/1234-5678", "USB"))
    }
    @Test fun fallsBackToDescriptionWithoutEnumerationIndex() {
        assertEquals("description:usb drive", externalVolumeIdentity(null, null, " USB Drive "))
    }
    @Test fun refusesToReuseKeysForDuplicateDescriptions() {
        val identities = listOf(
            externalVolumeIdentity(null, null, "USB Drive"),
            externalVolumeIdentity(null, null, " usb drive ")
        )
        assertEquals(listOf(null, null), uniqueExternalVolumeKeys(identities))
        assertNull(uniqueExternalVolumeKeys(listOf(identities.first())).single())
    }

    @Test fun refusesDuplicatePersistentUuidIdentities() {
        val identities = listOf(
            externalVolumeIdentity("ABCD", null, "USB Drive"),
            externalVolumeIdentity("abcd", null, "Another USB Drive")
        )
        assertEquals(listOf(null, null), uniqueExternalVolumeKeys(identities))
        assertEquals(true, isExternalVolumeIdentityAmbiguous(identities.first(), identities))
    }

    @Test fun refusesDuplicatePersistentMountPathIdentities() {
        val identities = listOf(
            externalVolumeIdentity(null, "/storage/1234-5678", "USB Drive"),
            externalVolumeIdentity(null, "/storage/1234-5678", "Another USB Drive")
        )
        assertEquals(listOf(null, null), uniqueExternalVolumeKeys(identities))
        assertEquals(true, isExternalVolumeIdentityAmbiguous(identities.first(), identities))
    }

    @Test fun keepsDistinctUuidAndPathIdentitiesAvailable() {
        val identities = listOf(
            externalVolumeIdentity("ABCD", null, "USB Drive"),
            externalVolumeIdentity(null, "/storage/1234", "USB Drive")
        )
        assertEquals(2, uniqueExternalVolumeKeys(identities).filterNotNull().distinct().size)
    }

    @Test fun detectsAmbiguousPersistedVolumeIdentity() {
        val identity = externalVolumeIdentity(null, null, "USB Drive")
        assertEquals(true, isExternalVolumeIdentityAmbiguous(identity, listOf(identity, identity)))
        assertEquals(true, isExternalVolumeIdentityAmbiguous(identity, listOf(identity)))
        assertEquals(false, isExternalVolumeIdentityAmbiguous("uuid:other", listOf("uuid:other")))
    }

    @Test fun createsStableStorageManagerVolumeKey() {
        assertEquals("usb-ad3ef737f718aec6", externalVolumeKey("uuid:abcd"))
    }
}
