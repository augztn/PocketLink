package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import fi.iki.elonen.NanoHTTPD
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.StandardCopyOption

/**
 * Restricted workspace console. This deliberately does not invoke a shell or
 * execute uploaded application code; each supported command is implemented as
 * a bounded filesystem operation inside one application's private workspace.
 */
internal object HostingWorkspaceConsoleOutput {
    const val MAX_DISPLAY_LINES = 20

    fun head(content: String): String =
        content.lineSequence().take(MAX_DISPLAY_LINES).joinToString("\n")

    fun tail(content: String): String =
        content.lineSequence().toList().takeLast(MAX_DISPLAY_LINES).joinToString("\n")
}

internal object HostingWorkspaceSearch {
    const val MAX_VISITED_ENTRIES = 1_000
    const val MAX_RESULTS = 100
    const val MAX_DEPTH = 12

    fun find(root: File, query: String): String {
        require(query.isNotBlank() && query.length <= 128 &&
            !query.contains('\u0000') && !query.contains('/') && !query.contains('\\\\')) {
            "Enter a filename fragment (1–128 characters)"
        }
        val canonicalRoot = root.canonicalFile
        require(canonicalRoot.isDirectory) { "Workspace directory not found" }
        val needle = query.trim().lowercase(Locale.ROOT)
        val pending = ArrayDeque<Pair<File, Int>>()
        val visited = HashSet<String>()
        val matches = ArrayList<String>()
        pending.add(canonicalRoot to 0)
        var visitedCount = 0
        var truncated = false
        while (pending.isNotEmpty()) {
            val (directory, depth) = pending.removeFirst()
            val canonicalDirectory = directory.canonicalFile
            require(canonicalDirectory == canonicalRoot ||
                canonicalDirectory.path.startsWith(canonicalRoot.path + File.separator)) {
                "Workspace contains an unsafe symbolic link"
            }
            if (!visited.add(canonicalDirectory.path)) continue
            val remaining = MAX_VISITED_ENTRIES - visitedCount
            val children = ArrayList<File>(minOf(remaining + 1, 64))
            var directoryHasMore = false
            java.nio.file.Files.newDirectoryStream(canonicalDirectory.toPath()).use { stream ->
                for (entry in stream) {
                    if (children.size > remaining) {
                        directoryHasMore = true
                        break
                    }
                    children.add(entry.toFile())
                }
            }
            children.sortBy { it.name }
            for (child in children) {
                if (++visitedCount > MAX_VISITED_ENTRIES) {
                    truncated = true
                    break
                }
                val canonicalChild = child.canonicalFile
                require(canonicalChild == canonicalRoot ||
                    canonicalChild.path.startsWith(canonicalRoot.path + File.separator)) {
                    "Workspace contains an unsafe symbolic link"
                }
                if (child.name.lowercase(Locale.ROOT).contains(needle)) {
                    val relative = canonicalChild.relativeTo(canonicalRoot).invariantSeparatorsPath
                    matches.add((if (canonicalChild.isDirectory) "d " else "f ") + "/" + relative)
                    if (matches.size >= MAX_RESULTS) {
                        truncated = pending.isNotEmpty() || directoryHasMore || children.lastOrNull() != child
                        break
                    }
                }
                if (canonicalChild.isDirectory) {
                    if (depth < MAX_DEPTH && canonicalChild.path !in visited) {
                        pending.add(canonicalChild to depth + 1)
                    } else if (depth >= MAX_DEPTH) {
                        truncated = true
                    }
                }
            }
            if (directoryHasMore) truncated = true
            if (truncated) break
        }
        val output = matches.ifEmpty { listOf("(no matches)") }.toMutableList()
        if (truncated) output.add("… search limit reached; narrow the filename fragment")
        return output.joinToString("\n")
    }
}

internal object HostingWorkspacePathPolicy {
    fun normalizeRelativePath(rawPath: String): String {
        require(rawPath.length <= 240) { "Path is too long" }
        require(!rawPath.contains('\u0000') && !rawPath.startsWith("/") &&
            !rawPath.startsWith("\\\\") && !Regex("^[A-Za-z]:").containsMatchIn(rawPath)) {
            "Use a relative workspace path"
        }
        val normalized = rawPath.replace('\\', '/')
        require(normalized.split('/').none { it == ".." }) {
            "Parent-directory traversal is not allowed"
        }
        return normalized
    }
}

