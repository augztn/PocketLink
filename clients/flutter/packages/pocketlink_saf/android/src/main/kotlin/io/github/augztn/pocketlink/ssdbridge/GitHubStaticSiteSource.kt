package io.github.augztn.pocketlink.ssdbridge

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/** Downloads public GitHub source archives without executing repository content. */
internal class GitHubStaticSiteSource {
    data class Repository(val owner: String, val name: String)

    private val OWNER_OR_REPO = Regex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$")
    private val BRANCH = Regex("^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")
    private val REDIRECT_HOSTS = setOf(
        "codeload.github.com",
        "objects.githubusercontent.com",
        "github-cloud.s3.amazonaws.com",
        "release-assets.githubusercontent.com"
    )

    fun parseRepositoryUrl(raw: String): Repository {
        val uri = try {
            URI(raw.trim())
        } catch (_: Exception) {
            throw IllegalArgumentException("Enter a valid public GitHub repository URL")
        }
        require(uri.scheme.equals("https", ignoreCase = true) &&
            uri.host.equals("github.com", ignoreCase = true) &&
            uri.port == -1 && uri.userInfo == null &&
            uri.rawQuery == null && uri.rawFragment == null
        ) { "Only public HTTPS github.com repository URLs are supported" }
        val segments = uri.path.trim('/').split('/')
        require(segments.size == 2) { "Use a repository URL in the form https://github.com/owner/repository" }
        val owner = segments[0]
        val name = segments[1].removeSuffix(".git")
        require(OWNER_OR_REPO.matches(owner) && OWNER_OR_REPO.matches(name) &&
            !owner.endsWith('.') && !name.endsWith('.')
        ) { "The GitHub repository owner or name is invalid" }
        return Repository(owner, name)
    }

    fun validateBranch(raw: String): String {
        val branch = raw.trim()
        require(BRANCH.matches(branch) && !branch.contains("..") &&
            !branch.contains("//") && !branch.endsWith("/") &&
            !branch.endsWith(".") && "@{" !in branch &&
            branch != "@"
        ) { "Enter a valid branch name (maximum 128 characters)" }
        require(branch.split('/').all { part ->
            part.isNotEmpty() && part != "." && part != ".." &&
                !part.startsWith(".") && !part.endsWith(".") &&
                !part.endsWith(".lock") &&
                part.none { it.isWhitespace() || it in "~^:?*[\\\\]" || it.code < 0x20 || it.code == 0x7f }
        }) { "The branch name contains an invalid Git reference component" }
        return branch
    }

    fun downloadAndNormalize(repositoryUrl: String, branch: String, temporaryDirectory: File): File {
        val repository = parseRepositoryUrl(repositoryUrl)
        val cleanBranch = validateBranch(branch)
        check(temporaryDirectory.mkdirs() || temporaryDirectory.isDirectory) {
            "Could not create a temporary Git deployment directory"
        }
        val downloaded = File.createTempFile("github-source-", ".zip", temporaryDirectory)
        val normalized = File.createTempFile("github-site-", ".zip", temporaryDirectory)
        try {
            download(repository, cleanBranch, downloaded)
            normalizeArchive(downloaded, normalized)
            require(normalized.length() in 1..MAX_ARCHIVE_BYTES) {
                "The normalized GitHub archive exceeds the 32 MiB deployment limit"
            }
            return normalized
        } catch (error: Exception) {
            normalized.delete()
            throw error
        } finally {
            downloaded.delete()
        }
    }

