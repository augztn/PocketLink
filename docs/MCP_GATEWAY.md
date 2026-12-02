# PocketLink MCP Gateway

## Decision record

- One shared MCP tool registry and policy boundary serves PocketLink's internal clients and a future remote MCP transport.
- Remote transport target: OpenAI Secure MCP Tunnel. Do not expose the Host API or MCP endpoint as a public listener.
- Approval policy: read-only by default; sensitive actions require explicit user approval; destructive actions require fresh on-device confirmation.
- main and backup-main are outside this implementation scope.

## Current implementation

The Android native module contains a transport-independent JSON-RPC dispatcher named McpGateway, registered with read-only tools for device telemetry, redacted media-index status, and local AI runtime status. The Flutter NativeMcpGateway wrapper uses the pocketlink/saf MethodChannel for an in-process read-only bridge. NativeApiServer also exposes a local stateless Streamable HTTP POST endpoint at `/mcp`; it stays unavailable until at least one client is paired, then requires a paired bearer token with the `read` scope, applies the existing localhost/Tailscale peer policy, rejects untrusted browser origins, validates optional MCP protocol-version headers, requires a bounded Content-Length, caps JSON requests at 256 KiB, rate-limits repeated invalid credentials per peer, and returns HTTP 202 for notifications or JSON responses for requests. The HTTP adapter supports protocol versions 2025-03-26 and 2025-06-18; it does not issue MCP sessions or provide SSE/GET streaming. The dispatcher implements MCP initialize, ping, tools/list, tools/call, and notification handling, with compatibility negotiation for 2025-03-26 and 2024-11-05 on the transport-independent bridge.

Tool risk is explicitly classified as READ_ONLY, SENSITIVE, or DESTRUCTIVE. Read-only tools execute without per-call approval. Mutation tools cannot be registered without an approval coordinator. Dispatch requires a transport-supplied authenticated client identity; identity is never accepted from JSON-RPC arguments. Sensitive tools require a one-use approval grant bound to the client ID, exact tool name, and canonical SHA-256 digest of arguments. Destructive tools additionally require a separate one-use device-confirmation grant. Grants expire, mismatches consume them, and replay is rejected. Tool annotations reflect risk classification. Existing production registry remains read-only; no mutation handlers have been enabled.

McpClientIdentityStore adds persistent paired-client records with per-client scopes, explicit local-pairing gate, 256-bit random bearer credentials, SHA-256 token verifiers (raw tokens are returned once and never persisted), rotation, listing, and revocation. All store instances serialize read-modify-write operations through one process-wide lock so concurrent MethodChannel operations cannot overwrite each other's client records. It stores only verifier metadata in app-private SharedPreferences; this avoids storing recoverable bearer secrets. Pairing, token rotation and revocation are exposed in Host → Settings → Security & Access through a local confirmation flow. Newly issued bearer tokens are returned once to the pairing UI, which offers an explicit copy action; the token is not placed in the paired-client listing. McpBearerAuthenticator parses a single HTTP Authorization bearer value and resolves it to a client principal and granted scopes for the local `/mcp` endpoint. Authenticated scope context is passed to the dispatcher; sensitive tools require the sensitive scope, and destructive tools require both sensitive and destructive scopes in addition to the one-use approval grants. The current production registry remains read-only. MCP tool-call audit events record only tool name, risk class, whether a client authenticated, and outcome; arguments, paths, peer addresses, and credentials are never included. Invalid bearer credentials are rate-limited after five failures per peer with a 15-minute in-memory cooldown and a bounded 256-peer table. The OpenAI tunnel identity is granted only the `read` scope; no sensitive or destructive tool is currently registered, so there is no path from a remote tunnel request to a device mutation. Audit callback failures cannot interrupt tool execution.

McpApprovalCoordinator is an in-memory policy primitive. The current Flutter bridge does not supply a remote authenticated identity, so sensitive calls through it fail closed. Pairing and approval APIs must only be invoked by trusted local UI after actual user actions; boolean flags are policy inputs, not proof by themselves.

## Security boundary

1. Android runtime permissions and persisted SAF grants remain authoritative.
2. MCP client identity and tool scopes must be checked by the transport before dispatch.
3. Read-only tools may execute without a per-call prompt only after the client identity is paired and granted read scopes.
4. Sensitive operations require explicit local approval bound to the exact tool and canonical arguments.
5. Destructive operations require a fresh device-side confirmation in addition to sensitive approval.
6. Never expose arbitrary shell, root, unrestricted filesystem paths, or security-setting mutation.
7. Audit metadata only. Do not record file contents, credentials, access tokens, or private paths.

