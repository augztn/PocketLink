# PocketLink WebDAV Server

## Current implementation

PocketLink exposes a read-only WebDAV view of its existing Android shared-storage root. It is an additional adapter on the native Host listener; it does not replace the PocketLink API, file manager, media index, or browser interface.

- Listener: the existing native Host on port `8000`.
- Base path: `/dav/`.
- Authentication: the existing Host HTTP Basic credentials or an authenticated browser session.
- Network policy: the existing loopback/Tailscale source-address policy. This first implementation does not enable ordinary LAN access.
- Default state: disabled.
- Storage scope: Android shared internal storage. SAF/USB volume exposure is not included in this first slice.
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

## Connect a client

Use this WebDAV URL in a compatible client:

```
http://<HOST_ADDRESS>:8000/dav/
```

Use the configured Host username and password. For remote access, use the device's Tailscale address. Do not expose the cleartext native port directly to the public internet.

## Supported methods

| Method | Behavior |
| --- | --- |
| OPTIONS | Advertises WebDAV class 1 and supported methods |
| PROPFIND | Lists resource properties; supports Depth 0 and 1 |
| GET | Reads original files; supports the existing byte-range response implementation |
| HEAD | Returns file headers without a response body |

Depth infinity is rejected to avoid unbounded recursive directory enumeration. Each immediate directory listing is capped at 2,000 entries; enumeration stops as soon as the cap is exceeded and returns HTTP 413 rather than first allocating the entire directory. The adapter filters child entries through PocketLink's canonical-path resolver, preventing directory traversal and symlink escape from the shared-storage root.

## Deliberate limitations

This is a first, read-only compatibility slice, not a complete writable WebDAV implementation. It does not yet expose removable SAF volumes, offer a LAN opt-in, or provide per-share credentials. Those capabilities require separate storage adapters and an explicit security/configuration design. Existing API peer policy and authentication are unchanged.

## Validation

The Android library unit tests cover the disabled default, PROPFIND XML escaping, rejection of write methods, and rejection of infinite-depth enumeration. Device-level interoperability with VLC, Kodi, desktop file managers, and Android WebDAV clients remains a release validation task.
