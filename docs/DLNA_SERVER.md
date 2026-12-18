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

The DLNA server currently streams original media only. There is no automatic DLNA profile negotiation or live transcoding, DLNA Search action, subtitle sidecar delivery, writable library access, or remote SSDP discovery. Optional pre-transcode jobs are a separate authenticated API workflow and are not advertised as alternate DLNA resources. Playback compatibility therefore depends on the client supporting the source codec/container. SMB3 is not part of this DLNA implementation.

## Optional pre-transcoding

PocketLink also exposes a separate authenticated Media3 pre-transcode job API. It is disabled by default and can convert a readable source file to H.264/AAC MP4 before a client requests it. The DLNA ContentDirectory still advertises the original indexed resource; the converted output is retrieved through the authenticated /api/media/transcode/jobs/<JOB_ID>/file endpoint. Automatic DLNA profile negotiation and live transcoding are not implemented.
