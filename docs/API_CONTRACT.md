# PocketLink Native Android API Contract

This document describes the native Android implementation in `clients/flutter/packages/pocketlink_saf`. It supersedes the older FastAPI deployment contract.

## Connection and security

- Base URL: `http://<tailscale-ip>:8000` for a Tailscale peer, or loopback for same-device access.
- The native server listens on port `8000`.
- Cleartext requests are accepted only when the remote source address is loopback or falls within the Tailscale address ranges below. This is an address-range filter, not cryptographic Tailscale peer authentication or verification that the socket arrived through the Tailscale VPN interface. The IPv4 range `100.64.0.0/10` is shared carrier-grade NAT address space and is not exclusive to Tailscale:
  - IPv4: `100.64.0.0/10`
  - IPv6: `fd7a:115c:a1e0::/48`
- Other LAN/public peers receive HTTP 403. Use a TLS-terminating reverse proxy for non-Tailscale network access; do not expose port 8000 directly.
- Every route, including `/health`, is subject to the peer policy.
- WebDAV is an opt-in, read-only service with two listener endpoints:
  - Compatibility listener: the native Host API on port `8000`, using `/dav/` and `/dav-volumes/{volume_id}/`.
  - Dedicated listener: port `8081`, using the same paths and an independently managed lifecycle.
  Both listeners retain the loopback/Tailscale source-address policy. Port `8000` retains native API authentication, including browser sessions. Port `8081` accepts Host HTTP Basic or Bearer credentials through the shared credential verifier; browser-session cookies are not accepted there. WebDAV does not broaden ordinary LAN access or change existing API routes.
- Failed HTTP Basic/Bearer password attempts are rate-limited independently per peer: five invalid attempts trigger a 15-minute in-memory cooldown and subsequent credential attempts receive HTTP 429 with `Retry-After`. Attempts are reserved atomically before password verification, so concurrent requests cannot all pass the threshold check. The limiter tracks at most 256 peers; it never evicts active lockouts or in-flight verifications to admit another peer. When full, new peer attempts fail closed with HTTP 429 and a short retry hint until expired failure history or lockouts are pruned. Failure history below the threshold expires after the cooldown interval. A successful Basic/Bearer authentication clears that peer's accumulated failure and cooldown state while releasing only its own in-flight reservation; other concurrent password verifications remain reserved against the threshold. Missing authorization headers and valid browser-session-cookie requests do not consume the password-attempt budget. MCP bearer authentication has its own independent limiter and uses the same atomic reservation and bounded-capacity rules. In-memory cooldown deadlines use a monotonic process clock, so system wall-clock changes do not extend or prematurely clear a lockout; all limiter state is reset when the process exits.
- `GET /health`, `GET /`, and `GET /login` are reachable without HTTP Basic authentication so the service probe and browser sign-in page can load. `GET /api/auth/config` is also public and returns only the configured login username so the browser can prefill its form. API routes accept HTTP Basic authentication using the configured Host username (default `admin`) or a valid short-lived browser session cookie. The native server verifies passwords against a salted PBKDF2-HMAC-SHA256 verifier. Flutter stores credentials using platform secure storage.
- Error responses use JSON: `{"detail":"..."}`. Invalid Discover `video_id` values return HTTP 400. Unexpected server-side failures return a generic HTTP 500 detail; diagnostic records retain only the exception type or controlled failure code, not the exception message.
- Native API JSON mutation bodies are limited to 1 MiB. The server validates a positive, numeric `Content-Length` against that limit before invoking NanoHTTPD body parsing; missing, invalid, empty, or oversized lengths are rejected. This preflight avoids parsing/staging an oversized JSON body before the application-level limit can run. Multipart file uploads use a separate path because model and media files may be large. At most two multipart uploads (internal files, removable storage, and GGUF imports combined) may parse or stage concurrently; additional uploads receive HTTP `429 Too Many Requests` with `Retry-After: 2`. This bounds simultaneous temporary-file and staging pressure without imposing an application-level file-size cap. If NanoHTTPD extracts an upload but the request omits the required filename field, or multipart parsing aborts after extracting a part, the parser deletes the unclaimed temporary file(s).

## Remote Host administration

These endpoints are authenticated with the same Host credential policy as the other native API routes. They are intended for the connected Client's Remote Host Management screen.

