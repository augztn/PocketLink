package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertEquals
import org.junit.Test

class InnerTubeXResolverTest {
    @Test
    fun forwardsOnlyPlaybackHeadersAndRejectsCredentialHeaders() {
        val headers = InnerTubeXResolver.playbackHeaders(
            mapOf(
                "User-Agent" to "PocketLinkTest/1.0",
                "Accept" to "*/*",
                "Accept-Language" to "en-US",
                "Referer" to "https://www.youtube.com/",
                "Origin" to "https://www.youtube.com",
                "Cookie" to "SID=secret",
                "Authorization" to "Bearer secret",
                "X-Internal" to "private",
                "X-Bad" to "value\r\nInjected: true"
            )
        )

        assertEquals(
            mapOf(
                "User-Agent" to "PocketLinkTest/1.0",
                "Accept" to "*/*",
                "Accept-Language" to "en-US",
                "Referer" to "https://www.youtube.com/",
                "Origin" to "https://www.youtube.com"
            ),
            headers
        )
    }
}
