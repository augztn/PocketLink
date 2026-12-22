package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD
import org.json.JSONArray
import org.json.JSONObject

internal class HostingApiRoutes(
    private val registry: HostingRegistry,
    private val parseJsonBody: (NanoHTTPD.IHTTPSession) -> JSONObject?,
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
                segments.size == 3 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.GET -> listApps(session)
                segments.size == 3 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.POST -> createApp(session)
                segments.size == 4 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.GET -> getApp(segments[3])
                segments.size == 4 && segments[2] == "apps" &&
                    session.method == NanoHTTPD.Method.DELETE -> deleteApp(segments[3])
                else -> error(
                    if (segments.size in 3..4) NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED
                    else NanoHTTPD.Response.Status.NOT_FOUND,
                    "Unsupported hosting operation"
                )
            }
        } catch (error: IllegalArgumentException) {
            error(NanoHTTPD.Response.Status.BAD_REQUEST, error.message ?: "Invalid hosting request")
        } catch (error: android.database.sqlite.SQLiteConstraintException) {
            error(NanoHTTPD.Response.Status.CONFLICT, "An application with this slug already exists")
        } catch (error: IllegalStateException) {
            error(NanoHTTPD.Response.Status.CONFLICT, error.message ?: "Hosting state conflict")
        } catch (_: Exception) {
            error(NanoHTTPD.Response.Status.INTERNAL_ERROR, "The hosting request could not be completed")
        }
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
        val sourceLabel = body.optString("source_label").takeIf { body.has("source_label") && it.isNotBlank() }
        val record = registry.create(name, slug, runtime, sourceType, sourceLabel)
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
        return jsonResponse(JSONObject().put("ok", true).put("deleted", id))
            .apply { addHeader("Cache-Control", "no-store") }
    }

    private fun HostingAppRecord.toJson() = JSONObject()
        .put("id", id)
        .put("name", name)
        .put("slug", slug)
        .put("runtime", runtime.wireValue)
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
    }
}
