package io.github.augztn.pocketlink.ssdbridge

/** Deterministic identity independent of the current volume enumeration index. */
internal fun externalVolumeIdentity(uuid: String?, directoryPath: String?, description: String): String {
    uuid?.trim()?.takeIf { it.isNotEmpty() }?.let { return "uuid:${it.lowercase()}" }
    directoryPath?.trim()?.takeIf { it.isNotEmpty() }?.let { return "path:$it" }
    return "description:${description.trim().lowercase()}"
}

internal fun externalVolumeKey(identity: String): String {
    val suffix = java.security.MessageDigest.getInstance("SHA-256")
        .digest(identity.toByteArray(Charsets.UTF_8))
        .take(8).joinToString("") { "%02x".format(it) }
    return "usb-$suffix"
}

/** Only UUID/path identities are safe to persist across reconnects. */
internal fun isExternalVolumeIdentityStable(identity: String): Boolean =
    identity.startsWith("uuid:") || identity.startsWith("path:")

/** Description-only identities can collide across different drives and reconnects. */
internal fun uniqueExternalVolumeKeys(identities: List<String>): List<String?> =
    identities.map { identity ->
        if (isExternalVolumeIdentityStable(identity) &&
            identities.count { it == identity } == 1
        ) externalVolumeKey(identity) else null
    }

internal fun isExternalVolumeIdentityAmbiguous(identity: String, identities: List<String>): Boolean =
    !isExternalVolumeIdentityStable(identity) || identities.count { it == identity } > 1
