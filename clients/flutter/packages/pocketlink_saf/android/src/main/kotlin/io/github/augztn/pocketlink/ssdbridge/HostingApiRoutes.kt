package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream

internal class HostingApiRoutes(
    private val registry: HostingRegistry,
    private val deploymentManager: StaticSiteDeploymentManager,
    private val secretStore: HostingSecretStore,
    private val githubSource: GitHubStaticSiteSource,
    private val temporaryDirectory: File,
    private val parseJsonBody: (NanoHTTPD.IHTTPSession) -> JSONObject?,
    private val parseMultipartFile: (NanoHTTPD.IHTTPSession) -> Pair<String, File>?,
    private val jsonResponse: (JSONObject) -> NanoHTTPD.Response
) {
    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (!session.uri.startsWith(BASE_PATH)) return null
        val segments = session.uri.split('/').filter { it.isNotEmpty() }
        if (segments.size < 3 || segments[0] != "api" || segments[1] != "hosting") {
            return error(NanoHTTPD.Response.Status.NOT_FOUND, "Hosting endpoint not found")
        }

        return try {
            when {
                segments.size == 3 && segments[2] == "runtimes" &&
                    session.method == NanoHTTPD.Method.GET -> listRuntimes()
                segments.size == 3 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.GET -> listApps(session)
                segments.size == 3 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.POST -> createApp(session)
                segments.size == 4 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.GET -> getApp(segments[3])
                segments.size == 4 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.DELETE -> deleteApp(segments[3])
                segments.size == 5 && segments[2] == "apps" && segments[4] == "secrets" &&
                    session.method == NanoHTTPD.Method.GET -> listSecrets(segments[3])
                segments.size == 5 && segments[2] == "apps" && segments[4] == "secrets" &&
                    session.method == NanoHTTPD.Method.POST -> putSecret(segments[3], session)
                segments.size == 6 && segments[2] == "apps" && segments[4] == "secrets" &&
                    session.method == NanoHTTPD.Method.DELETE -> deleteSecret(segments[3], segments[5])
                segments.size == 6 && segments[2] == "apps" && segments[4] == "deployments" &&
                    segments[5] == "github" && session.method == NanoHTTPD.Method.POST ->
                    deployGitHubStaticSite(segments[3], session)
                segments.size == 5 && segments[2] == "apps" && segments[4] == "deployments" &&
                    session.method == NanoHTTPD.Method.POST -> deployStaticSite(segments[3], session)
                segments.size == 5 && segments[2] == "apps" && segments[4] == "deployments" &&
                    session.method == NanoHTTPD.Method.GET -> listDeployments(segments[3])
                segments.size == 5 && segments[2] == "apps" && segments[4] == "backup" &&
                    session.method == NanoHTTPD.Method.GET -> exportStaticBackup(segments[3])
                segments.size == 5 && segments[2] == "apps" && segments[4] == "backup" &&
                    session.method == NanoHTTPD.Method.POST -> restoreStaticBackup(segments[3], session)
                segments.size == 5 && segments[2] == "apps" && segments[4] == "rollback" &&
                    session.method == NanoHTTPD.Method.POST -> rollbackStaticSite(segments[3], session)
                segments.size >= 5 && segments[2] == "apps" && segments[4] == "site" &&
                    (session.method == NanoHTTPD.Method.GET || session.method == NanoHTTPD.Method.HEAD) ->
                    serveStaticAsset(segments[3], session.uri.substringAfter("/site", "").removePrefix("/"), session.method)
                segments.size == 4 && segments[2] == "apps" && segments[3].isNotBlank() ->
                    error(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Unsupported application operation")
                else -> error(
                    if (segments.size in 3..5) NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED
                    else NanoHTTPD.Response.Status.NOT_FOUND,
                    "Unsupported hosting operation"
                )
            }
        } catch (error: IllegalArgumentException) {
            error(NanoHTTPD.Response.Status.BAD_REQUEST, error.message ?: "Invalid hosting request")
        } catch (error: java.io.IOException) {
            NanoHTTPD.newFixedLengthResponse(
                object : NanoHTTPD.Response.IStatus {
                    override fun getRequestStatus(): Int = 502
                    override fun getDescription(): String = "502 Bad Gateway"
                },
                "application/json; charset=utf-8",
                JSONObject().put(
                    "detail",
                    error.message?.takeIf { it.isNotBlank() } ?: "The upstream deployment source could not be reached"
                ).toString()
            ).apply {
                addHeader("Cache-Control", "no-store")
                addHeader("X-Content-Type-Options", "nosniff")
            }
        } catch (error: android.database.sqlite.SQLiteConstraintException) {
            error(NanoHTTPD.Response.Status.CONFLICT, "An application with this slug already exists")
        } catch (error: IllegalStateException) {
            error(NanoHTTPD.Response.Status.CONFLICT, error.message ?: "Hosting state conflict")
        } catch (_: Exception) {
            error(NanoHTTPD.Response.Status.INTERNAL_ERROR, "The hosting request could not be completed")
        }
    }

    private fun listRuntimes(): NanoHTTPD.Response {
        val items = JSONArray()
        HostingRuntimeCatalog.all.forEach { runtime ->
            val item = JSONObject()
                .put("id", runtime.runtime.wireValue)
                .put("available", runtime.available)
            runtime.reason?.let { item.put("reason", it) }
            items.put(item)
        }
        return jsonResponse(JSONObject()
            .put("items", items)
            .put("count", items.length())
            .put("host_platform", "android")
        ).apply { addHeader("Cache-Control", "no-store") }
    }

    private fun listApps(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val requestedLimit = session.parameters["limit"]?.firstOrNull()?.toIntOrNull() ?: 50
        val apps = JSONArray()
        registry.list(requestedLimit).forEach { apps.put(it.toJson()) }
        return jsonResponse(JSONObject().put("items", apps).put("count", apps.length()))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun createApp(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val body = parseJsonBody(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A valid JSON application body is required")
        val name = body.optString("name").trim()
        val slug = body.optString("slug").trim()
        val runtime = HostingRuntime.fromWire(body.optString("runtime"))
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A supported runtime is required")
        val sourceType = HostingSourceType.fromWire(body.optString("source_type"))
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A supported source_type is required")
        HostingRuntimeCatalog.requireAvailable(runtime)
        val workloadType = HostingWorkload.fromWire(body.optString("workload_type", "web"))
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A supported workload_type is required")
        val sourceLabel = body.optString("source_label").takeIf { body.has("source_label") && it.isNotBlank() }
        val record = registry.create(
            name = name,
            slug = slug,
            runtime = runtime,
            sourceType = sourceType,
            workloadType = workloadType,
            sourceLabel = sourceLabel
        )
        return jsonResponse(JSONObject().put("app", record.toJson()))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun getApp(id: String): NanoHTTPD.Response {
        val app = registry.get(id)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        return jsonResponse(JSONObject().put("app", app.toJson()))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun deleteApp(id: String): NanoHTTPD.Response {
        val deleted = registry.delete(id)
        if (!deleted) return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        deploymentManager.deleteAppData(id)
        secretStore.deleteApp(id)
        return jsonResponse(JSONObject().put("ok", true).put("deleted", id))
    }

    private fun listSecrets(id: String): NanoHTTPD.Response {
        if (registry.get(id) == null) {
            return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        }
        val names = JSONArray()
        secretStore.names(id).forEach { names.put(it) }
        return jsonResponse(JSONObject().put("items", names).put("count", names.length()))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun putSecret(id: String, session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        if (registry.get(id) == null) {
            return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        }
        val body = parseJsonBody(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A JSON secret body is required")
        val key = body.opt("key") as? String
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A secret key is required")
        val value = body.opt("value") as? String
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A secret value is required")
        secretStore.put(id, key, value)
        val names = JSONArray().apply { secretStore.names(id).forEach { put(it) } }
        return jsonResponse(JSONObject()
            .put("saved", true)
            .put("key", key)
            .put("items", names)
        ).apply { addHeader("Cache-Control", "no-store") }
    }

    private fun deleteSecret(id: String, key: String): NanoHTTPD.Response {
        if (registry.get(id) == null) {
            return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        }
        val deleted = secretStore.remove(id, key)
        return jsonResponse(JSONObject().put("deleted", deleted).put("key", key))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun deployGitHubStaticSite(id: String, session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val app = registry.get(id)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        if (app.runtime != HostingRuntime.STATIC || app.sourceType != HostingSourceType.GIT) {
            return error(NanoHTTPD.Response.Status.BAD_REQUEST, "GitHub deployments require a static Git application")
        }
        val body = parseJsonBody(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A JSON GitHub deployment request is required")
        val repositoryUrl = body.optString("repository_url").trim()
        val branch = body.optString("branch", "main").trim()
        if (repositoryUrl.isBlank() || branch.isBlank()) {
            return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A public GitHub repository URL and branch are required")
        }
        val archive = githubSource.downloadAndNormalize(repositoryUrl, branch, temporaryDirectory)
        return try {
            val release = deploymentManager.deploy(id, archive)
            jsonResponse(JSONObject().put("deployment", JSONObject()
                .put("id", release.id)
                .put("app_id", release.appId)
                .put("state", "active")
                .put("file_count", release.fileCount)
                .put("expanded_bytes", release.expandedBytes)
                .put("created_at", release.createdAt)
            )).apply {
                addHeader("Cache-Control", "no-store")
                addHeader("Location", "/api/hosting/apps/" + id + "/deployments")
            }
        } finally {
            archive.delete()
        }
    }

    private fun deployStaticSite(id: String, session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        val app = registry.get(id)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        val availability = HostingRuntimeCatalog.get(app.runtime)
        if (!availability.available) {
            return error(
                NanoHTTPD.Response.Status.CONFLICT,
                availability.reason ?: "The selected runtime is unavailable on this Host"
            )
        }
        if (app.sourceType == HostingSourceType.GIT) {
            return error(
                NanoHTTPD.Response.Status.CONFLICT,
                "Git applications must use the GitHub deployment endpoint"
            )
        }
        val length = session.headers["content-length"]?.toLongOrNull()
            ?: return error(NanoHTTPD.Response.Status.LENGTH_REQUIRED, "Content-Length is required")
        if (length !in 1..MAX_MULTIPART_BYTES) {
            return error(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "ZIP deployment upload exceeds 32 MiB")
        }
        val contentType = session.headers["content-type"].orEmpty()
        if (!contentType.startsWith("multipart/form-data", ignoreCase = true)) {
            return error(NanoHTTPD.Response.Status.UNSUPPORTED_MEDIA_TYPE, "Upload a ZIP file as multipart form data")
        }
        val upload = parseMultipartFile(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A multipart file field is required")
        val temporary = upload.second
        return try {
            if (!temporary.isFile || temporary.length() !in 1..StaticSiteArchiveInstaller.MAX_ARCHIVE_BYTES) {
                return error(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "ZIP archive exceeds the 32 MiB limit")
            }
            val release = deploymentManager.deploy(id, temporary)
            jsonResponse(JSONObject()
                .put("deployment", JSONObject()
                    .put("id", release.id)
                    .put("app_id", release.appId)
                    .put("state", "active")
                    .put("file_count", release.fileCount)
                    .put("expanded_bytes", release.expandedBytes)
                    .put("created_at", release.createdAt)
                )
            ).apply {
                addHeader("Cache-Control", "no-store")
                addHeader("Location", "/api/hosting/apps/$id/deployments")
            }
        } finally {
            temporary.delete()
        }
    }

    private fun listDeployments(id: String): NanoHTTPD.Response {
        staticAppError(id)?.let { return it }
        val items = JSONArray()
        val activeReleaseId = deploymentManager.activeReleaseId(id)
        deploymentManager.releases(id).forEach { release ->
            items.put(JSONObject()
                .put("id", release.id)
                .put("app_id", release.appId)
                .put("active", release.id == activeReleaseId)
                .put("file_count", release.fileCount)
                .put("expanded_bytes", release.expandedBytes)
                .put("created_at", release.createdAt))
        }
        return jsonResponse(JSONObject().put("items", items).put("count", items.length()))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun exportStaticBackup(id: String): NanoHTTPD.Response {
        staticAppError(id)?.let { return it }
        val backup = deploymentManager.createBackup(id, temporaryDirectory)
        val input = object : java.io.FilterInputStream(FileInputStream(backup.file)) {
            override fun close() {
                try {
                    super.close()
                } finally {
                    backup.file.delete()
                }
            }
        }
        return NanoHTTPD.newFixedLengthResponse(
            NanoHTTPD.Response.Status.OK,
            "application/zip",
            input,
            backup.file.length()
        ).apply {
            addHeader("Cache-Control", "no-store")
            addHeader("X-Content-Type-Options", "nosniff")
            addHeader("Content-Disposition", "attachment; filename=\"${backup.file.name}\"")
            addHeader("X-PocketLink-Backup-Files", backup.fileCount.toString())
            addHeader("X-PocketLink-Backup-Expanded-Bytes", backup.expandedBytes.toString())
        }
    }

    private fun restoreStaticBackup(id: String, session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        staticAppError(id)?.let { return it }
        val length = session.headers["content-length"]?.toLongOrNull()
            ?: return error(NanoHTTPD.Response.Status.LENGTH_REQUIRED, "Content-Length is required")
        if (length !in 1..MAX_MULTIPART_BYTES) {
            return error(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "Backup upload exceeds 32 MiB")
        }
        val contentType = session.headers["content-type"].orEmpty()
        if (!contentType.startsWith("multipart/form-data", ignoreCase = true)) {
            return error(NanoHTTPD.Response.Status.UNSUPPORTED_MEDIA_TYPE, "Upload a backup ZIP as multipart form data")
        }
        val upload = parseMultipartFile(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A multipart backup file field is required")
        val archive = upload.second
        return try {
            if (!archive.isFile || archive.length() !in 1..StaticSiteBackupArchive.MAX_ARCHIVE_BYTES) {
                return error(NanoHTTPD.Response.Status.PAYLOAD_TOO_LARGE, "Backup archive exceeds the 32 MiB limit")
            }
            val release = deploymentManager.deploy(id, archive)
            jsonResponse(JSONObject().put("deployment", JSONObject()
                .put("id", release.id)
                .put("app_id", release.appId)
                .put("state", "active")
                .put("restored", true)
                .put("file_count", release.fileCount)
                .put("expanded_bytes", release.expandedBytes)
                .put("created_at", release.createdAt)
            )).apply {
                addHeader("Cache-Control", "no-store")
                addHeader("Location", "/api/hosting/apps/$id/deployments")
            }
        } finally {
            archive.delete()
        }
    }

    private fun rollbackStaticSite(id: String, session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response {
        staticAppError(id)?.let { return it }
        val body = parseJsonBody(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A JSON rollback request is required")
        val releaseId = body.optString("release_id").trim()
        if (releaseId.isBlank()) {
            return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A release_id is required")
        }
        val release = deploymentManager.rollback(id, releaseId)
        return jsonResponse(JSONObject().put("deployment", JSONObject()
            .put("id", release.id)
            .put("app_id", release.appId)
            .put("state", "active")
            .put("rolled_back", true)
            .put("created_at", release.createdAt)
        )).apply { addHeader("Cache-Control", "no-store") }
    }

    private fun serveStaticAsset(id: String, requestPath: String, method: NanoHTTPD.Method): NanoHTTPD.Response {
        staticAppError(id)?.let { return it }
        val directory = deploymentManager.activeDirectory(id)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "No active static release exists")
        val file = StaticSiteFileResolver().resolve(directory, requestPath)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "Static asset not found")
        val response = NanoHTTPD.newFixedLengthResponse(
            NanoHTTPD.Response.Status.OK,
            StaticSiteFileResolver().mimeType(file),
            FileInputStream(file),
            file.length()
        )
        response.addHeader("Cache-Control", "private, no-store")
        response.addHeader("X-Content-Type-Options", "nosniff")
        // Static deployments are untrusted active content. A sandboxed opaque
        // origin keeps their JavaScript from sharing the authenticated Host origin.
        response.addHeader(
            "Content-Security-Policy",
            "sandbox allow-scripts allow-forms allow-popups allow-downloads"
        )
        if (method == NanoHTTPD.Method.HEAD) response.setRequestMethod(NanoHTTPD.Method.HEAD)
        return response
    }

    private fun staticAppError(id: String): NanoHTTPD.Response? {
        val app = registry.get(id)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        if (app.runtime != HostingRuntime.STATIC) {
            return error(
                NanoHTTPD.Response.Status.CONFLICT,
                HostingRuntimeCatalog.get(app.runtime).reason
                    ?: "Static site operations are not supported by this application runtime"
            )
        }
        return null
    }

    private fun HostingAppRecord.toJson() = JSONObject()
        .put("id", id)
        .put("name", name)
        .put("slug", slug)
        .put("runtime", runtime.wireValue)
        .put("workload_type", workloadType.wireValue)
        .put("source_type", sourceType.wireValue)
        .put("source_label", sourceLabel ?: JSONObject.NULL)
        .put("state", state.wireValue)
        .put("created_at", createdAt)
        .put("updated_at", updatedAt)

    private fun error(status: NanoHTTPD.Response.Status, message: String): NanoHTTPD.Response =
        NanoHTTPD.newFixedLengthResponse(
            status,
            "application/json; charset=utf-8",
            JSONObject().put("detail", message).toString()
        ).apply {
            addHeader("Cache-Control", "no-store")
            addHeader("X-Content-Type-Options", "nosniff")
        }

    companion object {
        private const val BASE_PATH = "/api/hosting/"
        private const val MAX_MULTIPART_BYTES = 33L * 1024 * 1024
    }
}
