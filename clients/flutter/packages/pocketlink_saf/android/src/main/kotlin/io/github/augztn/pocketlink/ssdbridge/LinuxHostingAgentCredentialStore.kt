package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.net.URI
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Host-owned Linux Hosting Agent credentials.
 *
 * The bearer token is encrypted at rest with a non-exportable Android Keystore
 * AES-256-GCM key. Only the in-process Host API should read the plaintext token;
 * browser responses must expose connection metadata, never this value.
 */
internal class LinuxHostingAgentCredentialStore(context: Context) {
    private val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    data class Config(val endpoint: String, val token: String)

    @Synchronized
    fun read(): Config? {
        val encoded = preferences.getString(CIPHERTEXT, null) ?: return null
        val ivEncoded = preferences.getString(IV, null) ?: return null
        return try {
            val iv = Base64.decode(ivEncoded, Base64.NO_WRAP)
            val ciphertext = Base64.decode(encoded, Base64.NO_WRAP)
            require(iv.size == GCM_IV_BYTES && ciphertext.size in (GCM_TAG_BYTES + 2)..MAX_CIPHERTEXT_BYTES)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.updateAAD(AAD)
            val plaintext = cipher.doFinal(ciphertext)
            val parts = String(plaintext, StandardCharsets.UTF_8).split('\n', limit = 2)
            require(parts.size == 2 && isValidEndpoint(parts[0]) && isValidToken(parts[1]))
            Config(parts[0], parts[1])
        } catch (_: Exception) {
            clear()
            null
        }
    }

    @Synchronized
    fun save(endpoint: String, token: String) {
        val normalized = endpoint.trim().trimEnd('/')
        val secret = token.trim()
        require(isValidEndpoint(normalized)) { "Use an HTTPS Linux Hosting Agent URL. HTTP is allowed only for localhost." }
        require(isValidToken(secret)) { "The Agent bearer token must be at least 32 characters without whitespace." }
        val plaintext = "$normalized\n$secret".toByteArray(StandardCharsets.UTF_8)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        cipher.updateAAD(AAD)
        val ciphertext = cipher.doFinal(plaintext)
        val editor = preferences.edit()
            .putString(IV, Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .putString(CIPHERTEXT, Base64.encodeToString(ciphertext, Base64.NO_WRAP))
        check(editor.commit()) { "Could not persist Linux Hosting Agent credentials." }
    }

    @Synchronized
    fun clear() {
        check(preferences.edit().remove(IV).remove(CIPHERTEXT).commit()) {
            "Could not clear Linux Hosting Agent credentials."
        }
    }

    private fun isValidToken(value: String): Boolean =
        value.length >= MIN_TOKEN_LENGTH && value.none(Char::isWhitespace) && '\u0000' !in value

    private fun isValidEndpoint(value: String): Boolean {
        val uri = runCatching { URI(value) }.getOrNull() ?: return false
        if (!uri.isAbsolute || uri.rawAuthority == null || uri.userInfo != null ||
            uri.rawQuery != null || uri.rawFragment != null ||
            (uri.rawPath != null && uri.rawPath.isNotEmpty() && uri.rawPath != "/")) return false
        val scheme = uri.scheme?.lowercase() ?: return false
        val host = uri.host?.lowercase() ?: return false
        if (scheme == "https") return host.isNotBlank()
        return scheme == "http" && host in LOCAL_HTTP_HOSTS
    }

    private fun secretKey(): SecretKey {
        val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (store.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "pocketlink.hosting.agent.credentials.v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val PREFERENCES = "linux-hosting-agent"
        private const val IV = "credentials_iv"
        private const val CIPHERTEXT = "credentials_ciphertext"
        private const val GCM_TAG_BITS = 128
        private const val GCM_TAG_BYTES = 16
        private const val GCM_IV_BYTES = 12
        private const val MIN_TOKEN_LENGTH = 32
        private const val MAX_CIPHERTEXT_BYTES = 16 * 1024
        private val AAD = "PocketLink/LinuxHostingAgent/v1".toByteArray(StandardCharsets.UTF_8)
        private val LOCAL_HTTP_HOSTS = setOf("localhost", "127.0.0.1", "::1")
    }
}