- `GET /api/remote/cloudflare`: returns the connection mode, Worker URL, whether a secret is configured, auto-start policy, and redacted tunnel status. The secret value is never returned.
- `POST /api/remote/cloudflare/config`: accepts `{mode: "quick"|"permanent", worker_url?: string, secret?: string, auto_start: boolean}`. An omitted/blank secret retains the saved secret. Permanent mode validates the HTTPS Worker origin and secret length. Quick Connect uses the Host's packaged cloudflared runtime.
- `POST /api/remote/cloudflare/start` and `POST /api/remote/cloudflare/stop`: start or stop the configured tunnel. Start reports service/runtime errors rather than reporting a false successful connection.
- `GET /api/remote/mcp`: returns MCP server status, paired-client labels/scopes and pending requests. Bearer tokens are never returned.
- `POST /api/remote/mcp`: accepts `{enabled: boolean}` to enable/disable the MCP endpoint. Enabling requires at least one paired client.
- `DELETE /api/remote/mcp/clients?id={client_id}`: revoke a paired client and its pending approvals immediately.
- `DELETE /api/remote/mcp/approvals?id={request_id}`: reject a pending approval request.

- `GET /api/diagnostics`: return up to the latest 200 redacted operational events.
- `DELETE /api/diagnostics`: clear the retained diagnostic journal. The Host immediately records a new audit event for the clear operation.

MCP pairing is deliberately Host-local. Sensitive MCP requests may be inspected and rejected remotely, but approval grants are issued only after explicit on-device owner approval; remote Client access does not bypass that control. Android SAF grants, runtime permissions and other OS-level actions remain Host-local.

## Path and volume rules

- Internal paths are relative to Android's shared-storage root.
- External paths are relative to a SAF tree granted by the user.
- Discover external volumes with `GET /api/storage/volumes`; use the returned `id` unchanged.
- Hidden path segments, dot segments, separators inside names, and control characters are rejected for mutations and SAF path traversal.
- The app must not assume a USB volume is available merely because it was previously mounted; inspect the returned `available` value.

## Host username

The Host username is configurable in Modules → Server Setup → Security & Authentication. The default is `admin` for existing installations. Valid usernames are 3–32 characters containing only ASCII letters, digits, dots, underscores or hyphens. The username is stored in the app's private preferences; the password remains a salted PBKDF2-HMAC-SHA256 verifier. Changing the username does not change the password. The Android Client's connection profile accepts the chosen username, and the browser login form reads it from `GET /api/auth/config`. Existing saved Client profiles may need their username updated after a change. MCP paired-client bearer tokens are independent of this login username.

## Endpoints

