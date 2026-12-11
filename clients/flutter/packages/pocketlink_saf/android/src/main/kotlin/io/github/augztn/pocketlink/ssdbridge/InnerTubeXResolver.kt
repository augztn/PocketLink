package io.github.augztn.pocketlink.ssdbridge

import com.metrolist.innertubex.InnerTube
import com.metrolist.innertubex.cipher.PlayerConfigRepository
import com.metrolist.innertubex.cipher.RemotePlayerConfigStore
import com.metrolist.innertubex.cipher.YouTubeCipherService
import com.metrolist.innertubex.extraction.AudioQuality
import com.metrolist.innertubex.extraction.ContentHints
import com.metrolist.innertubex.extraction.InnerTubeExtractor
import com.metrolist.innertubex.extraction.YtConfigParserImpl
import io.ktor.client.HttpClient
import io.ktor.client.engine.cio.CIO
import io.ktor.client.plugins.HttpTimeout
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.net.URI

/**
 * Third, independent Discover stream resolver.
 *
 * Uses direct audio only. SABR, HLS, progressive video, bounded-range clients,
 * cookies and PO-token providers are intentionally disabled for this first
 * integration so the returned stream fits PocketLink's existing MPV contract.
 */
internal object InnerTubeXResolver {
    private const val RESOLVE_TIMEOUT_MS = 22_000L
    private const val CONNECT_TIMEOUT_MS = 8_000L
    private const val SOCKET_TIMEOUT_MS = 16_000L

    private val httpClient: HttpClient by lazy {
        HttpClient(CIO) {
            install(HttpTimeout) {
                requestTimeoutMillis = RESOLVE_TIMEOUT_MS
                connectTimeoutMillis = CONNECT_TIMEOUT_MS
                socketTimeoutMillis = SOCKET_TIMEOUT_MS
            }
        }
    }

    private val extractor: InnerTubeExtractor by lazy {
        val client = InnerTube(httpClient)
        // Keep player-config caching in memory only and avoid a separate remote config source.
        val configStore = RemotePlayerConfigStore(
            httpClient = httpClient,
            repository = PlayerConfigRepository.disabled()
        )
        val cipher = YouTubeCipherService(httpClient, configStore)
        val parser = YtConfigParserImpl(
            httpClient = httpClient,
            innerTube = client,
            remotePlayerConfigStore = configStore,
            cipherService = cipher
        )
        InnerTubeExtractor(
            configParser = parser,
            cipherService = cipher,
            innerTube = client
        )
    }

    fun resolve(videoId: String, quality: String): Map<String, Any>? = runBlocking {
        withTimeout(RESOLVE_TIMEOUT_MS) {
            val selectedQuality = when (DiscoverPlaybackOptions.normalizeQuality(quality)) {
                DiscoverPlaybackOptions.DATA_SAVER -> AudioQuality.LOW
                else -> AudioQuality.HIGH
            }
            val stream = extractor.extract(
                videoId = videoId,
                hints = ContentHints(wantVideo = false).withStreamCapabilities(
                    allowHls = false,
                    allowSabr = false,
                    allowBoundedRange = false,
                    allowProgressive = false
                ),
                audioQuality = selectedQuality
            ) ?: return@withTimeout null

            if (stream.requireBoundedRange || stream.useRangeChunks) {
                return@withTimeout null
            }
            if (!isApprovedMediaUrl(stream.audioUrl)) return@withTimeout null
            val headers = playbackHeaders(stream.headers)
            val userAgent = headers.entries.firstOrNull {
                it.key.equals("User-Agent", ignoreCase = true)
            }?.value.orEmpty()
            val payload = linkedMapOf<String, Any>(
                "url" to stream.audioUrl,
                "mimeType" to (stream.mimeType ?: "audio/webm"),
                "bitrateBps" to (stream.bitrate ?: 0),
                "userAgent" to userAgent,
                "headers" to headers,
                "codec" to (stream.codecs ?: ""),
                "itag" to stream.itag,
                "resolver" to "InnerTubeX:${stream.clientName}",
                "quality" to DiscoverPlaybackOptions.normalizeQuality(quality),
                "qualityFallbackReason" to (
                    DiscoverPlaybackOptions.qualityFallbackReason(
                        quality,
                        (stream.bitrate ?: 0).toLong()
                    ) ?: ""
                ),
                "audioOnly" to true
            )
            stream.expiresAt?.let {
                payload["expiresAtEpochSeconds"] = it.toEpochMilliseconds() / 1_000L
            }
            payload
        }
    }

    internal fun playbackHeaders(source: Map<String, String>): Map<String, String> {
        val allowed = setOf("user-agent", "accept", "accept-language", "referer", "origin")
        return source.entries.mapNotNull { (name, value) ->
            val key = name.trim()
            val cleanValue = value.trim()
            if (key.lowercase() !in allowed || key.isEmpty() || cleanValue.isEmpty() ||
                key.any { it <= ' ' || it == ':' } || cleanValue.any { it == '\\r' || it == '\\n' }
            ) {
                null
            } else {
                key to cleanValue
            }
        }.toMap()
    }

    private fun isApprovedMediaUrl(value: String): Boolean = runCatching {
        val uri = URI(value)
        val host = uri.host?.lowercase().orEmpty()
        uri.scheme.equals("https", ignoreCase = true) &&
            uri.userInfo == null &&
            (host == "googlevideo.com" || host.endsWith(".googlevideo.com"))
    }.getOrDefault(false)
}
