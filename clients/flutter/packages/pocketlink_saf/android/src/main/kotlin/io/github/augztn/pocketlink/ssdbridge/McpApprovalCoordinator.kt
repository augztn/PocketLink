package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONArray
import org.json.JSONObject
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.UUID

/**
 * In-memory, one-use approval grants for MCP mutations.
 *
 * Call issueSensitiveApproval only after an explicit local user approval.
 * Call issueDeviceConfirmation only after a fresh on-device confirmation.
 * The transport must authenticate the client before any grant is consumed.
 */
internal class McpApprovalCoordinator(
    private val nowMillis: () -> Long = MonotonicClock::nowMillis,
    private val grantLifetimeMillis: Long = DEFAULT_GRANT_LIFETIME_MILLIS
) {
    internal data class Grant(
        val id: String,
        val expiresAtElapsedMillis: Long
    )

    private data class BoundGrant(
        val clientId: String,
        val toolName: String,
        val argumentsDigest: String,
        val expiresAtMillis: Long
    )

    internal data class PendingRequest(
        val id: String,
        val clientId: String,
        val toolName: String,
        val arguments: JSONObject,
        val createdAtElapsedMillis: Long,
        val expiresAtElapsedMillis: Long,
        var approvalGrantId: String? = null
    )

    private val sensitiveGrants = LinkedHashMap<String, BoundGrant>()
    private val deviceGrants = LinkedHashMap<String, BoundGrant>()
    private val pendingRequests = LinkedHashMap<String, PendingRequest>()

    init {
        require(grantLifetimeMillis in 1..MAX_GRANT_LIFETIME_MILLIS) {
            "Grant lifetime must be between 1 ms and 5 minutes"
        }
    }

    @Synchronized
    fun issueSensitiveApproval(
        clientId: String,
        toolName: String,
        arguments: JSONObject,
        approvedOnDevice: Boolean
    ): Grant? {
        if (!approvedOnDevice || !isValidBinding(clientId, toolName)) return null
        return issue(sensitiveGrants, clientId, toolName, arguments)
    }

    @Synchronized
    fun issueDeviceConfirmation(
        clientId: String,
        toolName: String,
        arguments: JSONObject,
        freshlyConfirmedOnDevice: Boolean
    ): Grant? {
        if (!freshlyConfirmedOnDevice || !isValidBinding(clientId, toolName)) return null
        return issue(deviceGrants, clientId, toolName, arguments)
    }

    /** Consumes the grant even when its binding does not match, preventing retries. */
    @Synchronized
    fun consumeSensitiveApproval(
        grantId: String,
        clientId: String,
        toolName: String,
        arguments: JSONObject
    ): Boolean = consume(sensitiveGrants, grantId, clientId, toolName, arguments)

    /** A destructive operation must consume a fresh device confirmation as well. */
    @Synchronized
    fun consumeDeviceConfirmation(
        grantId: String,
        clientId: String,
        toolName: String,
        arguments: JSONObject
    ): Boolean = consume(deviceGrants, grantId, clientId, toolName, arguments)

    @Synchronized
    fun requestApproval(clientId: String, toolName: String, arguments: JSONObject): PendingRequest? {
        pruneExpired()
        if (!isValidBinding(clientId, toolName) ||
            sensitiveGrants.size + deviceGrants.size + pendingRequests.values.count { it.approvalGrantId == null } >= MAX_PENDING_GRANTS
        ) return null
        val existing = pendingRequests.values.firstOrNull { request ->
            request.clientId == clientId && request.toolName == toolName &&
                constantTimeEquals(digest(request.arguments), digest(arguments))
        }
        if (existing != null) return existing.copy(arguments = JSONObject(existing.arguments.toString()))
        val now = nowMillis()
        val request = PendingRequest(UUID.randomUUID().toString(), clientId, toolName,
            JSONObject(arguments.toString()), now, now + grantLifetimeMillis)
        pendingRequests[request.id] = request
        return request
    }

    @Synchronized
    fun listPendingApprovals(): List<PendingRequest> {
        pruneExpired()
        return pendingRequests.values.map { it.copy(arguments = JSONObject(it.arguments.toString())) }
    }

    @Synchronized
    fun approvePendingRequest(requestId: String, approvedOnDevice: Boolean): Grant? {
        if (!approvedOnDevice) return null
        pruneExpired()
        val request = pendingRequests.remove(requestId) ?: return null
        val grant = issueSensitiveApproval(request.clientId, request.toolName, request.arguments, true)
        if (grant == null) {
            pendingRequests[requestId] = request
            return null
        }
        request.approvalGrantId = grant.id
        pendingRequests[requestId] = request
        return grant
    }

    @Synchronized
    fun rejectPendingRequest(requestId: String): Boolean = pendingRequests.remove(requestId) != null

    /** Lets any standard MCP client retry the identical call after local approval. */
    @Synchronized
    fun consumeApprovedRequest(clientId: String, toolName: String, arguments: JSONObject): Boolean {
        pruneExpired()
        val request = pendingRequests.values.firstOrNull {
            it.approvalGrantId != null && it.clientId == clientId && it.toolName == toolName &&
                constantTimeEquals(digest(it.arguments), digest(arguments))
        } ?: return false
        pendingRequests.remove(request.id)
        return consumeSensitiveApproval(request.approvalGrantId!!, clientId, toolName, arguments)
    }

    @Synchronized
    fun consumePendingApproval(requestId: String, clientId: String, toolName: String, arguments: JSONObject): Boolean {
        val request = pendingRequests.remove(requestId) ?: return false
        val grantId = request.approvalGrantId ?: return false
        if (request.expiresAtElapsedMillis <= nowMillis() || request.clientId != clientId ||
            request.toolName != toolName || !constantTimeEquals(digest(request.arguments), digest(arguments))
        ) return false
        return consumeSensitiveApproval(grantId, clientId, toolName, arguments)
    }

    @Synchronized
    fun revokeClient(clientId: String) {
        sensitiveGrants.entries.removeAll { it.value.clientId == clientId }
        deviceGrants.entries.removeAll { it.value.clientId == clientId }
        pendingRequests.entries.removeAll { it.value.clientId == clientId }
    }

    @Synchronized
    fun clear() {
        sensitiveGrants.clear()
        deviceGrants.clear()
        pendingRequests.clear()
    }

    private fun issue(
        store: MutableMap<String, BoundGrant>,
        clientId: String,
        toolName: String,
        arguments: JSONObject
    ): Grant? {
        pruneExpired()
        if (sensitiveGrants.size + deviceGrants.size +
            pendingRequests.values.count { it.approvalGrantId == null } >= MAX_PENDING_GRANTS
        ) return null
        val id = UUID.randomUUID().toString()
        val expiry = nowMillis() + grantLifetimeMillis
        store[id] = BoundGrant(clientId, toolName, digest(arguments), expiry)
        return Grant(id, expiry)
    }

    private fun consume(
        store: MutableMap<String, BoundGrant>,
        grantId: String,
        clientId: String,
        toolName: String,
        arguments: JSONObject
    ): Boolean {
        val grant = store.remove(grantId) ?: return false
        if (grant.expiresAtMillis <= nowMillis()) return false
        return grant.clientId == clientId &&
            grant.toolName == toolName &&
            constantTimeEquals(grant.argumentsDigest, digest(arguments))
    }

    private fun pruneExpired() {
        val now = nowMillis()
        sensitiveGrants.entries.removeAll { it.value.expiresAtMillis <= now }
        deviceGrants.entries.removeAll { it.value.expiresAtMillis <= now }
        pendingRequests.entries.removeAll { it.value.expiresAtElapsedMillis <= now }
    }

    private fun isValidBinding(clientId: String, toolName: String): Boolean =
        clientId.isNotBlank() && clientId.length <= 128 &&
            toolName.matches(Regex("[a-z][a-z0-9_]{1,63}"))

    private fun digest(value: JSONObject): String {
        val bytes = canonicalJson(value).toByteArray(StandardCharsets.UTF_8)
        val hash = MessageDigest.getInstance("SHA-256").digest(bytes)
        return hash.joinToString("") { "%02x".format(it) }
    }

    private fun canonicalJson(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "null"
        is JSONObject -> value.keys().asSequence().toList().sorted()
            .joinToString(prefix = "{", postfix = "}") { key ->
                JSONObject.quote(key) + ":" + canonicalJson(value.opt(key))
            }
        is JSONArray -> (0 until value.length()).joinToString(prefix = "[", postfix = "]") {
            canonicalJson(value.opt(it))
        }
        is String -> JSONObject.quote(value)
        is Number, is Boolean -> value.toString()
        else -> JSONObject.quote(value.toString())
    }

    private fun constantTimeEquals(left: String, right: String): Boolean {
        return MessageDigest.isEqual(
            left.toByteArray(StandardCharsets.US_ASCII),
            right.toByteArray(StandardCharsets.US_ASCII)
        )
    }

    companion object {
        const val DEFAULT_GRANT_LIFETIME_MILLIS = 120_000L
        const val MAX_GRANT_LIFETIME_MILLIS = 300_000L
        const val MAX_PENDING_GRANTS = 256
    }
}
