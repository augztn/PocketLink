package io.github.augztn.pocketlink.ssdbridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkAccessPolicyTest {
    @Test fun allowsLoopbackOnlyForLocalCleartext() {
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("127.0.0.1"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("::1"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("::ffff:127.0.0.1"))
    }

    @Test fun allowsTailscaleIpv4AndIpv6Ranges() {
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("100.64.0.1"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("100.127.255.254"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("fd7a:115c:a1e0::1234"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("::ffff:100.100.1.2"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("[fd7a:115c:a1e0::1234]"))
    }

    @Test fun localNetworkPolicyAllowsPrivateLanButRejectsPublicPeers() {
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("127.0.0.1"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("192.168.1.10"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("10.0.0.5"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("172.20.0.4"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("169.254.1.2"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("fd12:3456::1"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("fe80::1234"))
        assertTrue(NetworkAccessPolicy.allowsLocalNetworkPeer("::ffff:192.168.1.10"))
        assertFalse(NetworkAccessPolicy.allowsLocalNetworkPeer("8.8.8.8"))
        assertFalse(NetworkAccessPolicy.allowsLocalNetworkPeer("100.100.1.2"))
        assertFalse(NetworkAccessPolicy.allowsLocalNetworkPeer("fd7a:115c:a1e0::1234"))
        assertFalse(NetworkAccessPolicy.allowsLocalNetworkPeer("not-an-ip"))
        assertFalse(NetworkAccessPolicy.allowsLocalNetworkPeer(null))
    }

    @Test fun discoveredAddressesAlwaysPassTheTailscalePeerPolicy() {
        val addresses = NetworkAccessPolicy.tailscaleAddresses()
        assertTrue(addresses.distinct().size == addresses.size)
        assertTrue(addresses.none { it == "127.0.0.1" || it == "::1" })
        assertTrue(addresses.all { NetworkAccessPolicy.allowsCleartextPeer(it) })
    }

    @Test fun webDavCleartextPolicyRejectsOrdinaryLanPeers() {
        // The dedicated WebDAV listener must not send reusable Host credentials over plain Wi-Fi.
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("127.0.0.1"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("100.64.0.10"))
        assertTrue(NetworkAccessPolicy.allowsCleartextPeer("fd7a:115c:a1e0::10"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("192.168.1.10"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("10.0.0.5"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("172.20.0.4"))
    }

    @Test fun rejectsLanPublicAndMalformedPeers() {
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("192.168.1.10"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("10.0.0.5"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("8.8.8.8"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("100.63.255.255"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("100.128.0.1"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("::ffff:192.168.1.10"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer("not-an-ip"))
        assertFalse(NetworkAccessPolicy.allowsCleartextPeer(null))
    }
}
