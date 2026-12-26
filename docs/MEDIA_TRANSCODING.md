# PocketLink Media Pre-Transcoding

## Behavior

PocketLink can optionally convert an existing readable media file to an H.264 video / AAC audio MP4 output using AndroidX Media3 Transformer and the device's available media codecs. The operation runs asynchronously and writes to an app-private cache file. It is not a live streaming transcoder.

The feature is disabled by default. Enable it in Host → Modules → Files & Storage → Optional media transcoding. Conversion requests are authenticated and must identify a file in internal storage or an approved SAF volume.

## API

~~~http
GET /api/network-sharing/transcoding
POST /api/network-sharing/transcoding
Content-Type: application/json

{"enabled": true}
~~~

Queue a conversion:

~~~http
POST /api/media/transcode
Content-Type: application/json

{"path":"Videos/clip.mkv"}
~~~

For a SAF volume, include the exact volume ID:

~~~json
{"volume":"usb1","path":"Movies/clip.mkv"}
~~~

The API returns HTTP 202 with a job ID and output path. Poll GET /api/media/transcode/jobs, cancel with DELETE /api/media/transcode/jobs?id=<JOB_ID>, and retrieve a completed result with GET /api/media/transcode/jobs/<JOB_ID>/file. Output streaming reuses PocketLink's byte-range response implementation.

## Resource controls

- One active transcode job.
- Input size must be known and between 1 byte and 4 GiB.
- Output is limited to 2 GiB.
- At least 2.5 GiB free cache space is required before a job starts.
- Cache ceiling: 4 GiB.
- Cache expiry: 24 hours.
- Cache files live in app-private cache storage and are removed by cache pruning or Android cache reclamation.

A conversion can fail if the device lacks a compatible decoder or H.264/AAC encoder, if the source container is unsupported, or if the output exceeds the size limit. Errors are reported in the job state. No software encoder fallback is bundled.

## Integration boundary

This feature prepares a converted file for a client; it does not rewrite the original file or transcode live. When transcoding is enabled, DLNA automatically advertises and streams a completed, unexpired cache for matching video sources. DLNA browsing does not enqueue conversions. Cache matching uses source volume, relative path, modification time and size; if the source changes, the old cache is not selected. Without a matching cache, DLNA continues to serve the original media. Automatic client-profile negotiation is not included.
