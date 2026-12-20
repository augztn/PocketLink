package io.github.augztn.pocketlink.ssdbridge

import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/** Persists only hashed share grants in the app-private Host preferences. */
internal class MediaSharePreferencesPersistence(
    private val preferences: SharedPreferences
) : MediaShareTokenStore.Persistence {
    override fun load(): List<MediaShareTokenStore.ShareGrant> {
        val raw = preferences.getString(PREFERENCE_KEY, "[]") ?: "[]"
        val array = try { JSONArray(raw) } catch (_: Exception) { return emptyList() }
        return buildList {
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: continue
                val id = item.optString("id")
                val hash = item.optString("token_hash")
                val path = item.optString("path")
                val created = item.optLong("created_at", 0L)
                val expires = item.optLong("expires_at", 0L)
                val volume = if (item.isNull("volume")) null else item.optString("volume")
                if (id.isBlank() || !HASH_PATTERN.matches(hash) || created <= 0L ||
                    expires <= created || path.startsWith('/') || path.contains('\\') ||
                    (volume != null && !VOLUME_PATTERN.matches(volume)) ||
                    path.any { it.code < 0x20 || it.code == 0x7f } ||
                    path.split('/').any { it == "." || it == ".." || (it.isEmpty() && path.isNotEmpty()) }
                ) continue
                add(MediaShareTokenStore.ShareGrant(id, hash, volume, path, created, expires))
            }
        }
    }

    override fun save(grants: List<MediaShareTokenStore.ShareGrant>) {
        val array = JSONArray()
        grants.forEach { grant ->
            array.put(JSONObject()
                .put("id", grant.id)
                .put("token_hash", grant.tokenHash)
                .put("volume", grant.volumeId ?: JSONObject.NULL)
                .put("path", grant.relativePath)
                .put("created_at", grant.createdAtEpochMs)
                .put("expires_at", grant.expiresAtEpochMs))
        }
        check(preferences.edit().putString(PREFERENCE_KEY, array.toString()).commit()) {
            "Could not persist media share grants."
        }
    }

    companion object {
        private const val PREFERENCE_KEY = "media_share_grants_v1"
        private val HASH_PATTERN = Regex("[a-f0-9]{64}")
        private val VOLUME_PATTERN = Regex("[A-Za-z0-9_-]{1,80}")
    }
}
