# PocketLink Host dashboard

The Flutter Host screen is implemented by `LocalStorageSetupScreen`. Its navigation is a five-destination, bottom-anchored Host dock. This navigation is scoped to Host; the main PocketLink client navigation and mini-player remain owned by the app shell.

## Navigation

| Destination | Responsibility | Existing implementation reused |
| --- | --- | --- |
| Home | Host identity, service readiness, status refresh, quick actions and diagnostics guidance | Host intro/status cards and quick actions |
| Services | Native storage service lifecycle, device media/file indexing and Local AI GGUF model management | `HostStorageServiceCard`, `HostMediaScanCard`, `HostAiModelManagerCard` |
| Network | Optional Cloudflare tunnel configuration and connection lifecycle | `HostCloudflareTunnelCard` and existing native method-channel calls |
| Storage | Android storage permissions, SAF volume selection and removable-volume management | `HostDevicePermissionsCard`, `HostExternalStorageSection` |
| Settings | Host startup preference, server password and backend bridge-token configuration | Existing auto-start switch, `HostServerPasswordCard`, `HostBackendBridgeTokenCard` |

The five pages are backed by the `pocketlink/saf` MethodChannel. Local AI adds dedicated native model inventory, Android document-picker import and Save As export methods; existing storage, authentication and media method contracts remain unchanged.

## Compatibility constraints

- Preserve existing Android storage permissions, SAF grants, removable-volume IDs, media indexing and storage service start/stop behavior.
- Preserve the server password and backend bridge-token flows.
- Keep Cloudflare optional. Do not change the existing Tailscale/private-network behavior or connection defaults.
- Keep the existing Host diagnostics and About navigation.
- Do not create a second global bottom dock. The Host dock is shown only within the Host screen; the main client shell remains responsible for global navigation and mini-player behavior.
- PageView swiping and destination taps select the same five sections. Each page uses a stable PageStorageKey so its scroll position is retained while switching sections.

## Admin profile boundary

The current native Host API exposes server-password configuration but does not expose a supported admin display-name or login-username update contract. Do not implement an admin-name field as a UI-only or non-persistent placeholder, and do not change authentication identity implicitly. A persistent Admin Profile feature requires a native storage contract, an explicit distinction between display name and login username, and tests for persistence and authentication compatibility.

## Local AI integration

Local AI is Host-owned. The Android plugin contains a pinned `llama.cpp` CPU runtime and a Kotlin/JNI boundary for model loading, GGUF chat-template formatting, token generation, cancellation and unload. Shared GGUF files live in `Internal storage/PocketLink/AI Models`. Authenticated model-management endpoints support inventory, validated import, original-byte export and HTTPS-only Host-side downloads. Imports stage and validate the file, reject duplicate names and never overwrite an existing model.

The Services page provides model inventory, HTTPS URL downloads through the persistent Host download queue, Android document-picker import, Save As export, and load/unload controls. Before loading, the Host parses GGUF architecture and attention metadata, estimates model working-set plus KV-cache and runtime overhead, checks Android's available-memory and low-memory signals, and rejects loads estimated to exceed 75% of currently available memory. This estimate is conservative, not a guarantee against process termination. Current defaults are a 1024-token context and two CPU threads.

The Host exposes authenticated OpenAI-compatible `GET /v1/models` and `POST /v1/chat/completions` endpoints with SSE streaming and non-streaming text responses. Clients authenticate with the existing Host password as a Bearer token or with the existing HTTP Basic credentials. The Local AI Client can therefore use the Host's loaded model without downloading it or running inference on the Client. When Local AI is opened from Explore, the Client automatically reuses the active authenticated `ServerApi` session and discovers the loaded Host model. Third-party providers remain manually configurable. GPU acceleration and physical-device validation remain outstanding.
## Validation

Run from `clients/flutter`:

```sh
flutter analyze
flutter test
```

Run the Android plugin's relevant Gradle unit and instrumentation tests for native Host changes. Widget tests cover navigation, existing storage flows, auto-start persistence calls, security controls and the Cloudflare page. Device testing is still required for Android permissions, SAF providers, background startup and tunnel lifecycle.

Developer credit: **augztn (aka nightx24)**.
