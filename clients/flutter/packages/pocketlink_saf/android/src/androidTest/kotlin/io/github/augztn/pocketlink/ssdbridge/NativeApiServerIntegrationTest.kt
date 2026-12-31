package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import fi.iki.elonen.NanoHTTPD
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetSocketAddress
import java.net.Socket
import java.io.File
import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import android.util.Base64

@RunWith(AndroidJUnit4::class)
class NativeApiServerIntegrationTest {
    @Test
    fun staticHostingBackupExportAndRestoreRequireHostAuthentication() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("hosting-backup-test-$name", mode)
        }
        val credentials = ServerCredentials(context)
        val password = "hosting-backup-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "${credentials.username()}:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0")
        val appSlug = "backup-${UUID.randomUUID().toString().take(8)}"
        val archive = ByteArrayOutputStream().also { output ->
            ZipOutputStream(output).use { zip ->
                zip.putNextEntry(ZipEntry("index.html"))
                zip.write("<h1>Backup test</h1>".toByteArray(Charsets.UTF_8))
                zip.closeEntry()
                zip.putNextEntry(ZipEntry("assets/app.js"))
                zip.write("console.log('backup')".toByteArray(Charsets.UTF_8))
                zip.closeEntry()
            }
        }.toByteArray()

        fun multipart(boundary: String): ByteArray {
            val output = ByteArrayOutputStream()
            output.write("--$boundary\r\n".toByteArray(Charsets.US_ASCII))
            output.write("Content-Disposition: form-data; name=\"file\"; filename=\"site.zip\"\r\n".toByteArray(Charsets.US_ASCII))
            output.write("Content-Type: application/zip\r\n\r\n".toByteArray(Charsets.US_ASCII))
            output.write(archive)
            output.write("\r\n--$boundary--\r\n".toByteArray(Charsets.US_ASCII))
            return output.toByteArray()
        }

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val created = request(
                port, "/api/hosting/apps", authorization,
                method = "POST",
                body = """{"name":"Backup test","slug":"$appSlug","runtime":"static","source_type":"zip"}"""
                    .toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            assertEquals(200, created.first)
            val appId = org.json.JSONObject(created.second).getJSONObject("app").getString("id")

            val boundary = "PocketLinkBackupBoundary"
            val deployment = request(
                port, "/api/hosting/apps/$appId/deployments", authorization,
                method = "POST",
                body = multipart(boundary),
                contentType = "multipart/form-data; boundary=$boundary"
            )
            assertEquals("Initial static deployment must succeed", 200, deployment.first)

            val staticHeaders = requestStatusAndHeaders(
                port, "/api/hosting/apps/$appId/site/index.html", authorization
            ).second
            val staticCsp = staticHeaders["content-security-policy"].orEmpty()
            assertTrue(
                "Deployed HTML must run in a sandboxed opaque origin",
                staticCsp.contains("sandbox") && !staticCsp.contains("allow-same-origin")
            )
            val sandboxedApiRequest = request(
                port, "/api/auth/check", authorization,
                extraHeaders = mapOf("Origin" to "null")
            )
            assertEquals("Opaque-origin content must not call authenticated Host APIs", 403, sandboxedApiRequest.first)
            assertTrue("HTML media shares must be downloaded, not rendered inline",
                isActiveDocumentMime("text/html"))
            assertTrue("SVG media shares must be downloaded, not rendered inline",
                isActiveDocumentMime("image/svg+xml"))
            assertTrue("Ordinary audio shares must remain playable inline",
                !isActiveDocumentMime("audio/mpeg"))

            val deniedExport = request(port, "/api/hosting/apps/$appId/backup")
            assertEquals("Backup export must require Host authentication", 401, deniedExport.first)

            val exported = request(port, "/api/hosting/apps/$appId/backup", authorization)
            assertEquals("Authenticated backup export must return a ZIP", 200, exported.first)

            val restoreBoundary = "PocketLinkRestoreBoundary"
            val restored = request(
                port, "/api/hosting/apps/$appId/backup", authorization,
                method = "POST",
                body = multipart(restoreBoundary),
                contentType = "multipart/form-data; boundary=$restoreBoundary"
            )
            assertEquals("Backup restore must install a new immutable release", 200, restored.first)
            assertTrue(restored.second.contains("\"restored\":true"))
        } finally {
            server.stop()
        }
    }
    @Test
    fun readOnlyShareLinkStreamsAndCanBeRevokedWithoutHostCredentials() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("share-integration-test-$name", mode)
        }
        val credentials = ServerCredentials(context)
        val password = "share-integration-test-password"
        credentials.setPassword(password)
        val root = File(appContext.cacheDir, "share-root-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val media = File(root, "Music/shared-track.txt").apply {
            parentFile?.mkdirs()
            writeText("PocketLink shared media")
        }
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        val authorization = "Basic " + Base64.encodeToString(
            "${credentials.username()}:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP
        )

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val body = """{"path":"Music/shared-track.txt","expires_in_seconds":3600}"""
                .toByteArray(Charsets.UTF_8)
            val created = request(
                port, "/api/media/shares", authorization,
                method = "POST", body = body, contentType = "application/json"
            )
            assertEquals(200, created.first)
            val createdJson = org.json.JSONObject(created.second)
            val token = createdJson.getString("token")
            val shareId = createdJson.getString("id")
            assertTrue(token.matches(Regex("[A-Za-z0-9_-]{43}")))

            val dlnaUnauthenticated = request(port, "/api/network-sharing/dlna")
            assertEquals("DLNA configuration must require Host authentication", 401, dlnaUnauthenticated.first)
            val dlnaStatus = request(port, "/api/network-sharing/dlna", authorization)
            assertEquals(200, dlnaStatus.first)
            assertTrue("DLNA must remain disabled until explicitly enabled", dlnaStatus.second.contains("\"enabled\":false"))
            assertTrue(dlnaStatus.second.contains("\"port\":8200"))

            val transcodeUnauthenticated = request(port, "/api/network-sharing/transcoding")
            assertEquals("Transcoding configuration must require Host authentication", 401, transcodeUnauthenticated.first)
            val transcodeStatus = request(port, "/api/network-sharing/transcoding", authorization)
            assertEquals(200, transcodeStatus.first)
            assertTrue("Transcoding must remain disabled until explicitly enabled", transcodeStatus.second.contains("\"enabled\":false"))
            assertTrue(transcodeStatus.second.contains("\"profile\":\"h264_aac_mp4\""))

            val disabledTranscodeRequest = request(
                port, "/api/media/transcode", authorization,
                method = "POST",
                body = """{"path":"Music/shared-track.txt"}""".toByteArray(Charsets.UTF_8),
                contentType = "application/json"
            )
            assertEquals("Transcode jobs must be rejected while the feature is disabled", 403, disabledTranscodeRequest.first)

            val publicRead = request(port, "/share/$token")
            assertEquals("Share URL should not require the Host password", 200, publicRead.first)
            assertEquals("PocketLink shared media", publicRead.second)

            val rangedRead = request(
                port, "/share/$token", extraHeaders = mapOf("Range" to "bytes=11-16")
            )
            assertEquals(206, rangedRead.first)
            assertEquals("shared", rangedRead.second)

            val listing = request(port, "/api/media/shares", authorization)
            assertEquals(200, listing.first)
            assertTrue(listing.second.contains(shareId))
            assertTrue("Share listing must not disclose bearer tokens", !listing.second.contains(token))

            val revoked = request(
                port, "/api/media/shares?id=$shareId", authorization, method = "DELETE"
            )
            assertEquals(200, revoked.first)
            assertTrue(revoked.second.contains("\"revoked\":true"))

            val afterRevoke = request(port, "/share/$token")
            assertEquals(404, afterRevoke.first)
        } finally {
            server.stop()
            root.deleteRecursively()
            media.delete()
        }
    }

    @Test
    fun webDavPropfindIsReachableThroughNativeApiPortUsedByQuickConnect() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("quick-connect-webdav-$name", mode)
        }
        val root = File(context.cacheDir, "quick-connect-webdav-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        File(root, "Music/relay-track.txt").apply {
            parentFile?.mkdirs()
            writeText("WebDAV through Quick Connect")
        }
        val credentials = ServerCredentials(context)
        val password = "quick-connect-webdav-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "${credentials.username()}:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP
        )
        val preferences = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
        check(preferences.edit()
            .putBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, true)
            .putBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, true)
            .commit())
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        val propfindBody = """<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:allprop/></D:propfind>"""
            .toByteArray(Charsets.UTF_8)

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val denied = request(
                port, "/dav/", method = "PROPFIND",
                body = propfindBody,
                contentType = "application/xml; charset=utf-8",
                extraHeaders = mapOf("Depth" to "1")
            )
            assertEquals("Quick Connect WebDAV must retain PocketLink host authentication", 401, denied.first)

            val listing = request(
                port, "/dav/", authorization,
                method = "PROPFIND",
                body = propfindBody,
                contentType = "application/xml; charset=utf-8",
                extraHeaders = mapOf("Depth" to "1")
            )
            assertEquals("Quick Connect forwards WebDAV through the native API port", 207, listing.first)
            assertTrue("Root PROPFIND must list the Music collection", listing.second.contains("/dav/Music/"))

            val musicListing = request(
                port, "/dav/Music/", authorization,
                method = "PROPFIND",
                body = propfindBody,
                contentType = "application/xml; charset=utf-8",
                extraHeaders = mapOf("Depth" to "1")
            )
            assertEquals("Nested WebDAV PROPFIND must return a multistatus response", 207, musicListing.first)
            assertTrue("Nested WebDAV PROPFIND must list the file", musicListing.second.contains("relay-track.txt"))
            assertTrue("PROPFIND must not disclose file contents", !musicListing.second.contains("WebDAV through Quick Connect"))
        } finally {
            server.stop()
            preferences.edit()
                .remove(NativeWebDavRoutes.ENABLED_PREFERENCE)
                .remove(NativeWebDavRoutes.READ_ENABLED_PREFERENCE)
                .commit()
            root.deleteRecursively()
            context.getSharedPreferences("quick-connect-webdav-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun healthIsReachableAndApiRequiresValidCredentials() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        // Keep test credentials isolated from the app's real saved server password.
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("integration-test-$name", mode)
        }
        val credentials = ServerCredentials(context)
        val password = "integration-test-password"
        credentials.setPassword(password)
        // Let the OS allocate the port atomically when NanoHTTPD binds. Reserving
        // and then releasing a ServerSocket port creates a race with other processes.
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0")

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            assertTrue("Native API server did not bind an ephemeral port", port > 0)
            val health = request(port, "/health")
            assertEquals(200, health.first)
            assertTrue(health.second.contains("\"status\":\"ok\""))

            val browserPage = request(port, "/")
            assertEquals("Browser login page must be reachable without credentials", 200, browserPage.first)
            assertTrue("Browser login page must identify PocketLink", browserPage.second.contains("Sign in to PocketLink"))
            assertTrue("Browser login must include an accessible password visibility toggle",
                browserPage.second.contains("id=\"togglePasswordVisibility\"") &&
                    browserPage.second.contains("aria-label=\"Show password\"") &&
                    browserPage.second.contains("passwordInput.type=visible?'text':'password'"))
            assertTrue("Authenticated shell must stay hidden when logout returns to login",
                browserPage.second.contains(".shell[hidden]{display:none}"))
            assertTrue("Authenticated app shell must start hidden before browser authentication",
                browserPage.second.contains("<div id=\"appView\" class=\"shell\" hidden>"))
            assertEquals("Browser logout must be wired exactly once", 1,
                Regex("""\$\('logoutButton'\)\.onclick=""").findAll(browserPage.second).count())
            assertTrue("Browser logout must revoke only the browser session and return to login",
                browserPage.second.contains("fetch('/api/auth/logout',{method:'POST',credentials:'same-origin',cache:'no-store'})") &&
                    browserPage.second.contains("showLogin('');button.disabled=false"))
            assertTrue("Browser media views must expose pagination", browserPage.second.contains("Load more"))
            assertTrue("Browser media pagination must use API offsets", browserPage.second.contains("limit=40&offset="))
            assertTrue("Browser search pagination must use API offsets", browserPage.second.contains("limit='+pageSize+'&offset='+offset"))
            assertTrue("Browser previews must use direct native stream URLs", browserPage.second.contains("/api/files/stream?path="))
            assertTrue(
                "Media previews must use direct native stream URLs rather than Blob URLs",
                browserPage.second.contains("/api/files/stream?path=") &&
                    !browserPage.second.contains(".src=URL.createObjectURL")
            )
            assertTrue("Browser must expose an embedded PDF preview path", browserPage.second.contains("'pdf':'pdf'"))
            assertTrue("Browser must expose the Explore destination", browserPage.second.contains("data-view=\"explore\""))
            assertTrue("Browser must explain the Linux workload restart policy", browserPage.second.contains("Podman restarts an exited workload automatically"))
            assertTrue("Browser must expose opt-in continuous health recovery controls", browserPage.second.contains("Automatic health recovery (opt-in)") && browserPage.second.contains("/health-recovery"))
            assertTrue("Browser must expose a persistent music mini-player", browserPage.second.contains("id=\"playerDock\""))
            assertTrue("Browser must expose a dedicated Now Playing screen", browserPage.second.contains("id=\"nowPlayingOverlay\""))
            assertTrue("Now Playing must expose Discover lyrics", browserPage.second.contains("id=\"loadPlayerLyrics\""))
            assertTrue("Now Playing must expose radio recommendations", browserPage.second.contains("discoverRadioButton"))
            assertTrue("Now Playing must expose dialog semantics", browserPage.second.contains("aria-label=\"Now Playing\""))
            assertTrue("Queue must expose its expanded state", browserPage.second.contains("this.setAttribute('aria-expanded',opening?'true':'false')"))
            assertTrue("Current queue item must expose aria-current", browserPage.second.contains("button.setAttribute('aria-current','true')"))
            assertTrue("Player polish must respect reduced motion", browserPage.second.contains("@media(prefers-reduced-motion:reduce){.player-dock,.player-main"))
            assertTrue("Browser navigation must respect reduced motion", browserPage.second.contains("@media(prefers-reduced-motion:reduce){.nav-item,.sidebar,.topbar{transition:none}}"))
            assertTrue("Browser UI must retain the shared PocketLink glass design tokens", browserPage.second.contains("--glass-surface:") && browserPage.second.contains("--glass-blur:") && browserPage.second.contains("--shadow-floating:"))
            assertTrue("Web view transitions must restart on each navigation", browserPage.second.contains("viewRoot.classList.remove('view-enter')") && browserPage.second.contains("viewRoot.classList.add('view-enter')"))
            assertTrue("Web cards and surfaces must use restrained staggered entry motion", browserPage.second.contains("@keyframes surface-enter") && browserPage.second.contains("animation-delay:105ms"))
            assertTrue("Discover artwork must provide a shimmer loading state and a fallback for missing thumbnails", browserPage.second.contains("function createDiscoverArtwork(item)") && browserPage.second.contains("discover-artwork-fallback") && browserPage.second.contains("image.onerror=function(){image.hidden=true"));
            assertTrue("Discover artwork shimmer must respect reduced motion", browserPage.second.contains("@keyframes artwork-shimmer") && browserPage.second.contains("*::before,*::after{scroll-behavior:auto!important;animation-duration:.01ms!important"))
            assertTrue("Discover cards must use responsive glass surfaces with keyboard focus feedback", browserPage.second.contains(".discover-track-card{background:var(--glass-surface)") && browserPage.second.contains(".discover-track-card:focus-within"))
            assertTrue("Discover track shelves must be named keyboard-focusable scroll regions", browserPage.second.contains("grid.setAttribute('role','region')") && browserPage.second.contains("grid.setAttribute('aria-label',(title||'Discover')+' tracks')") && browserPage.second.contains("grid.setAttribute('tabindex','0')") && browserPage.second.contains(".discover-shelf .media-grid:focus-visible"))
            assertTrue("Indexed Music cards must reuse thumbnail loading and fallback behavior", browserPage.second.contains("if(view==='music')card.appendChild(createDiscoverArtwork({title:item.title||item.name,thumbnailUrl:item.thumbnailUrl||''}))"))
            assertTrue("Now Playing and the persistent player must use the shared glass surface system", browserPage.second.contains(".player-dock{background:var(--glass-surface)") && browserPage.second.contains(".now-playing-art{border:1px solid var(--glass-border)"))
            assertTrue("Discover and player micro-interactions must respect reduced motion", browserPage.second.contains("@media(prefers-reduced-motion:reduce){\n .discover-artwork:after") && browserPage.second.contains(".now-playing-controls .primary-play:hover{transform:none}"))
            assertTrue("Web page, modal, player and overlay motion must respect reduced motion", browserPage.second.contains(".view-enter:not([hidden]),.view-enter .dashboard-hero") && browserPage.second.contains(".now-playing-overlay:not([hidden]),.player-dock:not([hidden]),.sidebar-scrim.open{animation:none}"))
            assertTrue("Overview must use the responsive dashboard layout", browserPage.second.contains(".dashboard-hero{") && browserPage.second.contains(".dashboard-metrics{") && browserPage.second.contains(".dashboard-layout{"))
            assertTrue("Overview must render live host telemetry and storage volume data", browserPage.second.contains("function renderOverview()") && browserPage.second.contains("/api/system/telemetry") && browserPage.second.contains("/api/storage/volumes") && browserPage.second.contains("/api/index/status"))
            assertTrue("Overview quick access must navigate to existing views", browserPage.second.contains("dashboard-quick") && browserPage.second.contains("switchView(x[1])"))
            assertTrue("Overview storage meters must handle unavailable percentages safely", browserPage.second.contains(".dashboard-bar.unknown span") && browserPage.second.contains("Math.min(100,Number(volume.usage_percent))"))
            assertTrue("Host status rerenders must replace prior dashboard content before a scan refresh", browserPage.second.contains("function renderHostStatus(){var root=$('dynamicView');root.textContent='';"))
            assertTrue("Mobile navigation must expose its accessible menu state", browserPage.second.contains("aria-expanded=\"false\"") && browserPage.second.contains("aria-controls=\"sidebar\""))
            assertTrue("Mobile navigation must restore focus to the page heading after selection", browserPage.second.contains("$('pageHeadingTitle').focus({preventScroll:true})"))
            assertTrue("Mobile navigation must trap keyboard focus while open", browserPage.second.contains("e.key==='Tab'&&isMobileNavigation()"))
            assertTrue("Browser UI must retain phone and tablet breakpoints", browserPage.second.contains("@media(max-width:850px)") && browserPage.second.contains("@media(max-width:600px)"))
            assertTrue("Photo thumbnails must lazy-load", browserPage.second.contains("img.loading='lazy'"))
            assertTrue("Media library loading and pagination updates must be announced accessibly", browserPage.second.contains("status.setAttribute('role','status')") && browserPage.second.contains("status.setAttribute('aria-live','polite')") && browserPage.second.contains("status.setAttribute('aria-atomic','true')"))
            assertTrue("Photo thumbnail and preview failures must retain a labeled fallback instead of leaving blank cards", browserPage.second.contains("function photoPreviewFallback(name)") && browserPage.second.contains("img.onerror=function(){img.replaceWith(photoPreviewFallback(item.name))}") && browserPage.second.contains("image.onerror=function(){image.replaceWith(photoPreviewFallback(item.name))}"))
            assertTrue("Media actions must keep practical touch targets", browserPage.second.contains(".media-card .feature-toolbar .btn{min-height:40px}"))
            assertTrue("Mini-player controls must keep practical touch targets", browserPage.second.contains(".player-controls .icon-btn{width:40px;min-width:40px;height:40px}"))
            assertTrue("Narrow layouts must constrain Now Playing width", browserPage.second.contains(".now-playing-overlay{width:100%;max-width:100vw}"))
            assertTrue("Browser must expose a dedicated video player", browserPage.second.contains("id=\"videoPlayerModal\""))
            assertTrue("Browser must expose a Transfer Manager", browserPage.second.contains("function renderTransfers()"))
            assertTrue("Transfer Manager must track browser upload progress", browserPage.second.contains("uploads.id='browserTransferList'"))
            assertTrue("Explore must expose browser-local settings", browserPage.second.contains("function renderWebSettings()"))
            assertTrue("Web preferences must persist in local storage", browserPage.second.contains("pocketlink.web.preferences."))
            assertTrue("Browser Discover must use the authenticated native API", browserPage.second.contains("/api/discover/home?limit=30&region="))
            assertTrue("Browser Discover audio must use the same-origin authenticated stream proxy", browserPage.second.contains("/api/discover/stream?video_id="))
            assertTrue("Browser must implement Discover rendering", browserPage.second.contains("function renderDiscover()"))

            assertTrue("Media cards must retain responsive grid layout", browserPage.second.contains(".media-grid{gap:15px;align-items:stretch}"))
            assertTrue("Photo thumbnails must reserve square space", browserPage.second.contains(".media-thumb{aspect-ratio:1/1;background:var(--surface2)}"))
            assertTrue("Document results must use a dedicated responsive result grid", browserPage.second.contains(".document-results,.search-results{display:grid;gap:10px;margin-top:14px}"))
            assertTrue("File rows must expose visible focus feedback", browserPage.second.contains(".file-row:hover,.file-row:focus-within"))

            assertTrue("Explore must expose Local AI when the Host runtime supports it", browserPage.second.contains("function renderLocalAi()"))
            assertTrue("Local AI must use the authenticated OpenAI-compatible endpoint", browserPage.second.contains("/v1/chat/completions"))
            assertTrue("Browser Local AI must expose Host model management", browserPage.second.contains("function renderAiModelManager(root)"))
            assertTrue("Browser Local AI must list Host GGUF inventory", browserPage.second.contains("/api/ai/models"))
            assertTrue("Browser Local AI must support remote Host model loading", browserPage.second.contains("/api/ai/runtime/load"))
            assertTrue("Browser Local AI must support remote Host model unloading", browserPage.second.contains("/api/ai/runtime/unload"))
            assertTrue("Browser Local AI must support Host-side GGUF downloads", browserPage.second.contains("/api/ai/models/download"))
            assertTrue("Browser Local AI must render the shared curated model catalogue", browserPage.second.contains("aiHostModelCatalog"))
            assertTrue("Browser Local AI catalogue must include the lightweight SmolLM2 model", browserPage.second.contains("SmolLM2 360M Instruct"))
            assertTrue("Browser Local AI catalogue must include Qwen2.5", browserPage.second.contains("Qwen2.5 0.5B Instruct"))
            assertTrue("Browser Local AI catalogue must show Host download progress", browserPage.second.contains("downloaded_bytes"))
            assertTrue("Browser Local AI must support GGUF imports", browserPage.second.contains("/api/ai/models/import"))
            assertTrue("Explore must expose host-side downloads", browserPage.second.contains("Download manager"))
            assertTrue("Explore must expose storage locations", browserPage.second.contains("Drives & storage"))

            listOf(
                "data-view=\"home\"",
                "data-view=\"explore\"",
                "data-view=\"files\"",
                "data-view=\"photos\"",
                "data-view=\"music\"",
                "data-view=\"videos\"",
                "data-view=\"documents\"",
                "data-view=\"search\"",
                "data-view=\"downloads\"",
                "data-view=\"discover\"",
                "data-view=\"ai\"",
                "data-view=\"transfers\"",
                "data-view=\"host\"",
                "data-view=\"settings\"",
            ).forEach { view -> assertTrue("Browser navigation is missing $view", browserPage.second.contains(view)) }
            assertEquals("Auth probe must reject missing credentials", 401, request(port, "/api/auth/check").first)

            val browserAuth = request(
                port,
                "/api/auth/check",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP)
            )
            assertEquals("Auth probe must accept the configured password", 200, browserAuth.first)
            assertTrue(browserAuth.second.contains("\"authenticated\":true"))

            val runtimeUnauthenticated = request(port, "/api/ai/runtime")
            assertEquals("Host AI runtime controls must require authentication", 401, runtimeUnauthenticated.first)
            val runtimeAuth = "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP)
            val runtimeStatus = request(port, "/api/ai/runtime", runtimeAuth)
            assertEquals(200, runtimeStatus.first)
            assertTrue(runtimeStatus.second.contains("\"settings\""))
            val invalidRuntimeSettings = request(
                port,
                "/api/ai/runtime/settings",
                runtimeAuth,
                method = "PUT",
                body = """{"context_size":123,"threads":0}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Unsupported runtime settings must be rejected", 400, invalidRuntimeSettings.first)

            val unauthenticatedCapabilities = request(port, "/api/capabilities")
            assertEquals("Capability discovery must require authentication", 401, unauthenticatedCapabilities.first)
            val capabilities = request(port, "/api/capabilities", "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP))
            assertEquals(200, capabilities.first)
            val capabilityManifest = org.json.JSONObject(capabilities.second)
            assertEquals(1, capabilityManifest.getInt("schema_version"))
            assertEquals("legacy-unversioned", capabilityManifest.getString("api_versioning"))
            val advertisedCapabilities = capabilityManifest.getJSONArray("capabilities")
            val capabilityIds = (0 until advertisedCapabilities.length()).map {
                advertisedCapabilities.getJSONObject(it).getString("id")
            }
            listOf(
                "storage.internal",
                "storage.saf",
                "media.index",
                "downloads.host",
                "discover.music",
                "system.telemetry"
            ).forEach { id ->
                assertTrue(
                    "Capability manifest is missing $id. Returned IDs: $capabilityIds",
                    id in capabilityIds
                )
            }
            val discoverCapability = (0 until advertisedCapabilities.length())
                .map { advertisedCapabilities.getJSONObject(it) }
                .single { it.getString("id") == "discover.music" }
            val discoverOperations = discoverCapability.getJSONArray("operations")
            assertTrue(
                "Discover capability is missing GET /api/discover/stream. Returned operations: $discoverOperations",
                (0 until discoverOperations.length()).any {
                    discoverOperations.getString(it) == "GET /api/discover/stream"
                }
            )

            val browserEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"view_files"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Browser diagnostics must accept allow-listed navigation events", 200, browserEvent.first)
            assertTrue(browserEvent.second.contains("\"ok\":true"))
            val exploreEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"view_explore"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Explore navigation must be allow-listed", 200, exploreEvent.first)
            val discoverEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"view_discover"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Discover navigation must be allow-listed", 200, discoverEvent.first)
            val localAiEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"view_ai"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Local AI navigation must be allow-listed", 200, localAiEvent.first)
            val transferEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"view_transfers"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Transfers navigation must be allow-listed", 200, transferEvent.first)
            val settingsEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"view_settings"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Web Settings navigation must be allow-listed", 200, settingsEvent.first)
            val paginationEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"index_page_requested"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Browser pagination diagnostics must accept allow-listed events", 200, paginationEvent.first)
            val favoriteEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"media_favorite_toggled"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Browser favourite diagnostics must accept allow-listed events", 200, favoriteEvent.first)



            val invalidBrowserEvent = request(
                port,
                "/api/diagnostics/browser",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP),
                method = "POST",
                body = """{"event":"password_entered"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals("Browser diagnostics must reject arbitrary event payloads", 400, invalidBrowserEvent.first)

            val unauthenticated = request(port, "/api/storage/volumes")
            assertEquals(401, unauthenticated.first)

            val unauthenticatedIndex = request(port, "/api/index/status")
            assertEquals(401, unauthenticatedIndex.first)

            val unauthenticatedTelemetry = request(port, "/api/system/telemetry")
            assertEquals(401, unauthenticatedTelemetry.first)

            val unauthenticatedDiscover = request(port, "/api/discover/home")
            assertEquals("Discover endpoints must require the Host authentication contract", 401, unauthenticatedDiscover.first)
            val unauthenticatedDiscoverStream = request(port, "/api/discover/stream?video_id=abcdefghijk")
            assertEquals("Discover stream proxy must require the Host authentication contract", 401, unauthenticatedDiscoverStream.first)

            val invalidDiscoverResolve = request(
                port,
                "/api/discover/resolve?video_id=bad",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP)
            )
            assertEquals("Invalid Discover video IDs must be rejected as client errors", 400, invalidDiscoverResolve.first)
            assertTrue(invalidDiscoverResolve.second.contains("Invalid YouTube video ID"))
            val invalidDiscoverStream = request(
                port,
                "/api/discover/stream?video_id=bad",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP)
            )
            assertEquals("Invalid Discover stream IDs must be rejected as client errors", 400, invalidDiscoverStream.first)
            assertTrue(invalidDiscoverStream.second.contains("Invalid YouTube video ID"))

            val wrongPassword = request(
                port,
                "/api/storage/volumes",
                "Basic " + Base64.encodeToString("admin:incorrect-password".toByteArray(), Base64.NO_WRAP)
            )
            assertEquals(401, wrongPassword.first)

            val authorized = request(
                port,
                "/api/storage/volumes",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP)
            )
            assertEquals(200, authorized.first)
            assertTrue(authorized.second.contains("\"items\""))

            val telemetry = request(
                port,
                "/api/system/telemetry",
                "Basic " + Base64.encodeToString("admin:$password".toByteArray(), Base64.NO_WRAP)
            )
            assertEquals(200, telemetry.first)
            listOf(
                "\"device\"", "\"cpu\"", "\"memory\"", "\"storage\"", "\"battery\"",
                "\"health\"", "\"temperature_celsius\"", "\"voltage_millivolts\"",
                "\"thermal\"", "\"status\"",
            ).forEach { key ->
                assertTrue("Missing telemetry field $key", telemetry.second.contains(key))
            }
            assertTrue("Unsupported GPU telemetry must not be advertised", !telemetry.second.contains("\"gpu\""))
        } finally {
            server.stop()
            context.getSharedPreferences("integration-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun mcpEndpointRequiresExplicitEnableAndPairedBearerToken() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("integration-test-$name", mode)
        }
        val credentials = ServerCredentials(context)
        credentials.setPassword("mcp-integration-password")
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0")
        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val requestBody = """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"""
            assertEquals("MCP must be off by default", 404,
                request(port, "/mcp", "Bearer invalid", method = "POST",
                    body = requestBody.toByteArray(), contentType = "application/json").first)

            try {
                server.setMcpServerEnabled(true)
                throw AssertionError("MCP must not enable before a client is paired")
            } catch (_: IllegalStateException) {
                // Expected: pairing is a prerequisite for enabling the endpoint.
            }
            val identityStore = McpClientIdentityStore(context)
            val paired = identityStore.pair("Integration test client", setOf("read"), approvedOnDevice = true)!!

            val enabled = server.setMcpServerEnabled(true)
            assertEquals(true, enabled["enabled"])
            assertEquals("An enabled MCP endpoint must reject requests without a paired-client bearer token", 401,
                request(port, "/mcp", null, method = "POST",
                    body = requestBody.toByteArray(), contentType = "application/json").first)
            val authenticated = request(port, "/mcp", "Bearer ${paired.bearerToken}",
                method = "POST", body = requestBody.toByteArray(), contentType = "application/json")
            assertEquals(200, authenticated.first)
            assertTrue(authenticated.second.contains("pocketlink-mcp"))

            val disabled = server.setMcpServerEnabled(false)
            assertEquals(false, disabled["enabled"])
            assertEquals(404, request(port, "/mcp", "Bearer ${paired.bearerToken}",
                method = "POST", body = requestBody.toByteArray(), contentType = "application/json").first)

            server.setMcpServerEnabled(true)
            assertTrue(server.revokeMcpClient(paired.client.id))
            assertEquals(false, server.mcpServerStatus()["enabled"])
            assertEquals(404, request(port, "/mcp", "Bearer ${paired.bearerToken}",
                method = "POST", body = requestBody.toByteArray(), contentType = "application/json").first)
        } finally {
            server.stop()
            context.getSharedPreferences("integration-test-ssd-bridge", Context.MODE_PRIVATE).edit().clear().commit()
            context.getSharedPreferences("integration-test-pocketlink-mcp-clients", Context.MODE_PRIVATE).edit().clear().commit()
            context.getSharedPreferences("integration-test-pocketlink-auth", Context.MODE_PRIVATE).edit().clear().commit()
        }
    }

    @Test
    fun browserSessionCookieAuthorizesMediaStreamsAndLogoutRevokesIt() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("browser-session-test-$name", mode)
        }
        val root = File(context.cacheDir, "browser-session-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        File(root, "sample.mp3").writeBytes(ByteArray(128) { it.toByte() })
        val credentials = ServerCredentials(context)
        val password = "browser-session-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        server.start(30_000, false)
        try {
            val connection = java.net.URL(
                "http://127.0.0.1:${server.listeningPort}/api/auth/check"
            ).openConnection() as java.net.HttpURLConnection
            connection.setRequestProperty("Authorization", authorization)
            assertEquals(200, connection.responseCode)
            val setCookie = connection.getHeaderField("Set-Cookie")
            connection.inputStream.close()
            connection.disconnect()

            assertTrue("Browser login must issue an HttpOnly session cookie", setCookie?.contains("HttpOnly") == true)
            assertTrue("Browser session cookie must be SameSite strict", setCookie?.contains("SameSite=Strict") == true)
            val cookie = setCookie!!.substringBefore(';')
            val stream = request(
                server.listeningPort,
                "/api/files/stream?path=sample.mp3",
                extraHeaders = mapOf("Cookie" to cookie)
            )
            assertEquals("Native media elements must stream with the browser cookie", 200, stream.first)

            val logout = request(
                server.listeningPort,
                "/api/auth/logout",
                method = "POST",
                extraHeaders = mapOf("Cookie" to cookie)
            )
            assertEquals(200, logout.first)

            val revoked = request(
                server.listeningPort,
                "/api/files/stream?path=sample.mp3",
                extraHeaders = mapOf("Cookie" to cookie)
            )
            assertEquals("Logout must revoke the media session", 401, revoked.first)
        } finally {
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("browser-session-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun externalStorageAccessResolvesSafeDocumentPaths() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val root = File(appContext.cacheDir, "external-access-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val nested = File(root, "nested").apply { check(mkdir()) }
        File(nested, "inside.txt").writeText("safe")
        val preferences = appContext.getSharedPreferences(
            "external-access-test-${UUID.randomUUID()}", Context.MODE_PRIVATE
        )
        val access = ExternalStorageAccess(appContext, preferences) { name ->
            name.isNotBlank() && name != "." && name != ".." &&
                !name.startsWith(".") && !name.contains('/') && !name.contains('\\') &&
                !name.any { it.code < 32 }
        }

        try {
            val documentRoot = androidx.documentfile.provider.DocumentFile.fromFile(root)
            assertTrue(access.resolveDocument(documentRoot, "nested/inside.txt")?.isFile == true)
            assertTrue(access.resolveDocument(documentRoot, "../outside.txt") == null)
            assertTrue(access.resolveDocument(documentRoot, "nested/../inside.txt") == null)
            assertTrue(access.resolveDocument(documentRoot, ".hidden") == null)
        } finally {
            root.deleteRecursively()
            preferences.edit().clear().commit()
        }
    }

    @Test
    fun mediaIndexSettingsRoutesPreserveValidationAndConfigurationContract() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("index-route-test-$name", mode)
        }
        val root = File(context.cacheDir, "index-route-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val credentials = ServerCredentials(context)
        val password = "index-route-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val settings = request(port, "/api/index/settings", authorization)
            assertEquals(200, settings.first)
            assertTrue(settings.second.contains("\"interval_minutes\""))

            val invalidInterval = request(
                port,
                "/api/index/settings?enabled=true&interval_minutes=10",
                authorization,
                method = "POST"
            )
            assertEquals(400, invalidInterval.first)
            assertTrue(invalidInterval.second.contains("15 and 1440"))

            val updated = request(
                port,
                "/api/index/settings?enabled=false&interval_minutes=60&scan_on_startup=false&scan_on_storage_change=false",
                authorization,
                method = "POST"
            )
            assertEquals(200, updated.first)
            assertTrue(updated.second.contains("\"enabled\":false"))
            assertTrue(updated.second.contains("\"interval_minutes\":60"))
            assertTrue(updated.second.contains("\"scan_on_startup\":false"))
            assertTrue(updated.second.contains("\"scan_on_storage_change\":false"))
        } finally {
            server.closeMediaIndex()
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("index-route-test-ssd-bridge", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("index-route-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("index-route-test-media-index-report", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun concurrentUploadsAndRenamesNeverReplaceAnExistingDestination() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("mutation-test-$name", mode)
        }
        val root = File(context.cacheDir, "mutation-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val credentials = ServerCredentials(context)
        val password = "mutation-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        val executor = Executors.newFixedThreadPool(12)

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            File(root, "listed.txt").writeText("route-dispatch-check")
            val listing = request(port, "/api/files/", authorization)
            assertEquals(200, listing.first)
            assertTrue("Internal file listing route was not dispatched", listing.second.contains("listed.txt"))

            val protectedUpload = File(root, "protected.txt").apply { writeText("original-upload") }
            val rejectedUpload = request(
                port,
                "/api/files/upload?path=",
                authorization,
                method = "POST",
                body = multipartBody("protected.txt", "replacement".toByteArray()),
                contentType = "multipart/form-data; boundary=pocketlink-test-boundary"
            )
            assertEquals(409, rejectedUpload.first)
            assertEquals("original-upload", protectedUpload.readText())

            val payloads = (0 until 12).map { "upload-payload-$it".toByteArray() }
            val uploadGate = CountDownLatch(1)
            val uploadResponses = payloads.map { payload ->
                executor.submit<Pair<Int, String>> {
                    uploadGate.await()
                    request(
                        port,
                        "/api/files/upload?path=",
                        authorization,
                        method = "POST",
                        body = multipartBody("shared.txt", payload),
                        contentType = "multipart/form-data; boundary=pocketlink-test-boundary"
                    )
                }
            }
            uploadGate.countDown()
            val completedUploads = uploadResponses.map { it.get() }

            assertEquals(1, completedUploads.count { it.first == 200 })
            assertEquals(11, completedUploads.count { it.first != 200 })
            assertTrue(
                "Concurrent uploads must either conflict with the committed file or be rejected by upload admission",
                completedUploads.all { it.first == 200 || it.first == 409 || it.first == 429 }
            )
            assertTrue(
                "The committed upload must match exactly one complete request body",
                payloads.any { it.contentEquals(File(root, "shared.txt").readBytes()) }
            )

            val occupied = File(root, "occupied.txt").apply { writeText("original-rename-target") }
            val blockedSource = File(root, "blocked-source.txt").apply { writeText("source-content") }
            val rejectedRename = request(
                port,
                "/api/files/rename",
                authorization,
                method = "PATCH",
                body = """{"path":"blocked-source.txt","new_name":"occupied.txt"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(409, rejectedRename.first)
            assertEquals("original-rename-target", occupied.readText())
            assertEquals("source-content", blockedSource.readText())

            val sourceContents = (0 until 12).associate { index ->
                "source-$index.txt" to "rename-source-$index".toByteArray()
            }
            sourceContents.forEach { (name, bytes) -> File(root, name).writeBytes(bytes) }
            val renameGate = CountDownLatch(1)
            val renameResponses = sourceContents.keys.map { source ->
                executor.submit<Pair<Int, String>> {
                    renameGate.await()
                    request(
                        port,
                        "/api/files/rename",
                        authorization,
                        method = "PATCH",
                        body = """{"path":"$source","new_name":"renamed.txt"}""".toByteArray(),
                        contentType = "application/json"
                    )
                }
            }
            renameGate.countDown()
            val completedRenames = renameResponses.map { it.get() }

            assertEquals(1, completedRenames.count { it.first == 200 })
            // Preserve the exact HTTP outcomes in CI logs if any losing rename is not a conflict.
            assertEquals(
                "Every losing rename must be rejected by conflict or admission control: ${completedRenames.map { it.first }}",
                11,
                completedRenames.count { it.first == 409 || it.first == 429 }
            )
            assertTrue(
                "Concurrent rename requests may only succeed, conflict, or receive backpressure",
                completedRenames.all { it.first == 200 || it.first == 409 || it.first == 429 }
            )
            assertTrue(
                "The committed rename must preserve one complete source file",
                sourceContents.values.any { it.contentEquals(File(root, "renamed.txt").readBytes()) }
            )
            assertEquals(
                "All losing rename sources must remain untouched",
                11,
                sourceContents.keys.count { File(root, it).exists() }
            )
        } finally {
            executor.shutdownNow()
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("mutation-test-ssd-bridge", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("mutation-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun concurrentDeletesSerializeAndResolveAfterEarlierMutations() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("delete-mutation-test-$name", mode)
        }
        val root = File(context.cacheDir, "delete-mutation-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val target = File(root, "shared-delete.txt").apply { writeText("delete-once") }
        val credentials = ServerCredentials(context)
        val password = "delete-mutation-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        val executor = Executors.newFixedThreadPool(12)
        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val gate = CountDownLatch(1)
            val requests = (0 until 12).map {
                executor.submit<Pair<Int, String>> {
                    gate.await()
                    request(
                        port,
                        "/api/files/item?path=shared-delete.txt",
                        authorization,
                        method = "DELETE"
                    )
                }
            }
            gate.countDown()
            val responses = requests.map { it.get() }

            assertEquals("Exactly one request must delete the file", 1, responses.count { it.first == 200 })
            assertEquals("Every request after the first delete must fail", 11, responses.count { it.first != 200 })
            assertTrue("The target must be deleted exactly once", !target.exists())
        } finally {
            executor.shutdownNow()
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("delete-mutation-test-ssd-bridge", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("delete-mutation-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun nativeAndSafListenersSerializeMutationsAgainstTheSameDirectory() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("cross-listener-mutation-$name", mode)
        }
        val root = File(context.cacheDir, "cross-listener-mutation-" + UUID.randomUUID()).apply {
            check(mkdirs())
        }
        val credentials = ServerCredentials(context)
        val password = "cross-listener-mutation-password"
        credentials.setPassword(password)
        val basicAuthorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val token = "cross-listener-mutation-token"
        val nativeServer = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        val safServer = SafHttpServer(
            context,
            token,
            0
        ) { volume -> if (volume == "usb1") androidx.documentfile.provider.DocumentFile.fromFile(root) else null }
        val executor = Executors.newFixedThreadPool(2)
        nativeServer.start(30_000, false)
        safServer.start(30_000, false)

        try {
            val nativeHealth = request(nativeServer.listeningPort, "/health")
            assertEquals("Native API health must be independently reachable", 200, nativeHealth.first)
            assertTrue(nativeHealth.second.contains("\"service\":\"pocketlink-native\""))

            val bridgeHealth = request(safServer.listeningPort, "/health")
            assertEquals("File Bridge health must be independently reachable", 200, bridgeHealth.first)
            assertTrue(bridgeHealth.second.contains("\"service\":\"saf-bridge\""))
            assertEquals(
                "File Bridge operations must reject missing credentials",
                401,
                request(safServer.listeningPort, "/v1/volumes").first
            )
            val invalidBridgeAuth = request(
                safServer.listeningPort,
                "/v1/volumes",
                "Bearer invalid-token"
            )
            assertEquals(
                "File Bridge operations must reject an invalid token",
                401,
                invalidBridgeAuth.first
            )
            assertTrue(invalidBridgeAuth.second.contains("Unauthorized"))
            val authorizedBridgeVolumes = request(
                safServer.listeningPort,
                "/v1/volumes",
                "Bearer $token"
            )
            assertEquals(
                "File Bridge operations must accept the configured token",
                200,
                authorizedBridgeVolumes.first
            )
            assertTrue(authorizedBridgeVolumes.second.contains("\"items\""))

            val started = CountDownLatch(2)
            val nativeRequest = executor.submit<Pair<Int, String>> {
                started.countDown()
                request(
                    nativeServer.listeningPort,
                    "/api/files/mkdir",
                    basicAuthorization,
                    method = "POST",
                    body = "{\"path\":\"\",\"name\":\"shared-cross-listener-dir\"}".toByteArray(),
                    contentType = "application/json"
                )
            }
            val safRequest = executor.submit<Pair<Int, String>> {
                started.countDown()
                request(
                    safServer.listeningPort,
                    "/v1/mkdir?volume=usb1&path=&name=shared-cross-listener-dir",
                    "Bearer $token",
                    method = "POST"
                )
            }

            synchronized(StorageMutationCoordinator.lock) {
                assertTrue("Both listener requests must start", started.await(5, TimeUnit.SECONDS))
                Thread.sleep(300)
                assertTrue("Native API mutation bypassed the shared coordinator", !nativeRequest.isDone)
                assertTrue("SAF bridge mutation bypassed the shared coordinator", !safRequest.isDone)
            }

            val responses = listOf(nativeRequest.get(30, TimeUnit.SECONDS), safRequest.get(30, TimeUnit.SECONDS))
            assertEquals("Exactly one listener may create the shared directory", 1, responses.count { it.first == 200 })
            assertTrue(
                "The losing listener must reject the duplicate destination",
                responses.any { it.first != 200 }
            )
            assertTrue("The shared directory must exist exactly once", File(root, "shared-cross-listener-dir").isDirectory)
            assertEquals(1, root.listFiles()?.count { it.name == "shared-cross-listener-dir" } ?: 0)
        } finally {
            executor.shutdownNow()
            safServer.stop()
            nativeServer.stop()
            root.deleteRecursively()
            context.getSharedPreferences("cross-listener-mutation-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun fileStreamingReturnsFullAndRequestedByteRangeOverHttp() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("stream-test-$name", mode)
        }
        val root = File(context.cacheDir, "stream-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val source = File(root, "sample.txt").apply { writeText("0123456789") }
        val credentials = ServerCredentials(context)
        val password = "stream-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            val full = request(port, "/api/files/stream?path=sample.txt", authorization)
            assertEquals(200, full.first)
            assertEquals(source.readText(), full.second)

            val partial = request(
                port,
                "/api/files/stream?path=sample.txt",
                authorization,
                extraHeaders = mapOf("Range" to "bytes=2-5")
            )
            assertEquals(206, partial.first)
            assertEquals("2345", partial.second)
        } finally {
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("stream-test-ssd-bridge", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("stream-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun serverDownloadApiRequiresAuthenticationAndRejectsPrivateNetworkTargets() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("server-download-test-$name", mode)
        }
        val root = File(context.cacheDir, "server-download-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val credentials = ServerCredentials(context)
        val password = "server-download-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        server.start(30_000, false)
        try {
            val port = server.listeningPort
            assertEquals(401, request(port, "/api/downloads").first)
            val blocked = request(
                port,
                "/api/downloads",
                authorization,
                method = "POST",
                body = """{"url":"http://127.0.0.1/private.txt"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(400, blocked.first)
            assertTrue(blocked.second.contains("private or local"))
            val queue = request(port, "/api/downloads", authorization)
            assertEquals(200, queue.first)
            assertTrue(queue.second.contains("\"items\":[]"))
        } finally {
            server.closeServerDownloads()
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("server-download-test-server-downloads", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("server-download-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun audioMetadataEndpointReturnsSourceTrackProperties() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("audio-metadata-test-$name", mode)
        }
        val root = File(context.cacheDir, "audio-metadata-test-${UUID.randomUUID()}").apply {
            check(mkdirs())
        }
        val sampleRate = 44_100
        val channels = 2
        val bitsPerSample = 16
        val pcmBytes = sampleRate * channels * (bitsPerSample / 8)
        val header = java.nio.ByteBuffer.allocate(44)
            .order(java.nio.ByteOrder.LITTLE_ENDIAN)
            .apply {
                put("RIFF".toByteArray())
                putInt(36 + pcmBytes)
                put("WAVE".toByteArray())
                put("fmt ".toByteArray())
                putInt(16)
                putShort(1)
                putShort(channels.toShort())
                putInt(sampleRate)
                putInt(sampleRate * channels * (bitsPerSample / 8))
                putShort((channels * (bitsPerSample / 8)).toShort())
                putShort(bitsPerSample.toShort())
                put("data".toByteArray())
                putInt(pcmBytes)
            }.array()
        File(root, "metadata-test.wav").writeBytes(header + ByteArray(pcmBytes))
        val credentials = ServerCredentials(context)
        val password = "audio-metadata-test-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "admin:$password".toByteArray(), Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0", root)
        server.start(30_000, false)
        try {
            val response = request(
                server.listeningPort,
                "/api/media/audio-metadata?path=metadata-test.wav",
                authorization
            )
            assertEquals(200, response.first)
            assertTrue(response.second.contains("\"file_name\":\"metadata-test.wav\""))
            assertTrue(response.second.contains("\"codec_mime\":"))
            assertTrue(response.second.contains("\"sample_rate_hz\":44100"))
            assertTrue(response.second.contains("\"channels\":2"))
            assertTrue(response.second.contains("\"file_size_bytes\":"))
        } finally {
            server.stop()
            root.deleteRecursively()
            context.getSharedPreferences("audio-metadata-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun repeatedInvalidPasswordAttemptsReturn429WithRetryAfter() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("rate-limit-test-$name", mode)
        }
        val credentials = ServerCredentials(context)
        credentials.setPassword("rate-limit-test-correct-password")
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0")
        val invalidAuthorization = "Basic " + Base64.encodeToString(
            "admin:incorrect-password".toByteArray(), Base64.NO_WRAP
        )

        server.start(30_000, false)
        try {
            val port = server.listeningPort
            repeat(PeerAuthRateLimiter.DEFAULT_MAX_FAILURES) {
                assertEquals(401, request(port, "/api/files", invalidAuthorization).first)
            }

            val blocked = requestStatusAndHeaders(port, "/api/files", invalidAuthorization)
            assertEquals(429, blocked.first)
            val retryAfter = blocked.second["retry-after"]?.toLongOrNull()
            assertTrue("A positive Retry-After header is required", retryAfter != null && retryAfter in 1..900)
        } finally {
            server.stop()
            context.getSharedPreferences("rate-limit-test-pocketlink-auth", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    @Test
    fun linuxHostingAgentPairingAndAllowlistedProxyRequireHostAuthentication() {
        val appContext = ApplicationProvider.getApplicationContext<Context>()
        val context = object : ContextWrapper(appContext) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                appContext.getSharedPreferences("agent-pairing-test-$name", mode)
        }
        val agentToken = "agent-token-0123456789-abcdefghijklmnopqrstuvwxyz"
        val agent = object : NanoHTTPD("127.0.0.1", 0) {
            override fun serve(session: IHTTPSession): Response {
                if (session.headers["authorization"] != "Bearer $agentToken") {
                    return newFixedLengthResponse(Response.Status.UNAUTHORIZED, "application/json", """{"detail":"Unauthorized"}""")
                }
                if (session.uri == "/api/apps/0123456789abcdef0123456789abcdef/backup" && session.method == Method.GET) {
                    val archive = byteArrayOf(0x50, 0x4b, 0x03, 0x04, 0x01)
                    return newFixedLengthResponse(Response.Status.OK, "application/zip",
                        java.io.ByteArrayInputStream(archive), archive.size.toLong())
                }
                if (session.uri == "/api/apps/restore" && session.method == Method.POST) {
                    val files = HashMap<String, String>()
                    session.parseBody(files)
                    val upload = files["file"]?.let { java.io.File(it) }
                        ?: return newFixedLengthResponse(Response.Status.BAD_REQUEST, "application/json", """{"detail":"file missing"}""")
                    val size = upload.length()
                    upload.delete()
                    return newFixedLengthResponse(Response.Status.OK, "application/json",
                        """{"application":{"app_id":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","name":"restored-app","restored":true,"upload_bytes":$size}}""")
                }
                if (session.method == Method.POST || session.method == Method.PATCH || session.method == Method.PUT) {
                    session.parseBody(HashMap())
                }
                val payload = when {
                    session.uri == "/api/capabilities" -> """{"schema_version":"1","capabilities":[{"name":"apps"}]}"""
                    session.uri == "/api/apps" && session.method == Method.GET -> """{"items":[{"id":"0123456789abcdef0123456789abcdef","name":"demo","runtime":"python","state":"running"}]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/start" && session.method == Method.POST -> """{"state":"starting"}"""
                    session.uri == "/api/apps" && session.method == Method.POST -> """{"app":{"id":"fedcba9876543210fedcba9876543210","name":"new-app","slug":"new-app","runtime":"static","kind":"website"}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/deploy/github" && session.method == Method.POST -> """{"deployment":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","active":true}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/deployments" -> """{"items":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","active":true},{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","active":false}]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/rollback" && session.method == Method.POST -> """{"deployment":{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","active":true}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/domain" && session.method == Method.POST -> """{"domain":"demo.example.com","https_url":"https://demo.example.com","tls":"automatic"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/domain" && session.method == Method.DELETE -> """{"deleted":true}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef" && session.method == Method.DELETE -> """{"deleted":true,"app_id":"0123456789abcdef0123456789abcdef"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/logs" -> """{"logs":"demo started"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/secrets" && session.method == Method.GET -> """{"items":[{"name":"API_TOKEN"}]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/secrets" && session.method == Method.POST -> """{"stored":true,"name":"API_TOKEN"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/secrets/API_TOKEN" && session.method == Method.DELETE -> """{"deleted":true,"name":"API_TOKEN"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/schedules" && session.method == Method.GET -> """{"items":[{"id":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","action":"restart","interval_seconds":3600,"enabled":true}]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/schedules" && session.method == Method.POST -> """{"schedule":{"id":"ffffffffffffffffffffffffffffffff","action":"stop","interval_seconds":1800,"enabled":true}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/schedules/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" && session.method == Method.PATCH -> """{"schedule":{"id":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","enabled":false}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/schedules/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" && session.method == Method.DELETE -> """{"deleted":true}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/health-recovery" && session.method == Method.GET -> """{"recovery":{"enabled":false,"failure_threshold":3,"check_interval_seconds":30,"cooldown_seconds":300,"last_status":"disabled"}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/health-recovery" && session.method == Method.PUT -> """{"recovery":{"enabled":true,"failure_threshold":3,"check_interval_seconds":30,"cooldown_seconds":300,"last_status":"waiting"}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/health-check" && session.method == Method.GET -> """{"configured":true,"health_check":{"path":"/health","expected_status":200,"request_timeout_seconds":1.0,"startup_timeout_seconds":30.0}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/health-check" && session.method == Method.PUT -> """{"configured":true,"applies":"next_start_or_restart"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/health-check" && session.method == Method.DELETE -> """{"configured":false}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/resource-limits" && session.method == Method.GET -> """{"configured":true,"limits":{"memory_mib":512,"cpu_cores":1.0,"pids":128},"host_ceilings":{"memory_mib":2048}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/resource-limits" && session.method == Method.PUT -> """{"configured":true,"limits":{"memory_mib":1024,"cpu_cores":2.0,"pids":256}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/resource-limits" && session.method == Method.DELETE -> """{"configured":false}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/metrics" -> """{"cpu_percent":12.5,"memory_percent":32.0}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/metrics/history" -> """{"items":[]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/alerts" -> """{"items":[]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys" && session.method == Method.GET -> """{"items":[{"id":"cccccccccccccccccccccccccccccccc","key_type":"ssh-ed25519","fingerprint":"SHA256:example","created":1700000000}],"username":"demo","port":8023}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys" && session.method == Method.POST -> """{"key":{"id":"dddddddddddddddddddddddddddddddd","key_type":"ssh-ed25519","fingerprint":"SHA256:new","created":1700000001},"username":"demo","port":8023}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys/cccccccccccccccccccccccccccccccc" && session.method == Method.DELETE -> """{"deleted":true}"""
                    session.uri == "/api/sftp/status" -> """{"enabled":true,"listening":true,"port":8022,"host":"agent.example.ts.net"}"""
                    session.uri == "/api/sftp/users" && session.method == Method.GET -> """{"items":[{"username":"demo","writable":false,"enabled":true,"key_auth_required":false}]}"""
                    session.uri == "/api/sftp/users" && session.method == Method.POST -> """{"username":"newuser","writable":false,"enabled":true}"""
                    session.uri == "/api/sftp/users/newuser" && session.method == Method.PATCH -> """{"username":"newuser","writable":true,"enabled":true}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/databases" && session.method == Method.GET -> """{"items":[{"name":"appdata","size_bytes":4096}]}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/databases" && session.method == Method.POST -> """{"created":true,"database":{"name":"appdata","size_bytes":4096}}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/databases/appdata" && session.method == Method.DELETE -> """{"deleted":true,"name":"appdata"}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/databases/appdata/query" && session.method == Method.POST -> """{"columns":["id"],"rows":[[1]],"row_count":1,"truncated":false}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/databases/appdata/schema" && session.method == Method.GET -> """{"tables":[{"name":"records","columns":[{"name":"id","type":"INTEGER","primary_key":true}]}],"table_count":1,"truncated":false}"""
                    session.uri == "/api/apps/0123456789abcdef0123456789abcdef/databases/invalid.name" -> """{"detail":"Not found"}"""
                    session.uri == "/api/apps/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/webhook" && session.method == Method.POST -> """{"configured":true,"repository":"example/site","branch":"main","webhook_url":"https://agent.example/webhook","secret":"one-time-secret"}"""
                    session.uri == "/api/apps/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/webhook" && session.method == Method.GET -> """{"configured":true,"repository":"example/site","branch":"main","deliveries":[]}"""
                    session.uri == "/api/apps/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/webhook" && session.method == Method.DELETE -> """{"deleted":true}"""
                    session.uri == "/api/sftp/users/newuser" && session.method == Method.DELETE -> """{"deleted":true}"""
                    session.uri == "/api/sftp/users/demo/keys" && session.method == Method.GET -> """{"items":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","key_type":"ssh-ed25519","fingerprint":"SHA256:sftp-demo","created":1700000000}]}"""
                    session.uri == "/api/sftp/users/demo/keys" && session.method == Method.POST -> """{"key":{"id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","key_type":"ssh-ed25519","fingerprint":"SHA256:sftp-new","created":1700000001},"created":true,"password_authentication":"disabled_for_account"}"""
                    session.uri == "/api/sftp/users/demo/keys/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" && session.method == Method.DELETE -> """{"deleted":true,"key_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"""
                    session.uri == "/api/sftp/enable" && session.method == Method.POST -> """{"enabled":true}"""
                    session.uri == "/api/sftp/disable" && session.method == Method.POST -> """{"enabled":false}"""
                    else -> return newFixedLengthResponse(Response.Status.NOT_FOUND, "application/json", """{"detail":"Not found"}""")
                }
                return newFixedLengthResponse(Response.Status.OK, "application/json", payload)
            }
        }
        val credentials = ServerCredentials(context)
        val password = "agent-pairing-host-password"
        credentials.setPassword(password)
        val authorization = "Basic " + Base64.encodeToString(
            "${credentials.username()}:$password".toByteArray(Charsets.UTF_8),
            Base64.NO_WRAP
        )
        val server = NativeApiServer(context, credentials, 0, "0.0.0.0")
        agent.start(30_000, false)
        server.start(30_000, false)
        try {
            val port = server.listeningPort
            assertEquals(401, request(port, "/api/hosting-agent/connection").first)
            assertEquals(401, request(port, "/api/hosting-agent/proxy/apps").first)

            val connectBody = """{"endpoint":"http://127.0.0.1:${agent.listeningPort}","token":"$agentToken"}"""
                .toByteArray(Charsets.UTF_8)
            val connected = request(
                port, "/api/hosting-agent/connection", authorization,
                method = "POST", body = connectBody, contentType = "application/json"
            )
            assertEquals(200, connected.first)
            assertTrue(connected.second.contains("\"connected\":true"))
            assertTrue(!connected.second.contains(agentToken))

            val status = request(port, "/api/hosting-agent/connection", authorization)
            assertEquals(200, status.first)
            assertTrue(status.second.contains("\"connected\":true"))
            assertTrue(!status.second.contains(agentToken))

            val capabilities = request(port, "/api/hosting-agent/proxy/capabilities", authorization)
            assertEquals(200, capabilities.first)
            assertTrue(capabilities.second.contains("\"schema_version\":\"1\""))

            val apps = request(port, "/api/hosting-agent/proxy/apps", authorization)
            assertEquals(200, apps.first)
            assertTrue(apps.second.contains("\"name\":\"demo\""))

            val createdApp = request(
                port, "/api/hosting-agent/proxy/apps", authorization,
                method = "POST",
                body = """{"name":"new-app","slug":"new-app","runtime":"static","kind":"website"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, createdApp.first)
            assertTrue(createdApp.second.contains("\"new-app\""))

            val githubDeploy = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/deploy/github",
                authorization, method = "POST",
                body = """{"repository_url":"https://github.com/example/site","branch":"main"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, githubDeploy.first)
            assertTrue(githubDeploy.second.contains("\"active\":true"))

            val deploymentHistory = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/deployments",
                authorization
            )
            assertEquals(200, deploymentHistory.first)
            assertTrue(deploymentHistory.second.contains("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))

            val rollback = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/rollback",
                authorization, method = "POST",
                body = """{"release_id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, rollback.first)
            assertTrue(rollback.second.contains("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))

            val start = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/start",
                authorization, method = "POST", body = "{}".toByteArray(), contentType = "application/json"
            )
            assertEquals(200, start.first)
            assertTrue(start.second.contains("\"state\":\"starting\""))

            val setDomain = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/domain",
                authorization, method = "POST",
                body = """{"domain":"demo.example.com"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, setDomain.first)
            assertTrue(setDomain.second.contains("https://demo.example.com"))

            val removeDomain = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/domain",
                authorization, method = "DELETE"
            )
            assertEquals(200, removeDomain.first)
            assertTrue(removeDomain.second.contains("\"deleted\":true"))

            val deleteApp = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef",
                authorization, method = "DELETE"
            )
            assertEquals(200, deleteApp.first)
            assertTrue(deleteApp.second.contains("\"deleted\":true"))

            val logs = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/logs", authorization
            )
            assertEquals(200, logs.first)
            assertTrue(logs.second.contains("demo started"))

            val appSecrets = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/secrets",
                authorization
            )
            assertEquals(200, appSecrets.first)
            assertTrue(appSecrets.second.contains("API_TOKEN"))
            val putSecret = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/secrets",
                authorization, method = "POST",
                body = """{"name":"API_TOKEN","value":"secret-value"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, putSecret.first)
            assertTrue(putSecret.second.contains("stored"))
            assertTrue(!putSecret.second.contains("secret-value"))
            val deleteSecret = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/secrets/API_TOKEN",
                authorization, method = "DELETE"
            )
            assertEquals(200, deleteSecret.first)
            val invalidSecretName = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/secrets/invalid-name",
                authorization, method = "DELETE"
            )
            assertEquals(405, invalidSecretName.first)

            val appSchedules = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/schedules",
                authorization
            )
            assertEquals(200, appSchedules.first)
            assertTrue(appSchedules.second.contains("restart"))
            val createSchedule = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/schedules",
                authorization, method = "POST",
                body = """{"action":"stop","interval_seconds":1800}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, createSchedule.first)
            assertTrue(createSchedule.second.contains("ffffffffffffffffffffffffffffffff"))
            val updateSchedule = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/schedules/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
                authorization, method = "PATCH",
                body = """{"enabled":false}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, updateSchedule.first)
            assertTrue(updateSchedule.second.contains("false"))
            val deleteSchedule = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/schedules/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
                authorization, method = "DELETE"
            )
            assertEquals(200, deleteSchedule.first)
            val invalidScheduleId = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/schedules/invalid",
                authorization, method = "DELETE"
            )
            assertEquals(405, invalidScheduleId.first)


            val healthRecovery = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/health-recovery",
                authorization
            )
            assertEquals(200, healthRecovery.first)
            assertTrue(healthRecovery.second.contains("failure_threshold"))
            val saveHealthRecovery = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/health-recovery",
                authorization, method = "PUT",
                body = """{"enabled":true,"failure_threshold":3,"check_interval_seconds":30,"cooldown_seconds":300}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, saveHealthRecovery.first)
            val healthCheck = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/health-check",
                authorization
            )
            assertEquals(200, healthCheck.first)
            assertTrue(healthCheck.second.contains("/health"))
            val saveHealthCheck = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/health-check",
                authorization, method = "PUT",
                body = """{"path":"/health","expected_status":200,"request_timeout_seconds":1.0,"startup_timeout_seconds":30.0}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, saveHealthCheck.first)
            val resetHealthCheck = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/health-check",
                authorization, method = "DELETE"
            )
            assertEquals(200, resetHealthCheck.first)

            val resourceLimits = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/resource-limits",
                authorization
            )
            assertEquals(200, resourceLimits.first)
            assertTrue(resourceLimits.second.contains("memory_mib"))
            val saveResourceLimits = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/resource-limits",
                authorization, method = "PUT",
                body = """{"memory_mib":1024,"cpu_cores":2.0,"pids":256}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, saveResourceLimits.first)
            val resetResourceLimits = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/resource-limits",
                authorization, method = "DELETE"
            )
            assertEquals(200, resetResourceLimits.first)
            val metricsHistory = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/metrics/history",
                authorization
            )
            assertEquals(200, metricsHistory.first)
            val alerts = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/alerts",
                authorization
            )
            assertEquals(200, alerts.first)
            val databases = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/databases",
                authorization
            )
            assertEquals(200, databases.first)
            assertTrue(databases.second.contains("appdata"))
            val createDatabase = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/databases",
                authorization, method = "POST", body = """{"name":"appdata"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, createDatabase.first)
            val deleteDatabase = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/databases/appdata",
                authorization, method = "DELETE"
            )
            assertEquals(200, deleteDatabase.first)
            val queryDatabase = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/databases/appdata/query",
                authorization, method = "POST", body = """{"query":"SELECT id FROM records","max_rows":10}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, queryDatabase.first)
            assertTrue(queryDatabase.second.contains("\"columns\":[\"id\"]"))
            val databaseSchema = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/databases/appdata/schema",
                authorization
            )
            assertEquals(200, databaseSchema.first)
            assertTrue(databaseSchema.second.contains("\"name\":\"records\""))
            val invalidDatabaseName = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/databases/invalid.name",
                authorization, method = "DELETE"
            )
            assertEquals(405, invalidDatabaseName.first)

            val appSshKeys = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys",
                authorization
            )
            assertEquals(200, appSshKeys.first)
            assertTrue(appSshKeys.second.contains("demo"))
            assertTrue(appSshKeys.second.contains("demo"))
            val addAppSshKey = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys",
                authorization, method = "POST",
                body = """{"public_key":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial user@device"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, addAppSshKey.first)
            assertTrue(addAppSshKey.second.contains("SHA256:new"))
            val removeAppSshKey = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys/cccccccccccccccccccccccccccccccc",
                authorization, method = "DELETE"
            )
            assertEquals(200, removeAppSshKey.first)
            assertTrue(removeAppSshKey.second.contains("deleted"))
            val invalidSshKeyId = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/terminal/ssh-keys/invalid",
                authorization, method = "DELETE"
            )
            assertEquals(405, invalidSshKeyId.first)

            val applicationBackup = request(
                port, "/api/hosting-agent/proxy/apps/0123456789abcdef0123456789abcdef/backup",
                authorization
            )
            assertEquals(200, applicationBackup.first)
            assertTrue(applicationBackup.second.startsWith("PK"))

            val boundary = "PocketLinkBackupBoundary"
            val archiveBytes = byteArrayOf(0x50, 0x4b, 0x03, 0x04, 0x09)
            val multipartBackup = buildString {
                append("--$boundary\r\n")
                append("Content-Disposition: form-data; name=\"file\"; filename=\"pocketlink-backup.zip\"\r\n")
                append("Content-Type: application/zip\r\n\r\n")
                append(archiveBytes.toString(Charsets.ISO_8859_1))
                append("\r\n--$boundary--\r\n")
            }.toByteArray(Charsets.ISO_8859_1)
            val restoredBackup = request(
                port, "/api/hosting-agent/proxy/apps/restore", authorization,
                method = "POST", body = multipartBackup,
                contentType = "multipart/form-data; boundary=$boundary"
            )
            assertEquals(200, restoredBackup.first)
            assertTrue(restoredBackup.second.contains("restored-app"))
            assertTrue(restoredBackup.second.contains("\"upload_bytes\":5"))
            val sftpStatus = request(port, "/api/hosting-agent/proxy/sftp/status", authorization)
            assertEquals(200, sftpStatus.first)
            assertTrue(sftpStatus.second.contains("8022"))
            val sftpUsers = request(port, "/api/hosting-agent/proxy/sftp/users", authorization)
            assertEquals(200, sftpUsers.first)
            assertTrue(sftpUsers.second.contains("demo"))
            val webhookConfig = request(
                port, "/api/hosting-agent/proxy/apps/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/webhook", authorization, method = "POST",
                body = """{"repository_url":"https://github.com/example/site","branch":"main"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, webhookConfig.first)
            assertTrue(webhookConfig.second.contains("webhook_url"))
            val webhookRead = request(port, "/api/hosting-agent/proxy/apps/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/webhook", authorization)
            assertEquals(200, webhookRead.first)
            val webhookDelete = request(port, "/api/hosting-agent/proxy/apps/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/webhook", authorization, method = "DELETE")
            assertEquals(200, webhookDelete.first)
            val createSftpUser = request(
                port, "/api/hosting-agent/proxy/sftp/users", authorization, method = "POST",
                body = """{"username":"newuser","password":"sixteen-character-pass","writable":false}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, createSftpUser.first)
            val sftpKeys = request(port, "/api/hosting-agent/proxy/sftp/users/demo/keys", authorization)
            assertEquals(200, sftpKeys.first)
            assertTrue(sftpKeys.second.contains("SHA256:sftp-demo"))
            val addSftpKey = request(
                port, "/api/hosting-agent/proxy/sftp/users/demo/keys", authorization, method = "POST",
                body = """{"public_key":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEexamplekeymaterial user@device"}""".toByteArray(),
                contentType = "application/json"
            )
            assertEquals(200, addSftpKey.first)
            assertTrue(addSftpKey.second.contains("disabled_for_account"))
            val deleteSftpKey = request(
                port, "/api/hosting-agent/proxy/sftp/users/demo/keys/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                authorization, method = "DELETE"
            )
            assertEquals(200, deleteSftpKey.first)
            val invalidSftpKeyId = request(
                port, "/api/hosting-agent/proxy/sftp/users/demo/keys/invalid",
                authorization, method = "DELETE"
            )
            assertEquals(405, invalidSftpKeyId.first)
            val updateSftpUser = request(
                port, "/api/hosting-agent/proxy/sftp/users/newuser", authorization, method = "PATCH",
                body = """{"writable":true}""".toByteArray(), contentType = "application/json"
            )
            assertEquals(200, updateSftpUser.first)
            assertTrue(updateSftpUser.second.contains("\"writable\":true"))
            val deleteSftpUser = request(
                port, "/api/hosting-agent/proxy/sftp/users/newuser", authorization, method = "DELETE"
            )
            assertEquals(200, deleteSftpUser.first)
            val enableSftp = request(port, "/api/hosting-agent/proxy/sftp/enable", authorization, method = "POST")
            assertEquals(200, enableSftp.first)
            val disableSftp = request(port, "/api/hosting-agent/proxy/sftp/disable", authorization, method = "POST")
            assertEquals(200, disableSftp.first)

            val blockedMutation = request(
                port, "/api/hosting-agent/proxy/apps", authorization,
                method = "PATCH", body = "{}".toByteArray(), contentType = "application/json"
            )
            assertEquals(405, blockedMutation.first)

            val disconnected = request(port, "/api/hosting-agent/connection", authorization, method = "DELETE")
            assertEquals(200, disconnected.first)
            assertEquals(409, request(port, "/api/hosting-agent/proxy/apps", authorization).first)
        } finally {
            server.stop()
            agent.stop()
            context.getSharedPreferences("agent-pairing-test-linux-hosting-agent", Context.MODE_PRIVATE)
                .edit().clear().commit()
            context.getSharedPreferences("agent-pairing-test-ssd-bridge", Context.MODE_PRIVATE)
                .edit().clear().commit()
        }
    }

    private fun multipartBody(name: String, content: ByteArray): ByteArray {
        val prefix = (
            "--pocketlink-test-boundary\r\n" +
                "Content-Disposition: form-data; name=\"file\"; filename=\"$name\"\r\n" +
                "Content-Type: application/octet-stream\r\n\r\n"
            ).toByteArray(Charsets.UTF_8)
        val suffix = "\r\n--pocketlink-test-boundary--\r\n".toByteArray(Charsets.UTF_8)
        return prefix + content + suffix
    }

    private fun requestStatusAndHeaders(
        port: Int,
        path: String,
        authorization: String
    ): Pair<Int, Map<String, String>> {
        return Socket().use { socket ->
            socket.connect(InetSocketAddress("127.0.0.1", port), 5_000)
            socket.soTimeout = 10_000
            socket.getOutputStream().write(
                ("GET $path HTTP/1.1\r\n" +
                    "Host: 127.0.0.1:$port\r\n" +
                    "Authorization: $authorization\r\n" +
                    "Connection: close\r\n\r\n").toByteArray(Charsets.US_ASCII)
            )
            socket.getOutputStream().flush()
            val reader = socket.getInputStream().bufferedReader(Charsets.US_ASCII)
            val statusLine = reader.readLine()
                ?: error("Native API closed before returning an HTTP status")
            val status = statusLine.split(" ").getOrNull(1)?.toIntOrNull()
                ?: error("Invalid HTTP response: $statusLine")
            val headers = mutableMapOf<String, String>()
            while (true) {
                val line = reader.readLine() ?: break
                if (line.isEmpty()) break
                val separator = line.indexOf(':')
                if (separator > 0) {
                    headers[line.substring(0, separator).trim().lowercase()] =
                        line.substring(separator + 1).trim()
                }
            }
            status to headers
        }
    }

    private fun request(
        port: Int,
        path: String,
        authorization: String? = null,
        method: String = "GET",
        body: ByteArray = byteArrayOf(),
        contentType: String? = null,
        extraHeaders: Map<String, String> = emptyMap()
    ): Pair<Int, String> {
        return Socket().use { socket ->
            socket.connect(InetSocketAddress("127.0.0.1", port), 5_000)
            socket.soTimeout = 45_000
            val headers = buildString {
                append("$method $path HTTP/1.1\r\n")
                append("Host: 127.0.0.1:$port\r\n")
                append("Connection: close\r\n")
                if (authorization != null) append("Authorization: $authorization\r\n")
                if (contentType != null) append("Content-Type: $contentType\r\n")
                extraHeaders.forEach { (name, value) -> append("$name: $value\r\n") }
                if (body.isNotEmpty()) append("Content-Length: ${body.size}\r\n")
                append("\r\n")
            }
            socket.getOutputStream().apply {
                write(headers.toByteArray(Charsets.US_ASCII))
                if (body.isNotEmpty()) write(body)
                flush()
            }

            val input = socket.getInputStream().buffered()
            fun readHttpLine(): String {
                val bytes = ArrayList<Byte>()
                while (true) {
                    val value = input.read()
                    if (value == -1 || value == 10) break
                    if (value != 13) bytes.add(value.toByte())
                }
                return bytes.toByteArray().toString(Charsets.US_ASCII)
            }

            val statusLine = readHttpLine()
            val status = statusLine.split(" ").getOrNull(1)?.toIntOrNull()
                ?: error("Invalid HTTP response from native server: $statusLine")
            var contentLength = 0
            while (true) {
                val header = readHttpLine()
                if (header.isEmpty()) break
                if (header.startsWith("Content-Length:", ignoreCase = true)) {
                    contentLength = header.substringAfter(":").trim().toIntOrNull() ?: 0
                }
            }
            val responseBody = ByteArray(contentLength)
            var offset = 0
            while (offset < responseBody.size) {
                val count = input.read(responseBody, offset, responseBody.size - offset)
                if (count < 0) error("Native server closed before sending the full response body")
                offset += count
            }
            status to responseBody.toString(Charsets.UTF_8)
        }
    }
}
