# PocketLink Web UI Guide

**Project author and developer:** augztn (aka nightx24)  
**Source:** `clients/flutter/packages/pocketlink_saf/android/src/main/kotlin/io/github/augztn/pocketlink/ssdbridge/NativeWebUi.kt`

This guide describes the browser interface that is served directly by PocketLink's native Android host. It is written for end users, maintainers, contributors, and AI coding assistants that need an accurate description of the implementation.

## 1. What the Web UI is

PocketLink's Web UI is a same-origin browser client embedded in the native Android server. The host serves the HTML from `GET /` and `GET /login`. The browser then calls the same native HTTP API used by the Flutter client.

It is not a separate backend, and it does not require a separate Node.js, Python, or web-server process.

The authenticated `.shell` uses CSS Grid, so it explicitly defines `.shell[hidden]{display:none}`. This is required because the normal `.shell{display:grid}` author rule otherwise overrides the browser's default hidden styling. On logout, the login form is shown and the authenticated shell is fully removed from layout rather than remaining visible behind it.\n\nBrowser logout revokes the current browser-session cookie and returns that browser to the sign-in page. It does not stop the Android Host service or either listener, so other connected clients remain online; stopping the Host is a separate action in the Android app. The browser logout control has one handler and performs local session/UI cleanup after attempting server-side revocation.\n\nThe intended workflow is:

1. Start the PocketLink host on the Android device.
2. Connect from a trusted device using the host's Tailscale address, or use the configured Cloudflare Edge Bridge URL.
3. Open the host URL in a modern browser.
4. Sign in with the PocketLink native server username and password.
5. Use Explore to open files, indexed media, Discover, Local AI, search, host-side URL downloads, and read-only Host status.

## 2. Feature map

The Explore → WebDAV Hosting view reads and updates the authenticated Host WebDAV settings endpoint. It can enable or disable the listener and independently configure read and write access. The Explore → Application Deployment view manages Android static-site applications, including ZIP uploads, public GitHub deployments, deployment history and application deletion. Dynamic runtimes and Linux-only workload management remain in the separate Linux Hosting Agent panel; the Android Web UI does not advertise those runtimes as executable. Linux-only Explore entries now open an Agent connection view: an authenticated Host API verifies the Agent bearer token against its capability endpoint, stores it encrypted with Android Keystore, and exposes only read-only capability and application inventory through a fixed same-origin proxy. The browser never stores or receives the Agent token. The browser proxy now also exposes a narrow workload-management set: create and delete website workloads (deletion requires browser confirmation), deploy GitHub repositories to static or dynamic runtimes, per-app status and logs, deployment/build history with confirmed rollback to a selected retained release, resource-limit and metrics reads, configurable per-app resource limits (memory, CPU and process ceilings), HTTP health-check paths/timeouts with reset-to-default actions, opt-in continuous HTTP health recovery for dynamic websites (disabled by default, configurable failure threshold/check interval/cooldown, never starts manually stopped workloads, capped at three recovery attempts per hour), metrics and alert inspection, start/stop/restart, automatic Podman restart of exited workloads unless manually stopped, and custom-domain add/remove with automatic HTTPS when the Agent's Caddy integration is enabled. Each app identifier is validated and each upstream path/method is allowlisted; ZIP deployment uploads and arbitrary terminal access remain unavailable; SFTP account SSH-key management, application secrets, application backup/restore, GitHub webhook configuration (including one-time signing-secret display, webhook URL, delivery history and removal), recurring Linux workload start/stop/restart schedules (5 minutes to 30 days, with enable/disable/delete and last-run status), and encrypted application environment secrets (write-only values, name listing, update and deletion) are available through their documented authenticated Host proxy routes. Static websites cannot use process schedules. The Database Manager Explore view lists dynamic Linux-hosted apps and manages per-app SQLite files through authenticated `GET/POST/DELETE /api/apps/{id}/databases` Host proxy routes. Each database also has a read-only query console using `POST /api/apps/{id}/databases/{name}/query`; it accepts SELECT/WITH statements only and caps execution at 2 seconds, 100 rows and 256 KiB of results. SQLite opens the file read-only and denies mutation/schema operations. The Schema action uses authenticated `GET /api/apps/{id}/databases/{name}/schema` to inspect user tables and column definitions (maximum 100 tables and 200 columns per table); it permits only narrowly scoped `PRAGMA table_info` calls for discovered table names. Deletion still requires the workload to be stopped; PocketLink's internal registry is never exposed. The SSH/SFTP Explore view can enable or disable the Linux SFTP service, create and delete isolated accounts, enable or disable accounts, switch each account between read-only and writable access, and manage each account's SSH public keys through the authenticated Host proxy. Adding a public key disables password authentication for that account, as reported by the Agent. Private keys remain on the client device and are never uploaded. The Linux Hosting Agent manager remains the full management interface.