internal class HostingTerminalApiRoutes(
    context: Context,
    private val registry: HostingRegistry,
    private val parseJsonBody: (NanoHTTPD.IHTTPSession) -> JSONObject?,
    private val jsonResponse: (JSONObject) -> NanoHTTPD.Response
) {
    private val workspaceRoot = File(context.filesDir, "hosting").canonicalFile

    fun serveCapabilities(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (session.uri != CAPABILITIES_PATH) return null
        if (session.method != NanoHTTPD.Method.GET) {
            return error(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Use GET for hosting capabilities")
        }
        return jsonResponse(
            JSONObject()
                .put("platform", "android")
                .put("workspace_console", true)
                .put("environment_secrets", true)
                .put("interactive_shell", false)
                .put("process_execution", false)
                .put("ssh", false)
                .put("sftp", false)
                .put("ssh_reason", "An Android-compatible SSH server has not passed platform validation.")
        ).apply { addHeader("Cache-Control", "no-store") }
    }

    fun serve(session: NanoHTTPD.IHTTPSession): NanoHTTPD.Response? {
        if (!session.uri.startsWith(BASE_PATH)) return null
        if (session.method != NanoHTTPD.Method.POST) {
            return error(NanoHTTPD.Response.Status.METHOD_NOT_ALLOWED, "Use POST for workspace console commands")
        }
        val appId = session.uri.removePrefix(BASE_PATH).substringBefore('/')
        if (appId.isBlank() || appId.contains('/')) {
            return error(NanoHTTPD.Response.Status.BAD_REQUEST, "An application ID is required")
        }
        val app = registry.get(appId)
            ?: return error(NanoHTTPD.Response.Status.NOT_FOUND, "Application not found")
        val body = parseJsonBody(session)
            ?: return error(NanoHTTPD.Response.Status.BAD_REQUEST, "A JSON command request is required")
        val command = body.optString("command").trim()
        val argument = body.optString("path", ".")
        return try {
            val root = workspaceFor(app.id)
            val target = resolve(root, argument)
            val output = when (command) {
                "help" -> HELP
                "pwd" -> if (target == root) "/" else "/" + target.relativeTo(root).invariantSeparatorsPath
                "ls" -> list(root, target)
                "find" -> HostingWorkspaceSearch.find(root, argument)
                "cat" -> readText(root, target)
                "head" -> HostingWorkspaceConsoleOutput.head(readText(root, target))
                "tail" -> HostingWorkspaceConsoleOutput.tail(readText(root, target))
                "stat" -> stat(root, target)
                "write" -> writeText(root, target, body.optString("content"))
                "touch" -> touchFile(root, target)
                "mkdir" -> {
                    require(target != root) { "The workspace root already exists" }
                    require(!target.exists()) { "The path already exists" }
                    require(target.mkdirs()) { "Could not create the directory" }
                    "Created /" + target.relativeTo(root).invariantSeparatorsPath
                }
                else -> throw IllegalArgumentException("Unsupported command. Run 'help' for the allowed commands.")
            }
            NativeDiagnostics.record(
                level = "INFO", category = "hosting", component = "workspace_console",
                message = "Workspace console command completed",
                fields = mapOf("app_id" to app.id, "command" to command)
            )
            jsonResponse(JSONObject().put("ok", true).put("command", command).put("output", output))
                .apply { addHeader("Cache-Control", "no-store") }
        } catch (error: IllegalArgumentException) {
            error(NanoHTTPD.Response.Status.BAD_REQUEST, error.message ?: "Invalid workspace command")
        } catch (_: Exception) {
            error(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Workspace command could not be completed")
        }
    }

    private fun workspaceFor(appId: String): File {
        val appDirectory = File(workspaceRoot, appId).canonicalFile
        require(appDirectory.parentFile == workspaceRoot && appDirectory.name == appId) {
            "Invalid application workspace"
        }
        val workspace = File(appDirectory, "workspace")
        if (!workspace.exists()) require(workspace.mkdirs()) { "Could not initialize workspace" }
        val canonical = workspace.canonicalFile
        require(canonical.parentFile == appDirectory && canonical.isDirectory) {
            "Workspace path is not a safe directory"
        }
        return canonical
    }

    private fun resolve(root: File, rawPath: String): File {
        val normalized = HostingWorkspacePathPolicy.normalizeRelativePath(rawPath)
        val candidate = File(root, normalized).canonicalFile
        require(candidate == root || candidate.path.startsWith(root.path + File.separator)) {
            "Path escapes the application workspace"
        }
        return candidate
    }

    private fun list(root: File, directory: File): String {
        require(directory.isDirectory) { "Directory not found" }
        val children = directory.listFiles()?.sortedBy { it.name } ?: emptyList()
        require(children.size <= MAX_LIST_ENTRIES) { "Directory contains too many entries to display" }
        return children.joinToString("\n") { child ->
            val safe = child.canonicalFile
            require(safe == root || safe.path.startsWith(root.path + File.separator)) {
                "Workspace contains an unsafe symbolic link"
            }
            (if (child.isDirectory) "d " else "f ") + child.name +
                if (child.isFile) " (" + child.length() + " bytes)" else ""
        }.ifEmpty { "(empty)" }
    }

    private fun stat(root: File, file: File): String {
        require(file.exists()) { "Path not found" }
        val canonical = file.canonicalFile
        require(canonical == root || canonical.path.startsWith(root.path + File.separator)) {
            "Path escapes the application workspace"
        }
        val type = when {
            file.isDirectory -> "directory"
            file.isFile -> "file"
            else -> "other"
        }
        return buildString {
            append("Type: ").append(type)
            if (file.isFile) append("\nSize: ").append(file.length()).append(" bytes")
            append("\nModified: ").append(file.lastModified())
            append("\nPath: /").append(if (file == root) "" else file.relativeTo(root).invariantSeparatorsPath)
        }
    }

    private fun touchFile(root: File, file: File): String {
        require(file != root) { "Choose a file path inside the workspace" }
        val parent = file.parentFile?.canonicalFile
            ?: throw IllegalArgumentException("A parent directory is required")
        require(parent == root || parent.path.startsWith(root.path + File.separator)) {
            "File parent escapes the application workspace"
        }
        require(parent.isDirectory) { "Parent directory not found" }
        require(!file.exists()) { "The path already exists" }
        require(file.createNewFile()) { "Could not create file" }
        return "Created /" + file.relativeTo(root).invariantSeparatorsPath
    }

    private fun writeText(root: File, file: File, content: String): String {
        require(file != root && !file.isDirectory) { "Choose a file path inside the workspace" }
        val bytes = content.toByteArray(StandardCharsets.UTF_8)
        require(bytes.size <= MAX_READ_BYTES) { "Text content exceeds the 32 KiB write limit" }
        require(bytes.none { it == 0.toByte() }) { "NUL bytes are not allowed in text files" }
        val parent = file.parentFile?.canonicalFile
            ?: throw IllegalArgumentException("A parent directory is required")
        require(parent == root || parent.path.startsWith(root.path + File.separator)) {
            "File parent escapes the application workspace"
        }
        require(parent.isDirectory) { "Parent directory not found" }
        if (file.exists()) {
            val canonical = file.canonicalFile
            require(canonical == root || canonical.path.startsWith(root.path + File.separator)) {
                "File escapes the application workspace"
            }
        }
        val temporary = File.createTempFile("pl-write-", ".tmp", parent)
        try {
            temporary.outputStream().use { it.write(bytes) }
            try {
                java.nio.file.Files.move(
                    temporary.toPath(), file.toPath(),
                    StandardCopyOption.ATOMIC_MOVE,
                    StandardCopyOption.REPLACE_EXISTING
                )
            } catch (_: AtomicMoveNotSupportedException) {
                java.nio.file.Files.move(
                    temporary.toPath(), file.toPath(),
                    StandardCopyOption.REPLACE_EXISTING
                )
            }
        } finally {
            temporary.delete()
        }
        return "Wrote ${bytes.size} bytes to /" + file.relativeTo(root).invariantSeparatorsPath
    }

    private fun readText(root: File, file: File): String {
        require(file.isFile) { "File not found" }
        val canonical = file.canonicalFile
        require(canonical == root || canonical.path.startsWith(root.path + File.separator)) {
            "File escapes the application workspace"
        }
        require(file.length() <= MAX_READ_BYTES) { "File exceeds the 32 KiB console read limit" }
        val bytes = file.inputStream().use { input ->
            ByteArrayOutputStream().use { output ->
                val buffer = ByteArray(8 * 1024)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (count == 0) continue
                    require(output.size().toLong() + count <= MAX_READ_BYTES) {
                        "File exceeds the 32 KiB console read limit"
                    }
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            }
        }
        require(bytes.none { it == 0.toByte() }) { "Binary files cannot be displayed in the console" }
        return String(bytes, StandardCharsets.UTF_8)
    }

    private fun error(status: NanoHTTPD.Response.Status, message: String) =
        NanoHTTPD.newFixedLengthResponse(
            status, "application/json; charset=utf-8",
            JSONObject().put("detail", message).toString()
        ).apply {
            addHeader("Cache-Control", "no-store")
            addHeader("X-Content-Type-Options", "nosniff")
        }

    companion object {
        private const val BASE_PATH = "/api/hosting/apps/"
        private const val CAPABILITIES_PATH = "/api/hosting/terminal/capabilities"
        private const val MAX_PATH_CHARS = 240
        private const val MAX_READ_BYTES = 32 * 1024L
        private const val MAX_LIST_ENTRIES = 200
        private const val HELP = "PocketLink workspace console (restricted; no shell execution)\n" +
            "help                 Show commands\n" +
            "pwd                  Show workspace path\n" +
            "ls [path]            List a workspace directory\n" +
            "find fragment        Search workspace filenames (bounded)\n" +
            "cat path             Read a UTF-8 text file (max 32 KiB)\n" +
            "head path            Show the first 20 lines\n" +
            "tail path            Show the last 20 lines\n" +
            "stat path            Show file metadata\n" +
            "mkdir path           Create a directory\n" +
            "touch path           Create an empty file\n" +
            "write path           Write UTF-8 text from the content field (max 32 KiB)"
    }
}
