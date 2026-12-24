package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

/**
 * Persistent paired-client registry. Only a SHA-256 verifier of each random
 * 256-bit bearer token is stored; the raw token is returned once at pairing
 * or rotation and cannot be recovered from preferences.
 */
internal class McpClientIdentityStore(
    private val persistence: Persistence,
    private val randomBytes: (Int) -> ByteArray = { size -> ByteArray(size).also(SecureRandom()::nextBytes) },
    private val nowMillis: () -> Long = System::currentTimeMillis
) {
    internal interface Persistence {
        fun read(): String?
        fun write(value: String)
    }

    internal data class Client(
        val id: String,
        val label: String,
        val scopes: Set<String>,
        val createdAtMillis: Long
    )

    internal data class PairingResult(val client: Client, val bearerToken: String)

    constructor(context: Context) : this(object : Persistence {
        private val prefs = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        override fun read(): String? = prefs.getString(KEY_CLIENTS, null)
        override fun write(value: String) {
            check(prefs.edit().putString(KEY_CLIENTS, value).commit()) {
                "Could not persist paired MCP client data."
            }
        }
    })

    /** Pairing must be called only by a trusted local UI after explicit user approval. */
    fun pair(label: String, scopes: Set<String>, approvedOnDevice: Boolean): PairingResult? = withStoreLock {
        if (!approvedOnDevice || !isValidLabel(label) || !isValidScopes(scopes)) return@withStoreLock null
        val records = readRecords()
        // Never evict an existing identity: callers must explicitly revoke a
        // client before another can be paired when the registry is full.
        if (records.length() >= MAX_PAIRED_CLIENTS) return@withStoreLock null
        val id = UUID.randomUUID().toString()
        val token = newToken()
        val client = Client(id, label.trim(), scopes.toSet(), nowMillis())
        records.put(id, encode(client, tokenDigest(token)))
        persistence.write(records.toString())
        PairingResult(client, token)
    }

    /** Returns identity and granted scopes only; never returns the bearer token. */
    fun authenticate(bearerToken: String): Client? = withStoreLock {
        if (!bearerToken.startsWith(TOKEN_PREFIX) || bearerToken.length > MAX_TOKEN_LENGTH) return@withStoreLock null
        val suppliedDigest = tokenDigest(bearerToken)
        val records = readRecords()
        val keys = records.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val record = records.optJSONObject(key) ?: continue
            val expected = record.optString("token_digest")
            if (expected.isNotBlank() && constantTimeEquals(expected, suppliedDigest)) {
                return@withStoreLock decode(key, record)
            }
        }
        null
    }

    /** Rotation invalidates the previous bearer token immediately. */
    fun rotate(clientId: String, approvedOnDevice: Boolean): String? = withStoreLock {
        if (!approvedOnDevice) return@withStoreLock null
        val records = readRecords()
        val record = records.optJSONObject(clientId) ?: return@withStoreLock null
        val token = newToken()
        record.put("token_digest", tokenDigest(token))
        persistence.write(records.toString())
        token
    }

    fun revoke(clientId: String): Boolean = withStoreLock {
        val records = readRecords()
        if (!records.has(clientId)) return@withStoreLock false
        records.remove(clientId)
        persistence.write(records.toString())
        true
    }

    fun listClients(): List<Client> = withStoreLock {
        val records = readRecords()
        val result = ArrayList<Client>(records.length())
        val keys = records.keys()
        while (keys.hasNext()) {
            val id = keys.next()
            records.optJSONObject(id)?.let { record ->
                runCatching { decode(id, record) }.getOrNull()?.let(result::add)
            }
        }
        result
    }

    private inline fun <T> withStoreLock(block: () -> T): T = synchronized(PROCESS_LOCK, block)

    private fun readRecords(): JSONObject {
        val raw = persistence.read() ?: return JSONObject()
        return try {
            JSONObject(raw)
        } catch (_: Exception) {
            throw IllegalStateException("Paired MCP client data is corrupted.")
        }
    }

    private fun encode(client: Client, digest: String) = JSONObject()
        .put("label", client.label)
        .put("scopes", JSONArray(client.scopes.sorted()))
        .put("created_at", client.createdAtMillis)
        .put("token_digest", digest)

    private fun decode(id: String, record: JSONObject): Client {
        val scopesJson = record.optJSONArray("scopes") ?: JSONArray()
        val scopes = (0 until scopesJson.length()).map { scopesJson.getString(it) }.toSet()
        require(isValidScopes(scopes))
        return Client(id, record.getString("label"), scopes, record.getLong("created_at"))
    }

    private fun newToken(): String {
        val bytes = randomBytes(TOKEN_BYTES)
        require(bytes.size == TOKEN_BYTES) { "Secure random source returned an invalid token." }
        return TOKEN_PREFIX + Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    private fun tokenDigest(token: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(token.toByteArray(Charsets.UTF_8))
        return Base64.getEncoder().withoutPadding().encodeToString(digest)
    }

    private fun constantTimeEquals(left: String, right: String): Boolean =
        MessageDigest.isEqual(left.toByteArray(Charsets.US_ASCII), right.toByteArray(Charsets.US_ASCII))

    private fun isValidLabel(label: String): Boolean =
        label.trim().isNotEmpty() && label.trim().length <= MAX_LABEL_LENGTH &&
            label.none { it.isISOControl() }

    private fun isValidScopes(scopes: Set<String>): Boolean =
        scopes.isNotEmpty() && scopes.size <= ALLOWED_SCOPES.size && scopes.all { it in ALLOWED_SCOPES }

    companion object {
        private val PROCESS_LOCK = Any()
        private const val PREFERENCES = "pocketlink-mcp-clients"
        private const val KEY_CLIENTS = "paired_clients"
        private const val TOKEN_PREFIX = "plmcp_"
        private const val TOKEN_BYTES = 32
        private const val MAX_TOKEN_LENGTH = 96
        private const val MAX_LABEL_LENGTH = 48
        const val MAX_PAIRED_CLIENTS = 256
        val ALLOWED_SCOPES = setOf("read", "sensitive", "destructive")
    }
}