| Browser view | What it does | Native API used |
| --- | --- | --- |
| Overview | Shows device, internal-storage, battery, index and removable-volume summaries; links to common views | `GET /api/system/telemetry`, `GET /api/storage/volumes`, `GET /api/index/status` |
| Explore | Responsive library/tool grid for Photos, Music, Discover, Videos, Documents, Files, Search, Local AI and Downloads; includes hosting management for WebDAV and Android static-site deployment plus platform-aware capability entries for Linux-only services | Existing media, index, download, telemetry, AI, Discover, `/api/network-sharing/webdav`, `/api/hosting/*`, `/api/hosting-agent/connection` and allowlisted `/api/hosting-agent/proxy/*` Agent routes for inventory, lifecycle, logs, history, metrics, resource-limit reads/updates/resets, HTTP health-check configuration, metrics/history and alerts, custom-domain management, GitHub webhooks and recurring workload schedules |
| Web settings | Stores browser-local theme, Discover region, music volume, autoplay-next and default video speed preferences; clears browser-local media favourites | Browser `localStorage`; no Host configuration API |
| Files | Lists internal and available SAF volumes; folder navigation, breadcrumbs, local folder filtering, sequential uploads with byte progress, download, preview, create folder, rename and delete | `/api/files/*`, `/api/storage/*`, `GET /api/storage/volumes` |
| Photos | Browses indexed photo items in 40-item pages, supports browser-local favourites, and loads the first 12 supported image previews directly from the host | `GET /api/index/media?category=photo`, file stream routes |
| Music | Browses indexed audio items in 40-item pages, supports browser-local favourites and Play all, and uses a persistent queue, mini-player and dedicated Now Playing screen with seek, radio and available Discover lyrics | `GET /api/index/media?category=music`, file stream routes |
| Discover | Loads YouTube Music recommendations, paginated home shelves, search, moods/genres and radio; resolves tracks through native NewPipe/alternate player resolvers and streams through an authenticated same-origin byte-range proxy | `/api/discover/*`, including the authenticated `/api/discover/stream` proxy |
| Videos | Browses indexed video items in 40-item pages, supports browser-local favourites, and opens a dedicated browser video player with seeking and playback-speed selection | `GET /api/index/media?category=video`, file stream routes |
| Documents | Searches indexed files in 100-item pages; opens PDF and text-based files in an embedded browser viewer where supported, with a download fallback | `GET /api/index/files`, file stream/download routes |
| Search | Searches indexed files and folders in 100-item pages across indexed storage | `GET /api/index/files?q=...` |
| URL downloads | Adds a URL for the host to fetch and manages queued, active, paused, completed, failed and cancelled jobs | `/api/downloads` |
| Transfers | Tracks sequential browser uploads with live byte progress and cancellation, plus host-side URL download jobs; browser upload history is session-local | `POST /api/files/upload`, `POST /api/storage/upload`, `GET /api/downloads` and download-job actions |
| Local AI | Chats with the loaded Host model and remotely manages Host GGUF inventory, HTTPS downloads, browser uploads/imports, load/unload, runtime settings and model export; prompts and model files remain on the Host | `/v1/models`, `/v1/chat/completions`, `/api/ai/models`, `/api/ai/models/import`, `/api/ai/models/download`, `/api/ai/runtime/*`, `/api/downloads` |
| Host status | Displays device telemetry, storage volumes and index status; requests a media/file index scan | `/api/system/telemetry`, `/api/storage/volumes`, `/api/index/status`, `POST /api/index/scan` |

Host Status refresh and scan responses replace the existing view content before rendering the latest telemetry. A scan must never append another copy of the dashboard.

The Files view retains the native storage contract: internal paths are relative to Android shared storage; external paths use the exact volume IDs returned by `/api/storage/volumes`. A volume can be unavailable or read-only. The browser disables write actions when the selected external volume is not writable.

### Hosting catalogue

