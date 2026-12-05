# PocketLink Host dashboard

The Flutter Host experience is implemented by `LocalStorageSetupScreen`. It uses a persistent, bottom-anchored three-destination Host dock. This navigation is scoped to Host; the main PocketLink Client navigation and mini-player remain owned by the app shell.

## Main navigation

| Destination | Responsibility | Existing implementation |
| --- | --- | --- |
| Overview | Host identity, module readiness, status refresh, quick actions and diagnostics guidance | Host intro/status cards and quick actions |
| Modules | Five-entry, two-column directory. Files & Storage groups Media Library and Storage Manager | Existing setup, File Bridge status, indexing, storage-permission, AI, Cloudflare, MCP and backend-bridge controls |
| Settings | Network/remote-access shortcut, security/authentication shortcut, diagnostics and About | Routes to the owning Modules, Diagnostics and About screens |


## Server Setup

Server Setup is the first card inside Modules, not a separate bottom-navigation destination. It contains six expandable categories:

1. **Storage & Permissions:** storage readiness and a shortcut to Modules → Files & Storage → Storage Manager. Permission controls and ongoing volume management are owned by Storage Manager.
2. **Security & Authentication:** native server password setup/update. The native API supports a password verifier, not a configurable username; no username field is fabricated.
3. **Server Control:** start/stop controls for the aggregate Android Host foreground service. Server startup is not blocked by missing storage access when the bridge token or native server password is configured.
4. **Startup:** persisted device-boot auto-start preference. Background activity exemption remains a separate recommended permission managed by Storage Manager.
5. **Network & Remote Access:** optional shortcut to Modules → Remote Access. Cloudflare configuration remains in one place; existing Tailscale/private-network behavior is unchanged.
6. **MCP & Integrations:** optional shortcut to Modules → MCP Integration for provider-neutral MCP server configuration, external client pairing and access scopes.

The readiness summary is derived from independent native status values: aggregate Host service, native server API, File Bridge, storage access and native server-password configuration. The API and File Bridge are displayed separately; the summary must not report full readiness if either required service is unavailable. Local server operation does not require Cloudflare, Tailscale or MCP. Background activity exemption remains recommended rather than a hard prerequisite. Server startup is not gated by storage permission; storage-dependent file operations remain unavailable until a supported storage source is authorized. Native API and File Bridge lifecycle operations are isolated: a listener startup or runtime failure does not stop its healthy peer. The foreground service retries only failed configured listeners using bounded backoff and monitors NanoHTTPD listener liveness. Partial availability remains visible through the native status error.

Setup reuses the same underlying state and callbacks as the operational module sections. Configuration controls are not duplicated.

## Modules responsibilities

Modules is a compact two-column dashboard with five top-level entries. Files & Storage is one grouped card with two independently selectable destinations. The grid is centered and width-constrained on larger displays, with consistent card geometry. Advanced controls and long inventories are not stacked on the directory page.

- **Server Setup:** guided first-run configuration, readiness, authentication and server control.
- **Files & Storage:** groups two related destinations:
  - **Media Library:** scan and index photos, videos, music and searchable files. Automatic indexing can be enabled or disabled, with a 15–1,440 minute interval, startup scanning and storage-change scanning controls.
  - **Storage Manager:** manage Android internal-storage access, recommended background-activity exemption, discovered removable volumes and manual folder selection.
- **Local AI:** import, download, export, inspect and load/unload GGUF models. Its **AI Model Storage** subsection owns the `PocketLink/AI Models` directory, GGUF inventory, verification count and total model size.
- **Remote Access:** configure and operate the optional Cloudflare tunnel. Tailscale/private-network behavior remains unchanged. Generating a replacement Permanent Connect secret stops an active tunnel; the Host refreshes its status and prompts the user to update the Worker `TUNNEL_SECRET` before restarting.
- **MCP Integration:** provider-neutral MCP server enablement, client pairing, scopes, token rotation/revocation and the backend bridge credential. MCP is not presented as a ChatGPT-only integration.

AI inventory/runtime and MCP client/server state are refreshed when their detail views are opened rather than being loaded during initial Host screen startup. Cloudflare status remains available from the Host status refresh and can be refreshed from its own detail view.


## Storage responsibilities

Storage responsibilities are separated by ownership:
- **Files & Storage → Storage Manager:** Android all-files access, recommended background-activity exemption, discovered removable volumes, access mode, selected-volume status and manual folder selection.
- **Local AI → AI Model Storage:** the `PocketLink/AI Models` directory, actual GGUF inventory count, verification count and summed file size from the native model store. The folder path can be copied; model download/import/export/load actions remain in the Local AI model manager.

Server Setup surfaces storage readiness and a shortcut to Storage Manager for first-run convenience; Storage Manager remains the operational destination for ongoing permission and volume management. Native volume-change notifications are separate from the explicit storage-picker completion event, so unrelated drive changes cannot clear an in-flight Host action. The full `StorageBrowserScreen` is a connected-server browser, not a local Host file manager. Host-local arbitrary file browsing, file rename/delete operations and a total-device storage capacity meter are not implemented by this screen and must not be presented as available. Storage Manager does not invent capacity values.

