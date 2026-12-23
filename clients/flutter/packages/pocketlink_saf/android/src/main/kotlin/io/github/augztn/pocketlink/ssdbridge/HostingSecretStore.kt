package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypted per-application environment secrets.
 *
 * Values are AES-GCM encrypted with a non-exportable Android Keystore key.
 * The API intentionally exposes names only; plaintext values are available
 * only to trusted in-process runtime adapters.
 */
internal class HostingSecretStore(context: Context) {
    private val root = File(context.noBackupFilesDir, "hosting-secrets").canonicalFile

    @Synchronized
    fun names(appId: String): List<String> = read(appId).keys.sorted()

    @Synchronized
    fun value(appId: String, key: String): String? = read(appId)[key]

    @Synchronized
    fun put(appId: String, key: String, value: String) {
        require('\u0000' !in value) { "Environment secrets cannot contain NUL bytes" }
        val values = read(appId)
        values[key] = value
        val validated = HostingValidation.environment(values)
        write(appId, validated)
    }

    @Synchronized
    fun deleteApp(appId: String) {
        val file = secretFile(appId)
        Files.deleteIfExists(file.toPath())
        file.parentFile?.delete()
    }

    @Synchronized
    fun remove(appId: String, key: String): Boolean {
        val values = read(appId)
        if (values.remove(key) == null) return false
        if (values.isEmpty()) {
            Files.deleteIfExists(secretFile(appId).toPath())
        } else {
            write(appId, values)
        }
        return true
    }

    private fun read(appId: String): MutableMap<String, String> {
        val file = secretFile(appId)
        if (!file.exists()) return linkedMapOf()
        require(file.isFile && file.length() in MIN_FILE_BYTES..MAX_FILE_BYTES) {
            "Stored environment secrets are invalid or exceed the size limit"
        }
        val bytes = file.readBytes()
        require(bytes.size >= HEADER_BYTES + GCM_TAG_BYTES && readInt(bytes) == MAGIC) {
            "Stored environment secrets have an invalid format"
        }
        val iv = bytes.copyOfRange(4, HEADER_BYTES)
        val ciphertext = bytes.copyOfRange(HEADER_BYTES, bytes.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        cipher.updateAAD(appId.toByteArray(StandardCharsets.UTF_8))
        val plaintext = cipher.doFinal(ciphertext)
        require(plaintext.size <= MAX_SERIALIZED_BYTES) {
            "Stored environment secrets exceed the size limit"
        }
        val json = JSONObject(String(plaintext, StandardCharsets.UTF_8))
        val values = linkedMapOf<String, String>()
        val keys = json.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val value = json.opt(key)
            require(value is String) { "Stored environment secret is invalid" }
            values[key] = value
        }
        return HostingValidation.environment(values).toMutableMap()
    }

    private fun write(appId: String, values: Map<String, String>) {
        val json = JSONObject()
        values.toSortedMap().forEach { (key, value) -> json.put(key, value) }
        val plaintext = json.toString().toByteArray(StandardCharsets.UTF_8)
        require(plaintext.size <= MAX_SERIALIZED_BYTES) {
            "Environment configuration is too large"
        }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        cipher.updateAAD(appId.toByteArray(StandardCharsets.UTF_8))
        val ciphertext = cipher.doFinal(plaintext)
        val iv = cipher.iv
        require(iv.size == GCM_IV_BYTES) { "Unexpected Android Keystore IV length" }
        val bytes = ByteBuffer.allocate(HEADER_BYTES + ciphertext.size)
            .putInt(MAGIC)
            .put(iv)
            .put(ciphertext)
            .array()
        val target = secretFile(appId)
        val temporary = File.createTempFile("pl-secrets-", ".tmp", target.parentFile)
        try {
            temporary.outputStream().use { it.write(bytes) }
            try {
                Files.move(temporary.toPath(), target.toPath(),
                    StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(temporary.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
        } finally {
            temporary.delete()
        }
    }

    private fun secretFile(appId: String): File {
        require(appId.length == 36 && runCatching { java.util.UUID.fromString(appId) }.isSuccess) {
            "Invalid application identifier"
        }
        val appRoot = File(root, appId).canonicalFile
        require(appRoot.parentFile == root && appRoot.name == appId) {
            "Invalid application secret storage path"
        }
        check(appRoot.mkdirs() || appRoot.isDirectory) { "Could not create application storage" }
        return File(appRoot, "secrets.enc")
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

    private fun readInt(bytes: ByteArray): Int =
        ByteBuffer.wrap(bytes, 0, 4).getInt()

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "pocketlink.hosting.secrets.v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val MAGIC = 0x504c5331
        private const val GCM_TAG_BITS = 128
        private const val GCM_TAG_BYTES = 16
        private const val GCM_IV_BYTES = 12
        private const val HEADER_BYTES = 4 + GCM_IV_BYTES
        private const val MIN_FILE_BYTES = (HEADER_BYTES + GCM_TAG_BYTES).toLong()
        private const val MAX_SERIALIZED_BYTES =
            HostingValidation.MAX_ENVIRONMENT_TOTAL_BYTES * 6 + 4096
        private const val MAX_FILE_BYTES =
            (MAX_SERIALIZED_BYTES + HEADER_BYTES + GCM_TAG_BYTES).toLong()
    }
}