Explore includes individual hosting capability entries so the browser user can inspect the available hosting surface without mistaking an informational entry for a live control. WebDAV and static-site deployment are available on Android Host within their documented limits. Dynamic runtimes, build pipelines, custom domains and HTTPS, isolated SSH/SFTP, automation, workload monitoring/recovery and application-level backup workflows require the Linux Hosting Agent. The Linux Explore → Database Manager creates, lists and deletes isolated per-app SQLite database files in persistent `/data/databases/` storage for deployed dynamic workloads; deletion is blocked while the workload is running. SQLite management does not expose PocketLink's internal hosting registry. Managed PostgreSQL/MySQL hosting is not currently provided. The catalogue does not create new backend capabilities or expose unsupported API operations.

### Navigation and visual system

The sidebar keeps every browser destination available and groups them by task:

- **Workspace:** Overview and Explore.
- **Libraries:** Files, Photos, Music, Videos and Documents.
- **Tools:** Discover, Search, Local AI, Transfers, URL downloads, Host status and Web settings.

The mobile hamburger opens the same navigation in a slide-in drawer with a backdrop. Selecting a destination closes the drawer and moves keyboard focus to the page heading. Page changes replay a restrained fade-and-rise transition; dashboard, Explore and media cards enter with a short stagger. Preview dialogs, Now Playing and the persistent player use brief state transitions. All added motion is disabled by `prefers-reduced-motion`. Escape closes the drawer and restores focus to the menu button; Tab and Shift+Tab remain within the open drawer. The navigation remains scrollable on smaller screens so the complete destination list is reachable. No existing browser view or operation is removed by this organization.

Discover artwork uses lazy image decoding, a restrained shimmer while thumbnails load, and a branded fallback when a thumbnail is missing or fails. This keeps recommendation and search cards visually complete without inventing artwork or changing the Discover API. Photo library thumbnails and expanded previews also replace failed image requests with a labeled placeholder, so unavailable or unreadable files do not leave empty media cards. Media library loading, pagination, empty-result and failure updates are exposed through a polite live status region for screen-reader users.

The browser visual system uses shared dark/light theme tokens for surfaces, borders, accent colors, glass translucency, blur, shadows, radii and motion timing. The dark palette uses a black base, charcoal surfaces and PocketLink blue accent. Shared glass treatment is applied to the sidebar, sticky top bar and floating player/dialog surfaces rather than creating separate one-off styles. Motion respects `prefers-reduced-motion`; theme preferences remain browser-local.


### Features intentionally not represented as available

The browser is not yet a complete replacement for every Flutter screen. In particular:

- Host service start/stop, password changes, boot-start settings, Android permissions and SAF tree grants remain Android-host controls. The Remote management browser view exposes authenticated WebDAV, DLNA and transcoding controls, Cloudflare tunnel configuration/start/stop, MCP enablement/client revocation/pending-approval rejection, and bounded diagnostics viewing/clearing. New MCP pairing and sensitive approvals remain Host-local.
- The browser Transfer Manager tracks uploads initiated in the current browser tab and host-side URL download jobs. It does not expose the Flutter app's separate local-device transfer history or downloads initiated outside this browser session.
- Browser media favourites are stored in that browser's local storage, separately for the current host and media category. They do not synchronize with Flutter favourites or another browser/device.
- Imported playlists are stored by the Flutter client as `PocketLink/Discover/Playlists/playlists.json`; the browser does not yet expose playlist management or imported playlist playback.
- Photo people/location groupings are not yet available in the browser.
- Browser previews now use direct same-origin file URLs instead of fetching complete media files into JavaScript Blob objects. Audio, video and image elements can request the original file progressively; audio/video seeking uses the host's HTTP byte-range support when the browser requests ranges. PDF and text documents open in an embedded browser viewer where the browser supports that MIME type.
- Browser-native playback is codec- and browser-dependent. Discover audio streams are temporary and are resolved by the native bridge before the browser starts playback; the browser must support the returned codec/container. Matroska/MKV, uncommon audio codecs, Office formats and some mobile PDF viewers may not render inline; those files retain the Download fallback. This implementation does not transcode, recompress or impose artificial file-size caps. The browser player does not expose the native PAC Engine, bit-perfect output verification, USB DAC routing or Audio Lab controls; those remain Flutter-native features.
- Local AI chat is available when a GGUF model is loaded by the Host. The browser Local AI view also exposes remote Host model management: list and verify GGUF files, queue HTTPS downloads, upload/import a GGUF from the browser device, configure context size and CPU threads, load/unload the Host runtime, monitor GGUF download jobs, and export a stored model to the browser's download location. The browser does not run inference locally or store the Host's model files on the browser device. Model deletion is not exposed because the current Host API has no delete operation. The Flutter Client already exposes the Host model manager from its Local AI screen when connected to a PocketLink Host. Both clients use the same Host inventory and runtime. General photo/video/PDF/ZIP attachment analysis and AI-generated file editing are not yet implemented.
- SAF providers that cannot report a stable file length or seek to a requested byte range may not support reliable seeking. The native SAF response path retains its existing streaming fallback; byte-range seeking depends on the provider exposing a seekable descriptor.
- The embedded PDF viewer uses the browser's built-in PDF renderer and controls. Page navigation and zoom availability therefore vary by browser; PocketLink does not bundle a separate PDF rendering engine.
- Search is backed by the host index. It is not an unrestricted filesystem search and may not show results until an index scan has completed. The browser exposes Load more pagination: media requests 40 items per page; file search and document search request 100 items per page. The API supports offsets and the browser stops when a page contains fewer than the requested page size.
- The browser does not provide arbitrary shell access, copy/move operations, or offline cache management.

