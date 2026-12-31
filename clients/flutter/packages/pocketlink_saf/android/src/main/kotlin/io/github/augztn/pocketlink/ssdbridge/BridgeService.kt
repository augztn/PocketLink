package io.github.augztn.pocketlink.ssdbridge

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.IntentFilter
import android.app.PendingIntent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.IBinder
import androidx.core.content.ContextCompat
import androidx.core.app.NotificationCompat
import java.security.KeyStore

class BridgeService : Service() {
    private var bridgeServer: SafHttpServer? = null
    private var apiServer: NativeApiServer? = null
    private var cloudflareTunnel: CloudflareEdgeTunnel? = null
    private var storageReceiverRegistered = false
    private var apiRetryAttempt = 0
    private var bridgeRetryAttempt = 0
    private var apiConfigured = false
    private var bridgeConfigured = false
    private var stopping = false
    private val scanHandler = Handler(Looper.getMainLooper())
    private val startupRetry = Runnable { startHostComponents() }
    private val listenerMonitor = object : Runnable {
        override fun run() {
            if (stopping) return
            val apiWasRunning = apiRunning
            val bridgeWasRunning = bridgeRunning
            apiRunning = apiServer?.isAlive() == true
            bridgeRunning = bridgeServer?.isAlive() == true
            isRunning = apiRunning || bridgeRunning
            if (apiWasRunning && !apiRunning) {
                stopApiServer()
                apiRetryAttempt++
                recordListenerFailure(
                    "native_api_server",
                    IllegalStateException("Native API listener stopped unexpectedly."),
                    apiRetryAttempt
                )
            }
            if (bridgeWasRunning && !bridgeRunning) {
                stopBridgeServer()
                bridgeRetryAttempt++
                recordListenerFailure(
                    "saf_http_server",
                    IllegalStateException("File Bridge listener stopped unexpectedly."),
                    bridgeRetryAttempt
                )
            }
            if ((apiConfigured && !apiRunning) || (bridgeConfigured && !bridgeRunning)) {
                val apiDelay = if (apiConfigured && !apiRunning)
                    HostStartupRetryPolicy.delayForRetry(apiRetryAttempt) else null
                val bridgeDelay = if (bridgeConfigured && !bridgeRunning)
                    HostStartupRetryPolicy.delayForRetry(bridgeRetryAttempt) else null
                val retryDelay = listOfNotNull(apiDelay, bridgeDelay).minOrNull()
                scanHandler.removeCallbacks(startupRetry)
                if (retryDelay != null) scanHandler.postDelayed(startupRetry, retryDelay)
                lastError = buildList {
                    if (apiConfigured && !apiRunning) add("Native API: unavailable")
                    if (bridgeConfigured && !bridgeRunning) add("File Bridge: unavailable")
                }.joinToString("; ")
                if (retryDelay == null && !isRunning) {
                    stopForegroundCompat()
                    stopSelf()
                    return
                }
            }
            scanHandler.postDelayed(this, listenerMonitorIntervalMs())
        }
    }
    private val scanCheck = object : Runnable {
        override fun run() {
            apiServer?.runScheduledMediaScanCheck()
            scanHandler.postDelayed(this, scanCheckIntervalMs())
        }
    }
    private val storageReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val connected = intent.action == Intent.ACTION_MEDIA_MOUNTED
            if (intent.action in STORAGE_ACTIONS) {
                val volumeId = intent.data?.path
                    ?.trimEnd('/')
                    ?.substringAfterLast('/')
                    ?.takeIf { it.contains('-') && !it.equals("emulated", ignoreCase = true) }
                    ?.let { externalVolumeKey(externalVolumeIdentity(it, null, it)) }
                apiServer?.onStorageChanged(connected, volumeId)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        NativeDiagnostics.initialize(this)
        clearRetiredMcpTransportCredentials()
        NativeDiagnostics.record(
            level = "INFO",
            category = "lifecycle",
            component = "bridge_service",
            message = "Native host service creation started"
        )
        val channelId = "pocketlink-ssd-bridge"
        if (Build.VERSION.SDK_INT >= 26) {
            val manager = getSystemService(NotificationManager::class.java)
            manager.deleteNotificationChannel("homeserver-ssd-bridge")
            val channel = NotificationChannel(channelId, "PocketLink server", NotificationManager.IMPORTANCE_LOW)
            manager.createNotificationChannel(channel)
        }
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val contentIntent = launchIntent?.let {
            PendingIntent.getActivity(
                this, 8765, it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
        val notification: Notification = NotificationCompat.Builder(this, channelId)
            .setContentTitle("PocketLink is running")
            .setContentText("Your personal server is active. Tap to manage storage and connection settings.")
            .setSmallIcon(android.R.drawable.ic_menu_info_details)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setContentIntent(contentIntent)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
        startForeground(8765, notification)
        startHostComponents()
    }

    /**
     * Starts the existing listeners from persisted configuration. Transient
     * listener failures are retried in-place while the foreground service stays
     * alive; missing configuration is not retried.
     */
    /**
     * Remove encrypted credentials left by the retired vendor-specific MCP tunnel.
     * PocketLink now serves MCP clients directly through its paired-client endpoint.
     */
    private fun clearRetiredMcpTransportCredentials() {
        val legacyPreferences = getSharedPreferences("pocketlink_mcp_tunnel", MODE_PRIVATE)
        if (legacyPreferences.all.isNotEmpty() && !legacyPreferences.edit().clear().commit()) {
            NativeDiagnostics.record(
                level = "WARN",
                category = "security",
                component = "mcp_migration",
                message = "Could not clear retired MCP transport preferences"
            )
        }
        runCatching {
            val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val legacyAlias = "pocketlink_mcp_tunnel_runtime_v1"
            if (keyStore.containsAlias(legacyAlias)) keyStore.deleteEntry(legacyAlias)
        }.onFailure { error ->
            NativeDiagnostics.record(
                level = "WARN",
                category = "security",
                component = "mcp_migration",
                message = "Could not remove retired MCP transport encryption key",
                error = error
            )
        }
    }

    private fun startHostComponents() {
        val prefs = getSharedPreferences("ssd-bridge", MODE_PRIVATE)
        val token = prefs.getString("token", null).orEmpty()
        val credentials = ServerCredentials(this)
        bridgeConfigured = token.isNotBlank()
        apiConfigured = credentials.isConfigured()

        if (bridgeConfigured && bridgeServer?.isAlive() != true) {
            stopBridgeServer()
            try {
                bridgeServer = SafHttpServer(this, token).also { it.start() }
                bridgeRunning = bridgeServer?.isAlive() == true
                check(bridgeRunning) { "File Bridge did not become active." }
                bridgeRetryAttempt = 0
            } catch (error: Exception) {
                stopBridgeServer()
                recordListenerFailure("saf_http_server", error, ++bridgeRetryAttempt)
            }
        }

        if (apiConfigured && apiServer?.isAlive() != true) {
            stopApiServer()
            try {
                val server = NativeApiServer(this, credentials)
                apiServer = server
                server.start()
                check(server.isAlive()) { "Native API listener did not become active." }
                activeApiServer = server
                server.ensureMediaIndexStarted()
                server.ensureServerDownloadsStarted()
                runCatching { server.syncDlnaServer() }.onFailure { error ->
                    NativeDiagnostics.record(
                        level = "WARN", category = "network", component = "dlna",
                        message = "Saved DLNA setting could not be restored on Host startup", error = error
                    )
                }
                runCatching { server.restoreWebDavServer() }.onFailure { error ->
                    NativeDiagnostics.record(
                        level = "ERROR", category = "network", component = "webdav",
                        message = "Saved WebDAV setting could not be restored; the setting was disabled", error = error
                    )
                }
                apiRunning = true
                apiRetryAttempt = 0
                cloudflareTunnel = CloudflareEdgeTunnel.getInstance(this)
                cloudflareTunnel?.startIfConfigured()?.onFailure { error ->
                    NativeDiagnostics.record(
                        level = "WARN", category = "network",
                        component = "cloudflare_tunnel",
                        message = "Cloudflare auto-start could not begin", error = error
                    )
                }
                if (!storageReceiverRegistered) {
                    val filter = IntentFilter().apply {
                        addAction(Intent.ACTION_MEDIA_MOUNTED)
                        addAction(Intent.ACTION_MEDIA_UNMOUNTED)
                        addAction(Intent.ACTION_MEDIA_EJECT)
                        addAction(Intent.ACTION_MEDIA_REMOVED)
                        addDataScheme("file")
                    }
                    ContextCompat.registerReceiver(
                        this, storageReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED
                    )
                    storageReceiverRegistered = true
                }
                scanHandler.removeCallbacks(scanCheck)
                scanHandler.postDelayed(scanCheck, scanCheckIntervalMs())
            } catch (error: Exception) {
                stopApiServer()
                recordListenerFailure("native_api_server", error, ++apiRetryAttempt)
            }
        }

        apiRunning = apiServer?.isAlive() == true
        bridgeRunning = bridgeServer?.isAlive() == true
        isRunning = apiRunning || bridgeRunning
        val anyConfigured = apiConfigured || bridgeConfigured
        val apiDelay = if (apiConfigured && !apiRunning)
            HostStartupRetryPolicy.delayForRetry(apiRetryAttempt) else null
        val bridgeDelay = if (bridgeConfigured && !bridgeRunning)
            HostStartupRetryPolicy.delayForRetry(bridgeRetryAttempt) else null
        val retryDelay = listOfNotNull(apiDelay, bridgeDelay).minOrNull()

        if (!anyConfigured) {
            lastError = "Configure the Native API password or File Bridge token before starting PocketLink."
            stopForegroundCompat()
            stopSelf()
            return
        }

        val failures = buildList {
            if (apiConfigured && !apiRunning) add("Native API: unavailable")
            if (bridgeConfigured && !bridgeRunning) add("File Bridge: unavailable")
        }
        lastError = failures.takeIf { it.isNotEmpty() }?.joinToString("; ")
        NativeDiagnostics.record(
            level = if (failures.isEmpty()) "INFO" else "WARN",
            category = "lifecycle",
            component = "bridge_service",
            message = if (failures.isEmpty()) "Native Host listeners started" else "Host is partially available",
            fields = mapOf(
                "api_running" to apiRunning,
                "bridge_running" to bridgeRunning,
                "api_retry_attempt" to apiRetryAttempt,
                "bridge_retry_attempt" to bridgeRetryAttempt
            )
        )

        scanHandler.removeCallbacks(startupRetry)
        if (retryDelay != null) {
            scanHandler.postDelayed(startupRetry, retryDelay)
        } else if (!isRunning) {
            NativeDiagnostics.record(
                level = "ERROR", category = "lifecycle",
                component = "bridge_service",
                message = "All configured Host listeners exhausted startup retries"
            )
            stopForegroundCompat()
            stopSelf()
            return
        }
        scanHandler.removeCallbacks(listenerMonitor)
        scanHandler.postDelayed(listenerMonitor, listenerMonitorIntervalMs())
    }

    private fun recordListenerFailure(component: String, error: Exception, attempt: Int) {
        NativeDiagnostics.record(
            level = "ERROR", category = "service",
            component = component,
            message = "Listener startup failed; other Host listeners remain active",
            error = error,
            fields = mapOf("retry_attempt" to attempt)
        )
    }

    private fun stopApiServer() {
        scanHandler.removeCallbacks(scanCheck)
        cloudflareTunnel?.stop()
        cloudflareTunnel = null
        apiServer?.let { server ->
            runCatching { server.closeDlnaServer() }
            runCatching { server.closeWebDavServer() }
            runCatching { server.closeMediaTranscodeManager() }
            runCatching { server.stop() }
            runCatching { server.closeServerDownloads() }
            runCatching { server.closeHostingRegistry() }
            runCatching { server.closeMediaIndex() }
            if (activeApiServer === server) activeApiServer = null
        }
        apiServer = null
        apiRunning = false
        if (storageReceiverRegistered) {
            runCatching { unregisterReceiver(storageReceiver) }
            storageReceiverRegistered = false
        }
    }

    private fun stopBridgeServer() {
        runCatching { bridgeServer?.stop() }
        bridgeServer = null
        bridgeRunning = false
    }

    // Android may recreate this service with a null intent after reclaiming
    // the process. onCreate() rehydrates both listeners from persisted credentials.
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        NativeDiagnostics.record(
            level = "INFO",
            category = "lifecycle",
            component = "bridge_service",
            message = "Native host service stopping"
        )
        stopping = true
        scanHandler.removeCallbacks(startupRetry)
        scanHandler.removeCallbacks(listenerMonitor)
        stopServers()
        super.onDestroy()
    }

    private fun stopServers() {
        stopApiServer()
        stopBridgeServer()
        isRunning = false
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun batterySaverEnabled(): Boolean =
        getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
            .getBoolean("flutter.settings_battery_saver_enabled", false)

    private fun listenerMonitorIntervalMs(): Long =
        if (batterySaverEnabled()) BATTERY_SAVER_LISTENER_MONITOR_INTERVAL_MS
        else LISTENER_MONITOR_INTERVAL_MS

    private fun scanCheckIntervalMs(): Long =
        if (batterySaverEnabled()) BATTERY_SAVER_SCAN_CHECK_INTERVAL_MS
        else SCAN_CHECK_INTERVAL_MS

    companion object {
        @Volatile var isRunning: Boolean = false
        @Volatile var apiRunning: Boolean = false
        @Volatile var bridgeRunning: Boolean = false
        @Volatile var lastError: String? = null
        @Volatile private var activeApiServer: NativeApiServer? = null
        private const val SCAN_CHECK_INTERVAL_MS = 60_000L
        private const val LISTENER_MONITOR_INTERVAL_MS = 15_000L
        private const val BATTERY_SAVER_SCAN_CHECK_INTERVAL_MS = 300_000L
        private const val BATTERY_SAVER_LISTENER_MONITOR_INTERVAL_MS = 60_000L
        private val STORAGE_ACTIONS = setOf(
            Intent.ACTION_MEDIA_MOUNTED,
            Intent.ACTION_MEDIA_UNMOUNTED,
            Intent.ACTION_MEDIA_EJECT,
            Intent.ACTION_MEDIA_REMOVED
        )

        fun transcodingStatus(context: Context): Map<String, Any?> {
            val enabled = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
                .getBoolean(NativeApiServer.TRANSCODING_ENABLED_KEY, false)
            return mapOf(
                "enabled" to enabled,
                "profile" to "h264_aac_mp4",
                "maxInputBytes" to MediaTranscodePolicy.MAX_INPUT_BYTES,
                "maxOutputBytes" to MediaTranscodePolicy.MAX_OUTPUT_BYTES,
                "minFreeSpaceBytes" to MediaTranscodePolicy.MIN_FREE_SPACE_BYTES,
                "maxConcurrentJobs" to 1
            )
        }

        fun setTranscodingEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            check(context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE).edit()
                .putBoolean(NativeApiServer.TRANSCODING_ENABLED_KEY, enabled).commit()) {
                "Could not save transcoding setting."
            }
            return transcodingStatus(context)
        }


        fun webDavServerStatus(context: Context): Map<String, Any?> {
            val server = activeApiServer
            if (server != null) return server.webDavServerStatus()
            val preferences = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
            val enabled = preferences.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false)
            val writeEnabled = preferences.getBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, false)
            return mapOf(
                "enabled" to enabled,
                "running" to false,
                "port" to NativeApiServer.WEBDAV_PORT,
                "path" to NativeWebDavRoutes.DAV_ROOT,
                "mode" to if (writeEnabled) "read_write" else "read_only",
                "read_enabled" to preferences.getBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, true),
                "write_enabled" to writeEnabled,
                "access" to "localhost_or_tailscale"
            )
        }

        fun setWebDavReadEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            val server = activeApiServer
            if (server != null) return server.setWebDavReadEnabled(enabled)
            val preferences = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
            check(preferences.edit().putBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, enabled).commit()) {
                "Could not save WebDAV read permission."
            }
            return webDavServerStatus(context)
        }

        fun setWebDavWriteEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            val server = activeApiServer
            if (server != null) return server.setWebDavWriteEnabled(enabled)
            val preferences = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
            check(preferences.edit().putBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, enabled).commit()) {
                "Could not save WebDAV write permission."
            }
            return webDavServerStatus(context)
        }

        fun setWebDavServerEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            val server = activeApiServer
            if (server != null) return server.setWebDavEnabled(enabled)
            val preferences = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
            check(preferences.edit().putBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, enabled).commit()) {
                "Could not save WebDAV settings."
            }
            return webDavServerStatus(context)
        }

        fun dlnaServerStatus(context: Context): Map<String, Any?> {
            val enabled = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
                .getBoolean(NativeApiServer.DLNA_ENABLED_KEY, false)
            return mapOf(
                "enabled" to enabled,
                "running" to (activeApiServer?.isDlnaServerRunning() == true),
                "port" to DlnaHttpServer.DEFAULT_PORT,
                "discoveryPort" to 1900,
                "access" to "localhost_or_tailscale"
            )
        }

        fun setDlnaServerEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            val preferences = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
            val previous = preferences.getBoolean(NativeApiServer.DLNA_ENABLED_KEY, false)
            check(preferences.edit().putBoolean(NativeApiServer.DLNA_ENABLED_KEY, enabled).commit()) {
                "Could not save DLNA server state."
            }
            try {
                activeApiServer?.syncDlnaServer()
            } catch (error: Exception) {
                preferences.edit().putBoolean(NativeApiServer.DLNA_ENABLED_KEY, previous).commit()
                throw error
            }
            return dlnaServerStatus(context)
        }

        fun isMcpAvailable(): Boolean = activeApiServer != null

        fun revokeMcpClient(context: Context, clientId: String): Boolean {
            val revoked = activeApiServer?.revokeMcpClient(clientId)
                ?: McpClientIdentityStore(context).revoke(clientId)
            if (revoked && McpClientIdentityStore(context).listClients().isEmpty()) {
                check(context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE).edit()
                    .putBoolean(NativeApiServer.MCP_ENABLED_KEY, false).commit()) {
                    "Could not disable MCP after the last client was revoked."
                }
            }
            return revoked
        }

        fun mcpServerStatus(context: Context): Map<String, Any?> {
            val clients = McpClientIdentityStore(context).listClients()
            val enabled = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
                .getBoolean(NativeApiServer.MCP_ENABLED_KEY, false) && clients.isNotEmpty()
            return mapOf(
                "enabled" to enabled,
                "pairedClientCount" to clients.size,
                "endpointPath" to "/mcp",
                "port" to NativeApiServer.PORT,
                "tailscaleAddresses" to NetworkAccessPolicy.tailscaleAddresses(),
                "transport" to "Streamable HTTP",
                "protocolVersions" to listOf("2025-03-26", "2025-06-18")
            )
        }

        fun setMcpServerEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            if (enabled && McpClientIdentityStore(context).listClients().isEmpty()) {
                throw IllegalStateException("Pair at least one MCP client before enabling the server.")
            }
            check(context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE).edit()
                .putBoolean(NativeApiServer.MCP_ENABLED_KEY, enabled).commit()) {
                "Could not save MCP server state."
            }
            return mcpServerStatus(context)
        }

        fun mcpPendingApprovals(): List<Map<String, Any?>> =
            activeApiServer?.mcpPendingApprovals() ?: emptyList()

        fun approveMcpApproval(requestId: String): Boolean =
            activeApiServer?.approveMcpApproval(requestId) ?: false

        fun rejectMcpApproval(requestId: String): Boolean =
            activeApiServer?.rejectMcpApproval(requestId) ?: false

        fun mcpRequest(request: String): String? {
            val server = activeApiServer ?: return null
            val payload = try {
                org.json.JSONObject(request)
            } catch (_: Exception) {
                return org.json.JSONObject()
                    .put("jsonrpc", "2.0")
                    .put("id", org.json.JSONObject.NULL)
                    .put("error", org.json.JSONObject().put("code", -32700).put("message", "Parse error"))
                    .toString()
            }
            return server.handleMcpRequest(payload)?.toString()
        }

        fun mediaIndexStatus(): String? = activeApiServer?.mediaIndexStatus()

        fun mediaIndexSettings(): String? = activeApiServer?.mediaIndexSettings()

        fun mediaIndexSources(): String? = activeApiServer?.mediaIndexSources()
        fun mediaIndexMedia(category: String, query: String, limit: Int, offset: Int): String? =
            activeApiServer?.mediaIndexMedia(category, query, limit, offset)


        fun configureMediaIndexSource(
            volume: String,
            enabled: Boolean?,
            excludedPath: String?,
            excluded: Boolean?
        ): String? = activeApiServer?.configureMediaIndexSource(
            volume, enabled, excludedPath, excluded
        )

        fun updateMediaIndexSettings(
            enabled: Boolean,
            intervalMinutes: Int,
            scanOnStartup: Boolean,
            scanOnStorageChange: Boolean
        ): String? = activeApiServer?.updateMediaIndexSettings(
            enabled, intervalMinutes, scanOnStartup, scanOnStorageChange
        )

        fun refreshMediaIndex(): String? = activeApiServer?.refreshMediaIndex()

        fun retryMediaIndex(): String? = activeApiServer?.retryMediaIndex()
        
        fun serverDownloadJobs(): String? = activeApiServer?.serverDownloadJobs()

        fun enqueueAiModelDownload(url: String, filename: String): Map<String, Any?>? {
            val job = activeApiServer?.enqueueAiModelDownload(url, filename) ?: return null
            return mapOf(
                "id" to job.optString("id"),
                "file_name" to job.optString("file_name"),
                "status" to job.optString("status")
            )
        }
    }
}