    private fun download(repository: Repository, branch: String, destination: File) {
        val encodedRef = branch.split('/').joinToString("/") { encodeSegment(it) }
        var current = URI(
            "https://codeload.github.com/" + repository.owner + "/" + repository.name +
                "/zip/refs/heads/" + encodedRef
        )
        var redirects = 0
        while (true) {
            require(current.scheme.equals("https", true) &&
                (current.host.equals("codeload.github.com", true) ||
                    current.host.lowercase() in REDIRECT_HOSTS) &&
                current.userInfo == null && (current.port == -1 || current.port == 443)
            ) { "GitHub archive redirected to an unsupported host" }

            val connection = (URL(current.toString()).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = "GET"
                setRequestProperty("Accept", "application/zip")
                setRequestProperty("User-Agent", "PocketLink-Hosting")
            }
            try {
                val status = connection.responseCode
                if (status in 300..399) {
                    require(redirects < MAX_REDIRECTS) { "GitHub archive redirected too many times" }
                    val location = connection.getHeaderField("Location")
                        ?: throw IOException("GitHub archive returned an invalid redirect")
                    current = current.resolve(location)
                    redirects++
                    continue
                }
                if (status != HttpURLConnection.HTTP_OK) {
                    throw IOException("GitHub archive download failed (HTTP " + status + ")")
                }
                val declaredLength = connection.contentLengthLong
                require(declaredLength <= MAX_ARCHIVE_BYTES) {
                    "GitHub source archive exceeds the 32 MiB download limit"
                }
                connection.inputStream.use { input ->
                    FileOutputStream(destination).use { output ->
                        val buffer = ByteArray(COPY_BUFFER_BYTES)
                        var total = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            total += read
                            require(total <= MAX_ARCHIVE_BYTES) {
                                "GitHub source archive exceeds the 32 MiB download limit"
                            }
                            output.write(buffer, 0, read)
                        }
                    }
                }
                require(destination.length() > 0) { "GitHub returned an empty source archive" }
                return
            } finally {
                connection.disconnect()
            }
        }
    }

    internal fun normalizeArchive(source: File, destination: File) {
        var rootName: String? = null
        var entriesSeen = 0
        var filesSeen = 0
        var expandedBytes = 0L
        val explicitEntries = HashSet<String>()
        val files = HashSet<String>()

        ZipInputStream(BufferedInputStream(FileInputStream(source))).use { input ->
            ZipOutputStream(BufferedOutputStream(FileOutputStream(destination))).use { output ->
                while (true) {
                    val entry = input.nextEntry ?: break
                    entriesSeen++
                    require(entriesSeen <= MAX_ENTRIES) { "GitHub archive contains too many entries" }
                    val raw = entry.name
                    require(raw.isNotEmpty() && raw.length <= MAX_PATH_CHARS + 180 &&
                        '\u0000' !in raw && '\\' !in raw && !raw.startsWith("/")
                    ) { "GitHub archive contains an unsafe path" }
                    val path = raw.removeSuffix("/")
                    val parts = path.split('/')
                    require(parts.all { it.isNotEmpty() && it != "." && it != ".." }) {
                        "GitHub archive contains an unsafe path segment"
                    }
                    val root = rootName ?: parts.first().also { rootName = it }
                    require(parts.first() == root && root.matches(Regex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,179}$"))) {
                        "GitHub archive does not have one safe repository root directory"
                    }
                    val relativeParts = parts.drop(1)
                    if (relativeParts.isEmpty()) {
                        require(entry.isDirectory) { "GitHub archive contains a file outside its repository directory" }
                        input.closeEntry()
                        continue
                    }
                    val relative = relativeParts.joinToString("/")
                    require(relative.length <= MAX_PATH_CHARS &&
                        relativeParts.none { it.contains(':') }
                    ) { "GitHub archive contains an invalid deployment path" }
                    require(explicitEntries.add(relative)) { "GitHub archive contains duplicate paths" }
                    val ancestors = relativeParts.dropLast(1).indices.map { index ->
                        relativeParts.take(index + 1).joinToString("/")
                    }
                    require(ancestors.none { it in files }) {
                        "GitHub archive contains a file/directory path conflict"
                    }
                    if (entry.isDirectory) {
                        require(relative !in files) {
                            "GitHub archive contains a file/directory path conflict"
                        }
                        input.closeEntry()
                        continue
                    }
                    require(files.none { it.startsWith("$relative/") }) {
                        "GitHub archive contains a file/directory path conflict"
                    }
                    files.add(relative)
                    output.putNextEntry(ZipEntry(relative))
                    filesSeen++
                    var fileBytes = 0L
                    val buffer = ByteArray(COPY_BUFFER_BYTES)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        fileBytes += read
                        expandedBytes += read
                        require(fileBytes <= MAX_FILE_BYTES && expandedBytes <= MAX_EXPANDED_BYTES) {
                            "GitHub source expands beyond the deployment limits"
                        }
                        output.write(buffer, 0, read)
                    }
                    output.closeEntry()
                    input.closeEntry()
                }
            }
        }
        require(rootName != null && filesSeen > 0) { "GitHub repository archive contains no files" }
    }

    private fun encodeSegment(value: String): String =
        URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    companion object {
        const val MAX_ARCHIVE_BYTES = 32L * 1024 * 1024
        private const val MAX_EXPANDED_BYTES = 128L * 1024 * 1024
        private const val MAX_FILE_BYTES = 32L * 1024 * 1024
        private const val MAX_ENTRIES = 2_000
        private const val MAX_PATH_CHARS = 240
        private const val COPY_BUFFER_BYTES = 32 * 1024
        private const val CONNECT_TIMEOUT_MS = 10_000
        private const val READ_TIMEOUT_MS = 45_000
        private const val MAX_REDIRECTS = 3
    }
}