Do not add a visual control for any of these until a real, supported API and behavior exist.

## 3. Architecture and request flow

```text
Browser
  |
  | same-origin HTML + authenticated HTTP requests
  v
NativeApiServer (NanoHTTPD, Android)
  |
  +-- NetworkAccessPolicy
  |     +-- cleartext loopback / Tailscale peer policy
  |
  +-- NativeApiAuthentication
  |     +-- HTTP Basic envelope
  |     +-- salted PBKDF2 password verifier
  |
  +-- NativeBrowserSessions
        +-- random, expiring, revocable HttpOnly media-session cookie
  |
  +-- NativeFileStorageApiRoutes
  |     +-- internal shared storage operations
  |     +-- SAF removable-volume operations
  |     +-- original media/file responses
  |
  +-- MediaIndexApiRoutes
  |     +-- persistent SQLite-backed file/media index
  |
  +-- ServerDownloadApiRoutes
  |     +-- persistent host-side URL download queue
  |
  +-- SystemTelemetryReader
  |
  +-- DiscoverBridge
  |     +-- bounded NewPipe / alternate player extraction
  |     +-- authenticated /api/discover/* routes
  |
  +-- HostAiRuntimeManager
  |     +-- /v1/models and streaming /v1/chat/completions
  |
  +-- NativeCapabilities
  |     +-- authenticated capability manifest at GET /api/capabilities
  |
  +-- NativeDiagnostics
        +-- allow-listed browser navigation events
```

Important source files:

| File | Responsibility |
| --- | --- |
| `NativeWebUi.kt` | Embedded HTML, CSS, browser navigation, API calls and browser-side state |
| `NativeApiServer.kt` | HTTP listener, peer policy, authentication and top-level route dispatch |
| `NativeCapabilities.kt` | Authenticated, additive discovery manifest for implemented API capabilities |
| `NativeApiAuthentication.kt` | HTTP Basic header parsing and password-verifier delegation |
| `NativeBrowserSessions.kt` | Opaque, expiring browser session cookies for native media elements |
| `NativeApiRequestBodyParser.kt` | Bounded JSON and multipart request parsing |
| `NativeFileStorageApiRoutes.kt` | Internal and external storage route dispatch |
| `InternalStorageOperations.kt` | Internal shared-storage listing and mutations |
| `ExternalStorageOperations.kt` | SAF-backed removable storage operations |
| `NativeFileResponseOperations.kt` | Original file responses and HTTP byte-range handling |
| `MediaIndexApiRoutes.kt` | Media/file index status, search and scan routes |
| `MediaIndex.kt` | Persistent index, scanning and index status |
| `ServerDownloadApiRoutes.kt` | Host-side URL-download HTTP routes |
| `ServerDownloadManager.kt` | Persistent URL-download queue and transfer lifecycle |
| `SystemTelemetryReader.kt` | Device, CPU, memory, storage and battery snapshots |
| `NativeDiagnostics.kt` | Bounded, redacted native diagnostic journal |

### Authentication lifecycle

1. The sign-in form accepts the username and password.
   - The password field includes an accessible eye toggle. It reveals the password only in the current page, updates its accessible label/state, and returns to masked mode when sign-in succeeds or the login screen is restored.
