package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.net.wifi.WifiManager
import fi.iki.elonen.NanoHTTPD
import java.net.DatagramPacket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Owns the optional LAN-only DLNA listener and SSDP multicast discovery.
 * Port 8200 serves UPnP metadata/media; UDP 1900 is used only for discovery.
 */
internal class DlnaServer(
    context: Context,
    private val udn: String,
    private val browse: (DlnaBrowseRequest, String) -> DlnaBrowseResult?,
    private val serveMedia: (String, NanoHTTPD.IHTTPSession) -> NanoHTTPD.Response?
) {
    private val appContext = context.applicationContext
    private val lock = Any()
    private val running = AtomicBoolean(false)
    @Volatile private var socket: MulticastSocket? = null
    @Volatile private var worker: Thread? = null
    @Volatile private var httpServer: DlnaHttpServer? = null
    @Volatile private var multicastLock: WifiManager.MulticastLock? = null
    @Volatile private var networkInterface: NetworkInterface? = null
    @Volatile private var localAddress: String? = null

    fun isRunning(): Boolean = running.get() && httpServer?.isAlive() == true

    fun start() {
        synchronized(lock) {
            if (isRunning()) return
            stopLocked()
            val selected = selectNetworkInterface()
                ?: throw IllegalStateException("No active private LAN interface supports multicast")
            val address = selected.inetAddresses.asSequence().toList()
                .filterIsInstance<Inet4Address>()
                .firstOrNull { !it.isLoopbackAddress && NetworkAccessPolicy.allowsLocalNetworkPeer(it.hostAddress) }
                ?: throw IllegalStateException("No private IPv4 address is available for DLNA")
            val host = address.hostAddress ?: throw IllegalStateException("The DLNA interface has no IPv4 address")

            val server = DlnaHttpServer(
                port = DlnaHttpServer.DEFAULT_PORT,
                udn = udn,
                localAddress = host,
                browse = browse,
                serveMedia = serveMedia
            )
            server.start(10_000, false)
            check(server.isAlive()) { "DLNA HTTP listener did not start" }

            val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val acquiredLock = wifi?.createMulticastLock("PocketLink-DLNA")?.apply {
                setReferenceCounted(false)
                acquire()
            }
            try {
                val multicast = MulticastSocket(null).apply {
                    reuseAddress = true
                    bind(InetSocketAddress(SSDP_PORT))
                    networkInterface = selected
                    timeToLive = 2
                    soTimeout = SOCKET_TIMEOUT_MS
                    joinGroup(InetSocketAddress(SSDP_GROUP, SSDP_PORT), selected)
                }
                httpServer = server
                multicastLock = acquiredLock
                socket = multicast
                networkInterface = selected
                localAddress = host
                running.set(true)
                sendNotifications(multicast, host, "ssdp:alive")
                worker = Thread({ receiveLoop(multicast, host) }, "PocketLink-DLNA-SSDP").apply {
                    isDaemon = true
                    start()
                }
            } catch (error: Exception) {
                runCatching { acquiredLock?.release() }
                runCatching { server.stop() }
                throw error
            }
        }
    }

    fun stop() {
        synchronized(lock) { stopLocked() }
    }

    private fun stopLocked() {
        running.set(false)
        val currentSocket = socket
        val host = localAddress
        if (currentSocket != null && host != null) {
            runCatching { sendNotifications(currentSocket, host, "ssdp:byebye") }
        }
        runCatching { currentSocket?.close() }
        socket = null
        worker?.interrupt()
        worker = null
        runCatching { httpServer?.stop() }
        httpServer = null
        runCatching {
            multicastLock?.takeIf { it.isHeld }?.release()
        }
        multicastLock = null
        networkInterface = null
        localAddress = null
    }

    private fun receiveLoop(multicast: MulticastSocket, host: String) {
        var lastAliveAt = System.currentTimeMillis()
        val buffer = ByteArray(4 * 1024)
        while (running.get() && !multicast.isClosed) {
            try {
                val packet = DatagramPacket(buffer, buffer.size)
                multicast.receive(packet)
                val request = String(packet.data, packet.offset, packet.length, StandardCharsets.US_ASCII)
                if (request.startsWith("M-SEARCH", ignoreCase = true)) {
                    respondToSearch(multicast, packet, request, host)
                }
            } catch (_: SocketTimeoutException) {
                val now = System.currentTimeMillis()
                if (now - lastAliveAt >= ALIVE_INTERVAL_MS) {
                    runCatching { sendNotifications(multicast, host, "ssdp:alive") }
                    lastAliveAt = now
                }
            } catch (_: Exception) {
                if (running.get()) {
                    NativeDiagnostics.record(
                        level = "WARN",
                        category = "network",
                        component = "dlna_ssdp",
                        message = "SSDP receive loop stopped after a socket error"
                    )
                    stop()
                }
                break
            }
        }
    }

    private fun respondToSearch(
        multicast: MulticastSocket,
        request: DatagramPacket,
        raw: String,
        host: String
    ) {
        val headers = parseHeaders(raw)
        if (!headers["man"].orEmpty().contains("ssdp:discover", ignoreCase = true)) return
        val searchTarget = headers["st"]?.trim()?.takeIf { it.isNotEmpty() } ?: return
        val targets = targets()
        val matches = if (searchTarget.equals("ssdp:all", true)) targets else
            targets.filter { it.equals(searchTarget, ignoreCase = true) }
        matches.forEach { target ->
            val response = buildString {
                append("HTTP/1.1 200 OK\r\n")
                append("CACHE-CONTROL: max-age=1800\r\n")
                append("EXT:\r\n")
                append("LOCATION: http://").append(host).append(':')
                    .append(DlnaHttpServer.DEFAULT_PORT).append("/dlna/device.xml\r\n")
                append("SERVER: ").append(SERVER_HEADER).append("\r\n")
                append("ST: ").append(target).append("\r\n")
                append("USN: ").append(usn(target)).append("\r\n")
                append("BOOTID.UPNP.ORG: 1\r\n")
                append("CONFIGID.UPNP.ORG: 1\r\n\r\n")
            }.toByteArray(StandardCharsets.US_ASCII)
            runCatching {
                multicast.send(DatagramPacket(response, response.size, request.address, request.port))
            }
        }
    }

    private fun sendNotifications(multicast: MulticastSocket, host: String, nts: String) {
        targets().forEach { target ->
            val payload = buildString {
                append("NOTIFY * HTTP/1.1\r\n")
                append("HOST: ").append(SSDP_GROUP.hostAddress).append(':').append(SSDP_PORT).append("\r\n")
                append("NT: ").append(target).append("\r\n")
                append("NTS: ").append(nts).append("\r\n")
                append("USN: ").append(usn(target)).append("\r\n")
                if (nts == "ssdp:alive") {
                    append("CACHE-CONTROL: max-age=1800\r\n")
                    append("LOCATION: http://").append(host).append(':')
                        .append(DlnaHttpServer.DEFAULT_PORT).append("/dlna/device.xml\r\n")
                    append("SERVER: ").append(SERVER_HEADER).append("\r\n")
                    append("BOOTID.UPNP.ORG: 1\r\n")
                    append("CONFIGID.UPNP.ORG: 1\r\n")
                }
                append("\r\n")
            }.toByteArray(StandardCharsets.US_ASCII)
            multicast.send(DatagramPacket(payload, payload.size, SSDP_GROUP, SSDP_PORT))
        }
    }

    private fun targets(): List<String> = listOf(
        "upnp:rootdevice",
        "uuid:$udn",
        "urn:schemas-upnp-org:device:MediaServer:1",
        "urn:schemas-upnp-org:service:ContentDirectory:1",
        "urn:schemas-upnp-org:service:ConnectionManager:1"
    )

    private fun usn(target: String): String = when (target) {
        "upnp:rootdevice" -> "uuid:$udn::upnp:rootdevice"
        "uuid:$udn" -> "uuid:$udn"
        else -> "uuid:$udn::$target"
    }

    private fun parseHeaders(raw: String): Map<String, String> =
        raw.lineSequence().drop(1).mapNotNull { line ->
            val index = line.indexOf(':')
            if (index <= 0) null else
                line.substring(0, index).trim().lowercase() to line.substring(index + 1).trim()
        }.toMap()

    private fun selectNetworkInterface(): NetworkInterface? {
        val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
        val candidates = mutableListOf<NetworkInterface>()
        while (interfaces.hasMoreElements()) {
            val item = interfaces.nextElement()
            if (!runCatching { item.isUp && !item.isLoopback && item.supportsMulticast() }.getOrDefault(false)) continue
            val hasPrivateAddress = item.inetAddresses.asSequence().toList().any {
                it is Inet4Address && NetworkAccessPolicy.allowsLocalNetworkPeer(it.hostAddress)
            }
            if (hasPrivateAddress) candidates += item
        }
        return candidates.sortedBy { if (it.name.startsWith("wlan")) 0 else 1 }.firstOrNull()
    }

    companion object {
        private const val SSDP_PORT = 1900
        private const val SOCKET_TIMEOUT_MS = 1_000
        private const val ALIVE_INTERVAL_MS = 15L * 60L * 1000L
        private val SSDP_GROUP: InetAddress = InetAddress.getByName("239.255.255.250")
        private const val SERVER_HEADER = "Android/11 UPnP/1.1 PocketLink/1.0"
    }
}
