# PocketLink protocol compatibility

This document describes the protocols the Android Host actually exposes. It distinguishes implemented transport support from client interoperability that still requires device testing.

## Capability matrix

| Protocol / interface | State | Listener | Scope |
| --- | --- | --- | --- |
| PocketLink HTTP API and browser UI | Implemented | TCP 8000 | Existing authenticated Host API; loopback and Tailscale peer policy |
| WebDAV | Implemented, read-only | TCP 8000 at `/dav/`; optional dedicated TCP 8081 at `/dav/` | Internal shared storage and granted SAF volumes; loopback/Tailscale only |
| WebDAV through Cloudflare Edge Bridge | Implemented, read-only | HTTPS Worker URL at `/dav/` | Permanent Connect and Quick Connect relay to loopback port 8000; request bodies capped at 4 MiB |
| DLNA / UPnP AV | Implemented, read-only | UDP 1900 SSDP; TCP 8200 HTTP | Private LAN only; multicast discovery required |
| SMB2 / SMB3 | Not implemented | None | No SMB server is shipped or started |
| SFTP / FTP | Not implemented | None | No SFTP or FTP server is shipped or started |

The HTTP API on port 8000 is not an SMB share. WebDAV and DLNA do not provide file mutation. Do not configure a client as SMB merely because PocketLink exposes files over HTTP.

### Why SMB is still not shipped

