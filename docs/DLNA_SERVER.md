# PocketLink DLNA / UPnP Media Server

## Scope

PocketLink provides an optional, read-only UPnP AV MediaServer on Android. It exposes the existing indexed media library to DLNA-capable players and televisions. It does not replace the native API, WebDAV, file manager, or media index.

## Network listeners

| Transport | Port | Purpose |
| --- | ---: | --- |
| UDP multicast | 1900 | SSDP discovery on 239.255.255.250 |
| TCP | 8200 | Device description, UPnP SOAP control, and media streaming |
| TCP | 8000 | Existing authenticated PocketLink API; unchanged |

DLNA is disabled by default. Enabling it starts a separate listener and acquires Android's Wi-Fi multicast lock while discovery is active. Disabling it stops the HTTP listener, SSDP socket, and multicast lock.

## Browse model

The ContentDirectory root contains three read-only containers:

- Music
- Videos
- Photos

Items come from the existing media index. Each item advertises an opaque media ID and an absolute resource URL on port 8200. The resource handler decodes the ID, validates the storage volume and relative path, re-resolves the target through the existing internal-storage or SAF adapter, and streams the original file. Existing HTTP byte-range behavior is reused.

Supported UPnP services:

- MediaServer:1 device description.
- ContentDirectory:1 with Browse metadata and direct-child browsing.
- ConnectionManager:1 with GetProtocolInfo.

## Security boundary

The DLNA listener is separate from port 8000 and accepts only loopback, RFC1918 IPv4, IPv4 link-local, IPv6 ULA, and IPv6 link-local peers. It does not accept arbitrary public peers or Tailscale CGNAT addresses. No write operation is exposed. The existing native API's Tailscale restrictions and authentication are unchanged.

DLNA is a LAN protocol, not a public-share mechanism. Use Tailscale/WebDAV or controlled share links through a configured TLS tunnel for remote access.

## Host controls and API

In Host → Modules → Files & Storage, use **Enable DLNA / UPnP media server**. The default is off.

Authenticated API:

```http
GET /api/network-sharing/dlna
POST /api/network-sharing/dlna
Content-Type: application/json

{"enabled": true}
```

The status response includes `enabled`, `running`, the HTTP port, discovery port, and `private_lan_only` access mode. If no multicast-capable private LAN interface is available, enabling returns an error and restores the previous setting.

## Compatibility and current limitations

VLC, Kodi, and Smart TVs can discover the service when they share a multicast-capable LAN with the Host. Access-point isolation, guest Wi-Fi, multicast filtering, or firewall rules can prevent discovery even when direct HTTP access works.

The DLNA server does not perform live transcoding or negotiate client profiles. When optional transcoding is enabled and a completed, unexpired H.264/AAC cache exists for a video, the ContentDirectory advertises and streams that cached MP4 instead of the original. Browsing never starts a conversion. Cache identity includes the source volume, path, modification time and size, so a changed source does not reuse an older conversion. Without a matching cache, the original resource is served. DLNA Search, subtitle sidecar delivery, writable library access, and remote SSDP discovery are not implemented. SMB3 is not part of this DLNA implementation.

## Optional pre-transcoding

PocketLink also exposes a separate authenticated Media3 pre-transcode job API. It is disabled by default and can convert a readable source file to H.264/AAC MP4 before a client requests it. A completed cache is automatically selected for DLNA video discovery and streaming while transcoding remains enabled. The cache is not created on demand by DLNA browsing; first queue a conversion through the authenticated API or MCP tool. DLNA still does not negotiate client profiles or transcode live.
