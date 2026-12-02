# PocketLink MCP Gateway

## Decision record

- One shared MCP tool registry and policy boundary serves PocketLink's internal clients and a future remote MCP transport.
- Remote transport target: OpenAI Secure MCP Tunnel. Do not expose the Host API or MCP endpoint as a public listener.
- Approval policy: read-only by default; sensitive actions require explicit user approval; destructive actions require fresh on-device confirmation.
- main and backup-main are outside this implementation scope.

## Current implementation slice

The Android native module now contains a transport-independent JSON-RPC dispatcher named McpGateway, registered with read-only tools for device telemetry, redacted media-index status, and local AI runtime status. NativeApiServer exposes the dispatcher only through BridgeService and the pocketlink/saf Flutter MethodChannel method mcpRequest; the Flutter NativeMcpGateway wrapper is an in-process bridge, not a network endpoint. It implements MCP initialize, ping, tools/list, tools/call, and notification handling using protocol version 2025-03-26. Tool definitions carry read-only annotations. The registry rejects duplicate names and refuses write-capable tools until an approval coordinator is supplied. Tool exceptions are returned without leaking stack traces or internal exception messages.

This is the shared protocol/tool layer, not yet a remotely reachable MCP service. The dispatcher is deliberately not mounted on the existing HTTP listener: that listener authenticates with the Host password, and reusing that credential as a remote MCP identity would violate the separate-identity requirement. The Cloudflare Edge Tunnel is also not the OpenAI Secure MCP Tunnel.

## Security boundary

1. Android runtime permissions and persisted SAF grants remain authoritative.
2. MCP client identity and tool scopes must be checked before dispatch.
3. Read-only tools may execute without a per-call approval prompt only after the client identity has been paired and granted read scopes.
4. Sensitive operations require an explicit approval record bound to the exact tool and arguments.
5. Destructive operations require a fresh device-side confirmation; remote confirmation alone is insufficient.
6. Never expose arbitrary shell, root, unrestricted filesystem paths, or security-setting mutation.
7. Audit metadata only. Do not record file contents, credentials, access tokens, or private paths.

## Remote Secure MCP Tunnel gate

The OpenAI Secure MCP Tunnel is a transport, not an identity or consent system. Before enabling it in PocketLink, implementation must validate an Android-compatible tunnel-client runtime and define how the remote MCP caller is authenticated and mapped to PocketLink scopes. The existing Cloudflare tunnel must not proxy /mcp by default. No claim of ChatGPT connectivity is made until an end-to-end authenticated tunnel test passes.

## Planned tool groups

Initial read-only candidates, enabled only when backed by real native APIs:

- Device: device, battery, memory, and storage telemetry.
- Storage: approved volume discovery and bounded directory listing/search.
- Media: indexed media search, metadata, and index status.
- AI: installed model inventory and runtime status (model inventory is not yet exposed through MCP).
- Diagnostics: service state and redacted diagnostic summaries.
- PAC: playback and output status only where the runtime exposes verified state.

Mutations (file import/export, downloads, model switching, playback control, index configuration) remain disabled until their per-tool approval and cancellation semantics are implemented.

## Validation

The registered read-only tools are get_device_status, get_media_index_status, and get_ai_runtime_status. McpGatewayTest covers initialization, tool discovery, structured tool results, unknown-tool rejection, notifications, duplicate registration, and the write-tool guard. The Flutter native_mcp_gateway_test covers channel dispatch, request size limits, and malformed responses. Android Gradle tests and device-level transport/authentication tests are still required before enabling any external connection.