A candidate Android server, [anSMBserver](https://github.com/mycccc/anSMBserver), was evaluated as a possible integration source. Its published 1.0 verification record is not sufficient for PocketLink: it negotiates only up to SMB 3.0, uses the non-standard unprivileged port 4450, and explicitly records that outward file-data reads were **not verified** because a macOS client receives `STATUS_NOT_SUPPORTED` for `FileAllInformation` and disconnects before issuing a read. The same release verifies write operations and has no read-only share mode. See the candidate's [release verification](https://github.com/mycccc/anSMBserver/blob/main/docs/release-and-verification.md), [known limitations](https://github.com/mycccc/anSMBserver/blob/main/docs/limitations.md), and [architecture](https://github.com/mycccc/anSMBserver/blob/main/docs/architecture.md).

That candidate therefore cannot be embedded as-is: it does not meet the expected read-only media/file-serving contract, its read path is not verified, its dialect ceiling is SMB 3.0 rather than SMB 3.1.1, and its .NET-for-Android service/storage architecture is separate from PocketLink's Kotlin SAF host. Adopting it would also add a second Android service lifecycle and a separate .NET 10 / Android build toolchain. The project will keep SMB marked **not implemented** until a server implementation can be integrated against PocketLink's granted SAF documents, enforce read-only access at the protocol layer, and pass real Windows, macOS, and Linux client read tests. Port 4450 alone is not considered sufficient compatibility evidence.

## WebDAV client setup

1. On the Android Host, start PocketLink Host and grant access to the storage you intend to share.
2. Open **Host → Modules → WebDAV** and enable the service. Keep read access enabled.
3. In a WebDAV client, create a connection using one of the URLs below.
4. Enter the configured PocketLink Host username and password. Use HTTP Basic or Bearer authentication as supported by the client. Browser-session cookies are not accepted by the dedicated 8081 listener.
5. Browse and download. Upload, rename, delete, folder creation and other write operations are not supported.

### Private Tailscale connection

For internal shared storage:

```text
http://<HOST_TAILSCALE_IP>:8081/dav/
```

The compatibility route on the existing API listener remains available:

```text
http://<HOST_TAILSCALE_IP>:8000/dav/
```

For a user-granted USB/SAF volume, obtain its exact ID from the authenticated `GET /api/storage/volumes` response and use:

```text
http://<HOST_TAILSCALE_IP>:8081/dav-volumes/<VOLUME_ID>/
```

Use the volume ID unchanged. A disconnected drive or revoked Android storage grant makes that volume unavailable.

For Cloudflare remote access to a granted SAF volume, use the same public HTTPS hostname with the volume route unchanged:

```text
https://<YOUR_CLOUDFLARE_HOST>/dav-volumes/<VOLUME_ID>/
```

The Worker forwards the request path to the existing API listener without rewriting `/dav-volumes/` to `/dav/`. This route is subject to the same Host authentication and read-only restrictions.

### Cloudflare remote connection

Cloudflare Edge Bridge proxies to the existing loopback Host API on port 8000. It does not proxy the separate 8081 listener. Use the public HTTPS Worker or Quick Tunnel hostname with the existing `/dav/` path:

```text
https://<YOUR_CLOUDFLARE_HOST>/dav/
```

Do not append `:8081`. Enable WebDAV on the Host first, keep the Cloudflare tunnel connected, and enter the same Host username and password in the WebDAV client. The relay explicitly forwards `PROPFIND`, `GET`, `HEAD`, and `OPTIONS`; the native WebDAV route remains read-only. The relay's 4 MiB request-body limit does not limit ordinary GET downloads, whose response bodies are streamed. Large uploads are not supported in any case because WebDAV writes are disabled.

Cloudflare access is public HTTPS at the relay hostname, but the Host password is still required for WebDAV resources. Keep the tunnel secret private. See [Cloudflare Edge Bridge](CLOUDFLARE_EDGE_BRIDGE.md) and [WebDAV Server](WEBDAV_SERVER.md).

## DLNA / UPnP client setup

1. Connect the Android Host and playback device to the same multicast-capable private LAN.
2. In **Host → Modules → Files & Storage**, enable **DLNA / UPnP media server**.
3. In VLC or Kodi, open the local network / UPnP browser and select **PocketLink Media Server**.
4. Browse Music, Videos or Photos. The server streams original media bytes and supports HTTP byte ranges.

DLNA discovery uses UDP 1900 multicast; media and UPnP control use TCP 8200. Guest Wi-Fi, access-point isolation, multicast filtering and firewall rules can prevent discovery. Direct HTTP access may work even when SSDP discovery does not.

DLNA is not exposed through Cloudflare Edge Bridge and does not provide remote SSDP discovery over Tailscale. Use WebDAV over Tailscale or HTTPS for remote access instead. DLNA currently has no automatic profile negotiation or live transcoding; client codec/container support determines playback. The ContentDirectory advertises the original indexed media and ConnectionManager uses a wildcard HTTP-GET content format to avoid hiding indexed formats that are not in a hard-coded MIME list.

## Client compatibility expectations

| Client category | Available path | Qualification |
| --- | --- | --- |
| Android file manager with WebDAV support | WebDAV | Read-only; use Tailscale or Cloudflare HTTPS |
| VLC / Kodi on a private LAN | DLNA or WebDAV | Discovery/playback depends on LAN multicast and codec support |
| Windows / macOS / Linux file manager | WebDAV | Use a compatible WebDAV client; no native SMB share |
| Smart TV with UPnP/DLNA browser | DLNA | Same private LAN and multicast requirements |
| SMB-only client | None | SMB2/SMB3 server is not implemented |

These are protocol-level compatibility paths, not certification results. The repository's automated tests validate protocol parsing, routing, authentication boundaries and streaming behavior. Actual VLC, Kodi, Android file-manager, desktop and TV interoperability still requires testing on those clients and devices.

## Storage identity limitation

Android SAF providers can contain distinct documents with identical display names. PocketLink now rejects ambiguous path resolution and refuses ambiguous WebDAV directory listings instead of silently serving the wrong document or emitting duplicate WebDAV hrefs. The media-index schema has groundwork for opaque resource keys, but its catalog and APIs are still path-keyed; provider document IDs are not yet captured end-to-end. Duplicate-name documents are therefore not fully supported.

## Validation references

- [WebDAV implementation and route limits](WEBDAV_SERVER.md)
- [DLNA / UPnP implementation and limitations](DLNA_SERVER.md)
- [Cloudflare relay architecture and limits](CLOUDFLARE_EDGE_BRIDGE.md)

Run the Android unit tests and Android 11 instrumentation tests in CI before treating a source revision as validated. Passing unit tests do not establish device-level interoperability.
