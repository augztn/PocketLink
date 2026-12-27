package io.github.augztn.pocketlink.ssdbridge

import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ServerCredentialsInstrumentedTest {
    @Test
    fun verificationUsesAndWipesCallerPasswordBuffer() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        context.getSharedPreferences("pocketlink-auth", 0).edit().clear().commit()
        val credentials = ServerCredentials(context)
        credentials.setPassword("PocketLink-Test-Password-2026")

        val accepted = "PocketLink-Test-Password-2026".toCharArray()
        assertTrue(credentials.verify(accepted))
        assertArrayEquals(CharArray(accepted.size), accepted)

        val rejected = "Incorrect-Test-Password-2026".toCharArray()
        assertFalse(credentials.verify(rejected))
        assertArrayEquals(CharArray(rejected.size), rejected)
    }
    @Test
    fun malformedStoredVerifierFailsClosedAndWipesPasswordBuffer() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        context.getSharedPreferences("pocketlink-auth", 0).edit()
            .putString("password_salt", "not-base64!")
            .putString("password_hash", "also-not-base64!")
            .commit()
        val credentials = ServerCredentials(context)
        val candidate = "PocketLink-Test-Password-2026".toCharArray()

        assertFalse(credentials.verify(candidate))
        assertArrayEquals(CharArray(candidate.size), candidate)
    }

}