| Method | Path | Inputs | Purpose |
| --- | --- | --- | --- |
| GET | `/api/network-sharing/webdav` | — | Read WebDAV enabled state, read/write policy, listener status and supported methods |
| POST | `/api/network-sharing/webdav` | JSON: `{enabled: boolean, read_enabled?: boolean, write_enabled?: boolean}` | Enable/disable WebDAV and configure read/write policy; disabled by default |
| OPTIONS | `/dav/` | — | Advertise read-only WebDAV capabilities |
| PROPFIND | `/dav/{path}` | Header: `Depth: 0\|1` | List internal shared-storage properties and immediate children |
| GET/HEAD | `/dav/{path}` | — | Read original internal files; GET supports existing byte-range streaming |
| OPTIONS/PROPFIND | `/dav-volumes/{volume_id}/{path}` | Header for PROPFIND: `Depth: 0\|1` | Advertise/read/list a selected SAF volume; PROPFIND is limited to immediate children |
| GET/HEAD | `/dav-volumes/{volume_id}/{path}` | — | Read original SAF files; GET uses the existing SAF streaming and byte-range behavior |
| GET | `/health` | — | Service health; peer policy applies, no Basic auth |
| GET | `/api/auth/config` | — | Return configured username for browser login prefill; no password or secret is exposed |
| GET | `/api/files/` | Query: `path` | List internal directory |
| GET | `/api/files/download` | Query: `path` | Download original internal file |
| GET | `/api/files/stream` | Query: `path` | Stream original internal file inline |
| POST | `/api/files/upload` | Query: `path`; multipart: `file` | Upload to internal directory |
| POST | `/api/files/mkdir` | JSON: `{path, name}` | Create internal directory |
| PATCH | `/api/files/rename` | JSON: `{path, new_name}` | Rename internal file/directory |
| DELETE | `/api/files/item` | Query: `path` | Delete internal file or empty directory |
| POST | `/api/downloads` | JSON: `{url, directory?, filename?}` | Queue a URL for direct download by the host |
| GET | `/api/downloads` | — | List persistent host-side URL download jobs |
| POST | `/api/downloads/{id}/pause` | — | Pause a host-side download |
| POST | `/api/downloads/{id}/resume` | — | Resume or retry a host-side download |
| POST | `/api/downloads/{id}/cancel` | — | Cancel a host-side download |
| DELETE | `/api/downloads/{id}` | Query: optional `delete_file` | Remove a job and optionally its completed file |
| GET | `/api/storage/volumes` | — | List SAF volumes and availability |
| GET | `/api/system/telemetry` | — | Read host device, CPU utilization, memory, shared-storage, and battery telemetry |
| GET | `/api/capabilities` | — | Return the authenticated host's implemented capability manifest and API discovery schema |
| GET | `/api/storage/list` | Query: `volume`, `path` | List external directory |
| GET | `/api/storage/download` | Query: `volume`, `path` | Download/stream original external file |
| POST | `/api/storage/upload` | Query: `volume`, `path`; multipart: `file` | Upload to external directory |
| POST | `/api/storage/mkdir` | JSON: `{volume, path, name}` | Create external directory |
| POST | `/api/storage/rename` | JSON: `{volume, path, new_name}` | Rename external item |
| DELETE | `/api/storage/item` | Query: `volume`, `path` | Delete external item |
| GET | `/api/media/metadata` | Query: `path`; optional `volume` | Read video duration, width, and height |
| GET | `/api/media/audio-metadata` | Query: `path`; optional `volume` | Read source audio codec, sample rate, bit depth when exposed, channels, bitrate, tags, and file details without decoding the track |
| GET | `/api/media/thumbnail` | Query: `path`; optional `volume` | Generate a JPEG video preview thumbnail |
| GET | `/api/index/status` | — | Start the first background index scan if needed and return scan/index status |
| GET | `/api/index/sources` | — | Return registered media sources, availability, indexing state, and excluded relative folders |
| POST | `/api/index/source` | Query: `volume`; optional `enabled`; optional paired `excluded_path` and `excluded` | Persist source indexing enablement or add/remove a folder exclusion; triggers a reconciliation scan |
| POST | `/api/index/scan` | — | Request a full index refresh |
| GET | `/api/index/media` | Query: `category` (`music`, `video`, `photo`), optional `q`, `limit`, `offset` | Search indexed media; returns `items`, filtered `total_count`, effective `limit`/`offset`, and scan `status`. Items include `metadata_scanned`; video metadata may include `duration_ms`, `width`, `height`, `rotation_degrees`; photo metadata may include `width`, `height`, `rotation_degrees`, and EXIF `orientation` |
| GET | `/api/index/files` | Query: optional `q`, `limit`, `offset` | Search indexed files and folders |
| GET | `/api/discover/home` | Query: optional `limit`, `region` | Load YouTube Music home recommendations and continuation token |
| GET | `/api/discover/home/more` | Query: `continuation`; optional `limit`, `region` | Load the next recommendation page |
| GET | `/api/discover/search` | Query: `q`; optional `limit`, `region` | Search YouTube Music tracks |
| GET | `/api/discover/moods` | Query: optional `region` | List moods and genres |
| GET | `/api/discover/moods/browse` | Query: `browse_id`; optional `params`, `limit`, `region` | Browse a mood, genre or supported collection |
| GET | `/api/discover/radio` | Query: `video_id`; optional `limit`, `region` | Load related radio recommendations |
| GET | `/api/discover/resolve` | Query: `video_id`; optional `quality`, `resolver_profile`, `region` | Resolve a temporary playable audio stream |
| GET | `/api/discover/stream` | Query: `video_id`; optional `quality`, `resolver_profile`, `region`; supports a single byte `Range` | Proxy the resolved audio stream with native resolver headers and HTTP range support |
| GET | `/api/discover/lyrics` | Query: `video_id`; optional `region` | Retrieve available lyrics metadata |
| GET | `/api/ai/models` | — | List validated GGUF files stored on the Host |
| POST | `/api/ai/models/import` | Multipart: `file` | Import a GGUF file to Host model storage without overwriting |
| GET | `/api/ai/models/download` | Query: `filename` | Export a Host GGUF model as original bytes |
| POST | `/api/ai/models/download` | JSON: `{url, filename}` | Queue an HTTPS GGUF download directly to Host model storage |
| GET | `/api/ai/runtime` | — | Read Host runtime status and saved context/thread settings |
| PUT | `/api/ai/runtime/settings` | JSON: `{context_size, threads}` | Save validated settings for the next model load |
| POST | `/api/ai/runtime/load` | JSON: `{filename, context_size, threads}` | Load a validated GGUF model into the Host runtime |
| POST | `/api/ai/runtime/unload` | — | Unload the active Host model |
| GET | `/v1/models` | — | List the loaded local Host model using the OpenAI-compatible API |
| POST | `/v1/chat/completions` | JSON: `{model, messages, max_tokens, stream}` | Generate text with the loaded local Host model |
| POST | `/api/diagnostics/browser` | JSON: `{event}` | Record allow-listed browser navigation and operation events without storing paths, credentials, or search terms |

## Remote Host service settings

The authenticated Client can manage the Host settings exposed by these endpoints:

- `GET|POST /api/network-sharing/webdav`: listener enabled state and read/write access. Enabling write access is a privileged mutation and should require an explicit confirmation in the Client.
- `GET|POST /api/network-sharing/dlna`: enable or disable private-LAN DLNA discovery and serving.
- `GET|POST /api/network-sharing/transcoding`: enable or disable the bounded optional transcoding service.
- `GET|POST /api/index/settings`: automatic scan enablement, interval, startup scans and storage-change scans.
- `GET /api/system/telemetry`: read-only device health and resource telemetry.

These endpoints use the same Host authentication and network peer policy as the rest of the native API. They do not grant additional privileges. SAF tree grants, Android runtime/background permissions, Cloudflare tunnel setup, and other OS- or app-process-local settings still require the Host device; they are not represented as remotely editable controls.

## WebDAV listener mapping

The existing `/dav/` and `/dav-volumes/{volume_id}/` paths are available through both the compatibility listener on `8000/TCP` and the dedicated listener on `8081/TCP`. The dedicated listener is independently started and stopped. WebDAV is disabled by default. Both listeners remain read-only and retain their existing network restrictions.

Use `8081` for new WebDAV client configurations. Keep `8000` available for existing clients and compatibility.

## Capability discovery

`GET /api/capabilities` returns a manifest after the same HTTP Basic authentication and peer-policy checks as every other API route. It does not grant permissions or bypass authorization; each operation keeps its existing validation and storage checks.

The response contains:

- `schema_version`: version of the capability-manifest JSON schema (currently `1`).
- `api_base_path`: current API prefix (`/api`).
- `api_versioning`: `legacy-unversioned`, documenting that existing routes have not been moved or renamed.
- `capabilities`: implemented capability groups. Each group has a stable `id`, display `title`, `available` flag, and an `operations` array containing the supported HTTP method and route. A group may include a constraint note.

`available: true` means the host build implements those operations; it does not imply a removable drive is connected, a SAF grant is valid, or the caller is authorized for a particular action. For example, `storage.saf` can be implemented while its volume is unavailable or read-only.

The manifest describes implemented host functionality, including authentication, internal and SAF storage, media metadata and indexing, host-side URL downloads, local GGUF model chat, native YouTube Music discovery and stream resolution, MCP, system telemetry, and browser diagnostics. Host model management includes authenticated inventory, import, export, download, runtime status, settings, load, and unload operations. It does not advertise planned or unimplemented modules.

Clients may use this endpoint to discover host support, but must retain their existing fallback behavior if the endpoint is unavailable or an older host does not implement it. Unknown capability IDs and unknown schema versions must be ignored safely. Do not use the manifest as a substitute for handling API errors.

The manifest is additive. Existing routes and response contracts remain unchanged. Introduce versioned routes only for a future incompatible API change; do not silently repoint existing paths.

## Response shapes

Directory listings return `{"path":"...","items":[...]}`. Each item includes `name`, `type` (`file` or `directory`), `size`, and `modified`; `created` is included only when Android exposes a reliable creation timestamp.

Volume listings return `{"items":[{"id":"...","name":"...","available":true,"writable":true,"total_bytes":123,"used_bytes":45,"available_bytes":78,"usage_percent":36.6}]}`. Capacity fields are optional and are included only when Android can map the SAF tree to a mounted external-storage volume and read its filesystem statistics (Android 11+). Other SAF providers or unsupported Android versions omit capacity fields; PocketLink never estimates capacity by scanning files.

System telemetry returns a timestamp and separate `device`, `cpu`, `memory`, `storage`, and `battery` objects. CPU utilization is sampled from `/proc/stat` counter deltas and may be unavailable on devices that restrict access; the first sample is marked `sampling`. Guest CPU counters are excluded from the total because Linux already includes them in user/nice counters. Memory and shared-storage values are reported in bytes with percentage usage. Battery state is `charging`, `not_charging`, or `unknown`; battery health is reported as `good`, `overheat`, `dead`, `over_voltage`, `failure`, `cold`, or `unknown`. Battery temperature is exposed in degrees Celsius and voltage in millivolts only when Android reports plausible sensor values; unsupported readings are `null`. Temperature is the battery sensor reading, not CPU or SoC temperature. A separate `thermal.status` value reports Android's device thermal-throttling severity (`none`, `light`, `moderate`, `severe`, `critical`, `emergency`, `shutdown`, or `unknown`); it is a platform status, not a numeric processor temperature. GPU utilization is not exposed through standard Android APIs and is intentionally not included.

Mutation and upload success responses return `{"ok":true,"name":"..."}` (delete returns `{"ok":true}`). Video metadata returns `duration_ms`, `width`, and `height`. Audio metadata returns `codec`, `codec_mime`, `source_mime`, `sample_rate_hz`, `bit_depth`, `channels`, `bitrate_bps`, duration, embedded tags, and file details. Properties remain null when Android cannot read them; the filename extension is not treated as proof of codec. PCM bit depth is included only when the source track exposes its PCM encoding.

