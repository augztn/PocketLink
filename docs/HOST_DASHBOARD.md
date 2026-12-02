# PocketLink Host dashboard

The Flutter Host screen is implemented by `LocalStorageSetupScreen`. Its navigation is a five-destination, bottom-anchored Host dock. This navigation is scoped to Host; the main PocketLink client navigation and mini-player remain owned by the app shell.

## Navigation

| Destination | Responsibility | Existing implementation reused |
| --- | --- | --- |
| Home | Host identity, service readiness, status refresh, quick actions and diagnostics guidance | Host intro/status cards and quick actions |
| Services | Native storage service lifecycle and device media/file indexing | `HostStorageServiceCard`, `HostMediaScanCard` |
| Network | Optional Cloudflare tunnel configuration and connection lifecycle | `HostCloudflareTunnelCard` and existing native method-channel calls |
| Storage | Android storage permissions, SAF volume selection and removable-volume management | `HostDevicePermissionsCard`, `HostExternalStorageSection` |
| Settings | Host startup preference, server password and backend bridge-token configuration | Existing auto-start switch, `HostServerPasswordCard`, `HostBackendBridgeTokenCard` |

The five pages are backed by the existing `pocketlink/saf` MethodChannel. This navigation change does not introduce new native methods or change the existing method-channel contract.

## Compatibility constraints

- Preserve existing Android storage permissions, SAF grants, removable-volume IDs, media indexing and storage service start/stop behavior.
- Preserve the server password and backend bridge-token flows.
- Keep Cloudflare optional. Do not change the existing Tailscale/private-network behavior or connection defaults.
- Keep the existing Host diagnostics and About navigation.
- Do not create a second global bottom dock. The Host dock is shown only within the Host screen; the main client shell remains responsible for global navigation and mini-player behavior.
- PageView swiping and destination taps select the same five sections. Each page uses a stable PageStorageKey so its scroll position is retained while switching sections.

## Admin profile boundary

The current native Host API exposes server-password configuration but does not expose a supported admin display-name or login-username update contract. Do not implement an admin-name field as a UI-only or non-persistent placeholder, and do not change authentication identity implicitly. A persistent Admin Profile feature requires a native storage contract, an explicit distinction between display name and login username, and tests for persistence and authentication compatibility.

## Local AI integration boundary

Local AI is being migrated to a Host-owned runtime. The Android plugin contains a pinned `llama.cpp` CPU runtime and a Kotlin/JNI boundary for model load, token generation, cancellation and unload. The Host stores shareable GGUF files in `Internal storage/PocketLink/AI Models`. Authenticated `GET /api/ai/models` lists files and validates the GGUF magic header; `POST /api/ai/models/import` imports multipart GGUF files with staging and collision protection; `GET /api/ai/models/download?filename=...` exports the original file; and `POST /api/ai/models/download` queues HTTPS-only downloads into that directory using the existing resumable download manager. The Host model-manager UI, model-load lifecycle, model metadata/memory preflight, OpenAI-compatible chat/SSE routes and Client-to-Host streaming integration remain pending. Keep Local AI controls out of the dashboard until the corresponding UI and lifecycle operations are implemented and tested. GPU acceleration is not enabled.

## Validation

Run from `clients/flutter`:

```sh
flutter analyze
flutter test
```

Run the Android plugin's relevant Gradle unit and instrumentation tests for native Host changes. Widget tests cover navigation, existing storage flows, auto-start persistence calls, security controls and the Cloudflare page. Device testing is still required for Android permissions, SAF providers, background startup and tunnel lifecycle.

Developer credit: **augztn (aka nightx24)**.
