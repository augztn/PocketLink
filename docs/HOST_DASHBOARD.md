# PocketLink Host dashboard

The Flutter Host experience is implemented by `LocalStorageSetupScreen`. It uses a persistent, bottom-anchored four-destination Host dock. This navigation is scoped to Host; the main PocketLink Client navigation and mini-player remain owned by the app shell.

## Main navigation

| Destination | Responsibility | Existing implementation |
| --- | --- | --- |
| Overview | Host identity, service readiness, status refresh, quick actions and diagnostics guidance | Host intro/status cards and quick actions |
| Setup | Guided first-run readiness: server lifecycle, Android permissions, native server password, storage access and optional remote-access entry point | Existing functional setup controls composed into one guided page |
| Services | Six-card, two-column service directory with dedicated detail views for File Server, Media Library, Local AI, Storage, Remote Access and MCP Integration | Existing service, indexing, AI, storage, Cloudflare, MCP and backend-bridge controls |
| Settings | General startup behavior, remote-access shortcut, diagnostics and About | Existing auto-start switch, remote-access shortcut, diagnostics and About routes |


## Guided Setup

Setup is a compact readiness summary followed by five expandable steps. Only the chosen step expands, reducing the amount of scrolling on a phone. Setup composes existing functional controls; it does not introduce placeholder setup toggles or a second configuration backend.

The order is:
1. **Server:** existing file-service start/stop controls and readiness gating.
2. **Permissions:** Android all-files access and the recommended background-activity exemption. Permission state is refreshed from Android; opening Settings is not treated as a grant.
3. **User & Security:** native server password setup/update. The native API currently supports a password verifier, not a configurable username; do not invent a username field.
4. **Storage Access:** current readiness summary and a shortcut to Services → Storage for location selection, model-folder details and removable-volume/SAF management.
5. **Remote Access (optional):** shortcut to Services → Remote Access. Cloudflare's existing configuration UI remains in one place. Existing Tailscale/private-network behavior is unchanged and is not represented as a new in-app configuration flow.
   
Local server operation does not require Cloudflare or Tailscale. Background activity exemption is recommended rather than a hard prerequisite. Server start remains gated by actual storage access/selected-volume availability and the existing native implementation.

The Setup page reuses the same underlying state and callbacks as the operational sections. Password, permission and Cloudflare configuration controls are not duplicated across destinations.

## Services responsibilities

Services is a compact two-column dashboard with six cards. Selecting a card opens its own management view; advanced controls and long inventories are not stacked on the directory page.

- **File Server:** start/stop the existing native storage service and view its readiness.
- **Media Library:** scan and index photos, videos, music and searchable files.
- **Local AI:** import, download, export, inspect and load/unload GGUF models.
- **Storage:** internal shared-storage access, PocketLink model-folder location and removable-volume discovery/SAF permissions.
- **Remote Access:** configure and operate the optional Cloudflare tunnel. Tailscale/private-network behavior remains unchanged.
- **MCP Integration:** provider-neutral MCP server enablement, client pairing, scopes, token rotation/revocation and the backend bridge credential. MCP is not presented as a ChatGPT-only integration.

AI inventory/runtime and MCP client/server state are refreshed when their detail views are opened rather than being loaded during initial Host screen startup. Cloudflare status remains available from the Host status refresh and can be refreshed from its own detail view.


## Storage responsibilities

Storage is the single destination for physical and logical storage management:
- **Internal storage:** current Android all-files access state and the shared-storage PocketLink model folder.
- **PocketLink / AI Models:** actual GGUF inventory count, GGUF verification count and summed file size from the native model store. The folder path can be copied; model download/import/export/load actions remain in Services → Local AI.
- **External Drives:** discovered removable volumes, access mode, selected-volume status and manual folder selection.

