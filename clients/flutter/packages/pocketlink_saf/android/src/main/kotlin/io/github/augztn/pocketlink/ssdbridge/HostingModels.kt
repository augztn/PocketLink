package io.github.augztn.pocketlink.ssdbridge

import java.util.Locale

internal enum class HostingWorkload(val wireValue: String) {
    WEB("web"),
    TELEGRAM_BOT("telegram_bot");

    companion object {
        fun fromWire(value: String): HostingWorkload? =
            entries.firstOrNull { it.wireValue == value.trim().lowercase(Locale.ROOT) }
    }
}

internal enum class HostingRuntime(val wireValue: String) {
    NODE("node"),
    PYTHON("python"),
    GO("go"),
    PHP("php"),
    STATIC("static");

    companion object {
        fun fromWire(value: String): HostingRuntime? =
            entries.firstOrNull { it.wireValue == value.trim().lowercase(Locale.ROOT) }
    }
}


internal data class HostingRuntimeAvailability(
    val runtime: HostingRuntime,
    val available: Boolean,
    val reason: String?
)

/**
 * Runtime support is explicit and conservative. A staged runtime archive is
 * not executable on Android 10+ app-private storage, so only static hosting
 * is advertised until an Android-compatible launcher is implemented and
 * verified on-device.
 */
internal object HostingRuntimeCatalog {
    private const val ANDROID_RUNTIME_UNAVAILABLE =
        "Execution is not implemented for this Android Host. Runtime pack staging alone does not provide a safe executable runtime."

    val all: List<HostingRuntimeAvailability> = HostingRuntime.entries.map { runtime ->
        when (runtime) {
            HostingRuntime.STATIC -> HostingRuntimeAvailability(runtime, true, null)
            else -> HostingRuntimeAvailability(runtime, false, ANDROID_RUNTIME_UNAVAILABLE)
        }
    }

    fun get(runtime: HostingRuntime): HostingRuntimeAvailability =
        all.first { it.runtime == runtime }

    fun requireAvailable(runtime: HostingRuntime) {
        val availability = get(runtime)
        require(availability.available) {
            availability.reason ?: "The selected runtime is unavailable on this Android Host"
        }
    }
}

internal enum class HostingAppState(val wireValue: String) {
    DRAFT("draft"),
    DEPLOYED("deployed"),
    QUEUED("queued"),
    ACQUIRING("acquiring"),
    BUILDING("building"),
    BUILT("built"),
    STARTING("starting"),
    HEALTH_CHECK("health_check"),
    HEALTHY("healthy"),
    UNHEALTHY("unhealthy"),
    STOPPING("stopping"),
    STOPPED("stopped"),
    FAILED("failed"),
    DELETING("deleting"),
    DELETED("deleted");

    fun canTransitionTo(next: HostingAppState): Boolean =
        next in TRANSITIONS[this].orEmpty()

    companion object {
        private val TRANSITIONS = mapOf(
            DRAFT to setOf(QUEUED, DEPLOYED, DELETING),
            DEPLOYED to setOf(DEPLOYED, DELETING),
            QUEUED to setOf(ACQUIRING, FAILED, STOPPED, DELETING),
            ACQUIRING to setOf(BUILDING, FAILED, STOPPED, DELETING),
            BUILDING to setOf(BUILT, FAILED, STOPPED, DELETING),
            BUILT to setOf(STARTING, STOPPED, DELETING),
            STARTING to setOf(HEALTH_CHECK, FAILED, STOPPED, DELETING),
            HEALTH_CHECK to setOf(HEALTHY, FAILED, STOPPED, DELETING),
            HEALTHY to setOf(STOPPING, UNHEALTHY, DELETING),
            UNHEALTHY to setOf(STARTING, STOPPING, FAILED, DELETING),
            STOPPING to setOf(STOPPED, FAILED, DELETING),
            STOPPED to setOf(QUEUED, STARTING, DELETING),
            FAILED to setOf(QUEUED, STARTING, DELETING),
            DELETING to setOf(DELETED),
            DELETED to emptySet()
        )
    }
}

internal data class HostingResourcePolicy(
    val memoryLimitBytes: Long,
    val workspaceLimitBytes: Long,
    val buildTimeoutSeconds: Int
) {
    init {
        require(memoryLimitBytes in MIN_MEMORY_BYTES..MAX_MEMORY_BYTES) {
            "Memory limit is outside the supported range"
        }
        require(workspaceLimitBytes in MIN_WORKSPACE_BYTES..MAX_WORKSPACE_BYTES) {
            "Workspace limit is outside the supported range"
        }
        require(buildTimeoutSeconds in MIN_BUILD_TIMEOUT_SECONDS..MAX_BUILD_TIMEOUT_SECONDS) {
            "Build timeout is outside the supported range"
        }
    }

    companion object {
        const val MIN_MEMORY_BYTES = 64L * 1024 * 1024
        const val MAX_MEMORY_BYTES = 2L * 1024 * 1024 * 1024
        const val MIN_WORKSPACE_BYTES = 16L * 1024 * 1024
        const val MAX_WORKSPACE_BYTES = 20L * 1024 * 1024 * 1024
        const val MIN_BUILD_TIMEOUT_SECONDS = 30
        const val MAX_BUILD_TIMEOUT_SECONDS = 3_600
        val DEFAULT = HostingResourcePolicy(
            memoryLimitBytes = 256L * 1024 * 1024,
            workspaceLimitBytes = 512L * 1024 * 1024,
            buildTimeoutSeconds = 600
        )
    }
}

internal object HostingValidation {
    private val SLUG = Regex("^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$")
    private val ENVIRONMENT_KEY = Regex("^[A-Za-z_][A-Za-z0-9_]{0,127}$")

    fun slug(value: String): String {
        val normalized = value.trim().lowercase(Locale.ROOT)
        require(SLUG.matches(normalized)) { "Use 1–48 lowercase letters, numbers or internal hyphens" }
        require(normalized !in RESERVED_SLUGS) { "This application name is reserved" }
        return normalized
    }

    fun environment(values: Map<String, String>): Map<String, String> {
        require(values.size <= MAX_ENVIRONMENT_ENTRIES) { "Too many environment variables" }
        var totalBytes = 0
        val validated = LinkedHashMap<String, String>(values.size)
        values.forEach { (key, value) ->
            require(ENVIRONMENT_KEY.matches(key)) { "Invalid environment variable name" }
            require(value.length <= MAX_ENVIRONMENT_VALUE_CHARS) { "Environment variable value is too large" }
            totalBytes += key.toByteArray(Charsets.UTF_8).size + value.toByteArray(Charsets.UTF_8).size
            require(totalBytes <= MAX_ENVIRONMENT_TOTAL_BYTES) { "Environment configuration is too large" }
            validated[key] = value
        }
        return validated
    }

    const val MAX_ENVIRONMENT_ENTRIES = 128
    const val MAX_ENVIRONMENT_VALUE_CHARS = 16_384
    const val MAX_ENVIRONMENT_TOTAL_BYTES = 256 * 1024

    private val RESERVED_SLUGS = setOf(
        "api", "auth", "health", "login", "mcp", "share", "static", "hosting"
    )
}