## Browser interface and diagnostics

- `GET /` and `GET /login` serve the same-origin browser interface. The page itself is public only so a user can reach sign-in; storage, media, search, host telemetry, URL-download and diagnostics APIs remain authenticated.
- Browser navigation exposes Overview, Explore, Files, Photos, Music, Videos, Documents, Search, URL downloads, and read-only Host status. Explore links to Discover, Local AI, libraries, storage and host-side downloads. Each view uses the authenticated native API and storage/index contracts.
- `POST /api/diagnostics/browser` accepts only a fixed allow-list of navigation event names. The native diagnostics journal records the event name and component only; it does not accept arbitrary client-supplied messages, paths, search terms, filenames, URLs, credentials, or tokens.
- The browser keeps its Basic credential in page memory only. Reloading the page requires sign-in again. It does not persist the password or authorization header in local storage.
- Successful Basic-authenticated browser login issues an opaque random `PocketLinkSession` cookie with `HttpOnly`, `SameSite=Strict`, `Path=/`, and a 12-hour maximum age. The host retains at most 256 active sessions; creating another session at capacity evicts the oldest session. The cookie is not readable by page JavaScript and is accepted as an alternative authorization credential for same-origin native media requests. `POST /api/auth/logout` revokes the session and expires the cookie. The host enforces the 12-hour session lifetime using a monotonic process clock, so wall-clock adjustments do not extend or prematurely expire an active session; sessions are in-memory and do not survive process exit.
- Native browser audio, video, image and PDF/text preview elements request original file URLs directly. They do not fetch complete local media into JavaScript Blob memory. Music uses a persistent browser audio element, queue, mini-player and dedicated Now Playing view; Videos use a dedicated browser player with seeking and playback-speed controls. Discover stream URLs are temporary and resolved by the native NewPipe/alternate-player bridge. Browser codec support remains browser-dependent. SAF seeking depends on the provider exposing a seekable descriptor.

## Persistent indexing and fallback

- The Android host maintains a persistent SQLite file index and a separate media index for music, videos, and photos.
- Media source enablement and excluded relative folder paths are persisted by the Host. Disabling a source retains its existing catalog rows; excluding a folder removes only matching catalog rows during a successful scan and never deletes or modifies original files. Re-enabling a source or removing an exclusion allows the next scan to index it again.
- The first authenticated index request starts a background scan of internal storage and granted USB/SSD SAF volumes. Requests read persisted rows while a refresh runs.
- Explicit refresh requests a new scan; if one is already running, the request is coalesced into one follow-up scan. Complete source scans prune deleted entries; partial or failed scans retain previous rows.
- Scan status includes entries visited, directories visited, unchanged and newly indexed entries, current source/path, skipped-item details, and separate directory/file/media counts.
- SAF providers that report no modification timestamp use size and media category as a best-effort unchanged fingerprint. Same-size content changes cannot be detected on providers that never expose a timestamp; a full re-index can still be requested.
- File and media tables are written and pruned independently. A failure in one index does not invalidate the other.
- Flutter media and search screens fall back to their existing directory-walk implementations when index endpoints are unavailable or the index cannot provide results.
- SAF providers can expose incomplete directory listings or unreliable timestamps. Partial scans are reported and do not remove older indexed entries.
- The index stores metadata and paths only. It never copies, resizes, transcodes, compresses, or modifies original files.
- Indexed MIME metadata covers common audio, video, image, document, archive, and source-code formats; Android's MIME map is used as a fallback before `application/octet-stream`.

## Upload and download behavior

PocketLink does not impose an application-level upload or download size limit. Actual maximum sizes depend on available device storage, Android filesystem/SAF provider behavior, memory and OS constraints, and connection stability. Multipart upload parsing/staging is limited to two concurrent requests across the three upload endpoints; excess requests receive HTTP `429` and may be retried after the supplied `Retry-After` interval. Uploads are staged before finalization; clients should treat a non-2xx response as failure and refresh the listing before retrying.

## Host-side URL downloads

