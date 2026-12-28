# PocketLink WebDAV Server

## Current implementation

PocketLink exposes WebDAV views of Android shared storage and user-granted SAF volumes. Internal shared storage supports optional write access; SAF/USB volumes remain read-only. WebDAV is available through a compatibility adapter on the native Host listener (`8000/TCP`) and an independently managed dedicated listener (`8081/TCP`). Both reuse PocketLink's existing storage, authentication, network policy, and file-streaming infrastructure. WebDAV does not replace the PocketLink API, file manager, media index, or browser interface.

- Compatibility listener: the existing native Host on port `8000`, path `/dav/` (preserved).
- Dedicated private listener: port `8081`, path `/dav/`; it is independently started and stopped with the Host.
- Authentication: port `8081` accepts the existing Host HTTP Basic or Bearer credentials through the shared Host credential verifier; browser-session cookies are not accepted by this dedicated listener. Port `8000` retains the existing API authentication behavior, including authenticated browser sessions.
- Network policy: both ports `8000` and `8081` retain the existing loopback/Tailscale source-address policy. Port `8081` does not expose Host credentials to ordinary LAN peers. This does not change access to port `8000`.
- Default state: disabled.
- Storage scope: Android shared internal storage at `/dav/`, plus user-granted SAF/USB volumes at `/dav-volumes/{volume_id}/`. The existing `/dav/` namespace and paths are unchanged.
- SAF volume IDs are obtained from the authenticated `GET /api/storage/volumes` response and must be used unchanged. A disconnected volume or revoked SAF grant returns HTTP 404; reconnect or re-grant access before retrying.
- Permissions: service disabled by default. When enabled, read access defaults to on and write access defaults to off. Read and write permissions can be changed independently; write permission applies only to internal shared storage and is enforced by both native WebDAV listeners.
- Streaming: file GET requests reuse PocketLink's existing original-file response path, including byte-range handling.

## Read and write permissions

Read access is enabled by default when the WebDAV service is first enabled. It can be switched off in Host → Modules → WebDAV or through the authenticated API. When disabled, `GET`, `HEAD`, and `PROPFIND` return HTTP 403; `OPTIONS` remains available for client capability discovery.

Write access is disabled by default and must be explicitly enabled in Host → Modules → WebDAV. When enabled, internal shared storage supports `PUT`, `MKCOL`, and `DELETE`. Uploads require a valid `Content-Length`, are limited to 128 MiB, and are staged before replacement. Directory listings are bounded. The storage root cannot be deleted, and non-empty directories cannot be deleted. Write access does not extend to SAF/USB volume URLs, which remain read-only. Both preferences persist independently of the service master switch.

## Enable or disable

Use an authenticated request to the native API:

```sh
curl -u 'admin:<HOST_PASSWORD>' \
  http://<HOST_ADDRESS>:8000/api/network-sharing/webdav
```

Enable read-only access:

```sh
curl -u 'admin:<HOST_PASSWORD>' \
  -H 'Content-Type: application/json' \
  -d '{"enabled":true,"read_enabled":true,"write_enabled":false}' \
  http://<HOST_ADDRESS>:8000/api/network-sharing/webdav
```

Enable write access explicitly:

```sh
curl -u 'admin:<HOST_PASSWORD>' \
  -H 'Content-Type: application/json' \
  -d '{"enabled":true,"read_enabled":true,"write_enabled":true}' \
  http://<HOST_ADDRESS>:8000/api/network-sharing/webdav
```

Disable the service by sending `{"enabled":false}` to the same endpoint. Disable only read access with `{"enabled":true,"read_enabled":false}`; disable only write access with `{"enabled":true,"write_enabled":false}`. The settings are persisted in the app's private preferences. Replace the example username with the configured Host username.

## Host controls

Open **Host → Modules → WebDAV** to view the WebDAV status, enable or disable the service, and independently toggle read and write access. Write access is off by default and applies only to internal shared storage. The controls are available only while the native Host API is running. Their state is stored in the same private `ssd-bridge` preferences used by the authenticated API endpoint, so the Host switches and API settings stay synchronized. WebDAV remains disabled on a fresh install. The Client Explore → WebDAV Hosting screen and the native Host Web UI → Explore → WebDAV Hosting page use the same authenticated `/api/network-sharing/webdav` endpoint, so remote changes are reflected in the Host controls without maintaining separate settings.

The Host screen detects the device's Tailscale addresses through the existing Host network-status provider. It attempts a reverse DNS lookup and verifies that the returned `.ts.net` hostname resolves back to the same Tailscale address. When verified, the MagicDNS hostname is preferred; otherwise, the screen falls back to the detected Tailscale IP. Use the refresh control after connecting Tailscale or changing its DNS configuration. Copy buttons copy complete URLs rather than templates.

MagicDNS names work only when MagicDNS is enabled and the connecting client uses the Tailnet's DNS settings. The client must also be connected to the same Tailnet. Use the Tailscale IP fallback if the hostname cannot be resolved. For local testing on the Host device, use `127.0.0.1`. Neither listener enables ordinary LAN access.

## Connect a client

Use the dedicated private WebDAV URL in a compatible client for internal shared storage:

```
http://<HOST_ADDRESS>:8081/dav/
```

The legacy URL on port `8000` remains available for existing loopback/Tailscale clients:

```
http://<HOST_ADDRESS>:8000/dav/
```

For a removable SAF volume, first call `GET /api/storage/volumes`, copy its `id`, then connect to either listener:

```
http://<HOST_ADDRESS>:8081/dav-volumes/<VOLUME_ID>/
```

Use the configured Host username and password. For remote access, use the device's Tailscale address. Do not expose the cleartext native port directly to the public internet.

## Supported methods

| Method | Behavior |
| --- | --- |
| OPTIONS | Advertises WebDAV class 1 and supported methods |
| PROPFIND | Lists resource properties; supports Depth 0 and 1 |
| GET | Reads original files; supports the existing byte-range response implementation |
| HEAD | Returns file headers without a response body |
| PUT | Uploads or replaces an internal-storage file when write access is enabled; maximum 128 MiB |
| MKCOL | Creates an internal-storage directory when write access is enabled |
| DELETE | Deletes an internal-storage file or an empty directory when write access is enabled |
| MOVE | Renames/moves a resource within the same internal-storage root; cross-host destinations are rejected |

Depth infinity is rejected to avoid unbounded recursive directory enumeration. In accordance with RFC 4918, a PROPFIND request that omits the Depth header is treated as an infinity-depth request and receives HTTP 403; clients should explicitly send `Depth: 0` or `Depth: 1`. Each immediate directory listing is capped at 2,000 entries; enumeration stops as soon as the cap is exceeded and returns HTTP 413. Internal paths use PocketLink's canonical-path resolver. SAF paths are resolved segment-by-segment beneath the selected persisted document-tree grant; invalid dot segments and separators are rejected.

## Deliberate limitations

Writable methods currently apply only to the internal shared-storage root at `/dav/`. SAF/USB volume paths under `/dav-volumes/{volume_id}/` remain read-only, and arbitrary custom folder roots are not yet supported. WebDAV `MOVE` supports same-root rename/move and rejects cross-host destinations, unsafe directory nesting, and directory replacement. File replacement is supported unless the client sends `Overwrite: F`. WebDAV `COPY`, `PROPPATCH`, and locking are not implemented; use the PocketLink file manager for copy operations. Port `8081` uses the existing Host credential verifier and a bounded authentication rate limiter, and is restricted to loopback/Tailscale peers. Ordinary LAN access is deliberately not enabled: Basic/Bearer credentials over cleartext HTTP on Wi-Fi would expose reusable credentials to network observers. LAN support requires TLS or a separately scoped credential mechanism. There are no per-share credentials or WebDAV transcoding controls. SAF provider seeking varies; byte-range requests may be rejected when the provider cannot expose a seekable descriptor.

## Validation

The SAF route tests are Android instrumentation tests in `clients/flutter/packages/pocketlink_saf/android/src/androidTest/`; they exercise SAF-backed route behavior using Android's `DocumentFile` API. They are not ordinary JVM unit tests. The Android CI workflow includes an Android 11 native HTTP instrumentation-test step; its result must be checked in the specific workflow run before treating these tests as passed. Device-level interoperability with VLC, Kodi, desktop file managers, and Android WebDAV clients remains a separate release validation task.


## Controlled read-only share links

The native Host API supports individual-file share links. Possession of the unguessable URL grants read-only access to that one file until expiry or revocation.

Create a share using an authenticated Host API session:

```sh
curl -u 'admin:<HOST_PASSWORD>' -H 'Content-Type: application/json' -d '{"path":"Music/track.flac","expires_in_seconds":86400}' http://<HOST_ADDRESS>:8000/api/media/shares
```

For a SAF-backed volume, include its ID from `GET /api/storage/volumes`:

```json
{"volume":"usb1","path":"Movies/clip.mkv","expires_in_seconds":86400}
```

The response contains a one-time `token` and `url_path`. The token is never returned by the list endpoint and only its SHA-256 hash is persisted. Expiry must be between 60 seconds and 30 days. Share links support GET, HEAD, and the existing single-byte-range streaming behavior. They do not permit directory browsing, upload, mutation, or access to sibling files.

Manage grants with authenticated requests:

- `GET /api/media/shares` lists active grant metadata without tokens.
- `DELETE /api/media/shares?id=<SHARE_ID>` revokes a grant immediately.
- `POST /api/media/shares` creates a grant and returns its token once.

The public resource path is `/share/<TOKEN>`. On a private Tailscale connection, use the Host Tailscale address. For public access, route a configured Cloudflare Tunnel to the Host's loopback listener and share the resulting HTTPS URL. The existing listener peer filter remains in force; this feature does not make port 8000 directly reachable from arbitrary LAN or internet peers. Do not publish the native cleartext port directly.

Only existing readable files are accepted at creation time. Each request re-resolves the stored relative path through PocketLink's canonical internal-storage resolver or the selected SAF document-tree grant, so a deleted file or disconnected/revoked SAF volume becomes unavailable. Revoke links when no longer needed; do not treat a bearer URL as a substitute for transport encryption.