The Setup destination surfaces the storage readiness step and removable-drive approval controls for first-run convenience; Storage remains the operational destination for ongoing volume management. The full `StorageBrowserScreen` is a connected-server browser, not a local Host file manager. Host-local arbitrary file browsing, file rename/delete operations and a total-device storage capacity meter are not implemented by this screen and must not be presented as available. The Storage overview does not invent capacity values.

## Settings responsibilities

The Settings destination contains:
- **General:** automatic Host startup on device boot.
- **Network & Remote Access:** a shortcut to Services → Remote Access.
- **Diagnostics & Logs:** opens the existing diagnostics screen.
- **About PocketLink Host:** opens the existing About and license information.

Security, M## Navigation and behavior constraints

- Four bottom destinations, in this order: Overview, Setup, Services, Settings.
- Services uses a two-column grid with six service cards and separate detail views.
- Storage is a service destination, not a separate top-level navigation item.
- The dock remains visible on the four root sections, except while the keyboard is open.
- PageView swiping and destination taps select the same four sections. Each page uses a stable PageStorageKey so its scroll position is retained while switching sections.
- Overview quick actions route to Services → Storage and Settings.
- Preserve existing Android storage permissions, SAF grants, removable-volume IDs, media indexing and storage service start/stop behavior.
- An approved removable volume satisfies Host storage readiness even when Android all-files access for internal storage is unavailable.
- Preserve the server password and backend bridge-token flows.
- Keep Cloudflare optional. Do not change existing Tailscale/private-network behavior or connection defaults.
- Keep existing Host diagnostics and About navigation.
- Do not create a second global bottom dock. The Host dock is shown only within the Host screen; the main Client shell remains responsible for global navigation and mini-player behavior.


## Admin profile boundary

The current native Host API exposes server-password configuration but does not expose a supported admin display-name or login-username update contract. Do not implement an admin-name field as a UI-only or non-persistent placeholder, and do not change authentication identity implicitly. A persistent Admin Profile feature requires a native storage contract, an explicit distinction between display name and login username, and tests for persistence and authentication compatibility.

## Local AI integration

Local AI is Host-owned. The Android plugin contains a pinned `llama.cpp` CPU runtime and a Kotlin/JNI boundary for model loading, GGUF chat-template formatting, token generation, cancellation and unload. Shared GGUF files live in `Internal storage/PocketLink/AI Models`. Authenticated model-management endpoints support inventory, validated import, original-byte export and HTTPS-only Host-side downloads. Imports stage and validate the file, reject duplicate names and never overwrite an existing model.

The Services page provides model inventory, HTTPS URL downloads through the persistent Host download queue, Android document-picker import, Save As export, and load/unload controls. Before loading, the Host parses GGUF architecture and attention metadata, estimates model working-set plus KV-cache and runtime overhead, checks Android's available-memory and low-memory signals, and rejects loads estimated to exceed 75% of currently available memory. This estimate is conservative, not a guarantee against process termination. Current defaults are a 1024-token context and two CPU threads.

The Host exposes authenticated OpenAI-compatible `GET /v1/models` and `POST /v1/chat/completions` endpoints with SSE streaming and non-streaming text responses. Clients authenticate with the existing Host password as a Bearer token or with the existing HTTP Basic credentials. The Local AI Client can therefore use the Host's loaded model without downloading it or running inference on the Client. Third-party providers remain manually configurable. GPU acceleration and physical-device validation remain outstanding.

## Validation

Run from `clients/flutter`:

```sh
flutter analyze
flutter test
```

Run the Android plugin's relevant Gradle unit and instrumentation tests for native Host changes. Widget tests cover the four-destination Host navigation, the six-card Services directory, service detail navigation, Local AI model actions, storage access, auto-start persistence and removable-volume readiness. Device testing is still required for Android permissions, SAF providers, background startup and tunnel lifecycle. Device testing is still required for Android permissions, SAF providers, background startup and tunnel lifecycle.

Developer credit: **augztn (aka nightx24)**.
