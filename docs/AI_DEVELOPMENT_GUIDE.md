# Building a Self-Hosted Android App: PocketLink as a Learning Reference

**Project author and developer:** augztn (aka nightx24)  
**Project:** [PocketLink](https://github.com/augztn/PocketLink)

This guide explains the engineering ideas behind PocketLink for people who want to study it, build a similar application, or use an AI coding assistant to help create their own. It is a learning blueprint, not a claim that copying a few files is enough to produce a secure, production-ready server.

## 1. The problem being solved

A self-hosted Android storage application has two sides:

- **Host:** the Android device that owns the files, permissions, storage providers and server lifecycle.
- **Client:** another device or browser that connects to the host and browses, searches, transfers or plays content.

A typical architecture is:

```text
Android host device
  ├── Android storage permissions
  ├── Internal shared storage
  ├── USB / SSD through Storage Access Framework
  ├── Foreground service
  ├── HTTP API
  ├── File/media index
  └── Network access policy
          |
          | private or secured remote connection
          v
Client device
  ├── Flutter / native UI
  └── Web browser UI
```

The client should not access Android filesystem paths directly. It should ask the host API to perform operations inside storage roots the user explicitly granted.

## 2. Main engineering components

### Android host lifecycle

An Android server that should remain available while the app is not visible generally needs a foreground service and a user-visible notification. It must handle service recreation, shutdown, permissions being revoked, device reboot policy and storage attach/detach events.

PocketLink references:

- `clients/flutter/packages/pocketlink_saf/android/src/main/kotlin/io/github/augztn/pocketlink/ssdbridge/BridgeService.kt`
- `clients/flutter/packages/pocketlink_saf/android/src/main/kotlin/io/github/augztn/pocketlink/ssdbridge/PocketLinkSafPlugin.kt`

Do not assume that a background process can run forever. Android lifecycle and battery restrictions vary by device and OS version.

PocketLink keeps the host in its foreground service while recovering from transient listener-start failures. It retries configured host listeners in-place with bounded exponential backoff (2, 4, and 8 seconds; three retries), records each retry and the terminal outcome in native diagnostics, and stops retrying when no server configuration exists or the retry budget is exhausted. A successful retry clears the previous startup error. This is startup recovery, not a guarantee against OEM process termination, device shutdown, revoked permissions, or later runtime listener failure.

### Android storage and USB access

Internal shared storage and removable storage are different permission models.

- Internal storage access depends on the Android storage permissions and the app's configured shared-storage root.
- USB drives and many external providers should be accessed through Android's Storage Access Framework (SAF), using a persisted document-tree grant.
- A volume can be connected but read-only, unavailable, or only partially supported by its document provider.
- Do not hardcode volume IDs or infer that a drive is mounted from a previously saved path. Discover volumes and use the IDs returned by the host.

PocketLink references:

- `ExternalStorageAccess.kt`
- `ExternalStorageOperations.kt`
- `InternalStorageAccess.kt`
- `InternalStorageOperations.kt`
- API behavior: [API contract](API_CONTRACT.md)

### HTTP API and authentication

The client and host should communicate through a documented API rather than sharing implementation details. A useful first API surface includes:

- Health and authentication checks.
- Directory listing and file download/stream.
- Upload and file mutations.
- Removable-volume discovery and SAF operations.
- Search/index status and refresh.
- Media metadata and streaming.
- Host telemetry.
- Persistent host-side download jobs.

Protect every storage and device-information endpoint. PocketLink uses HTTP Basic authentication over its allowed connection paths and verifies the password against a salted PBKDF2-HMAC-SHA256 verifier. The browser sign-in page is public only so users can reach the login form; its API requests remain authenticated.

PocketLink references:

- `NativeApiServer.kt`
- `NativeApiAuthentication.kt`
- `NativeApiRequestBodyParser.kt`
- [API contract](API_CONTRACT.md)

Never expose a cleartext Android API directly to the public internet. Use a private overlay such as Tailscale or a correctly configured TLS/reverse-proxy architecture. PocketLink's optional Cloudflare Edge Bridge is a separate, outbound relay path; it does not replace the default private Tailscale setup.

### Capability discovery and forward compatibility

PocketLink exposes an authenticated `GET /api/capabilities` endpoint. It returns a versioned JSON manifest describing the capabilities actually implemented by the running native host, their stable IDs, and the HTTP operations associated with each capability.

The manifest schema has its own `schema_version`. This is deliberately separate from API route versioning: the current API remains under `/api` and is marked `legacy-unversioned`. Do not rename, remove, or silently repoint existing routes to introduce discovery.

A capability's `available: true` means the host build implements the operations. It does not guarantee that a removable volume is connected, that a SAF permission is still valid, that a provider is writable, or that the caller is authorized. Runtime API responses remain authoritative.

Client implementation rules:

- Treat capability discovery as optional. Older hosts may return 404 or be temporarily unreachable; preserve the client's existing behavior in that case.
- Ignore unknown capability IDs and unknown manifest fields.
- If the schema version is unknown, do not interpret the manifest; continue using established client behavior.
- Never hide an existing feature solely because discovery failed.
- Do not treat a capability manifest as an authorization token or permission grant.
- Add a capability only after its end-to-end host operation exists and is tested. Keep the manifest, API contract and tests synchronized.

This additive contract allows future clients and optional modules to adapt to host support without breaking existing screens, saved settings, routes or connection methods.

PocketLink reference: `NativeCapabilities.kt` and [API contract: capability discovery](API_CONTRACT.md).

### File operations and safe writes

A robust upload should not overwrite an existing destination accidentally. A safer sequence is:

1. Validate the requested relative path and filename.
2. Resolve the destination under a user-granted storage root.
3. Write to a staging/temporary file.
4. Verify the request completed successfully.
5. Atomically finalize the staged file when supported.
6. Return a clear conflict or error when finalization is unsafe.

Apply equivalent safeguards to rename and delete. Reject path traversal, hidden or invalid path segments, and operations outside granted roots. Treat SAF provider behavior as variable rather than assuming it behaves like a normal filesystem.

### Original media streaming

For large media, use streaming responses rather than loading the whole file into server memory. HTTP byte-range support allows a compatible client to seek without downloading the entire file first.

A single-range response should correctly handle:

- `Range` request parsing.
- `206 Partial Content` and `Content-Range`.
- `Accept-Ranges: bytes`.
- `416 Range Not Satisfiable` for invalid ranges.
- Correct content length and source MIME metadata.
- Cleanup of streams and file descriptors.

Do not silently transcode or recompress source files if the product promise is original media playback. Preview thumbnails are a separate derivative and must not modify the original.

PocketLink references:

- `NativeFileResponseOperations.kt`
- `NativeMediaMetadataOperations.kt`
- [API contract: media and byte ranges](API_CONTRACT.md)

### Search and indexing

Walking every folder on every search request is slow and expensive. A persistent index can store file metadata, media tags and relative paths.

A resilient scanner should:

- Run in the background.
- Persist scan state and progress.
- Coalesce repeated refresh requests.
- Detect unchanged entries where reliable metadata exists.
- Avoid pruning old rows after partial or failed scans.
- Report skipped items and permission/provider failures.
- Reconcile after storage attach/detach and interrupted scans.

An index stores metadata; it should not copy or modify original user files. SAF providers sometimes omit timestamps, so same-size content changes may be undetectable without a full re-scan.

PocketLink references:

- `MediaIndex.kt`
- `MediaIndexApiRoutes.kt`
- [API contract: indexing](API_CONTRACT.md)

### Flutter client

The client should centralize API transport, authentication, models, timeouts, cancellation and error mapping. Screens should not independently reimplement HTTP details.

Useful UI patterns include:

- A saved server profile and explicit connection state.
- Clear distinction between unavailable and read-only storage.
- Stable folder navigation and scroll state.
- Loading, empty, permission-denied and retry states.
- Transfer progress and cancellation.
- Media playback that uses the original stream contract.
- Buffering must not replace or disable the play/pause control. Show a loading indicator only during an explicit track-selection operation; keep the current play/pause state visible while the stream buffers or duration metadata is unavailable.
- Search backed by the host index, with a fallback only when its behavior is clear.

PocketLink references:

- `clients/flutter/lib/core/network/server_api.dart`
- `clients/flutter/lib/features/files/file_manager_screen.dart`
- `clients/flutter/lib/features/media/media_browser_screen.dart`
- `clients/flutter/lib/features/search/search_screen.dart`
- `clients/flutter/lib/features/home/home_dashboard.dart`

### Browser client

A browser interface can use the same-origin host API. It should not create a second backend or bypass the API authentication layer.

PocketLink embeds its HTML, CSS and JavaScript in `NativeWebUi.kt`, served by `NativeApiServer.kt`. Read [the Web UI guide](WEB_UI.md) for the browser feature map, request flow, security requirements and current limitations.

## 3. Networking choices

| Connection | Typical use | Important considerations |
| --- | --- | --- |
| LAN | Devices on the same trusted network | Address changes, Wi-Fi isolation and cleartext policy |
| Tailscale | Default private remote access | Peer identity, address discovery, encrypted overlay and connectivity diagnostics |
| Cloudflare Edge Bridge | Optional browser access over HTTPS | Relay deployment, shared secret, request-size limits and public exposure review |

Keep connection methods independent. An optional remote-access feature should not silently change or break the default private connection method.

PocketLink's current Cloudflare relay request body limit is 4 MiB. This is a relay-specific limitation; it is not a global PocketLink upload/download cap.

## 4. Diagnostics and operational reliability

Diagnostics are part of feature implementation. A useful event should help answer:

- Which component performed the operation?
- Did the operation start, complete, fail, or time out?
- Which safe status or error category was returned?
- How long did the operation take?
- Was the host or connection state available?

Do not log passwords, Basic authorization headers, tokens, tunnel URLs, raw private IPs, private file paths, filenames, or search terms. Redact secrets before persistence and export. Bound log size and ensure logging failure never interrupts file operations.

Host-side URL downloads use a persistent single-worker queue. The manager records lifecycle events (queued, started, paused, resumed, cancelled, removed, completed, and failed) plus interrupted-job recovery in native diagnostics. Events correlate by job ID and may include byte counters, but deliberately exclude source URLs, filenames, destination paths and exception messages. The queue itself persists detailed progress; diagnostics do not log every progress update.

The queue's Android instrumentation coverage lives in `ServerDownloadManagerIntegrationTest.kt`. It verifies pause/resume with an HTTP Range request and exact byte preservation, active-job recovery after manager/host shutdown, cancellation without finalizing a partial file, and restart recovery that refuses to treat an undersized existing destination as completed. The manager accepts an internal OkHttp `Call.Factory` injection point so these lifecycle tests use a deterministic transport instead of relying on emulator networking. Production construction continues to use the normal OkHttp client with the existing DNS/SSRF validation and redirect restrictions.

PocketLink references:

- `clients/flutter/lib/core/logging/app_logger.dart`
- `NativeDiagnostics.kt`
- Browser event route: `POST /api/diagnostics/browser`

## 5. A practical build sequence

For someone starting a similar project, this order reduces risk:

1. **Define the trust model.** Decide which device is the host, who can connect, and what storage roots the user grants.
2. **Build a read-only host API.** Start with health, authentication, volume discovery and directory listing.
3. **Add safe mutations.** Implement upload staging, create-folder, rename and delete with conflict and path-traversal tests.
4. **Add streaming.** Implement downloads and byte-range media responses; verify exact bytes against the source.
5. **Add the client.** Build connection profiles, file browsing and clear error states.
6. **Add Android lifecycle handling.** Add foreground service behavior, restart recovery and storage change handling.
7. **Add indexing.** Persist metadata and make partial scans recoverable.
8. **Add media and downloads.** Add metadata, playback, host-side URL jobs and progress.
9. **Add remote access.** Prefer a private overlay first; add optional public HTTPS access only with a reviewed threat model.
10. **Add browser parity.** Reuse the same API and test authentication, upload, preview and mobile layout.
11. **Add diagnostics and documentation.** Update both whenever behavior changes.
12. **Validate on real devices.** Emulators do not reproduce every SAF provider, USB device, OEM lifecycle policy or network condition.

## 6. Build and validation commands

For PocketLink's Flutter client:

```sh
cd clients/flutter
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

The native Android plugin has its own Gradle build and Android instrumentation tests. Use the repository's CI workflow as the repeatable source of truth for the exact Gradle tasks and environment.

For any new implementation, add focused tests for:

- Authentication and unauthorized access.
- Path traversal and storage-root confinement.
- Concurrent uploads and destination conflicts.
- Range requests and exact source-byte preservation.
- SAF unavailable/read-only/provider edge cases.
- Interrupted scans and index recovery.
- Service lifecycle and restart behavior.
- Browser navigation and API authentication.
- Diagnostics redaction and allow-list validation.

## 7. AI-assisted development

AI tools can accelerate implementation, but they need accurate project context. Give the assistant the README, this guide, the API contract, the relevant source files and the failing test/log excerpt. Ask it to inspect callers and tests before changing shared behavior.

A reusable prompt:

> I want to build or extend a self-hosted Android file and media application. First study the supplied architecture and API documents. Explain the host/client trust boundary, Android storage permissions, SAF behavior, API authentication, networking, file operations, streaming, indexing, diagnostics and tests before proposing code. Do not invent endpoints or platform capabilities. Identify assumptions and failure modes. Implement one complete vertical slice at a time, preserve source bytes, add focused tests, update diagnostics safely, and keep the human- and AI-facing documentation synchronized. Distinguish verified behavior from untested assumptions.

For a new application, do not copy PocketLink's credentials, signing keys, secrets, production configuration or user data. Treat PocketLink as an educational reference and design your own package identifiers, branding, threat model, storage policy and release process.

## 8. Documentation maintenance rule

Whenever a feature, API, architecture, configuration, setup step, limitation, diagnostic event or troubleshooting procedure changes:

1. Update the relevant user guide.
2. Update the developer/architecture explanation.
3. Update the API contract and examples when routes or payloads change.
4. Update the AI hand-off instructions if assumptions or source paths change.
5. Add or update tests.
6. State which checks passed and which still require device/browser validation.

## 9. Authorship

PocketLink is created and developed by **augztn (aka nightx24)**. The project concept, original product ideas, feature direction and implementation are part of the project's authored history. Contributors should receive separate, accurate credit for their work.


## Download integrity validation

The host download queue compares the staged file length with the expected HTTP response size before finalizing a download. A prematurely truncated response remains a failed job with its partial file available for a later retry; it is never exposed as a completed file. Instrumentation coverage exercises this case with a deterministic fake transport. Restart recovery marks an existing destination complete only when its length exactly matches the persisted expected total; a merely larger-than-last-progress file is never accepted as complete.


### HTTP partial-response validation

The host download queue accepts HTTP 206 responses only when the server supplies a syntactically valid `Content-Range` whose start matches the requested resume offset, whose end is within the declared total, and whose range length matches the response body length when known. Invalid partial responses fail the job and are not finalized. This also prevents a malformed 206 response at byte zero from being mistaken for a complete download. Instrumentation coverage verifies rejection when `Content-Range` is missing.


## Discover playback queue and recommendations

Discover playback uses a rolling queue rather than resolving every stream at once. The selected track starts immediately; nearby tracks are resolved first, and the queue coordinator keeps up to three upcoming tracks prepared. When playback consumes that buffer, it resolves more tracks from the loaded Discover feed. Once those tracks are exhausted, it requests related tracks from the current recommendation chain and continues appending unique results. This bounds simultaneous stream resolution and memory use while allowing long, continuously replenished sessions.

The rolling queue is controlled by **Settings → Music → Auto-queue remaining results**. Turning it off stops automatic additions. Imported playlists remain limited to their imported tracks and do not silently switch into radio recommendations.

The **Listening Picks** shelf combines related-track results seeded by the selected/recent track and up to three additional recent listening-history entries. Results are interleaved and deduplicated so one seed does not dominate the shelf. This is a local-history-based approximation using the available YouTube Music related-track endpoint; it is not Spotify's proprietary recommendation model and cannot guarantee Spotify-identical suggestions. Recommendations can stop when the upstream service returns no unseen tracks or the network is unavailable. Each provider radio refill is filtered against the active queue by video ID and normalized title/artist identity. A single refill allows at most two tracks per artist and four tracks from the seed artist, reducing repeated artists while preserving a rolling queue. These are per-batch diversity limits, not lifetime artist limits.

Implementation: `clients/flutter/lib/features/media/discover/discover_screen.dart`, `discover_service.dart`, and `discover_recently_played_store.dart`. Queue events are logged as `discover.queue_track_appended`, `discover.queue_recommendations_loaded`, and `discover.queue_recommendations_exhausted` without logging search terms or private listening metadata.
