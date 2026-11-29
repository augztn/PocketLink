package io.github.augztn.pocketlink.ssdbridge

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.media.AudioFormat
import android.media.MediaExtractor
import android.media.MediaFormat
import fi.iki.elonen.NanoHTTPD
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import org.json.JSONObject

/** Owns media metadata and thumbnail extraction for internal and SAF-backed files. */
internal class NativeMediaMetadataOperations(
    private val context: Context,
    private val externalStorage: ExternalStorageAccess,
    private val internalFile: (String) -> File?,
    private val bad: (String) -> NanoHTTPD.Response,
    private val notFound: (String) -> NanoHTTPD.Response,
    private val error: (NanoHTTPD.Response.Status, String) -> NanoHTTPD.Response,
    private val json: (JSONObject) -> NanoHTTPD.Response,
    private val fixedResponse: (String, ByteArray, String) -> NanoHTTPD.Response
) {
    private fun withMediaSource(
        volume: String?,
        relative: String,
        allowAudio: Boolean = false,
        action: (MediaMetadataRetriever) -> NanoHTTPD.Response
    ): NanoHTTPD.Response {
        if (relative.isBlank()) return bad("Media path is required")
        val retriever = MediaMetadataRetriever()
        return try {
            if (volume.isNullOrBlank()) {
                val file = internalFile(relative) ?: return notFound("Media not found")
                val supported = isVideoFile(file.name) || (allowAudio && isAudioFile(file.name))
                if (!file.isFile || !file.canRead() || !supported) return bad("Not a readable media file")
                retriever.setDataSource(file.absolutePath)
            } else {
                val root = externalStorage.root(volume) ?: return notFound("Storage permission not granted")
                val document = externalStorage.resolveDocument(root, relative) ?: return notFound("Media not found")
                val name = document.name.orEmpty()
                val supported = isVideoFile(name) || (allowAudio && isAudioFile(name))
                if (!document.isFile || !supported) return bad("Unsupported media file")
                retriever.setDataSource(context, document.uri)
            }
            action(retriever)
        } catch (_: SecurityException) {
            error(NanoHTTPD.Response.Status.FORBIDDEN, "Storage permission was revoked")
        } catch (_: Exception) {
            notFound("Media metadata is unavailable")
        } finally {
            try { retriever.release() } catch (_: Exception) { }
        }
    }

    fun videoMetadata(volume: String?, relative: String): NanoHTTPD.Response =
        withMediaSource(volume, relative, allowAudio = true) { retriever ->
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            json(JSONObject().put("duration_ms", duration)
                .put("width", if (rotation == 90 || rotation == 270) height else width)
                .put("height", if (rotation == 90 || rotation == 270) width else height))
        }

    /** Extracts source-track properties without decoding or buffering the audio payload. */
    fun audioMetadata(volume: String?, relative: String): NanoHTTPD.Response {
        if (relative.isBlank()) return bad("Media path is required")
        val retriever = MediaMetadataRetriever()
        val extractor = MediaExtractor()
        var fileSize = 0L
        var modified = 0L
        var fileName = relative.substringAfterLast('/')
        return try {
            if (volume.isNullOrBlank()) {
                val file = internalFile(relative) ?: return notFound("Audio file not found")
                if (!file.isFile || !file.canRead() || !isAudioFile(file.name)) return bad("Not a readable audio file")
                fileName = file.name
                fileSize = file.length()
                modified = file.lastModified()
                retriever.setDataSource(file.absolutePath)
                try { extractor.setDataSource(file.absolutePath) } catch (_: Exception) { }
            } else {
                val root = externalStorage.root(volume) ?: return notFound("Storage permission not granted")
                val document = externalStorage.resolveDocument(root, relative) ?: return notFound("Audio file not found")
                fileName = document.name.orEmpty()
                if (!document.isFile || !isAudioFile(fileName)) return bad("Unsupported audio file")
                fileSize = document.length()
                modified = document.lastModified()
                retriever.setDataSource(context, document.uri)
                try { extractor.setDataSource(context, document.uri, null) } catch (_: Exception) { }
            }

            val audioFormat = try {
                (0 until extractor.trackCount)
                    .asSequence()
                    .map { extractor.getTrackFormat(it) }
                    .firstOrNull { it.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
            } catch (_: Exception) { null }
            val format = audioFormat
            fun tag(key: Int): String? = retriever.extractMetadata(key)?.trim()?.takeIf { it.isNotEmpty() }
            fun formatInt(key: String): Int? = try {
                if (format != null && format.containsKey(key)) format.getInteger(key).takeIf { it > 0 } else null
            } catch (_: Exception) { null }
            val codecMime = format?.getString(MediaFormat.KEY_MIME)
            val sampleRate = formatInt(MediaFormat.KEY_SAMPLE_RATE)
                ?: tag(38)?.toIntOrNull()?.takeIf { it > 0 }
            val channels = formatInt(MediaFormat.KEY_CHANNEL_COUNT)
            val bitRate = formatInt(MediaFormat.KEY_BIT_RATE)
                ?: tag(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toIntOrNull()?.takeIf { it > 0 }
            // Only expose bit depth when the platform supplies an explicit value.
            val reportedBitDepth = tag(39)?.toIntOrNull()
                ?.takeIf { it in setOf(8, 16, 20, 24, 32) }
            val pcmBitDepth = if (codecMime == "audio/raw") {
                when (formatInt(MediaFormat.KEY_PCM_ENCODING)) {
                    AudioFormat.ENCODING_PCM_8BIT -> 8
                    AudioFormat.ENCODING_PCM_16BIT -> 16
                    AudioFormat.ENCODING_PCM_24BIT_PACKED -> 24
                    AudioFormat.ENCODING_PCM_32BIT, AudioFormat.ENCODING_PCM_FLOAT -> 32
                    else -> null
                }
            } else null
            val bitDepth = reportedBitDepth ?: pcmBitDepth
                ?: formatInt("bits-per-sample")?.takeIf { it in setOf(8, 16, 20, 24, 32) }
            val duration = tag(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()?.takeIf { it > 0L }
            val sourceMime = tag(MediaMetadataRetriever.METADATA_KEY_MIMETYPE)
            val codec = codecMime?.removePrefix("audio/")?.replace('-', ' ')?.uppercase(Locale.ROOT)
            json(JSONObject()
                .put("file_name", fileName)
                .put("file_extension", fileName.substringAfterLast('.', "").uppercase(Locale.ROOT).takeIf { it.isNotBlank() } ?: JSONObject.NULL)
                .put("codec", codec ?: JSONObject.NULL)
                .put("codec_mime", codecMime ?: JSONObject.NULL)
                .put("source_mime", sourceMime ?: JSONObject.NULL)
                .put("bit_depth", bitDepth ?: JSONObject.NULL)
                .put("sample_rate_hz", sampleRate ?: JSONObject.NULL)
                .put("channels", channels ?: JSONObject.NULL)
                .put("bitrate_bps", bitRate ?: JSONObject.NULL)
                .put("duration_ms", duration ?: JSONObject.NULL)
                .put("title", tag(MediaMetadataRetriever.METADATA_KEY_TITLE) ?: JSONObject.NULL)
                .put("artist", tag(MediaMetadataRetriever.METADATA_KEY_ARTIST) ?: JSONObject.NULL)
                .put("album", tag(MediaMetadataRetriever.METADATA_KEY_ALBUM) ?: JSONObject.NULL)
                .put("album_artist", tag(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST) ?: JSONObject.NULL)
                .put("genre", tag(MediaMetadataRetriever.METADATA_KEY_GENRE) ?: JSONObject.NULL)
                .put("year", tag(MediaMetadataRetriever.METADATA_KEY_YEAR) ?: JSONObject.NULL)
                .put("track_number", tag(MediaMetadataRetriever.METADATA_KEY_CD_TRACK_NUMBER) ?: JSONObject.NULL)
                .put("disc_number", tag(MediaMetadataRetriever.METADATA_KEY_DISC_NUMBER) ?: JSONObject.NULL)
                .put("file_size_bytes", fileSize)
                .put("modified_at_ms", modified))
        } catch (_: SecurityException) {
            error(NanoHTTPD.Response.Status.FORBIDDEN, "Storage permission was revoked")
        } catch (_: Exception) {
            notFound("Audio metadata is unavailable")
        } finally {
            try { extractor.release() } catch (_: Exception) { }
            try { retriever.release() } catch (_: Exception) { }
        }
    }

    fun videoThumbnail(volume: String?, relative: String): NanoHTTPD.Response =
        withMediaSource(volume, relative) { retriever ->
            val frame = retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return@withMediaSource notFound("Video thumbnail unavailable")
            val thumbnail = if (frame.width > 640) {
                Bitmap.createScaledBitmap(
                    frame, 640, (frame.height * 640f / frame.width).toInt().coerceAtLeast(1), true
                )
            } else frame
            val output = ByteArrayOutputStream()
            try {
                if (!thumbnail.compress(Bitmap.CompressFormat.JPEG, 78, output)) {
                    return@withMediaSource error(NanoHTTPD.Response.Status.INTERNAL_ERROR, "Could not encode thumbnail")
                }
                fixedResponse("image/jpeg", output.toByteArray(), "private, max-age=86400")
            } finally {
                if (thumbnail !== frame) thumbnail.recycle()
                frame.recycle()
                output.close()
            }
        }

    private fun isVideoFile(name: String): Boolean =
        name.substringAfterLast(".", "").lowercase(Locale.ROOT) in setOf(
            "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "mpeg", "mpg",
            "3gp", "ts", "m2ts", "mts", "flv", "f4v", "3g2", "m2v", "ogv", "vob", "rmvb"
        )

    private fun isAudioFile(name: String): Boolean =
        name.substringAfterLast(".", "").lowercase(Locale.ROOT) in setOf(
            "mp3", "flac", "m4a", "wav", "ogg", "aac", "opus", "wma", "aiff", "aif", "alac", "amr", "ape", "wv", "dsf", "dff"
        )
}
