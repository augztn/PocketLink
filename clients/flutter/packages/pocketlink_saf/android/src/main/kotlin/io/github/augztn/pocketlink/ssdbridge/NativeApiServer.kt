package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.os.Environment
import fi.iki.elonen.NanoHTTPD
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.File

/**
 * Native replacement for the Termux FastAPI file/storage routes.
 * The listener is bound to all interfaces for Tailscale reachability, while
 * NetworkAccessPolicy rejects cleartext peers outside loopback/Tailscale.
 * The browser shell and health probe are public; all API and file routes require
 * HTTP Basic authentication through the configured password verifier.
 */
internal class NativeApiServer(
    private val context: Context,
    private val credentials: ServerCredentials,
    listenPort: Int = PORT,
    bindHost: String = "0.0.0.0",
    internalRootOverride: File? = null
) : NanoHTTPD(bindHost, listenPort) {
    private val prefs = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
    private val requestBodyParser = NativeApiRequestBodyParser()
    private val apiAuthentication = NativeApiAuthentication(USERNAME, credentials::verify)
    private val browserSessions = NativeBrowserSessions()
    private val fileMetadata = NativeApiFileMetadata()
    private val externalStorage = ExternalStorageAccess(context, prefs, fileMetadata::isValidName)
    private val externalOperations by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        ExternalStorageOperations(
            context = context,
            prefs = prefs,
            storage = externalStorage,
            parseMultipart = requestBodyParser::multipartFile,
            parseJsonBody = requestBodyParser::jsonBody,
            isValidName = fileMetadata::isValidName,
            mimeFor = fileResponseOperations::mimeFor,
            formatDate = fileMetadata::formatDate,
            json = { value -> json(value) },
            bad = ::bad,
            notFound = ::notFound,
            error = ::jsonError,
            markMediaIndexDirty = ::markMediaIndexDirty,
            mutationLock = StorageMutationCoordinator.lock
        )
    }
    private val fileResponseOperations by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeFileResponseOperations(
            context = context,
            externalStorage = externalStorage,
            error = ::jsonError,
            notFound = ::notFound,
            bad = ::bad
        )
    }
    private val systemTelemetry by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        SystemTelemetryReader(context)
    }
    // Keep server startup and health checks independent of external-storage availability.
    private val internalRoot by lazy(LazyThreadSafetyMode.NONE) {
        (internalRootOverride ?: Environment.getExternalStorageDirectory()).canonicalFile
    }
    private val internalStorage by lazy(LazyThreadSafetyMode.NONE) {
        InternalStorageAccess(internalRoot, fileMetadata::isValidName)
    }
    private val internalOperations by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        InternalStorageOperations(
            root = { internalRoot },
            resolve = ::internalFile,
            isValidName = fileMetadata::isValidName,
            parseMultipart = requestBodyParser::multipartFile,
            parseJsonBody = requestBodyParser::jsonBody,
            fileJson = fileMetadata::fileJson,
            fileResponse = ::fileResponse,
            json = { value -> json(value) },
            error = { status, message -> jsonError(status, message) },
            markMediaIndexDirty = ::markMediaIndexDirty,
            mutationLock = StorageMutationCoordinator.lock
        )
    }
    private val mediaIndexDelegate = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        MediaIndexScanner(
            context,
            { internalRoot },
            {
                val ids = linkedSetOf<String>()
                prefs.all.keys.filter { it.startsWith("volume_uri_") }.forEach {
                    ids.add(it.removePrefix("volume_uri_"))
                }
                if (prefs.getString("usb1", null) != null) ids.add("usb1")
                if (prefs.getString("usb2", null) != null) ids.add("usb2")
                ids.mapNotNull { id -> externalStorage.root(id)?.let { root -> id to root } }
            }
        )
    }
    private val mediaIndex by mediaIndexDelegate
    private val fileStorageRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeFileStorageApiRoutes(
            listInternal = ::listInternal,
            serveInternalFile = ::serveInternalFile,
            uploadInternal = ::uploadInternal,
            mutateInternal = ::mutateInternal,
            deleteInternal = ::deleteInternal,
            listVolumes = ::listVolumes,
            listExternal = ::listExternal,
            serveExternalFile = ::serveExternalFile,
            uploadExternal = ::uploadExternal,
            mutateExternal = ::mutateExternal,
            deleteExternal = ::deleteExternal,
            videoMetadata = ::videoMetadata,
            audioMetadata = ::audioMetadata,
            videoThumbnail = ::videoThumbnail
        )
    }
    private val aiModelStore by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        HostAiModelStore(internalRoot)
    }
    private val serverDownloadsDelegate = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        ServerDownloadManager(context, { internalRoot }, ::markMediaIndexDirty)
    }
    private val serverDownloads by serverDownloadsDelegate
    private val serverDownloadRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        ServerDownloadApiRoutes(
            manager = serverDownloads,
            parseJsonBody = requestBodyParser::jsonBody,
            json = { value -> json(value) },
            bad = ::bad,
            notFound = ::notFound
        )
    }
    private val mediaIndexRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        MediaIndexApiRoutes(
            mediaIndex,
            jsonResponse = { value -> json(value) },
            badRequest = { message -> bad(message) },
            formatDate = { timestamp -> fileMetadata.formatDate(timestamp) }
        )
    }

    private fun markMediaIndexDirty() {
        if (mediaIndexDelegate.isInitialized()) mediaIndex.markDirty()
    }

    fun ensureMediaIndexStarted() = mediaIndex.ensureStarted()

    fun ensureServerDownloadsStarted() {
        serverDownloads.start()
    }

    fun closeServerDownloads() {
        if (serverDownloadsDelegate.isInitialized()) serverDownloads.close()
    }

    fun closeMediaIndex() {
        if (mediaIndexDelegate.isInitialized()) mediaIndex.close()
    }

    fun mediaIndexStatus(): String {
        mediaIndex.ensureStarted()
        return mediaIndex.status().toString()
    }

    fun mediaIndexSettings(): String = mediaIndex.automaticSettings().toString()

    fun updateMediaIndexSettings(
        enabled: Boolean,
        intervalMinutes: Int,
        scanOnStartup: Boolean,
        scanOnStorageChange: Boolean
    ): String = mediaIndex.configureAutomaticScanning(
        enabled, intervalMinutes, scanOnStartup, scanOnStorageChange
    ).toString()

    fun retryMediaIndex(): String {
        mediaIndex.retryFailedScan()
        return mediaIndex.status().toString()
    }

    fun runScheduledMediaScanCheck() = mediaIndex.runScheduledScanCheck()

    fun onStorageChanged(connected: Boolean, volumeId: String? = null) =
        mediaIndex.onStorageChanged(connected, volumeId)

    fun refreshMediaIndex(): String {
        mediaIndex.requestScan(force = true, trigger = "manual")
        return mediaIndex.status().toString()
    }

    override fun serve(session: IHTTPSession): Response {
        // The native listener is cleartext HTTP. Trust only loopback or peers
        // arriving through Tailscale's encrypted WireGuard address ranges.
        if (!NetworkAccessPolicy.allowsCleartextPeer(session.remoteIpAddress)) {
            return jsonError(
                Response.Status.FORBIDDEN,
                "Cleartext access is limited to localhost and Tailscale peers"
            )
        }
        if (session.uri == "/health" && session.method == Method.GET) {
            return json(JSONObject().put("status", "ok").put("service", "pocketlink-native"))
        }
        // The browser shell is public so a client can reach the login form.
        // Every API and file operation remains behind the existing password verifier.
        if ((session.uri == "/" || session.uri == "/login") && session.method == Method.GET) {
            return NativeWebUi.response()
        }
        val cookieHeader = session.headers["cookie"]
        if (session.uri == "/api/auth/logout" && session.method == Method.POST) {
            browserSessions.revoke(cookieHeader)
            return json(JSONObject().put("logged_out", true)).apply {
                addHeader(
                    "Set-Cookie",
                    "${NativeBrowserSessions.COOKIE_NAME}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
                )
                addHeader("Cache-Control", "no-store")
            }
        }
        val basicAuthorized = apiAuthentication.isAuthorized(session.headers)
        val browserAuthorized = browserSessions.isValid(cookieHeader)
        if (!basicAuthorized && !browserAuthorized) {
            return jsonError(Response.Status.UNAUTHORIZED, "Unauthorized")
                .apply { addHeader("WWW-Authenticate", "Basic realm=\"PocketLink\"") }
        }

        return try {
            val query = session.parameters.mapValues { (_, values) -> values.firstOrNull().orEmpty() }
            val path = query["path"].orEmpty()
            if (session.uri == "/api/ai/models" && session.method == Method.GET) {
                return json(aiModelStore.list()).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/ai/models/import" && session.method == Method.POST) {
                val upload = requestBodyParser.multipartFile(session)
                    ?: return bad("A multipart GGUF file upload is required")
                val (filename, temporaryFile) = upload
                return try {
                    val imported = aiModelStore.importModel(temporaryFile, filename)
                    json(JSONObject().put("ok", true).put("name", imported.name)
                        .put("size_bytes", imported.length()))
                } catch (error: ModelAlreadyExistsException) {
                    jsonError(Response.Status.CONFLICT, error.message ?: "A model with this name already exists")
                } catch (error: IllegalArgumentException) {
                    bad(error.message ?: "Invalid GGUF model")
                } finally {
                    temporaryFile.delete()
                }
            }
            if (session.uri == "/api/ai/models/download" && session.method == Method.GET) {
                val filename = query["filename"].orEmpty()
                val model = try {
                    aiModelStore.resolveModel(filename)
                } catch (error: IllegalArgumentException) {
                    return notFound(error.message ?: "GGUF model not found")
                }
                return fileResponseOperations.serveInternalFile(model, session, inline = false)
                    .apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/ai/models/download" && session.method == Method.POST) {
                val body = requestBodyParser.jsonBody(session)
                    ?: return bad("A JSON GGUF download request is required")
                val url = body.optString("url").trim()
                if (!url.startsWith("https://", ignoreCase = true)) {
                    return bad("GGUF model downloads must use HTTPS")
                }
                val filename = try {
                    aiModelStore.validateModelFileName(body.optString("filename").trim())
                } catch (error: IllegalArgumentException) {
                    return bad(error.message ?: "A valid GGUF filename is required")
                }
                aiModelStore.ensureDirectory()
                return json(serverDownloads.enqueue(
                    url,
                    HostAiModelStore.DIRECTORY_RELATIVE_PATH,
                    filename,
                    requireHttps = true
                )).apply { addHeader("Cache-Control", "no-store") }
            }
            serverDownloadRoutes.serve(session)?.let { return it }
            if (session.uri.startsWith("/api/index/")) {
                mediaIndexRoutes.serve(session, query)?.let { return it }
            }
            fileStorageRoutes.serve(session, query, path)?.let { return it }
            when {
                session.uri == "/api/auth/check" && session.method == Method.GET ->
                    json(JSONObject().put("authenticated", true)).apply {
                        if (basicAuthorized) {
                            val token = browserSessions.create()
                            addHeader(
                                "Set-Cookie",
                                "${NativeBrowserSessions.COOKIE_NAME}=$token; Path=/; HttpOnly; SameSite=Strict; Max-Age=${NativeBrowserSessions.COOKIE_MAX_AGE_SECONDS}"
                            )
                        }
                        addHeader("Cache-Control", "no-store")
                    }
                session.uri == "/api/capabilities" && session.method == Method.GET -> {
                    val manifest = NativeCapabilities.manifest()
                    NativeDiagnostics.record(
                        level = "INFO",
                        category = "api",
                        component = "capabilities",
                        message = "Native API capability manifest served",
                        fields = mapOf(
                            "schema_version" to NativeCapabilities.SCHEMA_VERSION,
                            "capability_count" to manifest.getJSONArray("capabilities").length()
                        )
                    )
                    json(manifest)
                }
                session.uri == "/api/diagnostics/browser" && session.method == Method.POST ->
                    recordBrowserEvent(session)
                session.uri == "/api/system/telemetry" && session.method == Method.GET ->
                    json(systemTelemetry.snapshot())
                else -> jsonError(Response.Status.NOT_FOUND, "Endpoint not found")
            }
        } catch (error: SecurityException) {
            jsonError(Response.Status.FORBIDDEN, "Android storage permission was revoked")
        } catch (error: Exception) {
            jsonError(Response.Status.INTERNAL_ERROR, error.message ?: "Storage operation failed")
        }
    }


    private fun recordBrowserEvent(session: IHTTPSession): Response {
        val body = try {
            requestBodyParser.jsonBody(session)
        } catch (_: Exception) {
            null
        } ?: return bad("A valid browser event payload is required")
        val event = body.optString("event")
        val allowedEvents = setOf(
            "view_home", "view_files", "view_photos", "view_music", "view_videos",
            "view_documents", "view_search", "view_downloads", "view_host",
            "files_refreshed", "file_upload_started", "file_upload_completed", "file_upload_failed",
            "media_play_requested", "search_submitted", "url_download_added",
            "url_download_action", "index_scan_requested",
            "file_mutation_completed", "file_mutation_failed", "folder_created", "index_page_requested", "index_page_failed", "media_favorite_toggled", "favorites_filter_toggled"
        )
        if (event !in allowedEvents) return bad("Unsupported browser event")
        NativeDiagnostics.record(
            level = "INFO",
            category = "browser",
            component = "web_ui",
            message = "Browser view opened",
            fields = mapOf("event" to event)
        )
        return json(JSONObject().put("ok", true))
    }

    private fun listInternal(relative: String): Response = internalOperations.list(relative)

    private fun serveInternalFile(relative: String, session: IHTTPSession, inline: Boolean): Response =
        internalOperations.serveFile(relative, session, inline)

    private fun fileResponse(file: File, session: IHTTPSession, inline: Boolean): Response =
        fileResponseOperations.serveInternalFile(file, session, inline)

    private fun uploadInternal(relative: String, session: IHTTPSession): Response =
        internalOperations.upload(relative, session)

    private fun mutateInternal(session: IHTTPSession, operation: String): Response =
        internalOperations.mutate(session, operation)

    private fun deleteInternal(relative: String): Response = internalOperations.delete(relative)

    private fun listVolumes(): Response = externalOperations.listVolumes()

    private fun listExternal(volume: String?, relative: String): Response =
        externalOperations.list(volume, relative)

    private fun serveExternalFile(volume: String?, relative: String, session: IHTTPSession): Response =
        fileResponseOperations.serveExternalFile(volume, relative, session)

    private fun uploadExternal(volume: String?, relative: String, session: IHTTPSession): Response =
        externalOperations.upload(volume, relative, session)

    private fun mutateExternal(session: IHTTPSession, operation: String): Response =
        externalOperations.mutate(session, operation)

    private fun deleteExternal(volume: String?, relative: String): Response =
        externalOperations.delete(volume, relative)

    private val mediaMetadataOperations by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeMediaMetadataOperations(
            context = context,
            externalStorage = externalStorage,
            internalFile = ::internalFile,
            bad = ::bad,
            notFound = ::notFound,
            error = ::jsonError,
            json = { value -> json(value) },
            fixedResponse = { mime, bytes, cacheControl ->
                newFixedLengthResponse(Response.Status.OK, mime, ByteArrayInputStream(bytes), bytes.size.toLong())
                    .apply { addHeader("Cache-Control", cacheControl) }
            }
        )
    }

    private fun videoMetadata(volume: String?, relative: String): Response =
        mediaMetadataOperations.videoMetadata(volume, relative)

    private fun audioMetadata(volume: String?, relative: String): Response =
        mediaMetadataOperations.audioMetadata(volume, relative)

    private fun videoThumbnail(volume: String?, relative: String): Response =
        mediaMetadataOperations.videoThumbnail(volume, relative)

    private fun internalFile(relative: String): File? = internalStorage.resolve(relative)

    private fun bad(message: String) = jsonError(Response.Status.BAD_REQUEST, message)
    private fun notFound(message: String) = jsonError(Response.Status.NOT_FOUND, message)
    private fun jsonError(status: Response.Status, message: String) =
        json(JSONObject().put("detail", message), status)
    private fun json(value: JSONObject, status: Response.Status = Response.Status.OK) =
        newFixedLengthResponse(status, "application/json; charset=utf-8", value.toString())

    companion object {
        const val PORT = 8000
        const val USERNAME = "admin"
        private const val STREAM_BUFFER_SIZE = 64 * 1024
    }
}