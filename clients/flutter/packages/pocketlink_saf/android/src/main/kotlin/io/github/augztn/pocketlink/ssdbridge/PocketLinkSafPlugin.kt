package io.github.augztn.pocketlink.ssdbridge

import android.app.Activity
import android.Manifest
import android.content.pm.PackageManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Environment
import android.os.storage.StorageManager
import android.os.storage.StorageVolume
import android.provider.Settings
import android.provider.DocumentsContract
import androidx.mediarouter.media.MediaRouter
import androidx.mediarouter.media.MediaRouteSelector
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastStateListener
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import androidx.core.content.ContextCompat
import androidx.core.app.ActivityCompat
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

class PocketLinkSafPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener,
    PluginRegistry.RequestPermissionsResultListener {
    private lateinit var channel: MethodChannel
    private lateinit var mediaChannel: MethodChannel
    private lateinit var context: Context
    private var activity: Activity? = null
    private var binding: ActivityPluginBinding? = null
    private var pendingVolumeId: String? = null
    private var pendingAiOperation: String? = null
    private var pendingAiFileName: String? = null
    private var pendingAiResult: MethodChannel.Result? = null
    private var pendingDiagnosticSaveResult: MethodChannel.Result? = null
    private var pendingDiagnosticSaveContent: String? = null
    private var pendingDiagnosticSaveFilename: String? = null
    private var originalVideoBrightness: Float? = null
    private var audioOutputMonitor: UsbAudioOutputMonitor? = null
    private var castRouter: MediaRouter? = null
    private var castSelector: MediaRouteSelector? = null
    private var castCallback: MediaRouter.Callback? = null
    private var castContext: CastContext? = null
    private var castStateListener: CastStateListener? = null
    private var pendingCastDiscoveryResult: MethodChannel.Result? = null
    @Volatile private var pacSession: PacPlaybackSession? = null
    @Volatile private var pacSessionId: Long = 0L
    @Volatile private var pacCommandExecutor: ExecutorService? = null
    private var volumeReceiverRegistered = false
    private var storageMediaReceiverRegistered = false
    private val audioManager by lazy {
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    }
    private val volumeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != "android.media.VOLUME_CHANGED_ACTION") return
            val stream = intent.getIntExtra(
                "android.media.EXTRA_VOLUME_STREAM_TYPE",
                AudioManager.STREAM_MUSIC
            )
            if (stream == AudioManager.STREAM_MUSIC) publishSystemMediaVolume()
        }
    }
    private val storageMediaReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_MEDIA_MOUNTED,
                Intent.ACTION_MEDIA_UNMOUNTED,
                Intent.ACTION_MEDIA_EJECT,
                Intent.ACTION_MEDIA_REMOVED,
                Intent.ACTION_MEDIA_BAD_REMOVAL -> channel.invokeMethod("storageChanged", status())
            }
        }
    }
    private val prefs by lazy { context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE) }
    private var storageManager: StorageManager? = null
    private val volumeCallback by lazy {
        object : StorageManager.StorageVolumeCallback() {
            override fun onStateChanged(volume: StorageVolume) {
                channel.invokeMethod("storageChanged", status())
            }
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        pacCommandExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "PAC-Control").apply { isDaemon = true }
        }
        NativeDiagnostics.initialize(context)
        NativeDiagnostics.record(
            level = "INFO",
            category = "lifecycle",
            component = "saf_plugin",
            message = "Native plugin attached to Flutter engine"
        )
        channel = MethodChannel(binding.binaryMessenger, "pocketlink/saf")
        mediaChannel = MethodChannel(binding.binaryMessenger, "pocketlink/media")
        audioOutputMonitor = UsbAudioOutputMonitor(context) {
            mediaChannel.invokeMethod("audioOutputChanged", audioOutputSnapshot())
        }.also { it.start() }
        channel.setMethodCallHandler(this)
        mediaChannel.setMethodCallHandler(this)
        try {
            ContextCompat.registerReceiver(
                context,
                volumeReceiver,
                IntentFilter("android.media.VOLUME_CHANGED_ACTION"),
                // Android's protected volume-change broadcast can originate from
                // privileged system components that are not considered the app.
                ContextCompat.RECEIVER_EXPORTED
            )
            volumeReceiverRegistered = true
        } catch (_: RuntimeException) {
            volumeReceiverRegistered = false
        }
        // StorageVolumeCallback is available from API 30. Dynamic media
        // broadcasts complement it for mount/eject refreshes without requesting
        // additional storage permissions. PocketLink's host minSdk is API 30.
        try {
            val storageFilter = IntentFilter().apply {
                addAction(Intent.ACTION_MEDIA_MOUNTED)
                addAction(Intent.ACTION_MEDIA_UNMOUNTED)
                addAction(Intent.ACTION_MEDIA_EJECT)
                addAction(Intent.ACTION_MEDIA_REMOVED)
                addAction(Intent.ACTION_MEDIA_BAD_REMOVAL)
                addDataScheme("file")
            }
            ContextCompat.registerReceiver(
                context,
                storageMediaReceiver,
                storageFilter,
                ContextCompat.RECEIVER_EXPORTED
            )
            storageMediaReceiverRegistered = true
        } catch (_: RuntimeException) {
            storageMediaReceiverRegistered = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            storageManager = context.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            try {
                storageManager?.registerStorageVolumeCallback(context.mainExecutor, volumeCallback)
            } catch (_: RuntimeException) {
                storageManager = null
            }
        }
        MediaPlaybackBridge.commandHandler = { action, position ->
            mediaChannel.invokeMethod("mediaCommand", mapOf("action" to action, "position" to position))
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "setLauncherIcon" -> setLauncherIcon(call, result)
            "mcpRequest" -> {
                val request = call.argument<String>("request")
                if (request.isNullOrBlank() || request.length > 256 * 1024) {
                    result.error("INVALID_MCP_REQUEST", "A non-empty MCP JSON-RPC request under 256 KiB is required.", null)
                } else {
                    if (!BridgeService.isMcpAvailable()) {
                        result.error("HOST_UNAVAILABLE", "Start the PocketLink Host service before using its MCP gateway.", null)
                    } else {
                        result.success(BridgeService.mcpRequest(request))
                    }
                }
            }


            "discoverMoods" -> {
                DiscoverBridge.moodAndGenres(
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverMoodBrowse" -> {
                DiscoverBridge.browseMood(
                    call.argument<String>("browseId").orEmpty(),
                    call.argument<String>("params"),
                    call.argument<Number>("limit")?.toInt() ?: 30,
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverSearch" -> {
                DiscoverBridge.search(
                    call.argument<String>("query").orEmpty(),
                    call.argument<Number>("limit")?.toInt() ?: 30,
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverHomeFeed" -> {
                DiscoverBridge.homeFeed(
                    call.argument<Number>("limit")?.toInt() ?: 30,
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverHomeMore" -> {
                DiscoverBridge.moreHome(
                    call.argument<String>("continuation").orEmpty(),
                    call.argument<Number>("limit")?.toInt() ?: 30,
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverHome" -> {
                DiscoverBridge.home(
                    call.argument<Number>("limit")?.toInt() ?: 30,
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverRadio" -> {
                DiscoverBridge.radio(
                    call.argument<String>("videoId").orEmpty(),
                    call.argument<Number>("limit")?.toInt() ?: 25,
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverResolve" -> {
                DiscoverBridge.resolve(
                    call.argument<String>("videoId").orEmpty(),
                    call.argument<String>("quality") ?: "best_available",
                    call.argument<String>("resolverProfile") ?: "automatic",
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverLyrics" -> {
                DiscoverBridge.lyrics(
                    call.argument<String>("videoId").orEmpty(),
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "discoverCaptions" -> {
                DiscoverBridge.captions(
                    call.argument<String>("videoId").orEmpty(),
                    call.argument<String>("region") ?: "IN",
                    result
                )
            }
            "getVideoBrightness" -> {
                val current = activity
                if (current == null) {
                    result.error("ACTIVITY_UNAVAILABLE", "Video brightness is unavailable.", null)
                    return
                }
                val windowBrightness = current.window.attributes.screenBrightness
                val brightness = if (windowBrightness >= 0f) {
                    windowBrightness
                } else {
                    Settings.System.getInt(
                        context.contentResolver,
                        Settings.System.SCREEN_BRIGHTNESS,
                        128
                    ) / 255f
                }
                result.success(brightness.coerceIn(0.01f, 1f).toDouble())
            }
            "setVideoBrightness" -> {
                val current = activity
                val value = call.argument<Number>("brightness")?.toFloat()
                if (current == null || value == null || !value.isFinite()) {
                    result.error("INVALID_BRIGHTNESS", "A valid video brightness value is required.", null)
                    return
                }
                if (originalVideoBrightness == null) {
                    originalVideoBrightness = current.window.attributes.screenBrightness
                }
                val attributes = current.window.attributes
                attributes.screenBrightness = value.coerceIn(0.01f, 1f)
                current.window.attributes = attributes
                result.success(true)
            }
            "restoreVideoBrightness" -> {
                val current = activity
                val original = originalVideoBrightness
                if (current != null && original != null) {
                    val attributes = current.window.attributes
                    attributes.screenBrightness = original
                    current.window.attributes = attributes
                }
                originalVideoBrightness = null
                result.success(true)
            }
            "pacStart" -> handlePacStart(call, result)
            "pacSetReplayGain" -> {
                val enabled = call.argument<Boolean>("enabled")
                if (enabled == null) {
                    result.error("PAC_REPLAYGAIN_INVALID", "A ReplayGain enabled flag is required.", null)
                    return
                }
                dispatchPacCommand(result, "PAC_REPLAYGAIN_FAILED", "PAC could not apply ReplayGain.") {
                    checkNotNull(pacSession) { "PAC playback is not active." }
                        .setReplayGainEnabled(enabled)
                    true
                }
            }
            "pacSetDspPreset" -> {
                val preset = call.argument<Number>("preset")?.toInt()
                if (preset == null || preset !in 0..3) {
                    result.error("INVALID_PAC_DSP_PRESET", "PAC DSP preset must be between 0 and 3.", null)
                    return
                }
                dispatchPacCommand(result, "PAC_DSP_FAILED", "PAC could not apply DSP settings.") {
                    checkNotNull(pacSession) { "PAC playback is not active." }.setDspPreset(preset)
                    true
                }
            }
            "pacSetDspSettings" -> {
                val values = call.argument<List<Number>>("settings")?.map { it.toDouble() }
                if (values == null || values.size != 21 || values.any { !it.isFinite() }) {
                    result.error("PAC_DSP_INVALID", "PAC DSP requires 21 finite settings.", null)
                    return
                }
                dispatchPacCommand(result, "PAC_DSP_FAILED", "PAC could not apply custom DSP settings.") {
                    checkNotNull(pacSession) { "PAC playback is not active." }.setDspSettings(values)
                    true
                }
            }
            "pacPause" -> dispatchPacCommand(result, "PAC_PAUSE_FAILED", "PAC could not pause.") {
                pacSession?.pause()
                true
            }
            "pacResume" -> dispatchPacCommand(result, "PAC_RESUME_FAILED", "PAC could not resume.") {
                pacSession?.resume()
                true
            }
            "pacSeek" -> {
                val positionMs = call.argument<Number>("positionMs")?.toLong()
                if (positionMs == null || positionMs < 0L) {
                    result.error("INVALID_PAC_SEEK", "A non-negative PAC seek position is required.", null)
                    return
                }
                dispatchPacCommand(result, "PAC_SEEK_FAILED", "PAC could not seek.") {
                    checkNotNull(pacSession) { "PAC playback is not active." }
                        .seekToMilliseconds(positionMs)
                    true
                }
            }
            "pacStop" -> dispatchPacCommand(result, "PAC_STOP_FAILED", "PAC could not stop.") {
                stopPacSession()
                true
            }
            "mediaStart", "mediaUpdate" -> {
                val intent = Intent(context, MediaPlaybackService::class.java).apply {
                    action = MediaPlaybackService.ACTION_UPDATE
                    putExtra(MediaPlaybackService.EXTRA_TITLE, call.argument<String>("title") ?: "PocketLink")
                    putExtra(MediaPlaybackService.EXTRA_ARTIST, call.argument<String>("artist") ?: "Personal music library")
                    putExtra(MediaPlaybackService.EXTRA_PLAYING, call.argument<Boolean>("playing") ?: false)
                    putExtra(MediaPlaybackService.EXTRA_POSITION, call.argument<Number>("positionMs")?.toLong() ?: 0L)
                    putExtra(MediaPlaybackService.EXTRA_DURATION, call.argument<Number>("durationMs")?.toLong() ?: 0L)
                }
                try {
                    if (call.method == "mediaStart") {
                        ContextCompat.startForegroundService(context, intent)
                    } else {
                        context.startService(intent)
                    }
                    result.success(true)
                } catch (error: Exception) {
                    result.error("MEDIA_SERVICE_START_FAILED", error.message ?: "Could not start media controls.", null)
                }
            }
            "mediaStop" -> {
                context.stopService(Intent(context, MediaPlaybackService::class.java))
                result.success(true)
            }
            "getAudioOutputStatus" -> result.success(audioOutputSnapshot())
            "startCastDiscovery" -> startCastDiscovery(result)
            "getCastDevices" -> result.success(castDevices())
            "selectCastDevice" -> selectCastDevice(call.argument<String>("id"), result)
            "stopCastDiscovery" -> {
                stopCastDiscovery()
                result.success(true)
            }
            "openSystemMediaOutputPicker" -> {
                val current = activity
                if (current == null) {
                    result.error("NO_ACTIVITY", "The Android media output picker is unavailable without an active screen.", null)
                    return
                }
                try {
                    current.startActivity(
                        Intent("com.android.systemui.action.LAUNCH_SYSTEM_MEDIA_OUTPUT_DIALOG")
                    )
                    result.success(true)
                } catch (failure: Exception) {
                    result.error(
                        "MEDIA_OUTPUT_PICKER_UNAVAILABLE",
                        failure.message ?: "This Android build does not expose the media output switcher.",
                        null
                    )
                }
            }
            "getPacOutputStatus" -> {
                val session = pacSession
                result.success(
                    session?.let {
                        mapOf(
                            "outputDeviceName" to it.routedDeviceName,
                            "outputDeviceType" to it.routedDeviceType,
                            "outputSampleRateHz" to it.outputSampleRateHz,
                            "outputChannelCount" to it.outputChannelCount,
                            "outputEncodingCode" to it.outputEncodingCode,
                            "isDopCarrier" to it.isDopCarrier
                        )
                    }
                )
            }
            "setAudioBitPerfectPreference" -> {
                val deviceId = call.argument<Number>("deviceId")?.toInt()
                val sampleRateHz = call.argument<Number>("sampleRateHz")?.toInt()
                val channelCount = call.argument<Number>("channelCount")?.toInt()
                val encoding = call.argument<String>("encoding")
                if (deviceId == null || sampleRateHz == null || sampleRateHz <= 0 ||
                    channelCount == null || channelCount <= 0 || encoding.isNullOrBlank()) {
                    result.error("INVALID_AUDIO_PROFILE", "A valid USB device and PCM profile are required.", null)
                    return
                }
                result.success(audioOutputMonitor?.setBitPerfectPreference(
                    deviceId, sampleRateHz, encoding, channelCount
                ) ?: mapOf("success" to false, "reason" to "Audio output monitor is unavailable."))
            }
            "clearAudioBitPerfectPreference" -> {
                val deviceId = call.argument<Number>("deviceId")?.toInt()
                if (deviceId == null) {
                    result.error("INVALID_AUDIO_DEVICE", "A USB audio device is required.", null)
                    return
                }
                result.success(audioOutputMonitor?.clearBitPerfectPreference(deviceId)
                    ?: mapOf("success" to false, "reason" to "Audio output monitor is unavailable."))
            }
            "getSystemMediaVolume" -> result.success(systemMediaVolume())
            "setSystemMediaVolume" -> {
                val requested = call.argument<Number>("volume")?.toDouble()
                if (requested == null || !requested.isFinite()) {
                    result.error("INVALID_VOLUME", "A finite media volume is required.", null)
                    return
                }
                val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                val target = (requested.coerceIn(0.0, 100.0) * max / 100.0).toInt()
                audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                result.success(systemMediaVolume())
            }
            "aiModelsList" -> {
                try {
                    requireAiModelStorageAccess()
                    val store = HostAiModelStore(Environment.getExternalStorageDirectory())
                    result.success(store.list().toString())
                } catch (error: Exception) {
                    result.error("AI_MODELS_LIST_FAILED", error.message ?: "Could not list local AI models.", null)
                }
            }
            "aiRuntimeStatus" -> {
                try {
                    result.success(HostAiRuntimeManager.snapshot(context))
                } catch (error: Exception) {
                    result.error("AI_RUNTIME_STATUS_FAILED", error.message ?: "Could not read AI runtime status.", null)
                }
            }
            "aiRuntimeSettings" -> {
                val settings = context.getSharedPreferences("host-ai-runtime", Context.MODE_PRIVATE)
                val storedContextSize = settings.getInt("context_size", 1024)
                val contextSize = listOf(512, 1024, 2048, 4096)
                    .filter { it <= storedContextSize }
                    .maxOrNull() ?: 512
                if (contextSize != storedContextSize) {
                    settings.edit().putInt("context_size", contextSize).apply()
                }
                val maxThreads = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
                result.success(mapOf(
                    "contextSize" to contextSize,
                    "threads" to settings.getInt("threads", 2).coerceIn(1, maxThreads),
                    "maxThreads" to maxThreads
                ))
            }
            "aiRuntimeSaveSettings" -> {
                val contextSize = call.argument<Number>("contextSize")?.toInt()
                val threads = call.argument<Number>("threads")?.toInt()
                val maxThreads = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
                if (contextSize == null || contextSize !in listOf(512, 1024, 2048, 4096) ||
                    threads == null || threads !in 1..maxThreads) {
                    result.error("INVALID_AI_RUNTIME_SETTINGS", "Choose a supported context length and a CPU thread count within this device's available processors.", null)
                } else {
                    val saved = context.getSharedPreferences("host-ai-runtime", Context.MODE_PRIVATE).edit()
                        .putInt("context_size", contextSize)
                        .putInt("threads", threads)
                        .commit()
                    if (!saved) {
                        result.error("AI_RUNTIME_SETTINGS_SAVE_FAILED", "Could not persist Local AI runtime settings.", null)
                    } else {
                        result.success(mapOf("contextSize" to contextSize, "threads" to threads, "maxThreads" to maxThreads))
                    }
                }
            }
            "aiRuntimeLoad" -> {
                val filename = call.argument<String>("filename").orEmpty()
                val settings = context.getSharedPreferences("host-ai-runtime", Context.MODE_PRIVATE)
                val maxThreads = Runtime.getRuntime().availableProcessors().coerceIn(1, 8)
                val contextSize = call.argument<Number>("contextSize")?.toInt() ?: settings.getInt("context_size", 1024)
                val threads = call.argument<Number>("threads")?.toInt() ?: settings.getInt("threads", 2).coerceIn(1, maxThreads)
                if (filename.isBlank()) {
                    result.error("AI_MODEL_REQUIRED", "Select a GGUF model before loading.", null)
                    return
                }
                if (contextSize !in listOf(512, 1024, 2048, 4096) || threads !in 1..maxThreads) {
                    result.error("INVALID_AI_RUNTIME_SETTINGS", "Choose a supported context length and a CPU thread count within this device's available processors.", null)
                    return
                }
                HostAiRuntimeManager.load(context, filename, contextSize, threads) { value, error ->
                    if (error != null) {
                        result.error("AI_RUNTIME_LOAD_FAILED", error.message ?: "Could not load the GGUF model.", null)
                    } else {
                        result.success(value)
                    }
                }
            }
            "aiRuntimeUnload" -> {
                HostAiRuntimeManager.unload { value, error ->
                    if (error != null) {
                        result.error("AI_RUNTIME_UNLOAD_FAILED", error.message ?: "Could not unload the GGUF model.", null)
                    } else {
                        result.success(value)
                    }
                }
            }
            "aiModelDownloadJobs" -> {
                result.success(BridgeService.serverDownloadJobs())
            }
            "aiModelDownload" -> {
                try {
                    requireAiModelStorageAccess()
                    val url = call.argument<String>("url").orEmpty()
                    val filename = call.argument<String>("filename").orEmpty()
                    require(url.startsWith("https://", ignoreCase = true)) {
                        "GGUF model downloads must use HTTPS."
                    }
                    require(filename.isNotBlank()) { "A GGUF filename is required." }
                    val job = BridgeService.enqueueAiModelDownload(url, filename)
                        ?: throw IllegalStateException(
                            "Start the Host service and configure its server password before downloading models."
                        )
                    result.success(job)
                } catch (error: Exception) {
                    result.error("AI_MODEL_DOWNLOAD_FAILED", error.message ?: "Could not queue the GGUF download.", null)
                }
            }
            "aiModelImport" -> {
                try {
                    requireAiModelStorageAccess()
                } catch (error: Exception) {
                    result.error("AI_STORAGE_PERMISSION_REQUIRED", error.message, null)
                    return
                }
                val current = activity
                if (current == null || pendingAiResult != null || pendingDiagnosticSaveResult != null) {
                    result.error("AI_PICKER_UNAVAILABLE", "The Android file picker is unavailable.", null)
                    return
                }
                pendingAiOperation = "import"
                pendingAiResult = result
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/octet-stream", "application/x-gguf"))
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    current.startActivityForResult(intent, REQUEST_AI_IMPORT)
                } catch (error: Exception) {
                    clearPendingAi()
                    result.error("AI_IMPORT_PICKER_FAILED", error.message ?: "Could not open the model file picker.", null)
                }
            }
            "aiModelExport" -> {
                try {
                    requireAiModelStorageAccess()
                } catch (error: Exception) {
                    result.error("AI_STORAGE_PERMISSION_REQUIRED", error.message, null)
                    return
                }
                val current = activity
                val filename = call.argument<String>("filename").orEmpty()
                if (current == null || pendingAiResult != null || pendingDiagnosticSaveResult != null || filename.isBlank()) {
                    result.error("AI_EXPORT_UNAVAILABLE", "A model and available Android file picker are required.", null)
                    return
                }
                pendingAiOperation = "export"
                pendingAiFileName = filename
                pendingAiResult = result
                try {
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_TITLE, filename)
                        addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    }
                    current.startActivityForResult(intent, REQUEST_AI_EXPORT)
                } catch (error: Exception) {
                    clearPendingAi()
                    result.error("AI_EXPORT_PICKER_FAILED", error.message ?: "Could not open the export destination picker.", null)
                }
            }
            "saveDiagnosticFile" -> {
                val current = activity
                val filename = call.argument<String>("filename").orEmpty()
                val content = call.argument<String>("content")
                if (current == null || pendingDiagnosticSaveResult != null ||
                    pendingAiResult != null || filename.isBlank() ||
                    !filename.matches(Regex("[A-Za-z0-9._-]{1,120}")) ||
                    content == null || content.toByteArray(Charsets.UTF_8).size > 2 * 1024 * 1024) {
                    result.error(
                        "DIAGNOSTIC_SAVE_UNAVAILABLE",
                        "A valid diagnostic report and available Android document picker are required.",
                        null
                    )
                    return
                }
                pendingDiagnosticSaveFilename = filename
                pendingDiagnosticSaveContent = content
                pendingDiagnosticSaveResult = result
                try {
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TITLE, filename)
                        addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    }
                    current.startActivityForResult(intent, REQUEST_DIAGNOSTIC_EXPORT)
                } catch (error: Exception) {
                    clearPendingDiagnosticSave()
                    result.error(
                        "DIAGNOSTIC_SAVE_PICKER_FAILED",
                        error.message ?: "Could not open the storage destination picker.",
                        null
                    )
                }
            }
            "status" -> result.success(status())
            "readNativeDiagnostics" -> result.success(NativeDiagnostics.read())
            "nativeDiagnosticsSize" -> result.success(NativeDiagnostics.read().toByteArray(Charsets.UTF_8).size)
            "clearNativeDiagnostics" -> {
                NativeDiagnostics.clear()
                result.success(true)
            }
            "mediaIndexStatus" -> result.success(BridgeService.mediaIndexStatus())
            "mediaIndexSettings" -> result.success(BridgeService.mediaIndexSettings())
            "mediaIndexSources" -> result.success(BridgeService.mediaIndexSources())
            "mediaIndexMedia" -> {
                val category = call.argument<String>("category") ?: "music"
                val query = call.argument<String>("query").orEmpty()
                val limit = call.argument<Number>("limit")?.toInt() ?: 50
                val offset = call.argument<Number>("offset")?.toInt() ?: 0
                try {
                    result.success(BridgeService.mediaIndexMedia(category, query, limit, offset))
                } catch (error: IllegalArgumentException) {
                    result.error("INVALID_MEDIA_QUERY", error.message, null)
                }
            }
            "configureMediaIndexSource" -> {
                val volume = call.argument<String>("volume")?.takeIf { it.isNotBlank() }
                val enabled = call.argument<Boolean>("enabled")
                val excludedPath = call.argument<String>("excludedPath")
                val excluded = call.argument<Boolean>("excluded")
                if (volume == null || ((excludedPath == null) != (excluded == null))) {
                    result.error("INVALID_MEDIA_SOURCE", "A source volume and a complete excluded-folder update are required.", null)
                } else {
                    try {
                        val sources = BridgeService.configureMediaIndexSource(
                            volume, enabled, excludedPath, excluded
                        )
                        if (sources == null) {
                            result.error("SERVER_NOT_RUNNING", "Start the native PocketLink server before changing media sources.", null)
                        } else {
                            result.success(sources)
                        }
                    } catch (error: IllegalArgumentException) {
                        result.error("INVALID_MEDIA_SOURCE", error.message ?: "Invalid media source configuration.", null)
                    }
                }
            }
            "updateMediaIndexSettings" -> {
                val enabled = call.argument<Boolean>("enabled")
                val intervalMinutes = call.argument<Number>("intervalMinutes")?.toInt()
                val scanOnStartup = call.argument<Boolean>("scanOnStartup")
                val scanOnStorageChange = call.argument<Boolean>("scanOnStorageChange")
                if (enabled == null || intervalMinutes == null || intervalMinutes !in 15..1440 ||
                    scanOnStartup == null || scanOnStorageChange == null) {
                    result.error("INVALID_MEDIA_INDEX_SETTINGS", "Valid automatic scan settings are required; interval must be 15–1440 minutes.", null)
                } else {
                    val settings = BridgeService.updateMediaIndexSettings(
                        enabled, intervalMinutes, scanOnStartup, scanOnStorageChange
                    )
                    if (settings == null) {
                        result.error("SERVER_NOT_RUNNING", "Start the native PocketLink server before changing media indexing settings.", null)
                    } else {
                        result.success(settings)
                    }
                }
            }
            "retryMediaIndex" -> {
                val scanStatus = BridgeService.retryMediaIndex()
                if (scanStatus == null) {
                    result.error("SERVER_NOT_RUNNING", "Start the native PocketLink server before retrying media indexing.", null)
                } else {
                    result.success(scanStatus)
                }
            }
            "refreshMediaIndex" -> {
                val scanStatus = BridgeService.refreshMediaIndex()
                if (scanStatus == null) {
                    result.error("SERVER_NOT_RUNNING", "Start the native PocketLink server before scanning device media.", null)
                } else {
                    result.success(scanStatus)
                }
            }
            "requestBackgroundAccess" -> result.success(requestBackgroundAccess())
            "openBackgroundAccessSettings" -> {
                try {
                    val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(intent)
                    result.success(true)
                } catch (error: Exception) {
                    result.error("BACKGROUND_SETTINGS_FAILED", error.message ?: "Could not open battery settings.", null)
                }
            }
            "mcpClientsList" -> {
                try {
                    result.success(McpClientIdentityStore(context).listClients().map { client ->
                        mapOf(
                            "id" to client.id,
                            "label" to client.label,
                            "scopes" to client.scopes.sorted(),
                            "createdAtMillis" to client.createdAtMillis
                        )
                    })
                } catch (error: Exception) {
                    result.error("MCP_CLIENT_LIST_FAILED", error.message ?: "Could not list paired MCP clients.", null)
                }
            }
            "mcpClientPair" -> {
                try {
                    val label = call.argument<String>("label").orEmpty()
                    val scopes = call.argument<List<String>>("scopes")?.toSet() ?: emptySet()
                    val approved = call.argument<Boolean>("approvedOnDevice") == true
                    val paired = McpClientIdentityStore(context).pair(label, scopes, approved)
                        ?: throw IllegalArgumentException("Client pairing was not approved or the name/scopes are invalid.")
                    result.success(mapOf(
                        "client" to mapOf(
                            "id" to paired.client.id,
                            "label" to paired.client.label,
                            "scopes" to paired.client.scopes.sorted(),
                            "createdAtMillis" to paired.client.createdAtMillis
                        ),
                        "bearerToken" to paired.bearerToken
                    ))
                } catch (error: Exception) {
                    result.error("MCP_CLIENT_PAIR_FAILED", error.message ?: "Could not pair MCP client.", null)
                }
            }
            "mcpClientRotate" -> {
                try {
                    val clientId = call.argument<String>("clientId").orEmpty()
                    val approved = call.argument<Boolean>("approvedOnDevice") == true
                    val token = McpClientIdentityStore(context).rotate(clientId, approved)
                        ?: throw IllegalArgumentException("Client token rotation was not approved or the client does not exist.")
                    result.success(mapOf("bearerToken" to token))
                } catch (error: Exception) {
                    result.error("MCP_CLIENT_ROTATE_FAILED", error.message ?: "Could not rotate MCP client token.", null)
                }
            }
            "mcpClientRevoke" -> {
                try {
                    val clientId = call.argument<String>("clientId").orEmpty()
                    result.success(BridgeService.revokeMcpClient(context, clientId))
                } catch (error: Exception) {
                    result.error("MCP_CLIENT_REVOKE_FAILED", error.message ?: "Could not revoke MCP client.", null)
                }
            }
            "transcodingStatus" -> {
                result.success(BridgeService.transcodingStatus(context))
            }
            "transcodingSetEnabled" -> {
                val enabled = call.argument<Boolean>("enabled")
                if (enabled == null) {
                    result.error("INVALID_TRANSCODING_STATE", "The transcoding enabled value must be a boolean.", null)
                } else {
                    try {
                        result.success(BridgeService.setTranscodingEnabled(context, enabled))
                    } catch (error: Exception) {
                        result.error("TRANSCODING_SETTINGS_FAILED", error.message ?: "Could not update transcoding settings.", null)
                    }
                }
            }
            "dlnaStatus" -> {
                result.success(BridgeService.dlnaServerStatus(context))
            }
            "dlnaSetEnabled" -> {
                val enabled = call.argument<Boolean>("enabled")
                if (enabled == null) {
                    result.error("INVALID_DLNA_STATE", "The DLNA enabled value must be a boolean.", null)
                } else {
                    try {
                        result.success(BridgeService.setDlnaServerEnabled(context, enabled))
                    } catch (error: Exception) {
                        result.error("DLNA_SETTINGS_FAILED", error.message ?: "Could not update DLNA settings.", null)
                    }
                }
            }
            "webDavStatus" -> {
                result.success(BridgeService.webDavServerStatus(context))
            }
            "webDavSetEnabled" -> {
                val enabled = call.argument<Boolean>("enabled")
                if (enabled == null) {
                    result.error("INVALID_WEBDAV_STATE", "The WebDAV enabled value must be a boolean.", null)
                } else {
                    try {
                        result.success(BridgeService.setWebDavServerEnabled(context, enabled))
                    } catch (error: Exception) {
                        result.error("WEBDAV_LISTENER_FAILED", error.message ?: "Could not update WebDAV listener.", null)
                    }
                }
            }
            "webDavSetReadEnabled" -> {
                val enabled = call.argument<Boolean>("enabled")
                if (enabled == null) {
                    result.error("INVALID_WEBDAV_PERMISSION", "The WebDAV read permission must be a boolean.", null)
                } else {
                    try {
                        result.success(BridgeService.setWebDavReadEnabled(context, enabled))
                    } catch (error: Exception) {
                        result.error("WEBDAV_PERMISSION_FAILED", error.message ?: "Could not update WebDAV read permission.", null)
                    }
                }
            }
            "webDavSetWriteEnabled" -> {
                val enabled = call.argument<Boolean>("enabled")
                if (enabled == null) {
                    result.error("INVALID_WEBDAV_PERMISSION", "The WebDAV write permission must be a boolean.", null)
                } else {
                    try {
                        result.success(BridgeService.setWebDavWriteEnabled(context, enabled))
                    } catch (error: Exception) {
                        result.error("WEBDAV_PERMISSION_FAILED", error.message ?: "Could not update WebDAV write permission.", null)
                    }
                }
            }
            "mcpApprovalList" -> result.success(BridgeService.mcpPendingApprovals())
            "mcpApprovalApprove" -> {
                val requestId = call.argument<String>("requestId").orEmpty()
                result.success(requestId.isNotBlank() && BridgeService.approveMcpApproval(requestId))
            }
            "mcpApprovalReject" -> {
                val requestId = call.argument<String>("requestId").orEmpty()
                result.success(requestId.isNotBlank() && BridgeService.rejectMcpApproval(requestId))
            }
            "mcpServerStatus" -> {
                try {
                    result.success(BridgeService.mcpServerStatus(context))
                } catch (error: Exception) {
                    result.error("MCP_SERVER_STATUS_FAILED", error.message ?: "Could not read MCP server status.", null)
                }
            }
            "mcpServerSetEnabled" -> {
                try {
                    val enabled = call.argument<Boolean>("enabled") == true
                    result.success(BridgeService.setMcpServerEnabled(context, enabled))
                } catch (error: Exception) {
                    result.error("MCP_SERVER_STATE_FAILED", error.message ?: "Could not update MCP server state.", null)
                }
            }
            "cloudflareGetConfig" -> result.success(CloudflareEdgeTunnel.getInstance(context).configSnapshot())
            "cloudflareGetStatus" -> result.success(CloudflareEdgeTunnel.getInstance(context).statusSnapshot())
            "cloudflareGenerateSecret" -> {
                try {
                    result.success(CloudflareEdgeTunnel.getInstance(context).generateSecret())
                } catch (error: Exception) {
                    result.error("CLOUDFLARE_SECRET_FAILED", error.message ?: "Could not generate a tunnel secret.", null)
                }
            }
            "cloudflareSaveConfig" -> {
                try {
                    val workerUrl = call.argument<String>("workerUrl").orEmpty()
                    val secret = call.argument<String>("secret").orEmpty()
                    val autoStart = call.argument<Boolean>("autoStart") ?: false
                    val mode = call.argument<String>("mode") ?: "permanent"
                    result.success(
                        CloudflareEdgeTunnel.getInstance(context).saveConfig(workerUrl, secret, autoStart, mode)
                    )
                } catch (error: Exception) {
                    result.error("CLOUDFLARE_CONFIG_FAILED", error.message ?: "Could not save Cloudflare settings.", null)
                }
            }
            "cloudflareStart" -> {
                CloudflareEdgeTunnel.getInstance(context).start()
                    .onSuccess { result.success(true) }
                    .onFailure { error ->
                        result.error("CLOUDFLARE_START_FAILED", error.message ?: "Could not start Cloudflare tunnel.", null)
                    }
            }
            "cloudflareStop" -> {
                CloudflareEdgeTunnel.getInstance(context).stop()
                result.success(true)
            }
            "token" -> result.success(ensureToken())
            "serverPasswordConfigured" -> result.success(ServerCredentials(context).isConfigured())
            "serverUsername" -> result.success(ServerCredentials(context).username())
            "setServerUsername" -> {
                val username = call.argument<String>("username")
                if (username.isNullOrBlank()) {
                    result.error("INVALID_USERNAME", "A server username is required.", null)
                    return
                }
                try {
                    ServerCredentials(context).setUsername(username)
                    result.success(true)
                } catch (error: IllegalArgumentException) {
                    result.error("INVALID_USERNAME", error.message, null)
                } catch (error: Exception) {
                    result.error("USERNAME_SAVE_FAILED", error.message ?: "Could not save server username.", null)
                }
            }
            "setServerPassword" -> {
                val password = call.argument<String>("password")
                if (password.isNullOrEmpty()) {
                    result.error("INVALID_PASSWORD", "A server password is required.", null)
                    return
                }
                try {
                    ServerCredentials(context).setPassword(password)
                    result.success(true)
                } catch (error: IllegalArgumentException) {
                    result.error("INVALID_PASSWORD", error.message, null)
                } catch (error: Exception) {
                    result.error("PASSWORD_SAVE_FAILED", error.message ?: "Could not save server password.", null)
                }
            }
            "internalStorageStatus" -> result.success(internalStorageGranted())
            "requestInternalStorageAccess" -> {
                val current = activity
                if (current == null) {
                    result.error("UNAVAILABLE", "Android settings cannot be opened right now.", null)
                    return
                }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                    result.success(true)
                    return
                }
                if (internalStorageGranted()) {
                    result.success(true)
                    return
                }
                try {
                    val intent = Intent(
                        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                        Uri.parse("package:${context.packageName}")
                    )
                    current.startActivity(intent)
                    result.success(false)
                } catch (_: Exception) {
                    try {
                        current.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                        result.success(false)
                    } catch (error: Exception) {
                        result.error("PERMISSION_SETTINGS_FAILED", error.message ?: "Could not open all-files access settings.", null)
                    }
                }
            }
            "selectVolume" -> {
                val requestedId = call.argument<String>("volumeId")
                val slot = call.argument<Int>("slot")
                val volume = discoverVolumes().firstOrNull { it.first == requestedId }
                val id = requestedId ?: slot?.takeIf { it in 1..2 }?.let { "usb$it" }
                val current = activity
                val manualPicker = requestedId?.matches(Regex("usb-manual-[a-f0-9]{16}")) == true
                if (id == null || current == null || pendingVolumeId != null ||
                    (requestedId != null && volume == null && !manualPicker)) {
                    result.error("UNAVAILABLE", "Storage picker is unavailable or the drive is no longer connected.", null)
                    return
                }
                pendingVolumeId = id
                val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && volume != null) {
                    volume.second.createOpenDocumentTreeIntent()
                } else {
                    Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                }.apply {
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                }
                try {
                    current.startActivityForResult(intent, REQUEST_TREE)
                    result.success(null)
                } catch (error: Exception) {
                    pendingVolumeId = null
                    result.error("PICKER_FAILED", error.message ?: "Could not open Android storage picker.", null)
                }
            }
            "start" -> {
                ensureToken()
                BridgeService.lastError = null
                val intent = Intent(context, BridgeService::class.java)
                try {
                    ContextCompat.startForegroundService(context, intent)
                    result.success(true)
                } catch (error: Exception) {
                    BridgeService.lastError = error.message ?: "Could not start the Android storage service."
                    result.error("START_FAILED", BridgeService.lastError, null)
                }
            }
            "getAutoStartOnBoot" -> result.success(
                prefs.getBoolean(KEY_AUTO_START_ON_BOOT, false)
            )
            "setAutoStartOnBoot" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                val saved = prefs.edit()
                    .putBoolean(KEY_AUTO_START_ON_BOOT, enabled)
                    .commit()
                if (saved) {
                    result.success(enabled)
                } else {
                    result.error(
                        "AUTO_START_SAVE_FAILED",
                        "Could not save the automatic startup preference.",
                        null
                    )
                }
            }
            "stop" -> {
                context.stopService(Intent(context, BridgeService::class.java))
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun systemMediaVolume(): Map<String, Any> {
        val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val current = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        return mapOf("volume" to (current * 100.0 / max), "current" to current, "max" to max)
    }

    private fun publishSystemMediaVolume() {
        mediaChannel.invokeMethod("systemMediaVolumeChanged", systemMediaVolume())
    }

    private fun requestBackgroundAccess(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val powerManager = context.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
        if (powerManager.isIgnoringBatteryOptimizations(context.packageName)) return true
        return try {
            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                .setData(Uri.parse("package:${context.packageName}"))
            val current = activity
            if (current != null) current.startActivity(intent)
            else context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            false
        } catch (_: Exception) {
            try {
                val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                val current = activity
                if (current != null) current.startActivity(intent)
                else context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                false
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun backgroundAccessGranted(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val powerManager = context.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
        return powerManager.isIgnoringBatteryOptimizations(context.packageName)
    }

    private fun internalStorageGranted(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()

    private fun requireAiModelStorageAccess() {
        check(internalStorageGranted()) {
            "Enable All files access in Host → Storage before managing shared AI models."
        }
    }

    private fun safAccessState(volumeId: String): SafVolumeAccessState {
        val storedUri = prefs.getString("volume_uri_$volumeId", null)
        val uri = storedUri?.let { runCatching { Uri.parse(it) }.getOrNull() }
        val grant = storedUri?.let { value ->
            runCatching {
                context.contentResolver.persistedUriPermissions
                    .firstOrNull { permission -> permission.uri.toString() == value }
            }.getOrNull()
        }
        val document = uri?.let { value ->
            runCatching { DocumentFile.fromTreeUri(context, value) }.getOrNull()
        }
        return safVolumeAccessState(
            hasStoredUri = storedUri != null,
            hasPersistedGrant = grant != null,
            hasReadPermission = grant?.isReadPermission == true,
            hasWritePermission = grant?.isWritePermission == true,
            documentExists = runCatching { document?.exists() == true }.getOrDefault(false),
            documentCanRead = runCatching { document?.canRead() == true }.getOrDefault(false),
            documentCanWrite = runCatching { document?.canWrite() == true }.getOrDefault(false)
        )
    }

    private fun status(): Map<String, Any?> = mapOf(
        "usb1" to volumeName("usb1"),
        "usb2" to volumeName("usb2"),
        "discoveredVolumes" to discoverVolumes().map { (id, volume) ->
            val directory = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) volume.directory else null
            val directAccess = internalStorageGranted() && directory?.isDirectory == true &&
                directory.canRead() && directory.listFiles() != null
            val safAccess = safAccessState(id)
            mapOf(
                "id" to id,
                "name" to volume.getDescription(context),
                "selected" to (directAccess || safAccess.selected),
                "access" to when {
                    directAccess -> "direct"
                    safAccess.readable -> "saf"
                    safAccess.selected -> "permission_unavailable"
                    else -> "not_granted"
                },
                "readable" to (directAccess || safAccess.readable),
                "writable" to if (directAccess) directory?.canWrite() == true else safAccess.writable,
                "state" to volume.state
            )
        },
        "running" to BridgeService.isRunning,
        "apiRunning" to BridgeService.apiRunning,
        "bridgeRunning" to BridgeService.bridgeRunning,
        "error" to BridgeService.lastError,
        "internalStorageGranted" to internalStorageGranted(),
        "backgroundAccessGranted" to backgroundAccessGranted(),
        "serverPasswordConfigured" to ServerCredentials(context).isConfigured()
    )

    private fun discoverVolumes(): List<Pair<String, StorageVolume>> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return emptyList()
        val manager = context.getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            ?: return emptyList()
        val mounted = manager.storageVolumes.mapNotNull { volume ->
            if (!volume.isRemovable || volume.state !in setOf(
                    Environment.MEDIA_MOUNTED,
                    Environment.MEDIA_MOUNTED_READ_ONLY
                )) return@mapNotNull null
            val identity = externalVolumeIdentity(
                uuid = volume.uuid,
                directoryPath = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) volume.directory?.absolutePath else null,
                description = volume.getDescription(context).toString()
            )
            identity to volume
        }
        val keys = uniqueExternalVolumeKeys(mounted.map { it.first })
        return mounted.mapIndexedNotNull { index, (_, volume) ->
            keys[index]?.let { it to volume }
        }
    }

    private fun volumeName(key: String): String {
        val raw = prefs.getString(key, null) ?: return "Not selected"
        return try {
            DocumentFile.fromTreeUri(context, Uri.parse(raw))?.name ?: "Permission unavailable"
        } catch (_: SecurityException) { "Permission revoked" }
    }

    private fun ensureToken(): String {
        prefs.getString("token", null)?.let { return it }
        val bytes = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
        val token = android.util.Base64.encodeToString(
            bytes, android.util.Base64.URL_SAFE or android.util.Base64.NO_WRAP or android.util.Base64.NO_PADDING
        )
        prefs.edit().putString("token", token).apply()
        return token
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        this.binding = binding
        binding.addActivityResultListener(this)
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)
    override fun onDetachedFromActivity() = detachActivity()
    private fun detachActivity() {
        binding?.removeActivityResultListener(this)
        binding?.removeRequestPermissionsResultListener(this)
        pendingCastDiscoveryResult?.error("CAST_PERMISSION_CANCELLED", "Cast discovery was cancelled because the permission request ended.", null)
        pendingCastDiscoveryResult = null
        if (pendingAiResult != null) {
            pendingAiResult?.success(null)
            clearPendingAi()
        }
        if (pendingDiagnosticSaveResult != null) {
            pendingDiagnosticSaveResult?.success(null)
            clearPendingDiagnosticSave()
        }
        if (pendingVolumeId != null) {
            pendingVolumeId = null
            channel.invokeMethod("selectionCancelled", null)
        }
        binding = null
        activity = null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode != REQUEST_CAST_LOCAL_NETWORK_PERMISSION) return false
        val callback = pendingCastDiscoveryResult
        pendingCastDiscoveryResult = null
        if (callback == null) return true
        if (grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }) {
            startCastDiscovery(callback)
        } else {
            callback.error(
                "CAST_PERMISSION_DENIED",
                "Allow local network access to discover nearby Google Cast devices.",
                null
            )
        }
        return true
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_DIAGNOSTIC_EXPORT) {
            val callback = pendingDiagnosticSaveResult
            val content = pendingDiagnosticSaveContent
            val filename = pendingDiagnosticSaveFilename
            clearPendingDiagnosticSave()
            if (callback == null) return true
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                callback.success(null)
                return true
            }
            try {
                val bytes = requireNotNull(content).toByteArray(Charsets.UTF_8)
                context.contentResolver.openOutputStream(data.data!!, "w")?.use { output ->
                    output.write(bytes)
                    output.flush()
                } ?: error("Could not write to the selected storage destination.")
                callback.success(mapOf(
                    "name" to requireNotNull(filename),
                    "sizeBytes" to bytes.size
                ))
            } catch (error: Exception) {
                callback.error(
                    "DIAGNOSTIC_SAVE_FAILED",
                    error.message ?: "Could not save the diagnostic report.",
                    null
                )
            }
            return true
        }
        if (requestCode == REQUEST_AI_IMPORT || requestCode == REQUEST_AI_EXPORT) {
            val operation = pendingAiOperation
            val callback = pendingAiResult
            val filename = pendingAiFileName
            clearPendingAi()
            if (callback == null) return true
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                callback.success(null)
                return true
            }
            try {
                val uri = data.data!!
                requireAiModelStorageAccess()
                if (operation == "import") {
                    val displayName = context.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                        ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                        ?.takeIf { it.isNotBlank() } ?: "imported-model.gguf"
                    require(displayName.endsWith(".gguf", ignoreCase = true)) { "Select a .gguf model file." }
                    val staged = File.createTempFile("pocketlink-ai-import-", ".gguf", context.cacheDir)
                    try {
                        context.contentResolver.openInputStream(uri)?.use { input ->
                            staged.outputStream().use { output -> input.copyTo(output) }
                        } ?: error("Could not read the selected model file.")
                        val imported = HostAiModelStore(Environment.getExternalStorageDirectory()).importModel(staged, displayName)
                        callback.success(mapOf("name" to imported.name, "sizeBytes" to imported.length()))
                    } finally {
                        staged.delete()
                    }
                } else {
                    val safeName = requireNotNull(filename)
                    val model = HostAiModelStore(Environment.getExternalStorageDirectory()).resolveModel(safeName)
                    context.contentResolver.openOutputStream(uri, "w")?.use { output ->
                        model.inputStream().use { input -> input.copyTo(output) }
                    } ?: error("Could not write to the selected export destination.")
                    callback.success(mapOf("name" to safeName, "sizeBytes" to model.length()))
                }
            } catch (error: Exception) {
                callback.error("AI_MODEL_FILE_OPERATION_FAILED", error.message ?: "The model file operation failed.", null)
            }
            return true
        }
        if (requestCode != REQUEST_TREE) return false
        val volumeId = pendingVolumeId
        pendingVolumeId = null
        if (volumeId == null || resultCode != Activity.RESULT_OK || data?.data == null) {
            channel.invokeMethod("selectionCancelled", null)
            return true
        }
        val uri = data.data!!
        val flags = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        try {
            if (flags == 0) {
                throw SecurityException("The storage picker did not grant read or write access.")
            }
            val rootName = DocumentFile.fromTreeUri(context, uri)?.name ?: volumeId
            val preferenceKey = "volume_uri_$volumeId"
            val nameKey = "volume_name_$volumeId"
            val previousUri = prefs.getString(preferenceKey, null)
            val previousName = prefs.getString(nameKey, null)
            val otherReferencedUris = prefs.all.entries
                .asSequence()
                .filter { (key, _) -> key.startsWith("volume_uri_") && key != preferenceKey }
                .mapNotNull { (_, value) -> value as? String }
                .toSet()

            val saved = PersistedTreePermissionReplacement.replace(
                previousUri = previousUri,
                selectedUri = uri.toString(),
                otherReferencedUris = otherReferencedUris,
                takeSelectedPermission = {
                    context.contentResolver.takePersistableUriPermission(uri, flags)
                },
                saveSelection = {
                    val committed = prefs.edit()
                        .putString(preferenceKey, uri.toString())
                        .putString(nameKey, rootName)
                        .commit()
                    if (committed) {
                        SelectionSaveResult.SAVED
                    } else {
                        val rolledBack = prefs.edit().apply {
                            if (previousUri == null) remove(preferenceKey)
                            else putString(preferenceKey, previousUri)
                            if (previousName == null) remove(nameKey)
                            else putString(nameKey, previousName)
                        }.commit()
                        if (rolledBack) SelectionSaveResult.FAILED_ROLLED_BACK
                        else SelectionSaveResult.FAILED_STATE_UNCERTAIN
                    }
                },
                releasePermission = { staleUri ->
                    val persistedGrant = context.contentResolver.persistedUriPermissions
                        .firstOrNull { it.uri.toString() == staleUri }
                    if (persistedGrant != null) {
                        val staleFlags =
                            (if (persistedGrant.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
                            (if (persistedGrant.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
                        if (staleFlags != 0) {
                            context.contentResolver.releasePersistableUriPermission(
                                Uri.parse(staleUri),
                                staleFlags
                            )
                        }
                    }
                }
            )
            if (!saved) {
                channel.invokeMethod("storageError", "Could not save the selected storage location.")
                return true
            }
            channel.invokeMethod("storageChanged", status())
            channel.invokeMethod("storageSelectionCompleted", null)
        } catch (error: SecurityException) {
            channel.invokeMethod("storageError", error.message ?: "Could not persist storage permission.")
        }
        return true
    }

    private fun setLauncherIcon(call: MethodCall, result: MethodChannel.Result) {
        val aliases = linkedMapOf(
            "horizontal_link" to "LauncherHorizontalLink",
            "diagonal_fusion" to "LauncherDiagonalFusion",
            "color_reversal" to "LauncherColorReversal",
            "circuit_link" to "LauncherCircuitLink",
            "dual_tone" to "LauncherDualTone",
            "p_link_monogram" to "LauncherPLinkMonogram",
            "magnetic_link" to "LauncherMagneticLink",
            "pocket_link" to "LauncherPocketLink"
        )
        val iconId = call.argument<String>("iconId")
        val selectedAlias = aliases[iconId]
        if (selectedAlias == null) {
            result.error("INVALID_APP_ICON", "The selected PocketLink app icon is not supported.", null)
            return
        }
        try {
            val packageManager = context.packageManager
            val components = aliases.values.map { alias ->
                android.content.ComponentName(context.packageName, "${context.packageName}.$alias")
            }
            val selected = android.content.ComponentName(
                context.packageName,
                "${context.packageName}.$selectedAlias"
            )
            // Enable the new launcher entry before disabling the previous one so
            // the package never temporarily has no launcher activity.
            packageManager.setComponentEnabledSetting(
                selected,
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP
            )
            components.filter { it != selected }.forEach { component ->
                packageManager.setComponentEnabledSetting(
                    component,
                    PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                    PackageManager.DONT_KILL_APP
                )
            }
            result.success(true)
        } catch (error: Exception) {
            result.error(
                "APP_ICON_UPDATE_FAILED",
                error.message ?: "Android could not update the PocketLink launcher icon.",
                null
            )
        }
    }

    private fun clearPendingAi() {
        pendingAiOperation = null
        pendingAiFileName = null
        pendingAiResult = null
    }

    private fun clearPendingDiagnosticSave() {
        pendingDiagnosticSaveResult = null
        pendingDiagnosticSaveContent = null
        pendingDiagnosticSaveFilename = null
    }

    private fun openPacDecoder(source: String, dop: Boolean = false): PacPlaybackDecoder {
        val uri = Uri.parse(source)
        return when (uri.scheme?.lowercase()) {
            "content" -> {
                val descriptor = context.contentResolver.openAssetFileDescriptor(uri, "r")
                    ?: error("PAC could not open the selected content URI.")
                PacNativeDecoder.fromAssetFileDescriptor(descriptor, dop)
            }
            "file" -> PacNativeDecoder(uri.path ?: error("PAC file URI has no path."), dop)
            else -> PacNativeDecoder(source, dop)
        }
    }

    private fun startCastDiscovery(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 37 && context.applicationInfo.targetSdkVersion >= 37 &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_LOCAL_NETWORK) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            val current = activity
            if (current == null) {
                result.error("NO_ACTIVITY", "Cast discovery needs an active app screen.", null)
                return
            }
            if (pendingCastDiscoveryResult != null) {
                result.error("CAST_PERMISSION_PENDING", "A Cast permission request is already in progress.", null)
                return
            }
            pendingCastDiscoveryResult = result
            ActivityCompat.requestPermissions(
                current,
                arrayOf(Manifest.permission.ACCESS_LOCAL_NETWORK),
                REQUEST_CAST_LOCAL_NETWORK_PERMISSION
            )
            return
        }
        try {
            val activeCastContext = CastContext.getSharedInstance(context)
            castContext = activeCastContext
            if (castStateListener == null) {
                val listener = CastStateListener {
                    mediaChannel.invokeMethod("audioOutputChanged", audioOutputSnapshot())
                }
                castStateListener = listener
                activeCastContext.addCastStateListener(listener)
            }
            val router = MediaRouter.getInstance(context)
            val selector = requireNotNull(activeCastContext.mergedSelector) { "Google Cast has no active media route selector." }
            val callback = castCallback ?: object : MediaRouter.Callback() {
                override fun onRouteAdded(router: MediaRouter, route: MediaRouter.RouteInfo) = Unit
                override fun onRouteChanged(router: MediaRouter, route: MediaRouter.RouteInfo) = Unit
                override fun onRouteRemoved(router: MediaRouter, route: MediaRouter.RouteInfo) = Unit
            }.also { castCallback = it }
            castRouter = router
            castSelector = selector
            router.addCallback(
                selector,
                callback,
                MediaRouter.CALLBACK_FLAG_REQUEST_DISCOVERY
            )
            mediaChannel.invokeMethod("audioOutputChanged", audioOutputSnapshot())
            result.success(true)
        } catch (error: Exception) {
            result.error(
                "CAST_UNAVAILABLE",
                error.message ?: "Google Cast discovery is unavailable on this device.",
                null
            )
        }
    }

    private fun audioOutputSnapshot(): Map<String, Any?> {
        val snapshot = mutableMapOf<String, Any?>()
        val currentSnapshot = audioOutputMonitor?.snapshot()
        if (currentSnapshot == null) {
            snapshot["connected"] = false
            snapshot["androidApi"] = Build.VERSION.SDK_INT
        } else {
            currentSnapshot.forEach { (key, value) -> snapshot[key] = value }
        }
        val session = castContext?.sessionManager?.currentCastSession
        snapshot["castConnected"] = session?.isConnected == true
        snapshot["castDeviceName"] = if (session?.isConnected == true) {
            session.castDevice?.friendlyName?.takeIf { it.isNotBlank() } ?: "Cast device"
        } else {
            null
        }
        return snapshot
    }

    private fun castDevices(): List<Map<String, Any?>> {
        val router = castRouter ?: return emptyList()
        val selector = castSelector ?: return emptyList()
        return router.routes
            .filter { it.isEnabled && it.matchesSelector(selector) }
            .distinctBy { it.id }
            .map { route ->
                mapOf(
                    "id" to route.id,
                    "name" to route.name.toString(),
                    "description" to (route.description?.toString() ?: ""),
                    "selected" to route.isSelected
                )
            }
    }

    private fun selectCastDevice(id: String?, result: MethodChannel.Result) {
        val router = castRouter
        val selector = castSelector
        if (id.isNullOrBlank() || router == null || selector == null) {
            result.error("CAST_DEVICE_UNAVAILABLE", "The selected Cast device is no longer available.", null)
            return
        }
        val route = router.routes.firstOrNull {
            it.id == id && it.isEnabled && it.matchesSelector(selector)
        }
        if (route == null) {
            result.error("CAST_DEVICE_UNAVAILABLE", "The selected Cast device is no longer available.", null)
            return
        }
        route.select()
        result.success(true)
    }

    private fun stopCastDiscovery() {
        val router = castRouter
        val callback = castCallback
        if (router != null && callback != null) {
            runCatching { router.removeCallback(callback) }
        }
        castRouter = null
        castSelector = null
    }

    private fun handlePacStart(call: MethodCall, result: MethodChannel.Result) {
        val source = call.argument<String>("source")?.takeIf { it.isNotBlank() }
        val sessionId = call.argument<Number>("sessionId")?.toLong()
        if (source == null || sessionId == null || sessionId <= 0L) {
            result.error("INVALID_PAC_SOURCE", "A PAC source and positive session ID are required.", null)
            return
        }
        val preferDop = call.argument<Boolean>("preferDop") == true
        dispatchPacCommand(result, "PAC_START_FAILED", "PAC could not start playback.") {
            stopPacSession()
            pacSessionId = sessionId
            val session = PacPlaybackSession(
                output = PacAudioTrackOutput(context),
                onCompleted = { publishPacEvent("pacCompleted", sessionId) },
                onFailure = { failure ->
                    publishPacEvent("pacFailed", sessionId, failure.message ?: "PAC playback failed.")
                }
            )
            pacSession = session
            if (preferDop) {
                try {
                    session.start { openPacDecoder(source, dop = true) }
                } catch (_: Throwable) {
                    // Unsupported DoP profiles fall back to PAC DSD-to-PCM.
                    session.start { openPacDecoder(source, dop = false) }
                }
            } else {
                session.start { openPacDecoder(source, dop = false) }
            }
            mapOf(
                "sessionId" to sessionId,
                "sampleRateHz" to session.sampleRateHz,
                "channelCount" to session.channelCount,
                "encodingCode" to session.encodingCode,
                "outputSampleRateHz" to session.outputSampleRateHz,
                "outputChannelCount" to session.outputChannelCount,
                "outputEncodingCode" to session.outputEncodingCode,
                "outputEncodingLabel" to when {
                    session.isDopCarrier -> "Packed 24-bit PCM (DoP carrier)"
                    session.outputEncodingCode == 2 -> "16-bit PCM"
                    session.outputEncodingCode == 3 && Build.VERSION.SDK_INT < 31 ->
                        "Float32 PCM (Android conversion)"
                    session.outputEncodingCode == 3 -> "24-bit packed PCM"
                    session.outputEncodingCode == 4 && Build.VERSION.SDK_INT < 31 ->
                        "Float32 PCM (Android conversion)"
                    session.outputEncodingCode == 4 -> "32-bit PCM"
                    else -> "Unknown PCM encoding"
                },
                "isDopCarrier" to session.isDopCarrier,
                "durationFrames" to session.durationFrames,
                "hasKnownDuration" to session.hasKnownDuration
            )
        }
    }

    /**
     * Serializes PAC lifecycle commands away from the platform thread.
     * Decoder opening, AudioTrack setup and renderer shutdown can block; using
     * one executor also preserves start/stop/seek ordering across track changes.
     */
    private fun dispatchPacCommand(
        result: MethodChannel.Result,
        errorCode: String,
        fallbackMessage: String,
        operation: () -> Any?
    ) {
        val executor = pacCommandExecutor
        if (executor == null) {
            result.error(errorCode, "PAC audio control is unavailable.", null)
            return
        }
        try {
            executor.execute {
                val outcome = runCatching(operation)
                context.mainExecutor.execute {
                    outcome.fold(
                        onSuccess = result::success,
                        onFailure = { failure ->
                            result.error(errorCode, failure.message ?: fallbackMessage, null)
                        }
                    )
                }
            }
        } catch (_: RejectedExecutionException) {
            result.error(errorCode, "PAC audio control is shutting down.", null)
        }
    }

    private fun stopPacSession() {
        val previous = pacSession
        pacSession = null
        pacSessionId = 0L
        previous?.close()
    }

    private fun publishPacEvent(method: String, sessionId: Long, message: String? = null) {
        context.mainExecutor.execute {
            if (pacSessionId != sessionId) return@execute
            val payload = mutableMapOf<String, Any>("sessionId" to sessionId)
            if (message != null) payload["message"] = message
            mediaChannel.invokeMethod(method, payload)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        NativeDiagnostics.record(
            level = "INFO",
            category = "lifecycle",
            component = "saf_plugin",
            message = "Native plugin detached from Flutter engine"
        )
        MediaPlaybackBridge.commandHandler = null
        pacCommandExecutor?.let { executor ->
            try {
                executor.execute { runCatching { stopPacSession() } }
                executor.shutdown()
            } catch (_: RejectedExecutionException) {
                runCatching { stopPacSession() }
            }
        } ?: runCatching { stopPacSession() }
        pacCommandExecutor = null
        stopCastDiscovery()
        castCallback = null
        castStateListener?.let { listener ->
            runCatching { castContext?.removeCastStateListener(listener) }
        }
        castStateListener = null
        castContext = null
        audioOutputMonitor?.close()
        audioOutputMonitor = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try { storageManager?.unregisterStorageVolumeCallback(volumeCallback) } catch (_: RuntimeException) { }
        }
        storageManager = null
        channel.setMethodCallHandler(null)
        mediaChannel.setMethodCallHandler(null)
        if (volumeReceiverRegistered) {
            try {
                context.unregisterReceiver(volumeReceiver)
            } catch (_: IllegalArgumentException) {
                // Receiver was already detached.
            }
            volumeReceiverRegistered = false
        }
        if (storageMediaReceiverRegistered) {
            try {
                context.unregisterReceiver(storageMediaReceiver)
            } catch (_: IllegalArgumentException) {
                // Receiver was already detached.
            }
            storageMediaReceiverRegistered = false
        }
    }

    companion object {
        private const val REQUEST_TREE = 8764
        private const val REQUEST_CAST_LOCAL_NETWORK_PERMISSION = 8417
        private const val REQUEST_AI_IMPORT = 8765
        private const val REQUEST_AI_EXPORT = 8766
        private const val REQUEST_DIAGNOSTIC_EXPORT = 8767
        const val KEY_AUTO_START_ON_BOOT = "auto_start_on_boot"
    }
}