- The host fetches the supplied HTTP(S) URL directly; file bytes do not pass through the Flutter client.
- Jobs and progress are persisted in app-private preferences. The host targets a 256-record queue cap. Before admitting a new job it prunes the oldest completed, failed, or cancelled records first; it never discards queued, paused, downloading, or finalizing jobs. If 256 non-terminal records occupy the queue, new admission is rejected until a job is removed or reaches a terminal state. Pruning removes queue metadata only and never deletes downloaded files. Queued and interrupted jobs are rehydrated when the foreground host service restarts. Enqueue, pause, resume, cancel, removal, startup recovery, and dispatch state changes roll back their in-memory queue mutation when the preference snapshot cannot be committed; removal does not delete the associated files in that case. Progress is checkpointed asynchronously at most once per five seconds or eight MiB, whichever comes first. A process crash can therefore lose the latest persisted progress counter, but startup recovery reconciles it with the actual `.part` file length before resuming. If a job still marked `downloading` already has a `.part` file matching its recorded total length, startup finalizes it locally rather than issuing a range request from end-of-file. A destination rename completed just before process death is also reconciled when the target has the expected length and the staging file is absent. If both destination and staging files exist, or an existing destination cannot be matched safely to the recorded download, recovery fails without overwriting or deleting either file. Progress checkpoints remain best-effort so a transient preference write failure does not interrupt the byte stream.
- Downloads stream to a hidden partial file and are finalized only after the response completes and the staged bytes are synced. Before moving the staging file, both normal download completion and startup recovery durably record a `finalizing` state. Startup recovery performs the rename only after that preference transaction succeeds, outside the rollback-sensitive transaction; if the subsequent completion commit fails, the durable `finalizing` journal and filesystem state are reconciled on the next host start. The same-directory move does not request replacement of an existing destination; if a destination appears before the move, finalization fails and preserves both files. After the move, the host records `completed`. On restart, a finalizing job is reconciled without overwriting files: a final target whose size matches the persisted expected length, with no staging file, is completed; a staging file whose size matches the persisted expected length, with no target, is renamed and completed; an incomplete staging file with no target is re-queued for range resume; ambiguous target/staging combinations are failed while preserving both files. If the final completion preference write fails after rename, the durable finalizing journal allows the next host start to reconcile it. Supported origins resume with HTTP byte ranges. A malformed or inconsistent partial response fails the attempt but preserves the existing .part file so a transient origin/proxy error cannot destroy resumable bytes. Pause, cancel, removal, and host shutdown invalidate the active attempt under the same lock used to register its HTTP call, preventing a late cancellation from affecting a subsequent queued job.
- The default destination is `Downloads/PocketLink` under internal shared storage. Files are grouped into `Videos`, `Music`, `Documents`, `Photos`, `Archives`, `APK`, or `Others`; the resolved category directory is canonicalized and rejected if a symlink would place it outside the shared-storage root. Supplying `directory` writes directly to that relative folder instead.
- The host rejects non-HTTP(S) URLs, embedded URL credentials, local/private IP addresses, and redirects to those addresses to reduce server-side request forgery risk.
- URL downloads are not size-limited by PocketLink. Available storage, origin behavior, Android lifecycle and network stability still apply.

## Host download diagnostics

The persistent host-side download queue records lifecycle events in the native diagnostic journal:

- `queued`, `started`, `paused`, `resumed`, `cancelled`, `removed`, `completed`, and `failed` events use category `transfer` and component `server_downloads`.
- Events include a job correlation ID and safe status/progress counters where available.
- Interrupted jobs recovered after host startup produce a recovery event with the number of jobs re-queued.
- Source URLs, filenames, destination paths, credentials, and exception messages are not included in these lifecycle events. The shared diagnostics sanitizer also redacts URL-valued and filename-valued fields if another component accidentally supplies them.
- Progress is persisted by the queue; diagnostics intentionally do not emit per-chunk or per-second progress events.

## Original media and byte ranges

- Internal downloads and streams return the source file bytes without transcoding or recompression.
- External storage streams use the SAF content provider and preserve original bytes.
- A valid single HTTP byte range returns `206 Partial Content`, `Content-Range`, and `Accept-Ranges: bytes`.
- Invalid or unsupported ranges return `416 Range Not Satisfiable`.
- Original file responses include `Cache-Control: no-transform`.
- `/api/media/thumbnail` is the only preview path that creates a resized/compressed image; it does not modify the source file.

## Known behavior and limitations

- Deleting an internal non-empty directory is rejected; delete its contents first.
- SAF providers differ in seek support. Range requests prefer a seekable file descriptor and fall back to stream skipping; a provider that cannot seek may reject a range.
- SAF providers may not expose creation timestamps.
- Copy/move/search, persistent offline caching, GPU telemetry, and arbitrary shell execution are not exposed by this native API.
- API evolution should preserve these existing routes and the raw-stream contract; add versioned routes for future incompatible changes.


## Controlled media share links

Authenticated Host endpoints:

