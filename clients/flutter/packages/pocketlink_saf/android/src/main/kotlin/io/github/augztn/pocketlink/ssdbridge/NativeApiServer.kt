package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.net.Uri
import android.os.Looper
import android.os.Environment
import fi.iki.elonen.NanoHTTPD
import org.json.JSONArray
import org.json.JSONObject
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FilterInputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.io.IOException
import java.util.UUID
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Native replacement for the Termux FastAPI file/storage routes.
 * The listener is bound to all interfaces for Tailscale reachability, while
 * NetworkAccessPolicy rejects cleartext peers outside loopback/Tailscale.
 * The browser shell and health probe are public. Authenticated API/file routes
 * use the configured password verifier; the explicit /share/<token> resource
 * is a read-only bearer capability and still passes the listener peer policy.
 */
internal class NativeApiServer(
    private val context: Context,
    private val credentials: ServerCredentials,
    listenPort: Int = PORT,
    bindHost: String = "0.0.0.0",
    internalRootOverride: File? = null
) : NanoHTTPD(bindHost, listenPort) {
    private val prefs = context.getSharedPreferences("ssd-bridge", Context.MODE_PRIVATE)
    private val mediaShareStore by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        MediaShareTokenStore(MediaSharePreferencesPersistence(prefs))
    }
    private val requestBodyParser = NativeApiRequestBodyParser()
    private val linuxHostingAgentRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeLinuxHostingAgentRoutes(
            store = LinuxHostingAgentCredentialStore(context),
            parseJsonBody = requestBodyParser::jsonBody,
            parseMultipartFile = requestBodyParser::multipartFile,
            json = { value -> json(value) },
            bad = ::bad,
            error = ::jsonError
        )
    }
    private val uploadAdmissionGate = UploadAdmissionGate(maxConcurrentUploads = 2)
    private val apiDeviceTokens by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeApiDeviceTokens(prefs)
    }
    private val apiAuthentication = NativeApiAuthentication(
        credentials::username,
        credentials::verify,
        verifyDeviceToken = apiDeviceTokens::isValid
    )
    private val apiAuthRateLimiter = PeerAuthRateLimiter()
    @Volatile private var webDavListener: NativeWebDavListener? = null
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
    private val webDavRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeWebDavRoutes(
            isEnabled = { prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false) },
            isReadEnabled = { prefs.getBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, true) },
            isWriteEnabled = { prefs.getBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, false) },
            resolveInternal = ::internalFile,
            internalRoot = { internalRoot },
            fileResponse = { file, session ->
                fileResponseOperations.serveInternalFile(file, session, inline = true)
            },
            mimeFor = fileResponseOperations::mimeFor,
            markMediaIndexDirty = ::markMediaIndexDirty,
            mutationLock = StorageMutationCoordinator.lock
        )
    }
    private val webDavVolumeRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeWebDavVolumeRoutes(
            isEnabled = { prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false) },
            isReadEnabled = { prefs.getBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, true) },
            resolveRoot = { volume -> externalStorage.root(volume) },
            fileResponse = { volume, relative, session ->
                serveExternalFile(volume, relative, session)
            },
            mimeFor = fileResponseOperations::mimeFor,
            isWriteEnabled = { prefs.getBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, false) },
            openOutputStream = { document -> context.contentResolver.openOutputStream(document.uri, "w") },
            markMediaIndexDirty = ::markMediaIndexDirty,
            mutationLock = StorageMutationCoordinator.lock,
            resolvedFileResponse = fileResponseOperations::serveExternalDocument
        )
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
    private val aiRuntimeRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        HostAiRuntimeApiRoutes(
            context = context,
            json = { value -> json(value) },
            bad = ::bad,
            error = ::jsonError,
            parseJsonBody = requestBodyParser::jsonBody
        )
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
    private val hostingRegistryDelegate = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        HostingRegistry(context)
    }
    private val hostingRegistry by hostingRegistryDelegate
    private val hostingDeploymentManagerDelegate = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        StaticSiteDeploymentManager(context, hostingRegistry)
    }
    private val hostingDeploymentManager by hostingDeploymentManagerDelegate
    private val hostingSecretStore by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        HostingSecretStore(context)
    }
    private val hostingTerminalRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        HostingTerminalApiRoutes(
            context = context,
            registry = hostingRegistry,
            parseJsonBody = { session -> requestBodyParser.jsonBody(session, 256L * 1024L) },
            jsonResponse = { value -> json(value) }
        )
    }
    private val hostingApiRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        HostingApiRoutes(
            registry = hostingRegistry,
            deploymentManager = hostingDeploymentManager,
            secretStore = hostingSecretStore,
            githubSource = GitHubStaticSiteSource(),
            temporaryDirectory = File(context.cacheDir, "hosting-github"),
            parseJsonBody = { session -> requestBodyParser.jsonBody(session, 64L * 1024L) },
            parseMultipartFile = requestBodyParser::multipartFile,
            jsonResponse = { value -> json(value) }
        )
    }
    private val mcpApprovalCoordinator by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        McpApprovalCoordinator()
    }
    private val mcpGateway by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        McpGateway(listOf(
            McpGateway.Tool(
                name = "get_device_status",
                description = "Read Android device, CPU, memory, storage, and battery telemetry.",
                handler = { _ -> systemTelemetry.snapshot() }
            ),
            McpGateway.Tool(
                name = "get_media_index_status",
                description = "Read redacted media index progress without exposing file paths or starting a scan.",
                handler = { _ ->
                    val status = mediaIndex.status(includeDatabaseStats = false)
                    JSONObject()
                        .put("state", status.optString("state"))
                        .put("scanned", status.optLong("scanned"))
                        .put("scanned_directories", status.optLong("scanned_directories"))
                        .put("indexed_count", status.optLong("indexed_count"))
                        .put("skipped", status.optLong("skipped"))
                        .put("last_successful_at", status.optLong("last_successful_at"))
                        .put("scan_trigger", status.optString("scan_trigger"))
                        .put("elapsed_ms", status.optLong("elapsed_ms"))
                }
            ),
            McpGateway.Tool(
                name = "get_ai_runtime_status",
                description = "Read local AI runtime availability and loaded-model state without exposing diagnostics.",
                handler = { _ ->
                    val runtime = HostAiRuntimeManager.snapshot(context)
                    JSONObject()
                        .put("available", runtime["available"])
                        .put("loaded", runtime["loaded"])
                        .put("state", runtime["state"])
                        .put("model", runtime["model"] ?: JSONObject.NULL)
                        .put("available_memory_bytes", runtime["available_memory_bytes"])
                        .put("low_memory", runtime["low_memory"])
                }
            ),
            McpGateway.Tool(
                name = "get_hosting_status",
                description = "Read Android static hosting application and release health. Does not expose paths, source URLs, or secrets.",
                handler = { _ ->
                    val apps = hostingRegistry.list(100)
                    val items = JSONArray()
                    var deployedCount = 0
                    var healthyStaticCount = 0
                    var missingStaticCount = 0
                    var retainedReleaseCount = 0
                    var retainedExpandedBytes = 0L
                    apps.forEach { app ->
                        val releases = hostingDeploymentManager.releases(app.id)
                        val activeId = hostingDeploymentManager.activeReleaseId(app.id)
                        val active = releases.firstOrNull { it.id == activeId }
                        val activeAvailable = active != null &&
                            hostingDeploymentManager.activeDirectory(app.id)?.isDirectory == true
                        if (app.state == HostingAppState.DEPLOYED) deployedCount++
                        if (app.runtime == HostingRuntime.STATIC && app.state == HostingAppState.DEPLOYED) {
                            if (activeAvailable) healthyStaticCount++ else missingStaticCount++
                        }
                        retainedReleaseCount += releases.size
                        retainedExpandedBytes += releases.sumOf { it.expandedBytes }
                        items.put(JSONObject()
                            .put("id", app.id)
                            .put("name", app.name)
                            .put("slug", app.slug)
                            .put("runtime", app.runtime.wireValue)
                            .put("workload_type", app.workloadType.wireValue)
                            .put("source_type", app.sourceType.wireValue)
                            .put("state", app.state.wireValue)
                            .put("updated_at", app.updatedAt)
                            .put("active_release", if (active == null) JSONObject.NULL else JSONObject()
                                .put("id", active.id)
                                .put("available", activeAvailable)
                                .put("file_count", active.fileCount)
                                .put("expanded_bytes", active.expandedBytes)
                                .put("created_at", active.createdAt))
                        )
                    }
                    JSONObject()
                        .put("platform", "android")
                        .put("sampled_at_ms", System.currentTimeMillis())
                        .put("application_count", apps.size)
                        .put("deployed_application_count", deployedCount)
                        .put("healthy_static_application_count", healthyStaticCount)
                        .put("missing_static_release_count", missingStaticCount)
                        .put("retained_release_count", retainedReleaseCount)
                        .put("retained_release_expanded_bytes", retainedExpandedBytes)
                        .put("process_execution_available", false)
                        .put("per_application_resource_enforcement_available", false)
                        .put("applications", items)
                }
            ),
            McpGateway.Tool(
                name = "get_webdav_status",
                description = "Read WebDAV service and permission state without exposing storage paths.",
                handler = { _ ->
                    JSONObject()
                        .put("enabled", prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false))
                        .put("read_enabled", prefs.getBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, true))
                        .put("write_enabled", prefs.getBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, false))
                        .put("port", NativeApiServer.WEBDAV_PORT)
                        .put("path", NativeWebDavRoutes.DAV_ROOT)
                }
            ),
            McpGateway.Tool(
                name = "get_media_transcode_jobs",
                description = "Read media transcoding job state and progress without exposing file paths.",
                handler = { _ ->
                    val items = JSONArray()
                    if (mediaTranscodeManagerDelegate.isInitialized()) {
                        mediaTranscodeManager.list().forEach { job ->
                            items.put(JSONObject()
                                .put("id", job.id)
                                .put("state", job.state)
                                .put("progress", job.progress)
                                .put("created_at_ms", job.createdAtEpochMs)
                                .put("updated_at_ms", job.updatedAtEpochMs))
                        }
                    }
                    JSONObject().put("items", items)
                }
            ),
            McpGateway.Tool(
                name = "request_media_transcode",
                description = "Queue an H.264/AAC media conversion. Requires explicit owner approval and the Host transcoding setting to be enabled.",
                inputSchema = JSONObject()
                    .put("type", "object")
                    .put("properties", JSONObject()
                        .put("path", JSONObject().put("type", "string").put("minLength", 1).put("maxLength", 1024))
                        .put("volume", JSONObject().put("type", "string").put("minLength", 1).put("maxLength", 128)))
                    .put("required", JSONArray().put("path"))
                    .put("additionalProperties", false),
                readOnly = false,
                handler = { arguments ->
                    check(prefs.getBoolean(TRANSCODING_ENABLED_KEY, false)) {
                        "Optional transcoding is disabled in Host settings"
                    }
                    val path = arguments.getString("path")
                    val volume = arguments.optString("volume").takeIf { arguments.has("volume") }
                    val sourceUri: Uri
                    val sourceSize: Long
                    val modifiedAt: Long
                    val sourceVolume = volume ?: "internal"
                    if (volume == null) {
                        val file = internalFile(path) ?: throw IllegalArgumentException("Source file not found")
                        require(file.isFile && file.canRead()) { "Only readable files can be transcoded" }
                        sourceUri = Uri.fromFile(file)
                        sourceSize = file.length()
                        modifiedAt = file.lastModified()
                    } else {
                        val root = externalStorage.root(volume) ?: throw IllegalArgumentException("Storage volume is unavailable")
                        val document = externalStorage.resolveDocument(root, path)
                            ?: throw IllegalArgumentException("Source file not found")
                        require(document.isFile && document.canRead()) { "Only readable files can be transcoded" }
                        sourceUri = document.uri
                        sourceSize = document.length()
                        modifiedAt = document.lastModified()
                    }
                    val sourceVersion = if (modifiedAt > 0L) modifiedAt.toString()
                        else "uncached-${UUID.randomUUID()}"
                    val job = mediaTranscodeManager.enqueue(
                        sourceUri = sourceUri,
                        sourceIdentity = "$sourceVolume:$path:$sourceVersion:$sourceSize",
                        inputSizeBytes = sourceSize
                    )
                    JSONObject()
                        .put("accepted", true)
                        .put("id", job.id)
                        .put("state", job.state)
                        .put("progress", job.progress)
                        .put("created_at_ms", job.createdAtEpochMs)
                        .put("updated_at_ms", job.updatedAtEpochMs)
                },
                risk = McpGateway.Risk.SENSITIVE
            ),
            McpGateway.Tool(
                name = "request_media_index_scan",
                description = "Request a full media index scan. Requires explicit approval in the PocketLink Host UI.",
                readOnly = false,
                handler = { _ ->
                    mediaIndex.requestScan(force = true, trigger = "mcp_approved")
                    JSONObject().put("accepted", true).put("status", "queued")
                },
                risk = McpGateway.Risk.SENSITIVE
            )
        ), approvals = mcpApprovalCoordinator, audit = { event ->
            NativeDiagnostics.record(
                level = if (event.outcome == "succeeded") "INFO" else "WARN",
                category = "security",
                component = "mcp_gateway",
                message = "MCP tool call ${event.outcome}",
                fields = mapOf(
                    "tool" to event.toolName,
                    "risk" to event.risk?.name,
                    "client_authenticated" to event.clientAuthenticated,
                    "outcome" to event.outcome
                )
            )
        })
    }

    private val mcpClientIdentityStore by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        McpClientIdentityStore(context)
    }
    private val mcpHttpEndpoint by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        McpHttpEndpoint(
            authenticator = McpBearerAuthenticator(mcpClientIdentityStore),
            dispatch = { request, principal ->
                mcpGateway.handle(request, principal.clientId, principal.scopes)
            }
        )
    }

    /** In-process Flutter bridge; network mutation tools still require authenticated paired clients. */
    fun handleMcpRequest(request: JSONObject): JSONObject? = mcpGateway.handle(request)

    fun mcpPendingApprovals(): List<Map<String, Any?>> =
        mcpApprovalCoordinator.listPendingApprovals().map { request ->
            mapOf(
                "id" to request.id,
                "clientId" to request.clientId,
                "toolName" to request.toolName,
                "arguments" to request.arguments.toString(),
                "createdAtElapsedMillis" to request.createdAtElapsedMillis,
                "expiresAtElapsedMillis" to request.expiresAtElapsedMillis,
                "approved" to (request.approvalGrantId != null)
            )
        }

    fun approveMcpApproval(requestId: String): Boolean =
        mcpApprovalCoordinator.approvePendingRequest(requestId, approvedOnDevice = true) != null

    fun rejectMcpApproval(requestId: String): Boolean =
        mcpApprovalCoordinator.rejectPendingRequest(requestId)

    fun revokeMcpClient(clientId: String): Boolean {
        mcpApprovalCoordinator.revokeClient(clientId)
        val revoked = mcpClientIdentityStore.revoke(clientId)
        if (revoked && mcpClientIdentityStore.listClients().isEmpty()) {
            check(prefs.edit().putBoolean(MCP_ENABLED_KEY, false).commit()) {
                "Could not disable MCP after the last client was revoked."
            }
        }
        return revoked
    }

    fun mcpServerStatus(): Map<String, Any?> {
        val pairedCount = mcpClientIdentityStore.listClients().size
        return mapOf(
            "enabled" to (prefs.getBoolean(MCP_ENABLED_KEY, false) && pairedCount > 0),
            "pairedClientCount" to pairedCount,
            "endpointPath" to "/mcp",
            "port" to PORT,
            "tailscaleAddresses" to NetworkAccessPolicy.tailscaleAddresses(),
            "transport" to "Streamable HTTP",
            "protocolVersions" to listOf("2025-03-26", "2025-06-18")
        )
    }

    fun setMcpServerEnabled(enabled: Boolean): Map<String, Any?> {
        if (enabled && mcpClientIdentityStore.listClients().isEmpty()) {
            throw IllegalStateException("Pair at least one MCP client before enabling the server.")
        }
        check(prefs.edit().putBoolean(MCP_ENABLED_KEY, enabled).commit()) {
            "Could not save MCP server state."
        }
        return mcpServerStatus()
    }

    private fun handleMcpHttpRequest(session: IHTTPSession): Response {
        if (!prefs.getBoolean(MCP_ENABLED_KEY, false)) {
            return jsonError(Response.Status.NOT_FOUND, "The MCP server is off. Enable it in Host Settings.")
        }
        if (!McpHttpEndpoint.originAllowed(session.headers["origin"])) {
            return jsonError(Response.Status.FORBIDDEN, "Cross-origin MCP requests are not allowed")
        }
        val pairedClients = runCatching { mcpClientIdentityStore.listClients() }.getOrElse {
            return jsonError(Response.Status.SERVICE_UNAVAILABLE, "MCP client registry is unavailable")
        }
        if (pairedClients.isEmpty()) {
            return jsonError(Response.Status.NOT_FOUND, "Pair an MCP client in Host Security & Access first")
        }
        if (session.method != Method.POST) {
            return newFixedLengthResponse(
                Response.Status.METHOD_NOT_ALLOWED,
                "application/json; charset=utf-8",
                JSONObject().put("detail", "MCP accepts POST requests only").toString()
            ).apply { addHeader("Allow", "POST") }
        }
        val contentLength = session.headers["content-length"]?.toLongOrNull()
            ?: return newFixedLengthResponse(
                Response.Status.LENGTH_REQUIRED,
                "application/json; charset=utf-8",
                JSONObject().put("detail", "MCP requests must include Content-Length").toString()
            )
        if (contentLength <= 0) {
            return newFixedLengthResponse(
                Response.Status.BAD_REQUEST,
                "application/json; charset=utf-8",
                JSONObject().put("detail", "MCP request body must not be empty").toString()
            )
        }
        if (contentLength > McpHttpEndpoint.MAX_REQUEST_CHARS) {
            return newFixedLengthResponse(
                Response.Status.PAYLOAD_TOO_LARGE,
                "application/json; charset=utf-8",
                JSONObject().put("detail", "MCP request body exceeds the 256 KiB limit").toString()
            )
        }
        val accept = session.headers["accept"].orEmpty()
        if (accept.isNotBlank() && !accept.split(',').any { it.trim().startsWith("application/json", ignoreCase = true) }) {
            return newFixedLengthResponse(
                Response.Status.NOT_ACCEPTABLE,
                "application/json; charset=utf-8",
                JSONObject().put("detail", "MCP clients must accept application/json responses").toString()
            )
        }
        val contentType = session.headers["content-type"].orEmpty()
        if (!contentType.startsWith("application/json", ignoreCase = true)) {
            return newFixedLengthResponse(
                Response.Status.UNSUPPORTED_MEDIA_TYPE,
                "application/json; charset=utf-8",
                JSONObject().put("detail", "MCP requests must use application/json").toString()
            )
        }
        val body = requestBodyParser.jsonBody(
            session,
            McpHttpEndpoint.MAX_REQUEST_CHARS.toLong()
        ) ?: return newFixedLengthResponse(
            Response.Status.BAD_REQUEST,
            "application/json; charset=utf-8",
            JSONObject().put("detail", "Invalid or oversized MCP JSON-RPC request").toString()
        )

        val result = mcpHttpEndpoint.handle(
            authorizationHeader = session.headers["authorization"],
            rawBody = body.toString(),
            protocolVersionHeader = session.headers["mcp-protocol-version"],
            originHeader = session.headers["origin"],
            remotePeer = session.remoteIpAddress
        )
        val status = Response.Status.lookup(result.statusCode) ?: Response.Status.INTERNAL_ERROR
        val response = newFixedLengthResponse(
            status,
            "application/json; charset=utf-8",
            result.body?.toString().orEmpty()
        )
        result.body?.optJSONObject("result")?.optString("protocolVersion")
            ?.takeIf { it.isNotBlank() }
            ?.let { response.addHeader("MCP-Protocol-Version", it) }
        result.retryAfterSeconds?.let { response.addHeader("Retry-After", it.toString()) }
        response.addHeader("Cache-Control", "no-store")
        response.addHeader("X-Content-Type-Options", "nosniff")
        return response
    }

    private val mediaIndexRoutes by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        MediaIndexApiRoutes(
            mediaIndex,
            jsonResponse = { value -> json(value) },
            badRequest = { message -> bad(message) },
            formatDate = { timestamp -> fileMetadata.formatDate(timestamp) }
        )
    }

    private val dlnaServerDelegate = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        val udn = prefs.getString("dlna_udn", null) ?: UUID.randomUUID().toString().also {
            check(prefs.edit().putString("dlna_udn", it).commit()) { "Could not persist the DLNA device identity." }
        }
        DlnaServer(
            context = context,
            udn = udn,
            browse = ::browseDlna,
            serveMedia = ::serveDlnaMedia
        )
    }
    private val dlnaServer by dlnaServerDelegate

    private val mediaTranscodeManagerDelegate = lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        MediaTranscodeManager(context)
    }
    private val mediaTranscodeManager by mediaTranscodeManagerDelegate

    private fun withUploadAdmission(block: () -> Response): Response {
        if (!uploadAdmissionGate.tryAcquire()) {
            val tooManyRequests = Response.Status.lookup(429) ?: Response.Status.SERVICE_UNAVAILABLE
            return jsonError(tooManyRequests, "Too many uploads are already in progress. Retry shortly.")
                .apply { addHeader("Retry-After", "2") }
        }
        return try {
            block()
        } finally {
            uploadAdmissionGate.release()
        }
    }

    private fun aiModelsResponse(): Response {
        val runtime = HostAiRuntimeManager.snapshot(context)
        val models = JSONArray()
        if (runtime["loaded"] == true) {
            val name = runtime["model"]?.toString().orEmpty()
            if (name.isNotBlank()) {
                models.put(JSONObject()
                    .put("id", name)
                    .put("object", "model")
                    .put("owned_by", "pocketlink"))
            }
        }
        return json(JSONObject().put("object", "list").put("data", models))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun aiChatCompletion(session: IHTTPSession): Response {
        val contentLength = session.headers["content-length"]?.toLongOrNull()
        if (contentLength != null && contentLength > MAX_AI_REQUEST_BYTES) {
            return jsonError(Response.Status.PAYLOAD_TOO_LARGE, "The chat request exceeds the 256 KiB limit")
        }
        val body = try {
            requestBodyParser.jsonBody(session)
        } catch (_: Exception) {
            null
        } ?: return bad("A valid chat completion JSON body is required")
        val messagesJson = body.optJSONArray("messages")
            ?: return bad("The messages array is required")
        if (messagesJson.length() !in 1..64) return bad("Between 1 and 64 messages are supported")

        val messages = ArrayList<NativeLlamaRuntime.ChatMessage>(messagesJson.length())
        var totalCharacters = 0
        for (index in 0 until messagesJson.length()) {
            val item = messagesJson.optJSONObject(index) ?: return bad("Each chat message must be an object")
            val role = item.optString("role")
            val content = item.opt("content") as? String
                ?: return bad("Only text chat message content is supported")
            if (role !in setOf("system", "user", "assistant")) {
                return bad("Unsupported chat role: $role")
            }
            totalCharacters += role.length + content.length
            if (content.length > 32_768 || totalCharacters > 32_768) {
                return bad("The combined chat history exceeds 32,768 characters")
            }
            messages.add(NativeLlamaRuntime.ChatMessage(role, content))
        }
        if (messages.last().role != "user") return bad("The final chat message must be from the user")

        val runtime = HostAiRuntimeManager.snapshot(context)
        if (runtime["loaded"] != true) {
            return jsonError(Response.Status.CONFLICT, "Load a GGUF model on the Host before chatting")
        }
        val loadedModel = runtime["model"]?.toString().orEmpty()
        val requestedModel = body.optString("model").trim()
        if (requestedModel.isNotEmpty() && requestedModel != loadedModel && requestedModel != "local") {
            return jsonError(Response.Status.NOT_FOUND, "The requested model is not loaded on this Host")
        }
        val maxTokens = body.optInt("max_tokens", 256)
        if (maxTokens !in 1..1024) return bad("max_tokens must be between 1 and 1024")
        val streaming = body.optBoolean("stream", false)
        NativeDiagnostics.record(
            level = "INFO",
            category = "ai",
            component = "local_ai_chat",
            message = "Local AI chat request accepted",
            fields = mapOf(
                "model" to loadedModel,
                "message_count" to messages.size,
                "prompt_characters" to totalCharacters,
                "max_tokens" to maxTokens,
                "streaming" to streaming
            )
        )
        return if (streaming) {
            streamAiChat(messages, loadedModel, maxTokens)
        } else {
            completeAiChat(messages, loadedModel, maxTokens)
        }
    }

    private fun streamAiChat(
        messages: List<NativeLlamaRuntime.ChatMessage>,
        model: String,
        maxTokens: Int
    ): Response {
        val input = PipedInputStream(STREAM_BUFFER_SIZE)
        val output = PipedOutputStream(input)
        val id = "chatcmpl-" + UUID.randomUUID().toString().replace("-", "")
        val created = System.currentTimeMillis() / 1000L
        try {
            val accepted = HostAiRuntimeManager.generate(
                messages = messages,
                maxTokens = maxTokens,
                onToken = { token ->
                    val delta = JSONObject().put("content", token)
                    writeSse(output, chatChunk(id, created, model, delta, JSONObject.NULL))
                }
            ) { generated, error ->
                NativeDiagnostics.record(
                    level = if (error == null) "INFO" else "ERROR",
                    category = "ai",
                    component = "local_ai_chat",
                    message = if (error == null) "Local AI generation completed" else "Local AI generation failed",
                    fields = mapOf(
                        "model" to model,
                        "output_characters" to (generated?.length ?: 0),
                        "error_type" to error?.javaClass?.simpleName
                    )
                )
                try {
                    if (error != null) {
                        writeSse(output, JSONObject().put("error", JSONObject()
                            .put("message", error.message ?: "Local AI generation failed")
                            .put("type", "server_error")))
                    } else {
                        writeSse(output, chatChunk(id, created, model, JSONObject(), "stop"))
                        output.write("data: [DONE]\n\n".toByteArray(Charsets.UTF_8))
                        output.flush()
                    }
                } catch (_: IOException) {
                    // The client disconnected; generation will finish or be cancelled independently.
                } finally {
                    runCatching { output.close() }
                }
            }
            if (!accepted) {
                runCatching { output.close() }
                runCatching { input.close() }
                return jsonError(
                    Response.Status.CONFLICT,
                    "A local AI generation is already in progress. Retry when it finishes."
                )
            }
        } catch (error: Exception) {
            NativeDiagnostics.record(
                level = "ERROR",
                category = "ai",
                component = "local_ai_chat",
                message = "Local AI streaming response could not start",
                fields = mapOf("error_type" to error.javaClass.simpleName)
            )
            runCatching { output.close() }
            runCatching { input.close() }
            return jsonError(Response.Status.INTERNAL_ERROR, error.message ?: "Could not start local AI generation")
        }
        return DisconnectSafeResponse.chunked(
            Response.Status.OK,
            "text/event-stream; charset=utf-8",
            input
        ).apply {
            addHeader("Cache-Control", "no-cache, no-store")
            addHeader("X-Accel-Buffering", "no")
        }
    }

    private fun completeAiChat(
        messages: List<NativeLlamaRuntime.ChatMessage>,
        model: String,
        maxTokens: Int
    ): Response {
        val latch = CountDownLatch(1)
        val generated = AtomicReference<String?>()
        val failure = AtomicReference<Throwable?>()
        val accepted = HostAiRuntimeManager.generate(messages, maxTokens, onToken = {}) { output, error ->
            generated.set(output)
            failure.set(error)
            latch.countDown()
        }
        if (!accepted) {
            return jsonError(
                Response.Status.CONFLICT,
                "A local AI generation is already in progress. Retry when it finishes."
            )
        }
        if (!latch.await(3, TimeUnit.MINUTES)) {
            NativeLlamaRuntime.cancel()
            return jsonError(Response.Status.INTERNAL_ERROR, "Local AI generation timed out")
        }
        failure.get()?.let { error ->
            return jsonError(Response.Status.INTERNAL_ERROR, error.message ?: "Local AI generation failed")
        }
        val content = generated.get().orEmpty()
        val choice = JSONObject()
            .put("index", 0)
            .put("message", JSONObject().put("role", "assistant").put("content", content))
            .put("finish_reason", "stop")
        return json(JSONObject()
            .put("id", "chatcmpl-" + UUID.randomUUID().toString().replace("-", ""))
            .put("object", "chat.completion")
            .put("created", System.currentTimeMillis() / 1000L)
            .put("model", model)
            .put("choices", JSONArray().put(choice)))
    }

    private fun chatChunk(
        id: String,
        created: Long,
        model: String,
        delta: JSONObject,
        finishReason: Any
    ): JSONObject = JSONObject()
        .put("id", id)
        .put("object", "chat.completion.chunk")
        .put("created", created)
        .put("model", model)
        .put("choices", JSONArray().put(JSONObject()
            .put("index", 0)
            .put("delta", delta)
            .put("finish_reason", finishReason)))

    private fun writeSse(output: PipedOutputStream, value: JSONObject) {
        output.write("data: ${value}\n\n".toByteArray(Charsets.UTF_8))
        output.flush()
    }

    private fun markMediaIndexDirty() {
        if (mediaIndexDelegate.isInitialized()) mediaIndex.markDirty()
    }

    fun ensureMediaIndexStarted() = mediaIndex.ensureStarted()


    fun webDavServerStatus(): Map<String, Any?> = mapOf(
        "enabled" to prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false),
        "running" to (webDavListener?.isAlive() == true),
        "port" to WEBDAV_PORT,
        "path" to NativeWebDavRoutes.DAV_ROOT,
        "mode" to if (prefs.getBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, false)) "read_write" else "read_only",
        "read_enabled" to prefs.getBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, true),
        "write_enabled" to prefs.getBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, false),
        "access" to "localhost_or_tailscale"
    )

    fun setWebDavReadEnabled(enabled: Boolean): Map<String, Any?> {
        check(prefs.edit().putBoolean(NativeWebDavRoutes.READ_ENABLED_PREFERENCE, enabled).commit()) {
            "Could not save WebDAV read permission."
        }
        return webDavServerStatus()
    }

    fun setWebDavWriteEnabled(enabled: Boolean): Map<String, Any?> {
        check(prefs.edit().putBoolean(NativeWebDavRoutes.WRITE_ENABLED_PREFERENCE, enabled).commit()) {
            "Could not save WebDAV write permission."
        }
        return webDavServerStatus()
    }

    fun setWebDavEnabled(enabled: Boolean): Map<String, Any?> {
        val previous = prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false)
        check(prefs.edit().putBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, enabled).commit()) {
            "Could not save WebDAV settings."
        }
        try {
            syncWebDavServer()
        } catch (error: Exception) {
            check(prefs.edit().putBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, previous).commit()) {
                "WebDAV failed to start and its previous setting could not be restored."
            }
            runCatching { syncWebDavServer() }
            throw error
        }
        return webDavServerStatus()
    }

    fun restoreWebDavServer() {
        if (!prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false)) return
        try {
            syncWebDavServer()
        } catch (error: Exception) {
            check(prefs.edit().putBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false).commit()) {
                "WebDAV failed to restore and its enabled setting could not be cleared."
            }
            throw error
        }
    }

    fun syncWebDavServer() {
        if (!prefs.getBoolean(NativeWebDavRoutes.ENABLED_PREFERENCE, false)) {
            closeWebDavServer()
            return
        }
        if (webDavListener?.isAlive() == true) return
        closeWebDavServer()
        val listener = NativeWebDavListener(
            port = WEBDAV_PORT,
            authenticate = { headers -> apiAuthentication.isAuthorized(headers) },
            rateLimiter = apiAuthRateLimiter,
            serveRoutes = { session ->
                webDavRoutes.serve(session) ?: webDavVolumeRoutes.serve(session)
                    ?: NanoHTTPD.newFixedLengthResponse(
                        NanoHTTPD.Response.Status.NOT_FOUND,
                        "text/plain; charset=utf-8",
                        "WebDAV resource not found"
                    )
            }
        )
        listener.start()
        check(listener.isAlive()) { "WebDAV listener did not become active on port $WEBDAV_PORT." }
        webDavListener = listener
    }

    fun closeWebDavServer() {
        webDavListener?.stop()
        webDavListener = null
    }


    fun ensureServerDownloadsStarted() {
        serverDownloads.start()
    }

    fun closeServerDownloads() {
        if (serverDownloadsDelegate.isInitialized()) serverDownloads.close()
    }

    fun closeHostingRegistry() {
        if (hostingRegistryDelegate.isInitialized()) hostingRegistry.close()
        if (hostingDeploymentManagerDelegate.isInitialized()) hostingDeploymentManager.close()
    }

    fun closeMediaIndex() {
        if (mediaIndexDelegate.isInitialized()) mediaIndex.close()
    }

    fun mediaIndexStatus(): String {
        mediaIndex.ensureStarted()
        return mediaIndex.status().toString()
    }

    fun mediaIndexSettings(): String = mediaIndex.automaticSettings().toString()

    fun mediaIndexSources(): String = mediaIndex.sources().toString()

    fun mediaIndexMedia(category: String, query: String, limit: Int, offset: Int): String {
        require(category in setOf("music", "video", "photo")) { "Invalid media category" }
        val safeLimit = limit.coerceIn(1, 100)
        val safeOffset = offset.coerceAtLeast(0)
        mediaIndex.ensureStarted()
        val items = JSONArray()
        mediaIndex.media(category, query, safeLimit, safeOffset).forEach { item ->
            items.put(JSONObject()
                .put("volume", item.volume).put("path", item.path).put("name", item.name)
                .put("type", item.type).put("size", item.size)
                .put("modified", fileMetadata.formatDate(item.modified)).put("mime", item.mime)
                .put("category", item.category).put("title", item.title).put("artist", item.artist)
                .put("album", item.album).put("duration_ms", item.durationMs)
                .put("metadata_scanned", item.metadataScanned).put("width", item.width)
                .put("height", item.height).put("rotation_degrees", item.rotationDegrees)
                .put("orientation", item.orientation))
        }
        return JSONObject().put("items", items)
            .put("total_count", mediaIndex.mediaCount(category, query))
            .put("limit", safeLimit).put("offset", safeOffset).toString()
    }

    fun configureMediaIndexSource(
        volume: String,
        enabled: Boolean?,
        excludedPath: String?,
        excluded: Boolean?
    ): String = mediaIndex.configureSource(volume, enabled, excludedPath, excluded).toString()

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

    fun serverDownloadJobs(): String {
        serverDownloads.start()
        return serverDownloads.list().toString()
    }

    fun enqueueAiModelDownload(rawUrl: String, rawFilename: String): JSONObject {
        val url = rawUrl.trim()
        require(url.startsWith("https://", ignoreCase = true)) {
            "GGUF model downloads must use HTTPS."
        }
        val filename = aiModelStore.validateModelFileName(rawFilename.trim())
        aiModelStore.ensureDirectory()
        return serverDownloads.enqueue(
            url,
            HostAiModelStore.DIRECTORY_RELATIVE_PATH,
            filename,
            requireHttps = true
        )
    }

    override fun serve(session: IHTTPSession): Response {
        // The native listener is cleartext HTTP. Trust only loopback or peers
        // using loopback or Tailscale source-address ranges (not interface identity).
        if (!NetworkAccessPolicy.allowsCleartextPeer(session.remoteIpAddress)) {
            return jsonError(
                Response.Status.FORBIDDEN,
                "Cleartext access is limited to localhost and Tailscale peers"
            )
        }
        if (session.uri == "/api/auth/config" && session.method == Method.GET) {
            return json(JSONObject().put("username", credentials.username()))
                .apply { addHeader("Cache-Control", "no-store") }
        }
        if (session.uri == "/health" && session.method == Method.GET) {
            return json(JSONObject().put("status", "ok").put("service", "pocketlink-native"))
        }
        // Share URLs are bearer-token capabilities. They bypass Host password auth,
        // but never bypass the listener peer policy above. Public exposure is intended
        // through an explicitly configured local tunnel, not by opening port 8000.
        if ((session.method == Method.GET || session.method == Method.HEAD) && session.uri.startsWith("/share/")) {
            return servePublicMediaShare(session)
        }
        if (session.uri == "/mcp") {
            return handleMcpHttpRequest(session)
        }
        // The browser shell is public so a client can reach the login form.
        // Every API and file operation remains behind the existing password verifier.
        if ((session.uri == "/" || session.uri == "/login") && session.method == Method.GET) {
            return NativeWebUi.response()
        }
        // Fetch Metadata is supplied by browsers and is not emitted by native clients.
        // Reject cross-site requests before cookie or cached Basic credentials can authorize them.
        if (NativeBrowserRequestPolicy.isUntrustedBrowserRequest(session.headers)) {
            return jsonError(Response.Status.FORBIDDEN, "Cross-site browser requests are not allowed.")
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
        val browserAuthorized = browserSessions.isValid(cookieHeader)
        val authorizationHeader = session.headers["authorization"]
        val hasPasswordCredentials = authorizationHeader?.let {
            it.startsWith("Basic ", ignoreCase = true) ||
                it.startsWith("Bearer ", ignoreCase = true)
        } == true
        val attemptReserved = !browserAuthorized && hasPasswordCredentials &&
            apiAuthRateLimiter.tryBeginAttempt(session.remoteIpAddress)
        if (!browserAuthorized && hasPasswordCredentials && !attemptReserved) {
            val remaining = apiAuthRateLimiter.remainingCooldownMillis(session.remoteIpAddress)
            val retryAfter = ((remaining + 999) / 1000).coerceAtLeast(1)
            val tooManyRequests = Response.Status.lookup(429) ?: Response.Status.SERVICE_UNAVAILABLE
            return jsonError(tooManyRequests, "Too many failed authentication attempts. Retry later.")
                .apply { addHeader("Retry-After", retryAfter.toString()) }
        }
        val basicAuthorized = try {
            !browserAuthorized && apiAuthentication.isAuthorized(session.headers)
        } catch (error: Exception) {
            if (attemptReserved) apiAuthRateLimiter.recordFailure(session.remoteIpAddress)
            throw error
        }
        if (!basicAuthorized && !browserAuthorized) {
            if (attemptReserved) apiAuthRateLimiter.recordFailure(session.remoteIpAddress)
            return jsonError(Response.Status.UNAUTHORIZED, "Unauthorized")
                .apply { addHeader("WWW-Authenticate", "Basic realm=\"PocketLink\"") }
        }
        if (basicAuthorized) apiAuthRateLimiter.recordSuccess(session.remoteIpAddress)

        return try {
            val query = session.parameters.mapValues { (_, values) -> values.firstOrNull().orEmpty() }
            val path = query["path"].orEmpty()
            val deviceTokenAuthorized = apiAuthentication.isDeviceToken(session.headers)
            if (session.uri == "/api/auth/devices") {
                if (deviceTokenAuthorized) {
                    return jsonError(Response.Status.FORBIDDEN, "A device credential cannot manage other device credentials.")
                }
                return when (session.method) {
                    Method.GET -> json(JSONObject().put("devices", apiDeviceTokens.list()))
                        .apply { addHeader("Cache-Control", "no-store") }
                    Method.POST -> try {
                        val issued = apiDeviceTokens.issue(query["label"].orEmpty())
                        json(issued).apply { addHeader("Cache-Control", "no-store") }
                    } catch (error: IllegalStateException) {
                        jsonError(Response.Status.CONFLICT, error.message ?: "Could not issue a device credential")
                    }
                    Method.DELETE -> {
                        val id = query["id"].orEmpty()
                        if (id.isBlank()) bad("A device credential id is required")
                        else json(JSONObject().put("revoked", apiDeviceTokens.revoke(id)))
                            .apply { addHeader("Cache-Control", "no-store") }
                    }
                    else -> jsonError(Response.Status.METHOD_NOT_ALLOWED, "Unsupported device credential operation")
                }
            }
            if (session.uri == "/api/remote/cloudflare" && session.method == Method.GET) {
                val tunnel = CloudflareEdgeTunnel.getInstance(context)
                val config = tunnel.configSnapshot()
                val status = tunnel.statusSnapshot()
                return json(JSONObject()
                    .put("worker_url", config["workerUrl"])
                    .put("has_secret", config["hasSecret"])
                    .put("auto_start", config["autoStart"])
                    .put("mode", config["mode"])
                    .put("status", JSONObject(status))
                ).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/remote/cloudflare/config" && session.method == Method.POST) {
                val body = requestBodyParser.jsonBody(session)
                    ?: return bad("A JSON Cloudflare settings body is required")
                val mode = body.optString("mode", "permanent")
                val workerUrl = body.optString("worker_url")
                val secret = body.optString("secret")
                val autoStart = body.opt("auto_start")
                if (autoStart !is Boolean) return bad("auto_start must be a boolean")
                return try {
                    val config = CloudflareEdgeTunnel.getInstance(context)
                        .saveConfig(workerUrl, secret, autoStart, mode)
                    json(JSONObject()
                        .put("worker_url", config["workerUrl"])
                        .put("has_secret", config["hasSecret"])
                        .put("auto_start", config["autoStart"])
                        .put("mode", config["mode"])
                        .put("status", JSONObject(CloudflareEdgeTunnel.getInstance(context).statusSnapshot()))
                    ).apply { addHeader("Cache-Control", "no-store") }
                } catch (error: Exception) {
                    bad(error.message ?: "Could not save Cloudflare settings")
                }
            }
            if (session.uri == "/api/remote/cloudflare/start" && session.method == Method.POST) {
                return try {
                    CloudflareEdgeTunnel.getInstance(context).start().getOrThrow()
                    json(JSONObject(CloudflareEdgeTunnel.getInstance(context).statusSnapshot()))
                } catch (error: Exception) {
                    jsonError(Response.Status.SERVICE_UNAVAILABLE, error.message ?: "Cloudflare connection could not start")
                }
            }
            if (session.uri == "/api/remote/cloudflare/stop" && session.method == Method.POST) {
                CloudflareEdgeTunnel.getInstance(context).stop()
                return json(JSONObject(CloudflareEdgeTunnel.getInstance(context).statusSnapshot()))
            }
            if (session.uri == "/api/remote/mcp" && session.method == Method.GET) {
                val clients = JSONArray()
                mcpClientIdentityStore.listClients().forEach { client ->
                    clients.put(JSONObject()
                        .put("id", client.id)
                        .put("label", client.label)
                        .put("scopes", JSONArray(client.scopes.sorted()))
                        .put("created_at", client.createdAtMillis))
                }
                val pending = JSONArray()
                mcpApprovalCoordinator.listPendingApprovals().forEach { request ->
                    pending.put(JSONObject()
                        .put("id", request.id)
                        .put("client_id", request.clientId)
                        .put("tool_name", request.toolName)
                        .put("arguments", request.arguments)
                        .put("created_at", request.createdAtElapsedMillis)
                        .put("expires_at", request.expiresAtElapsedMillis)
                        .put("approved", request.approvalGrantId != null))
                }
                return json(JSONObject()
                    .put("status", JSONObject(mcpServerStatus()))
                    .put("clients", clients)
                    .put("pending_approvals", pending)
                ).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/remote/mcp" && session.method == Method.POST) {
                val body = requestBodyParser.jsonBody(session)
                    ?: return bad("A JSON MCP settings body is required")
                if (body.opt("enabled") !is Boolean) return bad("enabled must be a boolean")
                return try {
                    json(JSONObject(setMcpServerEnabled(body.getBoolean("enabled"))))
                } catch (error: Exception) {
                    bad(error.message ?: "Could not update MCP server state")
                }
            }
            if (session.uri == "/api/remote/mcp/clients" && session.method == Method.DELETE) {
                val id = query["id"].orEmpty()
                if (id.isBlank()) return bad("A paired MCP client id is required")
                return json(JSONObject().put("revoked", revokeMcpClient(id)))
                    .apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/remote/mcp/approvals" && session.method == Method.DELETE) {
                val id = query["id"].orEmpty()
                if (id.isBlank()) return bad("An MCP approval request id is required")
                return json(JSONObject().put("rejected", rejectMcpApproval(id)))
                    .apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/media/shares" && session.method == Method.GET) {
                return listMediaShares()
            }
            if (session.uri == "/api/media/shares" && session.method == Method.POST) {
                return createMediaShare(session)
            }
            if (session.uri == "/api/media/shares" && session.method == Method.DELETE) {
                val id = query["id"].orEmpty()
                if (id.isBlank()) return bad("A share id is required")
                val revoked = mediaShareStore.revoke(id)
                return json(JSONObject().put("revoked", revoked)).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/network-sharing/transcoding" && session.method == Method.GET) {
                return mediaTranscodingStatus()
            }
            if (session.uri == "/api/network-sharing/transcoding" && session.method == Method.POST) {
                val body = requestBodyParser.jsonBody(session)
                    ?: return bad("A JSON transcoding settings body is required")
                if (body.opt("enabled") !is Boolean) return bad("The transcoding enabled field must be a boolean")
                val enabled = body.getBoolean("enabled")
                if (!prefs.edit().putBoolean(TRANSCODING_ENABLED_KEY, enabled).commit()) {
                    return jsonError(Response.Status.INTERNAL_ERROR, "Could not save transcoding settings")
                }
                return mediaTranscodingStatus()
            }
            if (session.uri == "/api/media/transcode" && session.method == Method.POST) {
                return createMediaTranscodeJob(session)
            }
            if (session.uri == "/api/media/transcode/jobs" && session.method == Method.GET) {
                return listMediaTranscodeJobs()
            }
            if (session.uri == "/api/media/transcode/jobs" && session.method == Method.DELETE) {
                val id = query["id"].orEmpty()
                if (id.isBlank()) return bad("A transcode job id is required")
                return json(JSONObject().put("cancelled", mediaTranscodeManager.cancel(id)))
                    .apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri.startsWith("/api/media/transcode/jobs/") &&
                session.uri.endsWith("/file") &&
                (session.method == Method.GET || session.method == Method.HEAD)
            ) {
                val id = session.uri.removePrefix("/api/media/transcode/jobs/").removeSuffix("/file").trimEnd('/')
                val output = mediaTranscodeManager.outputFile(id)
                    ?: return notFound("Transcoded output is not ready or has expired")
                return fileResponseOperations.serveInternalFile(output, session, inline = true)
            }
            if (session.uri == "/api/network-sharing/dlna" && session.method == Method.GET) {
                return json(JSONObject()
                    .put("enabled", prefs.getBoolean(DLNA_ENABLED_KEY, false))
                    .put("running", dlnaServerDelegate.isInitialized() && dlnaServer.isRunning())
                    .put("port", DlnaHttpServer.DEFAULT_PORT)
                    .put("discovery_port", 1900)
                    .put("access", "private_lan_only")
                    .put("protocol", "UPnP AV / DLNA")
                ).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/network-sharing/dlna" && session.method == Method.POST) {
                val body = requestBodyParser.jsonBody(session)
                    ?: return bad("A JSON DLNA settings body is required")
                if (body.opt("enabled") !is Boolean) return bad("The DLNA enabled field must be a boolean")
                val enabled = body.getBoolean("enabled")
                val previous = prefs.getBoolean(DLNA_ENABLED_KEY, false)
                if (!prefs.edit().putBoolean(DLNA_ENABLED_KEY, enabled).commit()) {
                    return jsonError(Response.Status.INTERNAL_ERROR, "Could not save DLNA settings")
                }
                try {
                    syncDlnaServer()
                } catch (error: Exception) {
                    prefs.edit().putBoolean(DLNA_ENABLED_KEY, previous).commit()
                    NativeDiagnostics.record(
                        level = "ERROR", category = "network", component = "dlna",
                        message = "DLNA listener could not start", error = error
                    )
                    return jsonError(Response.Status.SERVICE_UNAVAILABLE, "DLNA could not start on this network")
                }
                NativeDiagnostics.record(
                    level = "INFO", category = "network", component = "dlna",
                    message = if (enabled) "DLNA server enabled" else "DLNA server disabled"
                )
                return json(JSONObject()
                    .put("enabled", enabled)
                    .put("running", enabled && dlnaServer.isRunning())
                    .put("port", DlnaHttpServer.DEFAULT_PORT)
                    .put("discovery_port", 1900)
                    .put("access", "private_lan_only")
                ).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/network-sharing/webdav" && session.method == Method.GET) {
                val status = webDavServerStatus()
                return json(JSONObject()
                    .put("enabled", status["enabled"] == true)
                    .put("running", status["running"] == true)
                    .put("port", WEBDAV_PORT)
                    .put("mode", status["mode"])
                    .put("read_enabled", status["read_enabled"] == true)
                    .put("write_enabled", status["write_enabled"] == true)
                    .put("path", NativeWebDavRoutes.DAV_ROOT)
                    .put("saf_volume_path", NativeWebDavVolumeRoutes.DAV_ROOT + "/{volume_id}/")
                    .put("access", "private_lan_only")
                    .put("supported_methods", JSONArray().put("OPTIONS").put("PROPFIND").put("GET").put("HEAD")
                        .put("PUT").put("DELETE").put("MKCOL")))
                    .apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/network-sharing/webdav" && session.method == Method.POST) {
                val body = requestBodyParser.jsonBody(session)
                    ?: return bad("A JSON WebDAV settings body is required")
                if (body.opt("enabled") !is Boolean) {
                    return bad("The WebDAV enabled field must be a boolean")
                }
                if (body.has("read_enabled") && body.opt("read_enabled") !is Boolean) {
                    return bad("The WebDAV read_enabled field must be a boolean")
                }
                if (body.has("write_enabled") && body.opt("write_enabled") !is Boolean) {
                    return bad("The WebDAV write_enabled field must be a boolean")
                }
                return try {
                    setWebDavEnabled(body.getBoolean("enabled"))
                    if (body.has("read_enabled")) setWebDavReadEnabled(body.getBoolean("read_enabled"))
                    if (body.has("write_enabled")) setWebDavWriteEnabled(body.getBoolean("write_enabled"))
                    val status = webDavServerStatus()
                    NativeDiagnostics.record(
                        level = "INFO",
                        category = "network",
                        component = "webdav",
                        message = if (status["enabled"] == true) "WebDAV enabled" else "WebDAV disabled"
                    )
                    json(JSONObject()
                        .put("enabled", status["enabled"] == true)
                        .put("running", status["running"] == true)
                        .put("port", WEBDAV_PORT)
                        .put("mode", status["mode"])
                        .put("read_enabled", status["read_enabled"] == true)
                        .put("write_enabled", status["write_enabled"] == true))
                        .apply { addHeader("Cache-Control", "no-store") }
                } catch (error: Exception) {
                    jsonError(Response.Status.SERVICE_UNAVAILABLE, error.message ?: "Could not update WebDAV listener")
                }
            }
            webDavRoutes.serve(session)?.let { return it }
            webDavVolumeRoutes.serve(session)?.let { return it }
            if (session.uri == "/v1/models" && session.method == Method.GET) {
                return aiModelsResponse()
            }
            if (session.uri == "/v1/chat/completions" && session.method == Method.POST) {
                return aiChatCompletion(session)
            }
            aiRuntimeRoutes.serve(session)?.let { return it }
            if (session.uri == "/api/ai/models" && session.method == Method.GET) {
                return json(aiModelStore.list()).apply { addHeader("Cache-Control", "no-store") }
            }
            if (session.uri == "/api/ai/models" && session.method == Method.DELETE) {
                val filename = try {
                    aiModelStore.validateModelFileName(query["filename"].orEmpty())
                } catch (error: IllegalArgumentException) {
                    return bad(error.message ?: "A valid GGUF filename is required")
                }
                return try {
                    HostAiRuntimeManager.deleteModelIfUnused(filename) {
                        aiModelStore.deleteModel(filename)
                    }
                    json(JSONObject().put("ok", true).put("deleted", filename))
                } catch (error: IllegalArgumentException) {
                    bad(error.message ?: "Invalid GGUF model")
                } catch (error: Exception) {
                    jsonError(Response.Status.CONFLICT, error.message ?: "Could not delete the GGUF model")
                }
            }
            if (session.uri == "/api/ai/models/import" && session.method == Method.POST) {
                return withUploadAdmission {
                    val upload = requestBodyParser.multipartFile(session)
                        ?: return@withUploadAdmission bad("A multipart GGUF file upload is required")
                    val (filename, temporaryFile) = upload
                    try {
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
                val job = try {
                    enqueueAiModelDownload(body.optString("url"), body.optString("filename"))
                } catch (error: IllegalArgumentException) {
                    return bad(error.message ?: "A valid HTTPS GGUF download request is required")
                }
                return json(job).apply { addHeader("Cache-Control", "no-store") }
            }
            hostingTerminalRoutes.serveCapabilities(session)?.let { return it }
            if (session.uri == "/api/hosting-agent/proxy/apps/restore" && session.method == Method.POST) {
                return withUploadAdmission {
                    linuxHostingAgentRoutes.serve(session)
                        ?: jsonError(Response.Status.NOT_FOUND, "Agent backup restore route not found")
                }
            }
            linuxHostingAgentRoutes.serve(session)?.let { return it }
            if (session.uri.matches(Regex("^/api/hosting/apps/[^/]+/terminal$"))) {
                hostingTerminalRoutes.serve(session)?.let { return it }
            }
            if (session.uri.startsWith("/api/hosting/")) {
                if (session.method == Method.POST &&
                    session.uri.startsWith("/api/hosting/apps/") &&
                    (session.uri.endsWith("/deployments") || session.uri.endsWith("/deployments/github"))
                ) {
                    return withUploadAdmission {
                        hostingApiRoutes.serve(session)
                            ?: jsonError(Response.Status.NOT_FOUND, "Hosting deployment route not found")
                    }
                }
                hostingApiRoutes.serve(session)?.let { return it }
            }
            serverDownloadRoutes.serve(session)?.let { return it }
            if (session.uri.startsWith("/api/discover/")) {
                return serveDiscover(session, query)
            }
            if (session.uri.startsWith("/api/index/")) {
                mediaIndexRoutes.serve(session, query)?.let { return it }
            }
            if (
                session.method == Method.POST &&
                (session.uri == "/api/files/upload" || session.uri == "/api/storage/upload")
            ) {
                return withUploadAdmission {
                    fileStorageRoutes.serve(session, query, path)
                        ?: jsonError(Response.Status.NOT_FOUND, "Upload endpoint not found")
                }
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
                session.uri == "/api/diagnostics" && session.method == Method.GET -> {
                    val events = JSONArray()
                    NativeDiagnostics.read().lineSequence()
                        .filter { it.isNotBlank() }
                        .toList()
                        .takeLast(200)
                        .forEach { line ->
                            runCatching { JSONObject(line) }.getOrNull()?.let(events::put)
                        }
                    json(JSONObject()
                        .put("items", events)
                        .put("count", events.length())
                        .put("limit", 200)
                    ).apply { addHeader("Cache-Control", "no-store") }
                }
                session.uri == "/api/diagnostics" && session.method == Method.DELETE -> {
                    NativeDiagnostics.clear()
                    NativeDiagnostics.record(
                        level = "INFO",
                        category = "system",
                        component = "diagnostics",
                        message = "Diagnostic journal cleared remotely"
                    )
                    json(JSONObject().put("cleared", true))
                        .apply { addHeader("Cache-Control", "no-store") }
                }
                session.uri == "/api/system/telemetry" && session.method == Method.GET ->
                    json(systemTelemetry.snapshot())
                else -> jsonError(Response.Status.NOT_FOUND, "Endpoint not found")
            }
        } catch (error: SecurityException) {
            jsonError(Response.Status.FORBIDDEN, "Android storage permission was revoked")
        } catch (error: Exception) {
            NativeDiagnostics.record(
                level = "ERROR",
                category = "api",
                component = "native_api",
                message = "Unhandled API request failure",
                fields = mapOf("exception_type" to error.javaClass.simpleName)
            )
            jsonError(Response.Status.INTERNAL_ERROR, "The request could not be completed")
        }
    }


    private fun serveDiscover(session: IHTTPSession, query: Map<String, String>): Response {
        if (session.method != Method.GET) {
            return jsonError(Response.Status.METHOD_NOT_ALLOWED, "Discover endpoints accept GET requests only")
        }
        if (session.uri == "/api/discover/stream") {
            return serveDiscoverStream(session, query)
        }
        val region = query["region"].orEmpty().ifBlank { "IN" }
        val limit = query["limit"]?.toIntOrNull() ?: 30
        if (session.uri == "/api/discover/resolve") {
            val videoId = query["video_id"].orEmpty()
            if (!Regex("[A-Za-z0-9_-]{6,20}").matches(videoId)) {
                return bad("Invalid YouTube video ID")
            }
        }
        val dispatch: ((MethodChannel.Result) -> Unit) = when (session.uri) {
            "/api/discover/home" -> { result ->
                DiscoverBridge.homeFeed(limit, region, result)
            }
            "/api/discover/home/more" -> { result ->
                DiscoverBridge.moreHome(query["continuation"].orEmpty(), limit, region, result)
            }
            "/api/discover/search" -> { result ->
                DiscoverBridge.search(query["q"].orEmpty(), limit, region, result)
            }
            "/api/discover/moods" -> { result ->
                DiscoverBridge.moodAndGenres(region, result)
            }
            "/api/discover/moods/browse" -> { result ->
                DiscoverBridge.browseMood(
                    query["browse_id"].orEmpty(),
                    query["params"],
                    limit,
                    region,
                    result
                )
            }
            "/api/discover/radio" -> { result ->
                DiscoverBridge.radio(query["video_id"].orEmpty(), limit, region, result)
            }
            "/api/discover/resolve" -> { result ->
                DiscoverBridge.resolve(
                    query["video_id"].orEmpty(),
                    query["quality"] ?: "best_available",
                    query["resolver_profile"] ?: "automatic",
                    region,
                    result
                )
            }
            "/api/discover/lyrics" -> { result ->
                DiscoverBridge.lyrics(query["video_id"].orEmpty(), region, result)
            }
            else -> return notFound("Discover endpoint not found")
        }
        return awaitDiscover(dispatch)
    }

    /**
     * Discover extraction runs on bounded native executors and reports through
     * Flutter's MethodChannel result contract. HTTP requests wait on the server
     * worker, never the Android UI thread, and retain the same bounded work lanes.
     */
    private data class DiscoverAwaitResult(
        val payload: Any? = null,
        val error: String? = null,
        val status: Response.Status = Response.Status.INTERNAL_ERROR
    )

    private fun awaitDiscover(dispatch: (MethodChannel.Result) -> Unit): Response {
        val outcome = awaitDiscoverPayload(dispatch)
        outcome.error?.let { return jsonError(outcome.status, it) }
        return jsonAny(outcome.payload)
    }

    private fun awaitDiscoverPayload(
        dispatch: (MethodChannel.Result) -> Unit
    ): DiscoverAwaitResult {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return DiscoverAwaitResult(
                error = "Discover requests must run off the Android UI thread",
                status = Response.Status.SERVICE_UNAVAILABLE
            )
        }
        val latch = CountDownLatch(1)
        val payload = AtomicReference<Any?>()
        val failure = AtomicReference<String?>()
        try {
            dispatch(object : MethodChannel.Result {
                override fun success(result: Any?) {
                    payload.set(result)
                    latch.countDown()
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    failure.set(errorMessage ?: errorCode)
                    latch.countDown()
                }

                override fun notImplemented() {
                    failure.set("Discover operation is not implemented")
                    latch.countDown()
                }
            })
        } catch (error: Exception) {
            NativeDiagnostics.record(
                level = "ERROR",
                category = "api",
                component = "discover",
                message = "Could not dispatch Discover request",
                fields = mapOf("exception_type" to error.javaClass.simpleName)
            )
            return DiscoverAwaitResult(error = "Discover operation failed")
        }
        val completed = try {
            latch.await(45, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return DiscoverAwaitResult(
                error = "Discover request was interrupted",
                status = Response.Status.SERVICE_UNAVAILABLE
            )
        }
        if (!completed) return DiscoverAwaitResult(error = "Discover request timed out")
        failure.get()?.let {
            NativeDiagnostics.record(
                level = "WARN",
                category = "api",
                component = "discover",
                message = "Discover operation failed",
                fields = mapOf("failure_code" to it.take(64))
            )
            return DiscoverAwaitResult(error = "Discover operation failed")
        }
        return DiscoverAwaitResult(payload = payload.get())
    }

    private fun executeDiscoverStreamRequest(
        initialRequest: okhttp3.Request
    ): okhttp3.Response? {
        var request = initialRequest
        repeat(6) {
            val host = request.url.host.lowercase()
            if (request.url.scheme != "https" ||
                (host != "googlevideo.com" && !host.endsWith(".googlevideo.com"))
            ) {
                return null
            }
            val response = discoverStreamClient.newCall(request).execute()
            if (response.code !in 300..399) return response
            val location = response.header("Location")
            val nextUrl = location?.let { request.url.resolve(it) }
            response.close()
            if (nextUrl == null) return null
            request = request.newBuilder().url(nextUrl).build()
        }
        return null
    }

    private fun serveDiscoverStream(session: IHTTPSession, query: Map<String, String>): Response {
        val videoId = query["video_id"].orEmpty()
        if (!Regex("[A-Za-z0-9_-]{6,20}").matches(videoId)) {
            return bad("Invalid YouTube video ID")
        }
        val region = query["region"].orEmpty().ifBlank { "IN" }
        val outcome = awaitDiscoverPayload { result ->
            DiscoverBridge.resolve(
                videoId,
                query["quality"] ?: "best_available",
                query["resolver_profile"] ?: "automatic",
                region,
                result
            )
        }
        outcome.error?.let { return jsonError(outcome.status, it) }
        val stream = outcome.payload as? Map<*, *>
            ?: return jsonError(Response.Status.INTERNAL_ERROR, "The Discover resolver returned an invalid stream")
        val streamUrl = stream["url"]?.toString().orEmpty()
        val userAgent = stream["userAgent"]?.toString().orEmpty()
        val mimeType = stream["mimeType"]?.toString().orEmpty().ifBlank { "application/octet-stream" }
        val parsedUrl = Uri.parse(streamUrl)
        val initialHost = parsedUrl.host.orEmpty().lowercase()
        if (parsedUrl.scheme != "https" ||
            (initialHost != "googlevideo.com" && !initialHost.endsWith(".googlevideo.com"))
        ) {
            return jsonError(Response.Status.INTERNAL_ERROR, "The Discover resolver returned an unsupported stream host")
        }
        return proxyDiscoverStream(streamUrl, userAgent, mimeType, session.headers["range"])
    }

    private val discoverStreamClient by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        okhttp3.OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(45, TimeUnit.SECONDS)
            .build()
    }

    private fun proxyDiscoverStream(
        streamUrl: String,
        userAgent: String,
        mimeType: String,
        range: String?
    ): Response {
        val request = okhttp3.Request.Builder()
            .url(streamUrl)
            .header("User-Agent", userAgent.ifBlank { "Mozilla/5.0 PocketLink" })
            .header("Accept", "*/*")
            .header("Accept-Encoding", "identity")
            .apply {
                if (!range.isNullOrBlank() && Regex("bytes=\\d*-\\d*").matches(range)) {
                    header("Range", range)
                }
            }
            .build()
        val upstream = try {
            executeDiscoverStreamRequest(request)
        } catch (_: Exception) {
            null
        } ?: return jsonError(Response.Status.INTERNAL_ERROR, "Could not retrieve the Discover audio stream")
        val finalHost = upstream.request.url.host.lowercase()
        if (finalHost != "googlevideo.com" && !finalHost.endsWith(".googlevideo.com")) {
            upstream.close()
            return jsonError(Response.Status.INTERNAL_ERROR, "The Discover stream redirected to an unsupported host")
        }
        if (!upstream.isSuccessful) {
            val status = if (upstream.code == 416) {
                Response.Status.RANGE_NOT_SATISFIABLE
            } else {
                Response.Status.INTERNAL_ERROR
            }
            upstream.close()
            return jsonError(status, "The upstream Discover stream returned HTTP ${upstream.code}")
        }
        val body = upstream.body
        if (body == null) {
            upstream.close()
            return jsonError(Response.Status.INTERNAL_ERROR, "The Discover stream response was empty")
        }
        val status = if (upstream.code == 206) Response.Status.PARTIAL_CONTENT else Response.Status.OK
        val length = body.contentLength()
        val input = object : FilterInputStream(body.byteStream()) {
            override fun close() {
                try {
                    super.close()
                } finally {
                    upstream.close()
                }
            }
        }
        val response = if (length >= 0) {
            DisconnectSafeResponse.fixedLength(status, body.contentType()?.toString() ?: mimeType, input, length)
        } else {
            DisconnectSafeResponse.chunked(status, body.contentType()?.toString() ?: mimeType, input)
        }
        response.addHeader("Accept-Ranges", "bytes")
        upstream.header("Content-Range")?.let { response.addHeader("Content-Range", it) }
        response.addHeader("Cache-Control", "no-store")
        response.addHeader("X-Content-Type-Options", "nosniff")
        return response
    }

    private fun jsonAny(value: Any?): Response {
        val body = when (value) {
            is JSONObject -> value
            is JSONArray -> value
            is Map<*, *> -> JSONObject(value)
            is Collection<*> -> JSONArray(value)
            else -> JSONObject().put("data", value)
        }
        return newFixedLengthResponse(
            Response.Status.OK,
            "application/json; charset=utf-8",
            body.toString()
        )
    }

    private fun recordBrowserEvent(session: IHTTPSession): Response {
        val body = try {
            requestBodyParser.jsonBody(session)
        } catch (_: Exception) {
            null
        } ?: return bad("A valid browser event payload is required")
        val event = body.optString("event")
        val allowedEvents = setOf(
            "view_home", "view_explore", "view_discover", "view_files", "view_photos", "view_music", "view_videos",
            "view_documents", "view_search", "view_downloads", "view_host", "view_ai", "view_transfers", "view_settings",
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

    fun closeMediaTranscodeManager() {
        if (mediaTranscodeManagerDelegate.isInitialized()) mediaTranscodeManager.close()
    }

    private fun mediaTranscodingStatus(): Response =
        json(JSONObject()
            .put("enabled", prefs.getBoolean(TRANSCODING_ENABLED_KEY, false))
            .put("profile", "h264_aac_mp4")
            .put("max_input_bytes", MediaTranscodePolicy.MAX_INPUT_BYTES)
            .put("max_output_bytes", MediaTranscodePolicy.MAX_OUTPUT_BYTES)
            .put("min_free_space_bytes", MediaTranscodePolicy.MIN_FREE_SPACE_BYTES)
            .put("max_concurrent_jobs", 1)
            .put("cache_ttl_ms", MediaTranscodePolicy.CACHE_TTL_MS)
        ).apply { addHeader("Cache-Control", "no-store") }

    private fun createMediaTranscodeJob(session: IHTTPSession): Response {
        if (!prefs.getBoolean(TRANSCODING_ENABLED_KEY, false)) {
            return jsonError(Response.Status.FORBIDDEN, "Optional transcoding is disabled in Host settings")
        }
        val body = requestBodyParser.jsonBody(session)
            ?: return bad("A JSON transcode request is required")
        if (body.opt("path") !is String) return bad("A relative file path is required")
        val path = body.getString("path")
        if (path.isBlank()) return bad("A relative file path is required")
        if (body.has("volume") && !body.isNull("volume") && body.opt("volume") !is String) {
            return bad("volume must be a storage volume id or null")
        }
        val volume = if (body.has("volume") && !body.isNull("volume")) body.getString("volume") else null
        val sourceUri: Uri
        val sourceSize: Long
        val modifiedAt: Long
        val sourceVolume = volume ?: "internal"
        if (volume == null) {
            val file = internalFile(path) ?: return notFound("Source file not found")
            if (!file.isFile || !file.canRead()) return bad("Only readable files can be transcoded")
            sourceUri = Uri.fromFile(file)
            sourceSize = file.length()
            modifiedAt = file.lastModified()
        } else {
            val root = externalStorage.root(volume) ?: return notFound("Storage volume is unavailable")
            val document = externalStorage.resolveDocument(root, path)
                ?: return notFound("Source file not found")
            if (!document.isFile || !document.canRead()) return bad("Only readable files can be transcoded")
            sourceUri = document.uri
            sourceSize = document.length()
            modifiedAt = document.lastModified()
        }
        return try {
            val sourceVersion = if (modifiedAt > 0L) modifiedAt.toString()
                else "uncached-${UUID.randomUUID()}"
            val job = mediaTranscodeManager.enqueue(
                sourceUri = sourceUri,
                sourceIdentity = "$sourceVolume:$path:$sourceVersion:$sourceSize",
                inputSizeBytes = sourceSize
            )
            json(JSONObject()
                .put("id", job.id)
                .put("state", job.state)
                .put("progress", job.progress)
                .put("output_path", "/api/media/transcode/jobs/${job.id}/file")
                .put("created_at", job.createdAtEpochMs)
                .put("updated_at", job.updatedAtEpochMs)
                .put("error", job.error ?: JSONObject.NULL),
                Response.Status.ACCEPTED
            ).apply { addHeader("Cache-Control", "no-store") }
        } catch (error: IllegalArgumentException) {
            bad(error.message ?: "Invalid transcode request")
        } catch (error: IllegalStateException) {
            jsonError(Response.Status.SERVICE_UNAVAILABLE, error.message ?: "Transcoder is busy or storage is constrained")
        } catch (error: Exception) {
            jsonError(Response.Status.INTERNAL_ERROR, "Could not queue media transcoding")
        }
    }

    private fun listMediaTranscodeJobs(): Response {
        val items = JSONArray()
        mediaTranscodeManager.list().forEach { job ->
            items.put(JSONObject()
                .put("id", job.id)
                .put("state", job.state)
                .put("progress", job.progress)
                .put("created_at", job.createdAtEpochMs)
                .put("updated_at", job.updatedAtEpochMs)
                .put("error", job.error ?: JSONObject.NULL)
                .put("output_path", if (job.state == "complete") "/api/media/transcode/jobs/${job.id}/file" else JSONObject.NULL))
        }
        return json(JSONObject().put("items", items)).apply { addHeader("Cache-Control", "no-store") }
    }

    fun syncDlnaServer() {
        if (prefs.getBoolean(DLNA_ENABLED_KEY, false)) {
            dlnaServer.start()
        } else if (dlnaServerDelegate.isInitialized()) {
            dlnaServer.stop()
        }
    }

    fun closeDlnaServer() {
        if (dlnaServerDelegate.isInitialized()) dlnaServer.stop()
    }

    fun isDlnaServerRunning(): Boolean =
        dlnaServerDelegate.isInitialized() && dlnaServer.isRunning()

    private fun browseDlna(request: DlnaBrowseRequest, baseUrl: String): DlnaBrowseResult? {
        mediaIndex.ensureStarted()
        val categories = listOf("music", "video", "photo")
        val titles = mapOf("music" to "Music", "video" to "Videos", "photo" to "Photos")
        val pageSize = if (request.requestedCount == 0) DlnaContentDirectory.MAX_PAGE_SIZE
            else request.requestedCount.coerceAtMost(DlnaContentDirectory.MAX_PAGE_SIZE)
        if (request.objectId == "0") {
            if (request.browseFlag == "BrowseMetadata") {
                return DlnaBrowseResult(
                    containers = listOf(DlnaContainer("0", "-1", "PocketLink", 3)),
                    totalMatches = 1
                )
            }
            val containers = categories.map { category ->
                DlnaContainer(category, "0", titles.getValue(category), mediaIndex.mediaCount(category, ""))
            }.drop(request.startingIndex).take(pageSize)
            return DlnaBrowseResult(containers = containers, totalMatches = categories.size)
        }
        if (request.objectId in categories) {
            val title = titles.getValue(request.objectId)
            val total = mediaIndex.mediaCount(request.objectId, "")
            if (request.browseFlag == "BrowseMetadata") {
                return DlnaBrowseResult(
                    containers = listOf(DlnaContainer(request.objectId, "0", title, total)),
                    totalMatches = 1
                )
            }
            val items = mediaIndex.media(request.objectId, "", pageSize, request.startingIndex).map { item ->
                val id = dlnaMediaId(item.volume, item.category ?: request.objectId, item.path)
                val transcoded = if (request.objectId == "video") cachedDlnaTranscode(item.volume, item.path) else null
                DlnaMediaItem(
                    id = id,
                    parentId = request.objectId,
                    title = item.title?.takeIf { it.isNotBlank() } ?: item.name,
                    category = request.objectId,
                    mimeType = if (transcoded != null) "video/mp4" else item.mime,
                    sizeBytes = transcoded?.length() ?: item.size,
                    resourceUrl = "$baseUrl/media/$id",
                    durationMs = item.durationMs,
                    artist = item.artist,
                    album = item.album
                )
            }
            return DlnaBrowseResult(items = items, totalMatches = total)
        }
        val target = decodeDlnaMediaId(request.objectId) ?: return null
        if (request.browseFlag == "BrowseDirectChildren") {
            return DlnaBrowseResult(totalMatches = 0)
        }
        val item = dlnaMediaMetadata(target, baseUrl) ?: return null
        return DlnaBrowseResult(items = listOf(item), totalMatches = 1)
    }

    private data class DlnaMediaPath(val volume: String, val category: String, val path: String)

    private fun dlnaMediaId(volume: String, category: String, path: String): String {
        val raw = "$volume\u0000$category\u0000$path"
        val encoded = Base64.getUrlEncoder().withoutPadding().encodeToString(raw.toByteArray(Charsets.UTF_8))
        return "m_$encoded"
    }

    private fun decodeDlnaMediaId(id: String): DlnaMediaPath? {
        if (!id.startsWith("m_") || id.length > 4096) return null
        return try {
            val raw = Base64.getUrlDecoder().decode(id.removePrefix("m_")).toString(Charsets.UTF_8)
            val parts = raw.split('\u0000', limit = 3)
            if (parts.size != 3 || parts[0].isBlank() || parts[1] !in setOf("music", "video", "photo") ||
                parts[2].isBlank() || parts[2].startsWith('/') || parts[2].contains('\\') ||
                parts[2].split('/').any { it.isBlank() || it == "." || it == ".." }
            ) null else DlnaMediaPath(parts[0], parts[1], parts[2])
        } catch (_: Exception) {
            null
        }
    }

    private fun dlnaMediaMetadata(target: DlnaMediaPath, baseUrl: String): DlnaMediaItem? {
        val name: String
        val size: Long
        val mime: String
        if (target.volume == "internal") {
            val file = internalFile(target.path) ?: return null
            if (!file.isFile || !file.canRead()) return null
            name = file.name
            size = file.length()
            mime = fileResponseOperations.mimeFor(name)
        } else {
            val root = externalStorage.root(target.volume) ?: return null
            val document = externalStorage.resolveDocument(root, target.path) ?: return null
            if (!document.isFile || !document.canRead()) return null
            name = document.name ?: return null
            size = document.length()
            mime = document.type?.takeIf { it.isNotBlank() } ?: fileResponseOperations.mimeFor(name)
        }
        val transcoded = if (target.category == "video") cachedDlnaTranscode(target.volume, target.path) else null
        val id = dlnaMediaId(target.volume, target.category, target.path)
        return DlnaMediaItem(
            id = id, parentId = target.category, title = name, category = target.category,
            mimeType = if (transcoded != null) "video/mp4" else mime,
            sizeBytes = transcoded?.length() ?: size, resourceUrl = "$baseUrl/media/$id"
        )
    }

    /**
     * Return a completed, fresh MP4 cache for this source without starting a
     * conversion during DLNA discovery. Only explicitly enabled transcoding
     * and already-initialized managers are eligible.
     */
    private fun cachedDlnaTranscode(volume: String, relative: String): File? {
        if (!prefs.getBoolean(TRANSCODING_ENABLED_KEY, false) ||
            !mediaTranscodeManagerDelegate.isInitialized()
        ) return null
        val size: Long
        val modifiedAt: Long
        if (volume == "internal") {
            val source = internalFile(relative) ?: return null
            if (!source.isFile || !source.canRead()) return null
            size = source.length()
            modifiedAt = source.lastModified()
        } else {
            val root = externalStorage.root(volume) ?: return null
            val source = externalStorage.resolveDocument(root, relative) ?: return null
            if (!source.isFile || !source.canRead()) return null
            size = source.length()
            modifiedAt = source.lastModified()
        }
        if (modifiedAt <= 0L || !MediaTranscodePolicy.acceptsInputSize(size)) return null
        val sourceIdentity = "$volume:$relative:$modifiedAt:$size"
        val id = MediaTranscodePolicy.cacheId(sourceIdentity)
        return mediaTranscodeManager.outputFile(id)
    }

    private fun serveDlnaMedia(id: String, session: IHTTPSession): Response? {
        val target = decodeDlnaMediaId(id) ?: return null
        if (target.category == "video") {
            val transcoded = cachedDlnaTranscode(target.volume, target.path)
            if (transcoded != null) {
                return fileResponseOperations.serveInternalFile(transcoded, session, inline = true)
            }
        }
        return if (target.volume == "internal") {
            val file = internalFile(target.path) ?: return null
            if (!file.isFile || !file.canRead()) return null
            fileResponseOperations.serveInternalFile(file, session, inline = true)
        } else {
            val root = externalStorage.root(target.volume) ?: return null
            val document = externalStorage.resolveDocument(root, target.path) ?: return null
            if (!document.isFile || !document.canRead()) return null
            fileResponseOperations.serveExternalDocument(document, session)
        }
    }

    private fun internalFile(relative: String): File? = internalStorage.resolve(relative)

    private fun createMediaShare(session: IHTTPSession): Response {
        val body = try { requestBodyParser.jsonBody(session) } catch (_: Exception) { null }
            ?: return bad("A valid JSON share request is required")
        if (body.opt("path") !is String) return bad("A relative file path is required")
        val path = body.getString("path")
        if (path.isBlank()) return bad("A relative file path is required")
        if (body.has("volume") && !body.isNull("volume") && body.opt("volume") !is String) {
            return bad("volume must be a storage volume id or null")
        }
        val volume = if (body.has("volume") && !body.isNull("volume")) body.getString("volume") else null
        val ttlSeconds = body.optLong("expires_in_seconds", 0L)
        if (ttlSeconds !in 60L..2_592_000L) {
            return bad("expires_in_seconds must be between 60 and 2592000")
        }
        val available = if (volume == null) {
            internalFile(path)?.let { it.isFile && it.canRead() } == true
        } else {
            val root = externalStorage.root(volume) ?: return notFound("Storage volume is unavailable")
            val item = externalStorage.resolveDocument(root, path)
                ?: return notFound("Shared file is unavailable")
            item.isFile && item.canRead()
        }
        if (!available) return bad("Only an existing readable file can be shared")
        val created = try {
            mediaShareStore.create(volume, path, ttlSeconds * 1_000L)
        } catch (error: IllegalArgumentException) {
            return bad(error.message ?: "Invalid media share request")
        } catch (_: Exception) {
            return jsonError(Response.Status.INTERNAL_ERROR, "Could not persist the media share")
        }
        NativeDiagnostics.record(
            level = "INFO",
            category = "security",
            component = "media_shares",
            message = "Read-only media share created",
            fields = mapOf("share_id" to created.id, "volume" to (created.volumeId ?: "internal"))
        )
        return json(JSONObject()
            .put("id", created.id)
            .put("token", created.token)
            .put("path", created.relativePath)
            .put("volume", created.volumeId ?: JSONObject.NULL)
            .put("url_path", "/share/${created.token}")
            .put("created_at", created.createdAtEpochMs)
            .put("expires_at", created.expiresAtEpochMs)
            .put("access", "read_only")
        ).apply { addHeader("Cache-Control", "no-store") }
    }

    private fun listMediaShares(): Response {
        val items = JSONArray()
        mediaShareStore.list().forEach { grant ->
            items.put(JSONObject()
                .put("id", grant.id)
                .put("path", grant.relativePath)
                .put("volume", grant.volumeId ?: JSONObject.NULL)
                .put("created_at", grant.createdAtEpochMs)
                .put("expires_at", grant.expiresAtEpochMs)
                .put("access", "read_only"))
        }
        return json(JSONObject().put("items", items)).apply { addHeader("Cache-Control", "no-store") }
    }

    private fun servePublicMediaShare(session: IHTTPSession): Response {
        val token = session.uri.removePrefix("/share/")
        if (token.isBlank() || token.contains('/')) return notFound("Share link not found")
        val grant = try { mediaShareStore.find(token) } catch (_: Exception) { null }
            ?: return notFound("Share link is invalid, expired, or revoked")
        val response = if (grant.volumeId == null) {
            val file = internalFile(grant.relativePath)
                ?: return notFound("Shared file is unavailable")
            if (!file.isFile || !file.canRead()) return notFound("Shared file is unavailable")
            fileResponseOperations.serveInternalFile(file, session, inline = true)
        } else {
            val root = externalStorage.root(grant.volumeId)
                ?: return notFound("Shared storage volume is unavailable")
            val item = externalStorage.resolveDocument(root, grant.relativePath)
                ?: return notFound("Shared file is unavailable")
            if (!item.isFile || !item.canRead()) return notFound("Shared file is unavailable")
            fileResponseOperations.serveExternalDocument(item, session, forceAttachmentForActiveContent = true)
        }
        if (session.method == Method.HEAD) response.setRequestMethod(Method.HEAD)
        response.addHeader("Cache-Control", "private, no-store")
        response.addHeader("X-Content-Type-Options", "nosniff")
        return response
    }

    private fun bad(message: String) = jsonError(Response.Status.BAD_REQUEST, message)
    private fun notFound(message: String) = jsonError(Response.Status.NOT_FOUND, message)
    private fun jsonError(status: Response.Status, message: String) =
        json(JSONObject().put("detail", message), status)
    private fun json(value: JSONObject, status: Response.Status = Response.Status.OK) =
        newFixedLengthResponse(status, "application/json; charset=utf-8", value.toString())

    companion object {
        const val PORT = 8000
        const val WEBDAV_PORT = 8081
        const val MCP_ENABLED_KEY = "mcp_enabled"
        const val DLNA_ENABLED_KEY = "dlna_enabled"
        const val TRANSCODING_ENABLED_KEY = "transcoding_enabled"
        private const val STREAM_BUFFER_SIZE = 64 * 1024
        private const val MAX_AI_REQUEST_BYTES = 256L * 1024L
    }
}