2. The browser builds an HTTP Basic authorization value in page memory.
3. It validates the credentials using `GET /api/auth/check`.
4. Subsequent API calls attach the authorization header.
5. On HTTP 401, the browser clears the in-memory credential and returns to sign-in.
6. On page startup, the browser performs a same-origin `GET /api/auth/check` with cookies enabled. A valid HttpOnly browser-session cookie restores the authenticated app view without asking for the password again.
7. Sign-out calls `POST /api/auth/logout`, revokes the browser session and clears the credential and media object URLs.
8. The browser does not save the password or expose the session token to JavaScript-readable storage. Browser sessions are held by the running Host process and expire after 12 hours; a Host process restart or expired/revoked session requires sign-in again.

The login page itself is reachable without Basic authentication so users can reach the form. The API and storage routes remain authenticated. The native listener's peer policy still applies to the browser page and all other requests.

## 4. Security model

- Keep the browser and API same-origin. Do not add permissive CORS headers.
- Do not expose native port 8000 directly to the public internet.
- Use Tailscale for private access, or the documented Cloudflare Edge Bridge for its intended HTTPS browser access.
- The native cleartext listener only accepts loopback and Tailscale peer ranges. This policy is enforced by `NetworkAccessPolicy`.
- Preserve the native server password verifier and HTTP Basic authentication on all API routes.
- Never persist browser credentials or Basic authorization headers in local storage, URLs, diagnostic events, or filenames. The opaque browser-session cookie is intentionally HttpOnly, SameSite=Strict, scoped to `/`, short-lived (12 hours), revocable, and not readable by page JavaScript.
- Keep the Content Security Policy, `X-Content-Type-Options`, `Referrer-Policy`, `X-Frame-Options`, and `Cache-Control: no-store` response headers.
- Render names, paths, job errors and other server-provided strings using `textContent` or safe DOM properties. Do not interpolate untrusted file names into `innerHTML`.
- Keep browser diagnostics event names allow-listed. The browser must not send passwords, tokens, URLs, search terms, file names, or private paths as diagnostic fields.

The optional Cloudflare relay has a 4 MiB request-body limit documented in [the Cloudflare Edge Bridge guide](CLOUDFLARE_EDGE_BRIDGE.md). That relay limit is independent of the native local/Tailscale storage API.

## 5. Diagnostics

The browser sends only allow-listed navigation event names to authenticated `POST /api/diagnostics/browser`. The server records the event under component `web_ui`, category `browser`. Current event names are:

- `view_home`
- `view_explore`
- `view_discover`
- `view_ai`
- `view_transfers`
- `view_settings`
- `view_files`
- `view_photos`
- `view_music`
- `view_videos`
- `view_documents`
- `view_search`
- `view_downloads`
- `view_host`
- `files_refreshed`
- `file_upload_started`
- `file_upload_completed`
- `file_upload_failed`
- `media_play_requested`
- `search_submitted`
- `url_download_added`
- `url_download_action`
- `index_scan_requested`
- `file_mutation_completed`
- `file_mutation_failed`
- `folder_created`
- `index_page_requested`
- `index_page_failed`
- `media_favorite_toggled`
- `favorites_filter_toggled`

The endpoint rejects arbitrary event names and does not accept a client-supplied message or arbitrary fields. The native API also records a bounded operational event when `GET /api/capabilities` serves the capability manifest; the event contains only the schema version and capability count. Diagnostics must never contain user passwords, Basic authorization headers, Cloudflare secrets, tunnel URLs, file names, search queries, or private file paths.

When adding browser features, add only operational event names that help diagnose that feature. Update the allow-list, integration tests, this document, and the API contract together.

## 6. Build and test

The Web UI is packaged inside the Android native plugin; there is no separate web build step.

From the Flutter package:

```sh
cd clients/flutter
flutter pub get
flutter analyze
flutter test
```

Run the Android plugin unit and instrumentation tests using the repository's Gradle workflow. The browser-serving and API authentication integration coverage is in:

```text
clients/flutter/packages/pocketlink_saf/android/src/androidTest/kotlin/io/github/augztn/pocketlink/ssdbridge/NativeApiServerIntegrationTest.kt
```

The integration test should verify at least:

- `GET /` returns the PocketLink sign-in page without credentials.
- All expected navigation views are present in the served browser HTML.
- `/api/auth/check` rejects missing/wrong credentials, accepts the configured password and issues a browser session cookie on Basic-authenticated login.
- Browser-session cookies authenticate native media requests without exposing credentials in URLs; a valid cookie restores the app after page reload/reopen, and logout revokes the session.
- Full and ranged file streams remain available to cookie-authenticated browser media elements.
- Browser diagnostics accept allow-listed events and reject arbitrary events.
- Storage, index and telemetry APIs reject unauthenticated requests.
- Authenticated API behavior remains intact.

After changing the embedded HTML or JavaScript, parse/check the script and manually test the page in a desktop browser and a mobile browser. Automated Kotlin tests verify the served shell and API contracts; they do not prove visual quality or browser playback on every device.

## 7. Extending the Web UI safely

Use this order for a new browser feature:

1. Confirm that the native API already exposes the required operation. Keep `GET /api/capabilities` synchronized when adding or changing an implemented capability. Read [the API contract](API_CONTRACT.md) and the route implementation.
2. Reuse the existing endpoint and authentication helper. Do not create a parallel server or bypass the password verifier.
3. Add a navigation view only when the feature is functional end-to-end.
4. Build DOM nodes with `createElement`, `textContent`, and safe properties. Treat file names, paths, metadata and server errors as untrusted data.
5. Handle loading, empty, unavailable, read-only, permission-denied, expired-session and network-error states.
6. Avoid unbounded concurrent media fetches and avoid loading large media files into memory without making that limitation explicit.
7. Add a privacy-safe allow-listed diagnostic event if it materially improves troubleshooting.
8. Update `NativeApiServerIntegrationTest.kt` or a focused test for the behavior.
9. Update this guide, `docs/API_CONTRACT.md`, and the README when feature scope or behavior changes.
10. Run Flutter analysis/tests and the relevant Android Gradle tests; record what was and was not verified.

## 8. AI coding assistant hand-off

For an AI assistant working on the Web UI, provide:

- This guide: `docs/WEB_UI.md`
- API contract: `docs/API_CONTRACT.md`
- Browser source: `NativeWebUi.kt`
- Server dispatcher: `NativeApiServer.kt`
- Route implementation relevant to the requested feature
- Integration test: `NativeApiServerIntegrationTest.kt`

Suggested task prompt:

> You are modifying PocketLink, an Android-first self-hosted storage and media application. Read the supplied Web UI guide and API contract before editing. The browser client is embedded in NativeWebUi.kt and served by NativeApiServer.kt. Reuse the existing authenticated native APIs. Do not add fake controls, a parallel backend, permissive CORS, URL-embedded credentials, or diagnostic payloads containing secrets, search terms, filenames or private paths. Preserve Tailscale as the default private connection path and keep Cloudflare optional. Implement the smallest complete change, add a focused test, update privacy-safe diagnostics when operational behavior changes, and update the human- and AI-facing documentation. Work only on the currently authorized working branch; do not edit main, merge, create branches, or touch backup-main without explicit approval.

## 9. Known implementation status

This document describes the current browser implementation, not a promise of feature parity with every native screen. The browser Explore grid, Discover home/search/moods/radio flow, persistent local music player, Now Playing queue, dedicated video player, and Local AI streaming chat are implemented against authenticated native APIs. The limitations section is deliberate: controls should be added only when the server exposes a supported operation and the browser can handle it safely.

## 10. Web UI visual system and interaction conventions

The embedded browser UI uses the existing PocketLink theme tokens and native same-origin implementation. Recent visual polish adds shared easing/duration tokens, restrained surface and card hover feedback, a short view-entry transition, clearer active navigation indication, and a mobile navigation scrim. These are presentation-only changes: they do not add API capabilities or change file/media behavior.

- Keep the existing dark/light theme variables as the source of truth; new components should use semantic variables such as `--surface`, `--surface2`, `--line`, `--text`, `--muted` and `--accent`.
- Keep transitions short and purposeful. Prefer opacity and transform over animating layout dimensions.
- Respect `prefers-reduced-motion: reduce`; decorative transitions must not be required to understand state or complete an action.
- Mobile navigation must expose its expanded state, provide a dismissible scrim, close after navigation, and close on Escape.
- Preserve the existing Overview, Explore and library destinations. Do not duplicate the library shortcuts in Explore and primary navigation without a clear information-architecture reason.
- Use existing real data and APIs for metrics, status, and loading feedback. Never substitute fabricated status, progress, storage values, or placeholder actions.
- For future UI work, validate narrow phone, tablet and desktop widths, keyboard focus, reduced motion, loading/error/empty states, and browser zoom. The native-host browser UI has no separate frontend build pipeline; validate the embedded JavaScript and the Android serving/integration tests.