| Method | Path | Behavior |
| --- | --- | --- |
| POST | \`/api/media/shares\` | Create a read-only file share. JSON: \`path\`, optional \`volume\`, and \`expires_in_seconds\` (60–2,592,000). |
| GET | \`/api/media/shares\` | List active share metadata; bearer tokens are never returned. |
| DELETE | \`/api/media/shares?id=<SHARE_ID>\` | Revoke a share. |

Creation returns \`id\`, the one-time \`token\`, \`url_path\` (\`/share/<TOKEN>\`), and epoch-millisecond creation/expiry values. Only the token's SHA-256 hash is persisted. The unauthenticated resource endpoint accepts GET and HEAD at \`/share/<TOKEN>\`; it supports the existing byte-range response path and is read-only. The listener's loopback/Tailscale peer filter still applies. Public access therefore requires a configured local tunnel to the loopback listener; this endpoint does not open the native API to arbitrary peers. Current scope is individual files, not directory shares.

## Controlled media share links

Authenticated Host endpoints:

| Method | Path | Behavior |
| --- | --- | --- |
| POST | `/api/media/shares` | Create a read-only file share. JSON: `path`, optional `volume`, and `expires_in_seconds` (60–2,592,000). |
| GET | `/api/media/shares` | List active share metadata; bearer tokens are never returned. |
| DELETE | `/api/media/shares?id=<SHARE_ID>` | Revoke a share. |

Creation returns `id`, the one-time `token`, `url_path` (`/share/<TOKEN>`), and epoch-millisecond creation/expiry values. Only the token's SHA-256 hash is persisted. The unauthenticated resource endpoint accepts GET and HEAD at `/share/<TOKEN>`; it supports the existing byte-range response path and is read-only. The listener's loopback/Tailscale peer filter still applies. Public access therefore requires a configured local tunnel to the loopback listener; this endpoint does not open the native API to arbitrary peers. Current scope is individual files, not directory shares.



Static-release backup export and restore are authenticated and available only for static applications. Export streams the active release as a ZIP with a 32 MiB compressed limit, 128 MiB expanded limit and 2,000-file limit. Symbolic links and special files are rejected. Restore uses the existing ZIP installer and creates a new release, preserving the previous release for rollback. Backups exclude secrets, persistent writable app data, logs, runtime packs and registry metadata; this is not a full application backup.

## Optional DLNA / UPnP media server

- Authenticated status and configuration endpoint: `GET /api/network-sharing/dlna` and `POST /api/network-sharing/dlna`.
- POST JSON: `{"enabled":true}` or `{"enabled":false}`.
- The Host UI exposes the same opt-in switch.
- Discovery: UDP `1900` SSDP multicast to `239.255.255.250`.
- Media and UPnP descriptions: TCP `8200`, including `/dlna/device.xml`, ContentDirectory, ConnectionManager, and `/media/<opaque-id>`.
- The service is disabled by default and accepts only loopback/private-LAN peers. It does not expose the authenticated native API on port 8000 to LAN peers.
- The ContentDirectory browses the indexed Music, Videos, and Photos categories. Media streams use the existing internal/SAF storage resolvers and byte-range response code. The implementation is read-only.
- Current DLNA limitations: no SMB3, no DLNA Search action, no subtitle sidecars, no automatic DLNA profile negotiation, and no live transcoding. DLNA clients receive original media formats; optional pre-transcode jobs are a separate authenticated API workflow.

## Optional media transcoding

- Authenticated configuration: GET /api/network-sharing/transcoding and POST /api/network-sharing/transcoding with JSON {"enabled":true} or {"enabled":false}.
- Transcoding is disabled by default. The Host UI controls the setting.
- Queue a conversion: POST /api/media/transcode with JSON {"path":"Videos/clip.mkv"} and optional SAF volume ID. The only output profile is H.264/AAC MP4.
- The request returns HTTP 202 with a job ID, progress state, and output path. Poll GET /api/media/transcode/jobs; cancel with DELETE /api/media/transcode/jobs?id=<JOB_ID>.
- Retrieve completed output using authenticated GET /api/media/transcode/jobs/<JOB_ID>/file. The endpoint supports the existing byte-range file response.
- Resource limits: one active job; source file 1 byte–4 GiB; output up to 2 GiB; at least 2.5 GiB free cache space; 4 GiB cache ceiling; 24-hour cache expiry.
- The conversion uses Android device codecs through AndroidX Media3 Transformer. Unsupported codecs or unavailable hardware encoders produce a failed job, not a silent fallback. This is background file conversion, not live transcoding. DLNA does not yet advertise the converted file as an alternate resource.

## Application Hosting (Android static-site deployment milestone)

All hosting management routes below are authenticated through the existing Host password/session verifier and remain subject to the native listener's loopback/Tailscale cleartext peer policy. No hosting route bypasses the existing authentication boundary.

| Method | Path | Behavior |
| --- | --- | --- |
| GET | `/api/hosting/apps` | List up to 100 registered applications. Optional `limit` is clamped to 1–100. |
| POST | `/api/hosting/apps` | Create an application draft. JSON: `name`, `slug`, `runtime`, `source_type`, optional non-secret `source_label`. |
| GET | `/api/hosting/apps/{id}` | Retrieve an application by generated UUID. |
| DELETE | `/api/hosting/apps/{id}` | Delete a deletable app and its release files/metadata. |
| POST | `/api/hosting/apps/{id}/deployments` | Upload a static-site ZIP as multipart form data using the `file` field. |
| GET | `/api/hosting/apps/{id}/deployments` | List retained static release metadata, including the active-release flag. |
| GET | `/api/hosting/apps/{id}/backup` | Stream a bounded ZIP backup of the active static release. Response headers report file count and expanded bytes. |
| POST | `/api/hosting/apps/{id}/backup` | Restore a static-release backup from multipart form data using the `file` field. The archive is installed as a new immutable release. |
| GET | `/api/hosting/terminal/capabilities` | Return the host's actual workspace-console, interactive-shell, process-execution, SSH and SFTP availability. |
| POST | `/api/hosting/apps/{id}/terminal` | Run a restricted workspace operation. JSON: `command` (`help`, `pwd`, `ls`, `cat`, `mkdir`, `touch`, `write`), optional relative `path`, and optional UTF-8 `content` for `write` (maximum 32 KiB). This is not a shell and never executes application code. |
| POST | `/api/hosting/apps/{id}/rollback` | Activate a retained release. JSON: `release_id`. |
| GET/HEAD | `/api/hosting/apps/{id}/site/{path}` | Serve an asset from the active static release. An empty path serves root `index.html`. |

Supported runtime identifiers are `node`, `python`, `go`, `php`, and `static`; source identifiers are `git`, `zip`, and `local`. These are registry metadata values, not runtime availability claims. Only apps with runtime `static` and source type `zip` or `git` can currently deploy. Git deployments use the public GitHub acquisition endpoint described below; private Git credentials and build execution are not supported.

Static ZIP upload requires a positive `Content-Length` no greater than 33 MiB including multipart overhead. The extracted archive is limited to 32 MiB compressed, 128 MiB expanded, 32 MiB per file and 2,000 entries. A root `index.html` is required. Traversal, absolute paths, backslashes, NULs, duplicate entries, file/directory conflicts, overlong paths, and excessive compression ratios are rejected. The imported content is never executed.

A successful deployment is extracted to an immutable app-private release directory, recorded in a dedicated SQLite release store, and selected as the active release. The application record transitions to `deployed`. Previous releases are retained and can be reactivated through the rollback endpoint; rollback does not rebuild source. Deployment history contains release ID, file count, expanded bytes and creation time; it does not expose absolute paths. Failed deployment extraction is removed. A static asset response uses an explicit MIME mapping, `Cache-Control: private, no-store`, and `X-Content-Type-Options: nosniff`.

Static assets are served only through the authenticated native API listener. This milestone does not provide unauthenticated website hosting, custom domains, HTTPS, a reverse proxy, public tunnel exposure, Git acquisition, build pipelines, runtime execution, rollback selection, or Node.js/Python/Go/PHP deployment. Do not infer those capabilities from accepted runtime identifiers.

Application slugs are normalized to lowercase and must be 1–48 characters using letters, digits and internal hyphens. Reserved management paths are rejected. Environment validation and resource-policy models exist in the native domain layer, but environment secret storage and enforcement are not exposed through the API yet.

Application metadata is persisted in `pocketlink_hosting.db`; static release metadata is persisted separately in `pocketlink_hosting_releases.db`. Both databases are app-private and separate from the media index. The registry stores no Git credentials, environment values or source URL credentials. The `source_label` field is display metadata and rejects credential-bearing URL authority values.

The capability manifest advertises the implemented registry, ZIP deployment, deployment listing and authenticated static asset routes. It explicitly states that non-static runtimes, Git acquisition, builds, process execution, domains, HTTPS and public ingress are unavailable.

Duplicate slugs return HTTP 409. Invalid names, slugs, runtimes and source types return HTTP 400. Missing apps/releases/assets return HTTP 404. Unsupported runtime/source combinations are rejected. List and detail responses use `Cache-Control: no-store` and never contain environment values, credentials or private filesystem paths.


### Linux dynamic workload resource metrics

- Authenticated endpoint: `GET /api/apps/{app_id}/metrics`.
- Returns one point-in-time rootless Podman sample: `cpu_percent`, `memory_usage_bytes`, `memory_limit_bytes`, `memory_percent`, `network_rx_bytes`, `network_tx_bytes`, `block_read_bytes`, `block_write_bytes`, `process_count`, and `sampled_at`.
- Values unavailable from the installed Podman version are `null`. A stopped workload returns `available: false`; a Podman failure returns HTTP 503.
- This endpoint does not persist history or provide alerting. Existing rootless Podman CPU, memory, and PID limits enforce workload ceilings. It is Linux-agent functionality, not an Android process-monitoring capability.
