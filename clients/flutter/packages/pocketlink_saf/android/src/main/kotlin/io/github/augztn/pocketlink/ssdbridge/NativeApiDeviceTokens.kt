package io.github.augztn.pocketlink.ssdbridge

import android.content.SharedPreferences
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Revocable, per-device API credentials. Only SHA-256 digests are persisted;
 * the 256-bit secret is returned exactly once when a credential is issued.
 */
internal class NativeApiDeviceTokens(
    private val preferences: SharedPreferences,
    private val random: SecureRandom = SecureRandom(),
    private val nowMillis: () -> Long = System::currentTimeMillis
) {
    private val lock = Any()

    fun issue(label: String): JSONObject {
        val cleanLabel = label.trim().take(MAX_LABEL_LENGTH).ifBlank { "Unnamed device" }
        val idBytes = ByteArray(ID_BYTES).also(random::nextBytes)
        val secretBytes = ByteArray(SECRET_BYTES).also(random::nextBytes)
        val id = encode(idBytes)
        val secret = encode(secretBytes)
        val token = "$TOKEN_PREFIX$id.$secret"
        val entry = JSONObject()
            .put("id", id)
            .put("label", cleanLabel)
            .put("secret_sha256", digest(secret))
            .put("created_at", nowMillis())
        synchronized(lock) {
            val records = readRecords()
            if (records.length() >= MAX_TOKENS) {
                throw IllegalStateException("The device credential limit has been reached. Revoke an unused device first.")
            }
            records.put(entry)
            check(preferences.edit().putString(PREFERENCE_KEY, records.toString()).commit()) {
                "Could not persist the new device credential."
            }
        }
        return JSONObject()
            .put("id", id)
            .put("label", cleanLabel)
            .put("token", token)
            .put("created_at", nowMillis())
    }

    fun isValid(token: String): Boolean {
        if (token.length !in MIN_TOKEN_LENGTH..MAX_TOKEN_LENGTH || !token.startsWith(TOKEN_PREFIX)) return false
        val credential = token.removePrefix(TOKEN_PREFIX).split('.', limit = 2)
        if (credential.size != 2) return false
        val id = credential[0]
        val secret = credential[1]
        if (id.length != ENCODED_ID_LENGTH || secret.length != ENCODED_SECRET_LENGTH) return false
        val suppliedDigest = digest(secret)
        synchronized(lock) {
            val records = readRecords()
            for (index in 0 until records.length()) {
                val item = records.optJSONObject(index) ?: continue
                if (item.optString("id") != id) continue
                val expected = item.optString("secret_sha256")
                return expected.isNotEmpty() && MessageDigest.isEqual(
                    expected.toByteArray(Charsets.US_ASCII),
                    suppliedDigest.toByteArray(Charsets.US_ASCII)
                )
            }
        }
        return false
    }

    fun list(): JSONArray = synchronized(lock) {
        val source = readRecords()
        JSONArray().apply {
            for (index in 0 until source.length()) {
                val item = source.optJSONObject(index) ?: continue
                put(JSONObject()
                    .put("id", item.optString("id"))
                    .put("label", item.optString("label"))
                    .put("created_at", item.optLong("created_at")))
            }
        }
    }

    fun revoke(id: String): Boolean = synchronized(lock) {
        if (id.isBlank() || id.length > ENCODED_ID_LENGTH) return@synchronized false
        val source = readRecords()
        val retained = JSONArray()
        var removed = false
        for (index in 0 until source.length()) {
            val item = source.optJSONObject(index) ?: continue
            if (item.optString("id") == id) removed = true else retained.put(item)
        }
        if (removed) {
            check(preferences.edit().putString(PREFERENCE_KEY, retained.toString()).commit()) {
                "Could not persist device credential revocation."
            }
        }
        removed
    }

    private fun readRecords(): JSONArray {
        val raw = preferences.getString(PREFERENCE_KEY, null) ?: return JSONArray()
        return try {
            JSONArray(raw)
        } catch (error: Exception) {
            // Never reinterpret a damaged registry as empty: a later issue or
            // revoke would otherwise overwrite every credential record.
            throw IllegalStateException(
                "The device credential registry is corrupted; refusing to modify it.",
                error
            )
        }
    }

    private fun digest(value: String): String =
        Base64.encodeToString(
            MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8)),
            Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING
        )

    private fun encode(bytes: ByteArray): String =
        Base64.encodeToString(bytes, Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING)

    companion object {
        private const val PREFERENCE_KEY = "native_api_device_tokens_v1"
        private const val TOKEN_PREFIX = "plk_"
        private const val ID_BYTES = 12
        private const val SECRET_BYTES = 32
        private const val ENCODED_ID_LENGTH = 16
        private const val ENCODED_SECRET_LENGTH = 43
        private const val MIN_TOKEN_LENGTH = 64
        private const val MAX_TOKEN_LENGTH = 80
        private const val MAX_LABEL_LENGTH = 64
        private const val MAX_TOKENS = 128
    }
}
