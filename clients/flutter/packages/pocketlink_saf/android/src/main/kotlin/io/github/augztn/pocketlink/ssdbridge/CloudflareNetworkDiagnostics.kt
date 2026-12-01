// SPDX-License-Identifier: GPL-3.0-only
package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.provider.Settings

/**
 * Records privacy-conscious Android network state for host connectivity failures.
 * Never records SSID, BSSID, IP addresses, DNS server addresses, or VPN/provider names.
 */
internal object CloudflareNetworkDiagnostics {
    fun recordSnapshot(context: Context, reason: String) {
        val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val networks = connectivity?.allNetworks.orEmpty()
        val capabilities = networks.mapNotNull { network ->
            connectivity?.getNetworkCapabilities(network)
        }
        val active = connectivity?.activeNetwork
        val activeCapabilities = if (connectivity != null && active != null) {
            connectivity.getNetworkCapabilities(active)
        } else null
        val activeLinkProperties = if (connectivity != null && active != null) {
            connectivity.getLinkProperties(active)
        } else null

        fun hasTransport(transport: Int): Boolean =
            capabilities.any { it.hasTransport(transport) }

        val privateDnsMode = runCatching {
            Settings.Global.getString(context.contentResolver, "private_dns_mode")
        }.getOrNull()?.takeIf { it in setOf("off", "opportunistic", "hostname") } ?: "unknown"

        val transport = when {
            activeCapabilities == null -> "none"
            activeCapabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            activeCapabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            activeCapabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            activeCapabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }

        NativeDiagnostics.record(
            level = "INFO",
            category = "network",
            component = "cloudflare_quick_tunnel",
            message = "Android network and device snapshot",
            fields = mapOf(
                "snapshot_reason" to reason,
                "wifi_connected" to hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
                "cellular_connected" to hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
                "ethernet_available" to hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET),
                "vpn_active" to (activeCapabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true),
                "active_transport" to transport,
                "active_has_internet_capability" to (activeCapabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true),
                "active_network_validated" to (activeCapabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true),
                "active_captive_portal" to (activeCapabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL) == true),
                "active_dns_server_count" to (activeLinkProperties?.dnsServers?.size ?: 0),
                "private_dns_mode" to privateDnsMode,
                "device_manufacturer" to Build.MANUFACTURER,
                "device_model" to Build.MODEL,
                "android_release" to Build.VERSION.RELEASE,
                "android_sdk" to Build.VERSION.SDK_INT,
                "supported_abis" to Build.SUPPORTED_ABIS.take(4)
            )
        )
    }
}
