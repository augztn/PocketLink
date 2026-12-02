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

class BridgeService : Service() {
    private var bridgeServer: SafHttpServer? = null
    private var apiServer: NativeApiServer? = null
    private var cloudflareTunnel: CloudflareEdgeTunnel? = null
    private var mcpTunnelRuntime: McpTunnelRuntime? = null
    private var storageReceiverRegistered = false
    private var startupRetryAttempt = 0
    private val scanHandler = Handler(Looper.getMainLooper())
    private val startupRetry = Runnable { startHostComponents() }
    private val scanCheck = object : Runnable {
        override fun run() {
            apiServer?.runScheduledMediaScanCheck()
            scanHandler.postDelayed(this, SCAN_CHECK_INTERVAL_MS)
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
    private fun startHostComponents() {
        var configuredServer = false
        try {
            val prefs = getSharedPreferences("ssd-bridge", MODE_PRIVATE)
            val token = prefs.getString("token", null).orEmpty()
            if (token.isNotBlank()) {
                configuredServer = true
                bridgeServer = SafHttpServer(this, token).also { it.start() }
                bridgeRunning = true
                NativeDiagnostics.record(
                    level = "INFO",
                    category = "service",
                    component = "saf_http_server",
                    message = "SAF bridge server started"
                )
            }

            val credentials = ServerCredentials(this)
            if (credentials.isConfigured()) {
                configuredServer = true
                apiServer = NativeApiServer(this, credentials).also {
                    it.start()
                    activeApiServer = it
                    it.ensureMediaIndexStarted()
                    it.ensureServerDownloadsStarted()
                    NativeDiagnostics.record(
                        level = "INFO",
                        category = "service",
                        component = "native_api_server",
                        message = "Native API server started",
                        fields = mapOf("port" to NativeApiServer.PORT)
                    )
                }
                apiRunning = true
                mcpTunnelRuntime = McpTunnelRuntime(this, checkNotNull(apiServer)).also {
                    activeMcpTunnelRuntime = it
                    it.restoreIfEnabled()
                }
                cloudflareTunnel = CloudflareEdgeTunnel.getInstance(this)
                cloudflareTunnel?.startIfConfigured()?.onFailure { failure ->
                    NativeDiagnostics.record(
                        level = "WARN",
                        category = "network",
                        component = "cloudflare_tunnel",
                        message = "Cloudflare auto-start could not begin",
                        error = failure
                    )
                }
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
                scanHandler.postDelayed(scanCheck, SCAN_CHECK_INTERVAL_MS)
            }

            check(bridgeRunning || apiRunning) {
                "Set a native server password or configure USB storage before starting PocketLink."
            }
            startupRetryAttempt = 0
            lastError = null
            isRunning = true
            NativeDiagnostics.record(
                level = "INFO",
                category = "lifecycle",
                component = "bridge_service",
                message = "Native host service started",
                fields = mapOf(
                    "api_running" to apiRunning,
                    "bridge_running" to bridgeRunning
                )
            )
        } catch (error: Exception) {
            NativeDiagnostics.record(
                level = "ERROR",
                category = "service",
                component = "bridge_service",
                message = "Native host service startup failed",
                error = error
            )
            stopServers()
            lastError = error.message ?: "Could not start the PocketLink service."

            val nextAttempt = startupRetryAttempt + 1
            val delayMs = if (configuredServer) {
                HostStartupRetryPolicy.delayForRetry(nextAttempt)
            } else {
                null
            }
            if (delayMs != null) {
                startupRetryAttempt = nextAttempt
                NativeDiagnostics.record(
                    level = "WARN",
                    category = "lifecycle",
                    component = "bridge_service",
                    message = "Scheduling host startup recovery",
                    fields = mapOf(
                        "retry_attempt" to nextAttempt,
                        "retry_limit" to HostStartupRetryPolicy.MAX_RETRIES,
                        "retry_delay_ms" to delayMs
                    )
                )
                scanHandler.postDelayed(startupRetry, delayMs)
            } else {
                NativeDiagnostics.record(
                    level = "ERROR",
                    category = "lifecycle",
                    component = "bridge_service",
                    message = "Host startup recovery exhausted or configuration missing",
                    fields = mapOf("retry_attempts" to startupRetryAttempt)
                )
                stopForegroundCompat()
                stopSelf()
            }
        }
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
        scanHandler.removeCallbacks(startupRetry)
        stopServers()
        super.onDestroy()
    }

    private fun stopServers() {
        scanHandler.removeCallbacks(scanCheck)
        mcpTunnelRuntime?.stop()
        mcpTunnelRuntime?.let { if (activeMcpTunnelRuntime === it) activeMcpTunnelRuntime = null }
        mcpTunnelRuntime = null
        if (storageReceiverRegistered) {
            runCatching { unregisterReceiver(storageReceiver) }
            storageReceiverRegistered = false
        }
        cloudflareTunnel?.stop()
        cloudflareTunnel = null
        try { apiServer?.stop() } catch (_: Exception) { }
        try { apiServer?.closeServerDownloads() } catch (_: Exception) { }
        try { apiServer?.closeMediaIndex() } catch (_: Exception) { }
        try { bridgeServer?.stop() } catch (_: Exception) { }
        apiServer?.let { if (activeApiServer === it) activeApiServer = null }
        apiServer = null
        bridgeServer = null
        apiRunning = false
        bridgeRunning = false
        isRunning = false
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        @Volatile var isRunning: Boolean = false
        @Volatile var apiRunning: Boolean = false
        @Volatile var bridgeRunning: Boolean = false
        @Volatile var lastError: String? = null
        @Volatile private var activeApiServer: NativeApiServer? = null
        @Volatile private var activeMcpTunnelRuntime: McpTunnelRuntime? = null
        private const val SCAN_CHECK_INTERVAL_MS = 60_000L
        private val STORAGE_ACTIONS = setOf(
            Intent.ACTION_MEDIA_MOUNTED,
            Intent.ACTION_MEDIA_UNMOUNTED,
            Intent.ACTION_MEDIA_EJECT,
            Intent.ACTION_MEDIA_REMOVED
        )

        fun isMcpAvailable(): Boolean = activeApiServer != null

        fun revokeMcpClient(context: Context, clientId: String): Boolean =
            activeApiServer?.revokeMcpClient(clientId) ?: McpClientIdentityStore(context).revoke(clientId)

        fun mcpTunnelStatus(context: Context): Map<String, Any?> =
            activeMcpTunnelRuntime?.statusSnapshot() ?: mapOf(
                "configured" to runCatching { McpTunnelCredentialStore(context).load() != null }.getOrDefault(false),
                "enabled" to context.getSharedPreferences("pocketlink_mcp_tunnel", Context.MODE_PRIVATE)
                    .getBoolean("enabled", false),
                "state" to "host_stopped",
                "lastError" to null,
                "lastCallAtMillis" to 0L,
                "requestsHandled" to 0L,
                "failures" to 0L
            )

        fun configureMcpTunnel(tunnelId: String, apiKey: String): Map<String, Any?> =
            (activeMcpTunnelRuntime ?: throw IllegalStateException("Start PocketLink Host before configuring the Secure MCP Tunnel."))
                .configure(tunnelId, apiKey)

        fun setMcpTunnelEnabled(context: Context, enabled: Boolean): Map<String, Any?> {
            activeMcpTunnelRuntime?.let { return it.setEnabled(enabled) }
            val preferences = context.getSharedPreferences("pocketlink_mcp_tunnel", Context.MODE_PRIVATE)
            if (enabled && runCatching { McpTunnelCredentialStore(context).load() == null }.getOrDefault(true)) {
                throw IllegalStateException("Configure a Secure MCP Tunnel before enabling it.")
            }
            check(preferences.edit().putBoolean("enabled", enabled).commit()) {
                "Could not save Secure MCP Tunnel state."
            }
            return mcpTunnelStatus(context)
        }

        fun clearMcpTunnel(context: Context): Map<String, Any?> {
            activeMcpTunnelRuntime?.let { return it.clear() }
            context.getSharedPreferences("pocketlink_mcp_tunnel", Context.MODE_PRIVATE)
                .edit().putBoolean("enabled", false).commit()
            McpTunnelCredentialStore(context).clear()
            return mcpTunnelStatus(context)
        }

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

        fun refreshMediaIndex(): String? = activeApiServer?.refreshMediaIndex()
        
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