The design references supplied for PocketLink are inspiration only. Do not copy their branding, assets, code or architecture. Apply suitable dashboard information hierarchy and media-player interaction patterns within PocketLink's existing native-host web architecture.

### Overview dashboard

The Overview is a read-only operational snapshot assembled from the authenticated native APIs. It presents the host identity and Android version, internal storage usage and free capacity, battery state, indexed-file count, removable storage availability/writability, memory usage, media-index state and last successful scan when those values are reported.

- Host telemetry comes from `GET /api/system/telemetry`; storage locations come from `GET /api/storage/volumes`; index information comes from `GET /api/index/status`.
- Storage meters use the API-reported `usage_percent`. Missing percentages render as unavailable rather than as an assumed empty drive. Percentages are clamped for presentation only; the API values are not modified.
- Quick-access actions navigate to existing browser views. Full device diagnostics remain in Host status.
- Refresh reloads the overview from the same APIs. No new server capability, persistent state, or background polling is introduced.
- Keep API failures visible and do not substitute sample values, estimated capacity, fabricated uptime, or synthetic service health. If a field is absent, show an unavailable/not-reported state.
- The dashboard is responsive: metrics collapse to two columns on compact screens and the storage/status panels stack on narrower layouts. Keep the same reduced-motion and semantic theme-token conventions as the rest of the browser UI.

## 11. Media, document and file-browser presentation

The media and file views share a responsive card/list treatment while retaining their existing data and actions.

- Photos use square, lazy-loaded thumbnails; the existing host stream URL remains the source. Preview expansion is constrained to the viewport.
- Music and video cards retain their existing Play/Preview, Download and Favorite actions. Keep action labels and `aria-pressed` state synchronized with real favorite state.
- Documents and global search use compact result cards with readable filenames, wrapping paths, and distinct action rows. Keep preview availability limited to the existing supported file types.
- File rows provide restrained hover/focus feedback. Folder rows remain keyboard-operable; action targets should remain at least 36–44 CSS px where layout permits.
- On narrow screens, hide redundant file size/date columns rather than forcing horizontal scrolling. Keep names ellipsized in the row and expose full context through the existing navigation/preview flows.
- Keep media pagination, lazy loading, direct stream/download URLs, favorites persistence and error handling unchanged. Do not fetch or invent artwork from third-party services.

These are presentation conventions only. Any future changes to indexing, file operations, media playback, preview support or API behavior require a separate implementation and documentation update.

## 12. Browser player and queue presentation

The persistent browser mini-player and dedicated Now Playing view share a restrained interaction treatment. The mini-player remains available while navigating browser views; opening or closing Now Playing does not stop playback or mutate the queue.

- Keep the existing same-origin media source resolution, audio element lifecycle, seek behavior, autoplay-next preference, and previous/next semantics unchanged.
- The queue identifies the current track with both a visual state and `aria-current`; each track remains a keyboard-operable button. The Queue toggle exposes its expanded state through `aria-expanded`.
- Keep Now Playing exposed as a modal dialog to assistive technology. Do not add a new navigation destination or change the persistent player placement.
- Artwork remains sourced only from the existing track metadata. Use restrained opacity/transform transitions and preserve the existing fallback when artwork is absent or fails to load.
- Respect `prefers-reduced-motion: reduce` for player, artwork and queue transitions.
- Browser playback remains browser-native and codec-dependent. These presentation changes do not expose or emulate PAC Engine, bit-perfect output, USB DAC routing, or native audio controls.

The player polish is presentation and accessibility work only; it does not add playback APIs or change queue behavior.

### Discover and player surface refinement

The Discover shelves, indexed media cards, persistent player dock and Now Playing overlay share the same restrained glass treatment.

