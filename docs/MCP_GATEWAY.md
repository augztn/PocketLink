# PocketLink MCP Gateway

## Decision record

- One shared MCP tool registry and policy boundary serves PocketLink's internal clients and a future remote MCP transport.
- Remote transport target: OpenAI Secure MCP Tunnel. Do not expose the Host API or MCP endpoint as a public listener.
- Approval policy: read-only by default; sensitive actions require explicit user approval; destructive actions require fresh on-device confirmation.
- main and backup-main are outside this implementation scope.

## Current implementation slice

The Android native module contains a transport-independent JSON-RPC dispatcher named McpGateway, registered with read-only tools for device telemetry, redacted media-index status, and local AI runtime status. NativeApiServer exposes the dispatcher only through BridgeService and the pocketlink/saf Flutter MethodChannel method mcpRequest; the Flutter NativeMcpGateway wrapper is an in-process bridge, not a network endpoint. It implements MCP initialize, ping, tools/list, tools/call, and notification handling using protocol version 2025-06-18, with compatibility negotiation for 2025-03-26 and 2024-11-05. Unsupported client versions receive the server's supported default version. The dispatcher validates JSON-RPC request IDs and params, suppresses notification responses, and validates tool arguments against the registered JSON Schema subset (object properties, required fields, additional-property policy, primitive types, enums, string bounds/patterns, numeric bounds, and array items). Tool definitions carry read-only annotations. The registry rejects duplicate names and refuses write-capable tools until an approval coordinator is integrated. Tool exceptions are returned without leaking stack traces or internal exception messages.

A transport-independent McpApprovalCoordinator has now been added as a tested policy primitive. It issues short-lived, one-use grants only when the local UI reports explicit approval; binds each grant to the authenticated client ID, exact tool name, and canonical SHA-256 digest of the arguments; rejects expired, mismatched, and replayed grants; and supports client grant revocation. Destructive actions require a separate, fresh device-confirmation grant. This class is not yet wired into McpGateway or a mutation handler, and no write-capable tools are registered. It is an in-memory primitive: process death clears outstanding grants, by design. It does not yet provide durable paired-client identity, authentication, scopes, or audit storage.

This is the shared protocol/tool layer and internal Flutter bridge, not yet a remotely reachable Streamable HTTP MCP service. The dispatcher is deliberately not mounted on the existing HTTP listener: that listener authenticates with the Host password, and reusing that credential as a remote MCP identity would violate the separate-identity requirement. The Cloudflare Edge Tunnel is also not the OpenAI Secure MCP Tunnel.

## Security boundary

1. Android runtime permissions and persisted SAF grants remain authoritative.
2. MCP client identity and tool scopes must be checked before dispatch.
3. Read-only tools may execute without a per-call approval prompt only after the client identity has been paired and granted read scopes.
4. Sensitive operations require an explicit approval record bound to the exact tool and canonical arguments.
5. Destructive operations require a fresh device-side confirmation in addition to the sensitive-action approval.
6. Approval grants are short-lived, one-use, client-bound, tool-bound, and argument-bound. Failed binding attempts consume the grant.
7. Never expose arbitrary shell, root, unrestricted filesystem paths, or security-setting mutation.
8. Audit metadata only. Do not record file contents, credentials, access tokens, or private paths.

## Remote Secure MCP Tunnel gate

The OpenAI Secure MCP Tunnel is a transport, not an identity or consent system. The official tunnel-client provides release binaries for Linux, macOS, and Windows and an embeddable Go SDK. The current upstream module declares Go 1.27 and toolchain Go 1.27.4; its SDK accepts an MCP in-memory transport, which is a better integration seam than launching the CLI. Android/mobile is not documented as a supported product target. PocketLink adds a compile-only Android ARM64 compatibility check against the pinned upstream v0.0.21 SDK using the Android NDK. Passing that check proves only that the Go package cross-compiles; it does not prove a JNI bridge, Android process lifecycle, foreground-service behavior, runtime networking, or end-to-end tunnel operation. Those remain required before enabling the tunnel in the app. Do not download and execute an arbitrary Linux ARM64 binary on Android or assume Android compatibility from ARM64 alone. See the [upstream tunnel-client](https://github.com/openai/tunnel-client) and [Secure MCP Tunnel guide](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels). The existing Cloudflare tunnel must not proxy /mcp by default. The remote tunnel is not implemented or enabled in this branch yet. A tunnel ID and runtime API key are also required at deployment time; they must be supplied through secure local configuration, never committed. No claim of ChatGPT connectivity is made until an end-to-end authenticated tunnel test passes.

## ChatGPT connector availability

The remote tunnel and the ChatGPT connector are separate prerequisites. Current OpenAI Help Center guidance lists custom MCP connections and full MCP support for Business and Enterprise/Edu on ChatGPT web, and states that custom MCP connections are not available on mobile. A running PocketLink tunnel alone does not grant ChatGPT connector access. Re-check the current [ChatGPT custom MCP requirements](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) before deployment. The current Free account cannot be assumed to attach a custom MCP server directly.

## Planned tool groups

Initial read-only candidates, enabled only when backed by real native APIs:

- Device: device, battery, memory, and storage telemetry.
- Storage: approved volume discovery and bounded directory listing/search.
- Media: indexed media search, metadata, and index status.
- AI: installed model inventory and runtime status (model inventory is not yet exposed through MCP).
- Diagnostics: service state and redacted diagnostic summaries.
- PAC: playback and output status only where the runtime exposes verified state.

Mutations (file import/export, downloads, model switching, playback control, index configuration) remain disabled until approval grants are integrated into dispatch and each mutation has cancellation semantics.

## Validation

The registered read-only tools are get_device_status, get_media_index_status, and get_ai_runtime_status. McpGatewayTest covers protocol negotiation, JSON-RPC envelope/params validation, tool schema validation, read-only annotations, and notification behavior. McpApprovalCoordinatorTest covers local-approval gating, client/tool/argument binding, canonical argument hashing, expiry, one-use consumption, separate destructive confirmation, and client revocation. The Flutter native_mcp_gateway_test covers channel dispatch, request size limits, and malformed responses. Android Gradle tests and device-level transport/authentication tests are still required before enabling any external connection. The dispatcher does not yet implement the 2026-07-28 stateless HTTP transport contract, remote client identity/pairing, scopes, wired approval dispatch, or audit logging.