## Remote Secure MCP Tunnel gate

The OpenAI Secure MCP Tunnel is a transport, not an identity or consent system. The official tunnel-client SDK is the intended integration seam, but Android/mobile runtime support still requires a verified JNI bridge, lifecycle handling, foreground-service behavior, runtime networking, and end-to-end authenticated testing. Cross-compilation alone is not proof of runtime support. Do not download and execute an arbitrary Linux ARM64 binary on Android. See the [upstream tunnel-client](https://github.com/openai/tunnel-client) and [Secure MCP Tunnel guide](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels). The existing Cloudflare tunnel must not proxy /mcp by default. The Android app now includes an outbound OpenAI Secure MCP Tunnel runtime, supervised by the existing foreground `BridgeService`. It polls `https://api.openai.com/v1/tunnels/{tunnel_id}/poll` and posts correlated responses to `/response`; it opens no inbound Internet listener. The runtime uses a bounded four-worker queue, bounded poll-body parsing, retry/backoff for transient failures, opaque shard-token response headers, and monotonic command deadlines. It dispatches only through the native MCP gateway with a fixed `read` scope. The runtime key is validated against the tunnel metadata endpoint and encrypted with Android Keystore AES-256-GCM, with the tunnel ID as authenticated additional data. Credentials are not returned to Flutter after save and are never written to diagnostics. This is an independent Android client of the documented Secure MCP Tunnel wire protocol, not the official Go SDK. The connection remains disabled until the user supplies a tunnel ID/runtime key and enables it in Host → Security & Access → ChatGPT Secure MCP Tunnel. A live ChatGPT connector round-trip still requires real credentials and an end-to-end device test. Tunnel IDs and runtime API keys must be supplied through secure local configuration, never committed. No claim of ChatGPT connectivity is made until an end-to-end authenticated tunnel test passes.

## ChatGPT connector availability

The remote tunnel and ChatGPT connector are separate prerequisites. Check current [ChatGPT custom MCP requirements](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt) before deployment; availability varies by plan and client platform.

## Planned tool groups

- Device: device, battery, memory, and storage telemetry.
- Storage: approved volume discovery and bounded directory listing/search.
- Media: indexed media search, metadata, and index status.
- AI: installed model inventory and runtime status (model inventory is not yet exposed through MCP).
- Diagnostics: service state and redacted diagnostic summaries.
- PAC: playback and output status only where the runtime exposes verified state.

Per-client pairing, scopes, token rotation and revocation are available locally. MCP mutation handlers (file import/export, downloads, model switching, playback control, index configuration) remain disabled until transport authentication, a real per-action approval UI, cancellation semantics, and audit logging are integrated.

## Validation

McpGatewayTest covers protocol negotiation, JSON-RPC envelope/params validation, tool schema validation, read-only annotations, notification behavior, and privacy-safe audit events. McpHttpEndpointTest covers bearer authentication, read-scope enforcement, origin/protocol validation, body-size limits, peer lockout, and notification status behavior. McpTunnelProtocolTest covers opaque command correlation, response-timeout parsing, and response envelope construction; McpTunnelCredentialStoreTest covers tunnel ID and runtime-key validation. McpApprovalCoordinatorTest covers local-approval gating, client/tool/argument binding, canonical argument hashing, expiry, one-use consumption, separate destructive confirmation, and client revocation. McpGatewayApprovalTest covers authenticated-client gating, scope enforcement, sensitive approval dispatch, destructive confirmation requirements, and risk annotations. McpClientIdentityStoreTest covers local pairing approval, non-persistence of raw tokens, persistence, rotation, scope validation, and revocation. Flutter native_mcp_gateway_test covers channel dispatch, request size limits, and malformed responses. McpClientIdentityStoreTest also exercises concurrent pairing through independent store instances sharing the same persistence backend. Android Gradle tests and device-level transport/authentication tests remain required before enabling any external connection.


## Local MCP client management

Host → Settings → Security & Access provides a paired-client manager. Pairing requires a client label, explicit scope selection and a second on-device approval step. Read is the default scope; selecting destructive automatically grants sensitive as well because destructive dispatch requires both. The generated 256-bit bearer token is shown only after pairing or rotation and can be copied at that time. Rotation invalidates the prior token; revocation removes the client record. The list view never returns bearer credentials. This UI manages identity only: it does not create a remote listener or enable Cloudflare/OpenAI tunnel access.
