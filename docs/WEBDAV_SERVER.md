# PocketLink WebDAV Server

## Current implementation

PocketLink exposes a read-only WebDAV view of its existing Android shared-storage root. It is an additional adapter on the native Host listener; it does not replace the PocketLink API, file manager, media index, or browser interface.

- Listener: the existing native Host on port `8000`.
- Base path: `/dav/`.
- Authentication: the existing Host HTTP Basic credentials or an authenticated browser session.
- Network policy: the existing loopback/Tailscale source-address policy. This first implementation does not enable ordinary LAN access.
- Default state: disabled.
- Storage scope: Android shared internal storage at `/dav/`, plus user-granted SAF/USB volumes at `/dav-volumes/{volume_id}/`. The existing `/dav/` namespace and paths are unchanged.
- SAF volume IDs are obtained from the authenticated `GET /api/storage/volumes` response and must be used unchanged. A disconnected volume or revoked SAF grant returns HTTP 404; reconnect or re-grant access before retrying.
- Permissions: read-only. Upload, delete, rename, move, copy, lock, and collection creation methods are rejected.
- Streaming: file GET requests reuse PocketLink's existing original-file response path, including byte-range handling.

## Enable or disable

Use an authenticated request to the native API:

```sh
curl -u 'admin:<HOST_PASSWORD>' \
  http://<HOST_ADDRESS>:8000/api/network-sharing/webdav
```

Enable:

```sh
curl -u 'admin:<HOST_PASSWORD>' \
  -H 'Content-Type: application/json' \
  -d '{"enabled":true}' \
  http://<HOST_ADDRESS>:8000/api/network-sharing/webdav
```

Disable by sending `{"enabled":false}` to the same endpoint. The setting is persisted in the app's private preferences. Replace the example username with the configured Host username.

## Host controls

Open **Host → Modules → Files & Storage** to view the WebDAV status and enable or disable the service. The control is available only while the native Host API is running. Its state is stored in the same private `ssd-bridge` preferences used by the authenticated API endpoint, so the Host switch and API setting stay synchronized. WebDAV remains disabled on a fresh install.

The Host screen displays a copyable address template. Replace `<HOST_ADDRESS>` with the device's loopback address for local testing or its Tailscale address for a private remote connection. The screen does not enable ordinary LAN access.

## Connect a client

Use this WebDAV URL in a compatible client for internal shared storage:

```
http://<HOST_ADDRESS>:8000/dav/
```

For a removable SAF volume, first call `GET /api/storage/volumes`, copy its `id`, then connect to:

```
http://<HOST_ADDRESS>:8000/dav-volumes/<VOLUME_ID>/
```

Use the configured Host username and password. For remote access, use the device's Tailscale address. Do not expose the cleartext native port directly to the public internet.

## Supported methods

| Method | Behavior |
| --- | --- |
| OPTIONS | Advertises WebDAV class 1 and supported methods |
| PROPFIND | Lists resource properties; supports Depth 0 and 1 |
| GET | Reads original files; supports the existing byte-range response implementation |
| HEAD | Returns file headers without a response body |

Depth infinity is rejected to avoid unbounded recursive directory enumeration. Each immediate directory listing is capped at 2,000 entries; enumeration stops as soon as the cap is exceeded and returns HTTP 413. Internal paths use PocketLink's canonical-path resolver. SAF paths are resolved segment-by-segment beneath the selected persisted document-tree grant; invalid dot segments and separators are rejected.

## Deliberate limitations

This remains a read-only compatibility slice, not a complete writable WebDAV implementation. It does not offer ordinary LAN access, per-share credentials, or transcoding. SAF provider seeking varies; byte-range requests may be rejected when the provider cannot expose a seekable descriptor. Existing API peer policy and authentication are unchanged.

## Validation

The SAF route tests are Android instrumentation tests in `clients/flutter/packages/pocketlink_saf/android/src/androidTest/`; they exercise SAF-backed route behavior using Android's `DocumentFile` API. They are not ordinary JVM unit tests. The latest CI run validates the APK build, Flutter analysis/tests, and Linux AppImage, but does not include a device/emulator instrumentation-test job. Therefore the SAF instrumentation cases and device-level interoperability with VLC, Kodi, desktop file managers, and Android WebDAV clients remain unverified release checks.
