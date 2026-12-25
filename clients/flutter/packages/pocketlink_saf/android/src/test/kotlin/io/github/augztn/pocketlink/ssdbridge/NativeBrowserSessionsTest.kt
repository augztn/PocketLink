package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.SecureRandom

class NativeBrowserSessionsTest {
    @Test
    fun browserRequestPolicyRejectsCrossSiteFetchMetadataButAllowsNativeClients() {
        assertTrue(NativeBrowserRequestPolicy.isUntrustedBrowserRequest(mapOf("sec-fetch-site" to "cross-site")))
        assertTrue(NativeBrowserRequestPolicy.isUntrustedBrowserRequest(mapOf("Sec-Fetch-Site" to "CROSS-SITE")))
        assertTrue(NativeBrowserRequestPolicy.isUntrustedBrowserRequest(mapOf("sec-fetch-site" to "same-site")))
        assertFalse(NativeBrowserRequestPolicy.isUntrustedBrowserRequest(mapOf("sec-fetch-site" to "same-origin")))
        assertFalse(NativeBrowserRequestPolicy.isUntrustedBrowserRequest(emptyMap()))
    }

    @Test
    fun createsOpaqueCookieSessionsAndValidatesThem() {
        var now = 1_000L
        val sessions = NativeBrowserSessions(nowMillis = { now }, random = SecureRandom())

        val first = sessions.create()
        val second = sessions.create()

        assertNotEquals(first, second)
        assertTrue(sessions.isValid("theme=dark; ${NativeBrowserSessions.COOKIE_NAME}=$first"))
        assertTrue(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$second"))
        assertFalse(sessions.isValid(null))
        assertFalse(sessions.isValid("PocketLinkSession=unknown"))
    }



    @Test
    fun defaultSessionLimitEvictsOldestSession() {
        val sessions = NativeBrowserSessions(random = SecureRandom())
        var oldest: String? = null
        var newest: String? = null

        repeat(NativeBrowserSessions.DEFAULT_MAX_SESSIONS + 1) { index ->
            val token = sessions.create()
            if (index == 0) oldest = token
            newest = token
        }

        assertFalse(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=${requireNotNull(oldest)}"))
        assertTrue(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=${requireNotNull(newest)}"))
    }

    @Test
    fun activeSessionStorageRemainsBounded() {
        var now = 1_000L
        val sessions = NativeBrowserSessions(
            nowMillis = { now },
            random = SecureRandom(),
            lifetimeMillis = 60_000L,
            maxSessions = 2
        )

        val oldest = sessions.create()
        val middle = sessions.create()
        val newest = sessions.create()

        assertFalse(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$oldest"))
        assertTrue(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$middle"))
        assertTrue(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$newest"))
        now += 60_001L
        assertFalse(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$middle"))
        assertFalse(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$newest"))
    }

    @Test
    fun sessionsExpireAndCanBeRevoked() {
        var now = 1_000L
        val sessions = NativeBrowserSessions(
            nowMillis = { now },
            random = SecureRandom(),
            lifetimeMillis = 500L
        )
        val token = sessions.create()
        val cookie = "${NativeBrowserSessions.COOKIE_NAME}=$token"

        assertTrue(sessions.isValid(cookie))
        sessions.revoke(cookie)
        assertFalse(sessions.isValid(cookie))

        val expiring = sessions.create()
        now += 501L
        assertFalse(sessions.isValid("${NativeBrowserSessions.COOKIE_NAME}=$expiring"))
    }
}
