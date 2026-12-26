# PocketLink MCP Server

## Overview

PocketLink provides a provider-neutral [Model Context Protocol](https://modelcontextprotocol.io) server for any compatible MCP client. It uses the standard Streamable HTTP transport at `/mcp`; it is not tied to a particular AI assistant, model provider, desktop app, or IDE.

The server is **off by default**. Pair a client in PocketLink Host → Settings → Security & Access, then explicitly enable the MCP server. Each client receives its own random bearer token and access scopes. Tokens are shown only once; rotate or revoke a client to invalidate its token.

## Connection requirements

- Same Android device: `http://127.0.0.1:8000/mcp`.
- Another device on the same Tailscale network: use one of the live Tailscale endpoint addresses shown in Host → Settings → Security & Access.
- Remote clients outside the tailnet: use Cloudflare Permanent Connect and the public HTTPS Worker URL, followed by `/mcp`. See [Remote Claude Desktop connector](#remote-claude-desktop-connector).

The Host card discovers active Tailscale IPv4/IPv6 interface addresses and provides a copy action for each complete endpoint URL, so the address does not need to be guessed or typed manually.
- PocketLink discovers the Host device's active Tailscale IPv4 and IPv6 addresses and displays copyable endpoint URLs in the Host card. PocketLink deliberately rejects ordinary LAN cleartext peers; do not expose port 8000 directly to the public Internet.
- The Host server must be running, the MCP server enabled, and the client paired.
- Transport: Streamable HTTP (JSON-RPC 2.0 over HTTP POST). Supported HTTP protocol-version headers: `2025-03-26` and `2025-06-18`. Legacy HTTP+SSE is not implemented.

## Pair a client

1. Open Host → Settings → Security & Access → MCP server & client access.
2. Select **Pair a client** and enter a descriptive label. The label is for your own device list; it does not restrict which MCP product can connect.
3. Grant the minimum required scopes. Read is the default. Sensitive and destructive actions remain unavailable unless a corresponding tool is registered and the separate approval requirements are met.
4. Confirm pairing on the Android device.
5. Copy the bearer token from the one-time dialog and add it to the MCP client's HTTP Authorization header.
6. Enable **MCP server**. It remains unavailable until at least one client is paired.

Disable the MCP server to return `/mcp` to an unavailable state without deleting paired-client records. Revoke a client to invalidate its token; revoking the last client also disables the server.

## Client configuration examples

Replace `<Host-Tailscale-IP>` with the Tailscale address of the Android Host and `<MCP-BEARER-TOKEN>` with the token shown when pairing. Store tokens in the client's secret/environment facility where available; do not commit them to a repository.

### Claude Code

```sh
claude mcp add --transport http pocketlink http://<Host-Tailscale-IP>:8000/mcp \
  --header "Authorization: Bearer <MCP-BEARER-TOKEN>"
```

### Claude Desktop (local stdio bridge)

For clients that need a local stdio bridge to reach a tailnet-only endpoint, use `mcp-remote`:

```json
{
  "mcpServers": {
    "pocketlink": {
      "command": "npx",
      "args": [
        "-y", "mcp-remote",
        "http://<Host-Tailscale-IP>:8000/mcp",
        "--allow-http",
        "--header", "Authorization: Bearer <MCP-BEARER-TOKEN>"
      ]
    }
  }
}
```

### Remote Claude Desktop connector

Claude's remote custom connectors are reached by Anthropic's cloud infrastructure, not by the computer running Claude Desktop. A private Tailscale URL is therefore not reachable by that connector. Use the public HTTPS URL from **Cloudflare Permanent Connect**.

1. Deploy and configure the Worker using [Cloudflare Edge Bridge](CLOUDFLARE_EDGE_BRIDGE.md). Start the PocketLink Host service and Permanent Connect tunnel, and wait until the tunnel reports **CONNECTED**.
2. Pair a dedicated client in PocketLink Host → Settings → Security & Access → MCP server & client access. Label it `Claude Desktop`, grant only `read`, and copy the one-time MCP bearer token.
3. In Claude Desktop, open **Settings → Connectors** (or **Customize → Connectors**), choose **Add custom connector**, and name it `PocketLink`.
4. Set the remote URL to `https://<your-worker-hostname>/mcp`.
5. Choose **No sign in** for fixed-header authentication. Add this request header:
   - Name: `Authorization`
   - Value: `Bearer <MCP-BEARER-TOKEN>`
6. Save the connector and enable PocketLink for the conversation from the Connectors menu.

The Cloudflare Worker requires an Authorization header on non-public API routes and forwards the MCP bearer header to the Android endpoint. The native endpoint still verifies the paired token and `read` scope; the tunnel secret does not replace MCP authentication. Do not put the tunnel secret or the PocketLink server password in Claude.

**Compatibility status:** the Worker relay preserves the MCP Authorization, Content-Type, Accept and MCP-Protocol-Version headers. The Android endpoint rejects non-local browser Origin values. Claude's remote connector must therefore make a server-to-server request without an untrusted browser Origin header. The repository tests cover relay header preservation and native origin rejection, but a live Claude-to-Cloudflare-to-Android handshake has not yet been verified on a running device. Treat this route as implementation-ready but not end-to-end certified until that device test passes.

Claude documents fixed request-header authentication for custom connectors, but a [publicly reported Claude connector issue](https://github.com/anthropics/claude-ai-mcp/issues/644) describes some static-header configurations entering OAuth instead of sending the configured header. This is a reported client-side compatibility issue, not a confirmed PocketLink defect. If Claude redirects to an `/authorize` URL or the Worker receives no `Authorization` header, verify the connector's **No sign in** and request-header settings; do not weaken PocketLink bearer authentication to work around it. The local Claude Desktop `mcp-remote` + Tailscale configuration above is the fallback when cloud connector authentication or Origin behavior is incompatible.

### Cursor

Add the following entry to `~/.cursor/mcp.json` or the project's `.cursor/mcp.json`:

```json
{
  "mcpServers": {
    "pocketlink": {
      "url": "http://<Host-Tailscale-IP>:8000/mcp",
      "headers": {
        "Authorization": "Bearer <MCP-BEARER-TOKEN>"
      }
    }
  }
}
```

### Visual Studio Code

Add an MCP server entry to `.vscode/mcp.json`:

```json
{
  "servers": {
    "pocketlink": {
      "type": "http",
      "url": "http://<Host-Tailscale-IP>:8000/mcp",
      "headers": {
        "Authorization": "Bearer <MCP-BEARER-TOKEN>"
      }
    }
  }
}
```

Other clients can connect if they support MCP Streamable HTTP and a custom `Authorization: Bearer` header. Client-specific configuration syntax may differ.

## Available tools

The production registry exposes read-only tools for:

- Android device, CPU, memory, storage and battery telemetry.
- Redacted media-index status and progress.
- Local AI runtime availability and loaded-model status.
- WebDAV enabled/read/write state, listener port and root path (no local file paths).
- Media transcode job IDs, state, progress and timestamps (no source paths or output URLs).
- Android static-hosting application and release health.

Sensitive tools:

- `request_media_index_scan` queues a full media index scan.
- `request_media_transcode` queues an H.264/AAC conversion for a relative internal-storage path or a path within an explicitly named SAF volume. The Host transcoding setting must already be enabled. The tool returns the job ID and state, not a file path or download URL.

A paired client must have the `sensitive` scope for either operation. The first call creates a short-lived approval request and returns its request ID; it does not start the operation. The Host owner reviews the client, tool and exact arguments in Host → Modules → MCP Integration and explicitly approves or rejects the request. After approval, the MCP client retries the identical tool call; no vendor-specific or custom MCP parameter is required. The gateway consumes the approved one-use grant only for the original client, tool and exact arguments. Approval expires with the request. Requests are held in memory and disappear when the Host process exits.

The registry does not expose shell execution, arbitrary filesystem access, file mutation, model downloads, model switching, playback control, or service restart tools. Do not assume a tool exists because a client advertises it.

## Host login username

The native Host API uses a configurable Basic-auth username and the Host password. The default remains `admin` for existing installations. Change it in Host → Modules → Server Setup → Security & Authentication. Usernames are 3–32 characters and may contain letters, numbers, dots, underscores and hyphens. The Android Client connection profile accepts the configured username; the browser login page loads the current Host username automatically. Changing the username does not change the password or revoke paired MCP bearer tokens. Existing browser sessions may continue until they expire or are logged out; reconnect Android Client profiles using the new username.

## Security model

- The paired-client registry is bounded to 256 identities. When full, new pairing requests are rejected; existing clients are never silently evicted. Revoke an existing client before pairing another. Legacy installations already above the limit retain all existing records but cannot add clients until the count falls below the limit.
- Each paired client has an independent 256-bit random bearer token. Only its SHA-256 verifier is stored.
- Tokens are shown once. Rotation invalidates the previous token immediately; revocation removes the client.
- The endpoint requires a paired identity with the `read` scope and rejects untrusted browser origins.
- Cleartext requests are restricted to loopback and Tailscale peers. Ordinary LAN peers are blocked by the native network policy.
- Request bodies are limited to 256 KiB. Invalid credentials are rate-limited per peer.
- Tool risk is classified as READ_ONLY, SENSITIVE or DESTRUCTIVE. Sensitive actions require an explicit Host-owner approval bound to the client, tool and exact arguments; destructive actions also require fresh device confirmation. Pending requests and grants are bounded in memory and expire using a monotonic process clock. Requests are process-local and discarded when the Host process exits.
- Audit records contain tool name, risk class, authentication state and outcome only. They do not contain bearer tokens, tool arguments, file paths or peer addresses.
- The Flutter in-process bridge remains read-only. It is separate from the authenticated HTTP endpoint.

## Implementation boundary

PocketLink uses one transport-independent native MCP registry for its local Flutter bridge and authenticated HTTP endpoint. The server does not depend on a vendor-specific tunnel service. Tailscale remains the private remote path; Cloudflare Permanent Connect provides the public HTTPS relay path. Both preserve the native bearer authentication, origin checks and network policy.

## Validation

Native tests cover protocol negotiation, JSON-RPC validation, tool schemas, risk annotations, paired-client authentication, scope enforcement, rate limiting, origin checks, body limits, approval grants and privacy-safe audit metadata. Worker tests cover relay header filtering and request forwarding. Android integration tests verify the live HTTP endpoint. Device testing is still required for real client handshakes over Tailscale and Cloudflare, including Claude Desktop.
