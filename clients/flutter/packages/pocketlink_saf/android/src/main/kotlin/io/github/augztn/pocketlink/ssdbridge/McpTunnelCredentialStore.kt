package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Android-Keystore-backed storage for the OpenAI Secure MCP Tunnel runtime key. */
internal class McpTunnelCredentialStore(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    internal data class Credentials(val tunnelId: String, val apiKey: String)

    @Synchronized
    fun save(tunnelId: String, apiKey: String) {
        require(isValidTunnelId(tunnelId)) { "Tunnel ID is invalid." }
        require(isValidApiKey(apiKey)) { "Tunnel runtime key is invalid." }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
        cipher.updateAAD(tunnelId.toByteArray(Charsets.UTF_8))
        val encrypted = cipher.doFinal(apiKey.toByteArray(Charsets.UTF_8))
        check(prefs.edit()
            .putString(KEY_TUNNEL_ID, tunnelId)
            .putString(KEY_IV, Base64.encodeToString(cipher.iv, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))
            .putString(KEY_CIPHERTEXT, Base64.encodeToString(encrypted, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))
            .commit()) { "Could not save encrypted MCP tunnel credentials." }
    }

    @Synchronized
    fun load(): Credentials? {
        val tunnelId = prefs.getString(KEY_TUNNEL_ID, null) ?: return null
        val ivText = prefs.getString(KEY_IV, null) ?: return null
        val ciphertextText = prefs.getString(KEY_CIPHERTEXT, null) ?: return null
        require(isValidTunnelId(tunnelId)) { "Stored tunnel ID is invalid." }
        val iv = Base64.decode(ivText, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            .also { require(it.size == GCM_IV_BYTES) }
        val ciphertext = Base64.decode(ciphertextText, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
            .also { require(it.size in 17..MAX_CIPHERTEXT_BYTES) }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(create = false), GCMParameterSpec(GCM_TAG_BITS, iv))
        cipher.updateAAD(tunnelId.toByteArray(Charsets.UTF_8))
        val apiKey = cipher.doFinal(ciphertext).toString(Charsets.UTF_8)
        require(isValidApiKey(apiKey)) { "Stored tunnel runtime key is invalid." }
        return Credentials(tunnelId, apiKey)
    }

    @Synchronized
    fun clear() {
        check(prefs.edit().remove(KEY_TUNNEL_ID).remove(KEY_IV).remove(KEY_CIPHERTEXT).commit()) {
            "Could not clear MCP tunnel credentials."
        }
        val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        if (store.containsAlias(KEY_ALIAS)) store.deleteEntry(KEY_ALIAS)
    }

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (store.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        check(create) { "MCP tunnel encryption key is missing." }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE).run {
            init(
                KeyGenParameterSpec.Builder(
                    KEY_ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
            )
            generateKey()
        }
    }

    companion object {
        private const val PREFS_NAME = "pocketlink_mcp_tunnel"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "pocketlink_mcp_tunnel_runtime_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        private const val GCM_IV_BYTES = 12
        private const val MAX_CIPHERTEXT_BYTES = 528
        private const val KEY_TUNNEL_ID = "tunnel_id"
        private const val KEY_IV = "api_key_iv"
        private const val KEY_CIPHERTEXT = "api_key_ciphertext"

        private val TUNNEL_ID_PATTERN =
            Regex("^tunnel_(?:[a-z0-9]{32}|[a-z0-9]{4}_[a-z0-9]{32})$")

        fun isValidTunnelId(value: String): Boolean = TUNNEL_ID_PATTERN.matches(value)

        fun isValidApiKey(value: String): Boolean =
            value.isNotBlank() && value.length <= 512 &&
                value.all { it.code in 0x21..0x7e }
    }
}
