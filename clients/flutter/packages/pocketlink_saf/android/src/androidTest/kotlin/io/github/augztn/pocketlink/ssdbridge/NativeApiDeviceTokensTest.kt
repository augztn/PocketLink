package io.github.augztn.pocketlink.ssdbridge

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NativeApiDeviceTokensTest {
    @Test
    fun issuesPersistsListsAndRevokesOpaqueDeviceCredentials() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val preferences = context.getSharedPreferences("device-token-security-test", 0)
        preferences.edit().clear().commit()

        val store = NativeApiDeviceTokens(preferences)
        val issued = store.issue("Living-room TV")
        val id = issued.getString("id")
        val token = issued.getString("token")

        assertTrue(token.startsWith("plk_"))
        assertTrue(store.isValid(token))
        assertEquals("Living-room TV", store.list().getJSONObject(0).getString("label"))
        assertFalse(preferences.getString("native_api_device_tokens_v1", "").orEmpty().contains(token))

        val reloaded = NativeApiDeviceTokens(preferences)
        assertTrue(reloaded.isValid(token))
        assertNotEquals(token, reloaded.issue("Phone").getString("token"))
        assertTrue(reloaded.revoke(id))
        assertFalse(reloaded.isValid(token))
        assertFalse(reloaded.revoke(id))
        assertEquals(1, reloaded.list().length())
    }

    @Test
    fun corruptedRegistryFailsClosedWithoutOverwritingStoredData() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val preferences = context.getSharedPreferences("device-token-corrupted-test", 0)
        val corrupted = "{not-valid-json"
        preferences.edit().putString("native_api_device_tokens_v1", corrupted).commit()
        val store = NativeApiDeviceTokens(preferences)

        var issueFailed = false
        try {
            store.issue("Replacement")
        } catch (_: IllegalStateException) {
            issueFailed = true
        }
        assertTrue("Issuing a credential must fail for a corrupted registry", issueFailed)

        var listFailed = false
        try {
            store.list()
        } catch (_: IllegalStateException) {
            listFailed = true
        }
        assertTrue("Listing a corrupted registry must report the integrity failure", listFailed)

        var revokeFailed = false
        try {
            store.revoke("existing-id")
        } catch (_: IllegalStateException) {
            revokeFailed = true
        }
        assertTrue("Revoking against a corrupted registry must fail closed", revokeFailed)
        assertEquals(corrupted, preferences.getString("native_api_device_tokens_v1", null))
    }

    @Test
    fun rejectsMalformedAndTamperedDeviceCredentials() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val preferences = context.getSharedPreferences("device-token-invalid-test", 0)
        preferences.edit().clear().commit()
        val store = NativeApiDeviceTokens(preferences)
        val token = store.issue("Tablet").getString("token")

        assertFalse(store.isValid(""))
        assertFalse(store.isValid("plk_invalid"))
        assertFalse(store.isValid(token.dropLast(1) + if (token.last() == 'a') "b" else "a"))
    }
}