## Settings responsibilities

The Settings destination contains four clearly separated categories. Module-specific options stay inside their owning module; Settings contains only Host-wide shortcuts:
- Automatic Host startup on device boot is configured in Modules → Server Setup → Startup. Settings does not duplicate the switch.
- **Network & Remote Access:** a shortcut to Modules → Remote Access. Tunnel controls remain owned by that module.
- **Security & Access:** a shortcut to Modules → Server Setup → Security & Authentication. The native server-password editor remains in one place; Settings does not create a second password form or unsupported session controls.
- **Diagnostics & Logs:** opens the existing diagnostics screen for native logs and diagnostic reports.
- **About PocketLink Host:** opens the existing About and license information.

## Navigation and behavior constraints

- Three bottom destinations, in this order: Overview, Modules, Settings.
- Server Setup is the first card in the two-column Modules dashboard, not a separate navigation destination.
- Modules uses five top-level entries, with Files & Storage grouping Media Library and Storage Manager.
- Files & Storage is a grouped module destination; Media Library and Storage Manager retain separate detail views. File Bridge availability is shown in Server Setup, not as a standalone module.
- The dock remains visible on the three root sections, except while the keyboard is open.
- PageView swiping and destination taps select the same three sections. Each root page uses a stable PageStorageKey so its scroll position is retained while switching sections.
- The Modules dock destination returns to the module directory when a detail view is open. The directory and each module detail view use separate scroll-storage keys so returning to the directory does not inherit a deep detail-page scroll offset.
- Module detail headers identify the active module. The Host app-bar Back action calls the embedded Host exit callback when supplied; when Host is opened as a standalone route, it pops that route instead of presenting a no-op control.
- Overview quick actions route to Modules → Files & Storage → Storage Manager and Modules → Server Setup.
- Preserve existing Android storage permissions, SAF grants, removable-volume IDs, media indexing and Server Setup start/stop behavior. Starting the Host service must not be blocked solely because storage access has not yet been granted.
- An approved removable volume satisfies Host storage readiness even when Android all-files access for internal storage is unavailable.
- Preserve the server password and backend bridge-token flows.
- Keep Cloudflare optional. Do not change existing Tailscale/private-network behavior or connection defaults.
- Keep existing Host diagnostics and About navigation.
- Do not create a second global bottom dock. The Host dock is shown only within the Host screen; the main Client shell remains responsible for global navigation and mini-player behavior.


## Admin profile boundary

The current native Host API exposes server-password configuration but does not expose a supported admin display-name or login-username update contract. Do not implement an admin-name field as a UI-only or non-persistent placeholder, and do not change authentication identity implicitly. A persistent Admin Profile feature requires a native storage contract, an explicit distinction between display name and login username, and tests for persistence and authentication compatibility.

## Local AI integration

Local AI is Host-owned. The Android plugin contains a pinned `llama.cpp` CPU runtime and a Kotlin/JNI boundary for model loading, GGUF chat-template formatting, token generation, cancellation and unload. Shared GGUF files live in `Internal storage/PocketLink/AI Models`. Authenticated model-management endpoints support inventory, validated import, original-byte export and HTTPS-only Host-side downloads. Imports stage and validate the file, reject duplicate names and never overwrite an existing model.

The Modules page provides model inventory, HTTPS URL downloads through the persistent Host download queue, Android document-picker import, Save As export, load/unload controls and persisted runtime settings. Runtime settings expose supported context lengths (512, 1,024, 2,048, 4,096 and 8,192 tokens) and a CPU thread count bounded by the device's available processors. Settings are persisted in native preferences and applied on the next model load. Before loading, the Host parses GGUF architecture and attention metadata, estimates model working-set plus KV-cache and runtime overhead, checks Android's available-memory and low-memory signals, and rejects loads estimated to exceed 75% of currently available memory. This estimate is conservative, not a guarantee against process termination.

The Host exposes authenticated OpenAI-compatible `GET /v1/models` and `POST /v1/chat/completions` endpoints with SSE streaming and non-streaming text responses. Clients authenticate with the existing Host password as a Bearer token or with the existing HTTP Basic credentials. The Local AI Client can therefore use the Host's loaded model without downloading it or running inference on the Client. Third-party providers remain manually configurable. GPU acceleration and physical-device validation remain outstanding.

## Validation

Run from `clients/flutter`:

```sh
flutter analyze
flutter test
```

Run the Android plugin's relevant Gradle unit and instrumentation tests for native Host changes. Widget tests cover the three-destination Host navigation, the five-entry Modules directory and its Files & Storage grouping, six Server Setup categories, module detail navigation, Local AI model actions and AI Model Storage ownership, storage permissions, auto-start persistence, media indexing controls and removable-volume readiness. Device testing is still required for Android permissions, SAF providers, background startup, indexing behavior and tunnel lifecycle.

Developer credit: **augztn (aka nightx24)**.