- Discover cards use the existing artwork URL and fallback behavior. Their surface, title, metadata and Play/Open controls have clearer hierarchy, keyboard focus feedback and responsive sizing. The indexed Music library also displays each track's available thumbnail through the same lazy-loading and fallback component; missing artwork remains a branded placeholder.
- The Discover search field expands to the available width on compact screens; shelves remain horizontally scrollable within their own containers. Each track shelf is also a named, keyboard-focusable region with a visible focus ring, so keyboard users can scroll the horizontal list without changing playback behavior.
- The persistent player dock uses the shared glass surface, border, blur and floating shadow tokens. Its controls retain their existing actions and accessible labels.
- Now Playing uses a subtle accent atmosphere, bounded artwork presentation, and clearer current-queue and lyrics surfaces. No playback state, queue, stream resolution, or audio lifecycle behavior changes.
- Hover and press feedback is presentation-only. The reduced-motion stylesheet disables the new transitions and suppresses hover scaling.
- These refinements are inspired by the supplied dashboard and music-player references, but retain PocketLink's own visual identity and embedded native-host architecture.

## 13. Responsive and accessibility validation

The embedded browser UI uses the existing 850 px tablet/navigation breakpoint and 600 px compact-phone breakpoint. Keep these responsive behaviors intact unless a separately scoped layout change is requested.

- Keep media-card actions and standard player controls at practical 40 px minimum targets; navigation controls retain their larger existing hit areas. At exceptionally narrow widths, preserve the compact layout without causing page-level horizontal overflow.
- Photo thumbnails are created with native lazy loading and retain their reserved square aspect ratio to limit layout shift.
- Preserve visible keyboard focus on buttons, fields, file rows and queue entries. Interactive controls must not depend on hover.
- Keep long filenames, paths, titles and artist labels constrained or safely wrapped; do not allow them to widen the page.
- The Discover shelves intentionally scroll horizontally within their own container. This is not page-level horizontal overflow.
- Maintain the global reduced-motion override and component-specific reduced-motion rules.
- Recheck loading, empty, error, pagination, favorite, playback and queue states after visual changes. Keep real API-backed feedback; do not add placeholder data or progress.

CI validates embedded JavaScript syntax, Android integration assertions, Flutter analysis/builds and selected test suites. Those checks do not replace manual browser verification at phone, tablet and desktop widths, keyboard-only navigation, browser zoom, or assistive-technology testing.

## Linux application SSH terminal keys

Web UI → Explore → SSH / SFTP also lists dynamic Linux-hosted applications and lets the user register or remove per-application SSH public keys for the isolated workload terminal. The interface displays the Agent-reported SSH username and port, key type, fingerprint, and creation time. Private keys remain on the client device and are never uploaded. Static websites are excluded because they do not provide a workload terminal.

These operations are forwarded only through the authenticated Host proxy to the Agent's existing `/api/apps/{app_id}/terminal/ssh-keys` endpoints. The proxy accepts only a validated 32-character application ID, the exact key-management methods, and a validated 32-character key ID for deletion. It does not expose the Agent bearer token to browser code.

## Linux application backup and restore

Web UI → Explore → Backup & Restore connects to the paired Linux Hosting Agent. It lists Linux-hosted applications and downloads each application backup as a ZIP through a bounded binary stream; restores upload a ZIP using multipart form data. The Host proxy keeps the Agent bearer token server-side, disables redirects, and limits archive transfers to 1 GiB.

The Agent refuses to back up a running dynamic workload so persistent data is consistent. Restore never overwrites an existing application or its files. Restored dynamic workloads remain stopped, and restored scheduled jobs are disabled. The Agent also verifies encrypted application secrets against the original hosting secret key; backups cannot be restored onto a host with a different key.

This browser manager covers Linux Hosting Agent application backups. It does not create backups of the Android Host's own internal storage or Android static-site deployment records.

## Linux application secrets and scheduled actions

In Web UI → Explore → Automation Manager, GitHub push webhooks can be configured per Linux-hosted application, viewed, and removed. The generated signing secret is returned only during configuration and must be copied into the GitHub repository webhook settings immediately; it cannot be retrieved later. Recent delivery status is displayed. In Web UI → Explore → Runtime Manager, each Linux application card includes collapsible Environment secrets and Scheduled workload actions sections. Secret names follow the Agent's uppercase environment-variable format. Values are sent only over the authenticated Host proxy, encrypted by the Agent, cleared from the form after storage, and never listed or displayed again. Removing a secret requires confirmation.

Dynamic applications can create recurring start, stop, or restart actions at intervals from 300 seconds to 2,592,000 seconds. Existing schedules can be enabled, disabled, or deleted. Static websites do not expose process schedules. These controls use the Agent's existing per-application APIs; no new scheduler or secret store is introduced in the browser.
