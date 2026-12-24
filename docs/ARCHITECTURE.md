# PocketLink Architecture and Ownership Boundaries

**Status:** Architecture baseline for incremental refactoring  
**Scope:** Flutter client and native Android host  
**Non-goal:** This document does not authorize a rewrite, mass file move, UI redesign, or replacement of working services.

## Media transition and Discover rendering safeguards

- The global Now Playing overlay keeps its player subtree mounted while music is active. Opening starts on the next animation frame without an extra post-frame wait; closing uses a 300 ms full-distance settle and scales the settle duration to the remaining drag distance (with a 90 ms minimum). The old 700 ms idle-settle watchdog is removed so it cannot introduce a delayed jump after an interrupted drag.
- The morph clip interpolates the source corner radius to zero and owns an opaque full-screen hit-test layer while expanded, preventing downward dismiss gestures from reaching Discover underneath. The static mini-player is suppressed while the morph controller is above its collapsed threshold. The shared cover remains opaque during the morph; its own bottom-alpha shader is disabled so it cannot expose the card fallback palette as an edge seam.
- Discover hero media and foreground copy remain anchored during paging; only the PageView performs horizontal movement. The extra per-page translation/scale that exposed a black viewport seam has been removed. The current, previous and next hero artworks are warmed through the existing bounded thumbnail cache. The five-second auto-advance timer is suspended while the Now Playing overlay progress exceeds 0.05; an in-flight hero page animation is stopped when the overlay begins opening and auto-advance resumes after it collapses.
- Now Playing observes PersistentAudioPlayer queue notifications as well as the MPV playlist stream. The queue notification publishes the new item before the engine playlist event, allowing track-scoped artwork and lyrics to be invalidated immediately rather than waiting for the second event. Existing request-generation checks remain responsible for rejecting late artwork/lyrics responses.
- Discover automatic stream resolution now tries InnerTubeX first, NewPipe second, and the YouTube Player API last. This follows captured Android timings: InnerTubeX completed in approximately 0.6–1.7 seconds, while NewPipe incurred 5.2 seconds of lock wait plus 1.7 seconds of extraction in the latest diagnostic. Explicit resolver profiles continue to honor their configured order. Retry User-Agent values are sanitized before they reach mpv's strict HTTP-header validator.
- The transport loading ring remains active while a new selection is resolving, while the engine reports buffering, while duration is unknown, and while playback is requested but the playback position has not advanced from zero. This distinguishes the startup interval from an ordinary paused-at-zero state.
- The current track-title marquee is disabled and reset while the shared morph progress is below 0.99; it resumes only after the expanded player has settled. Discover publishes pending-selection metadata and opens the overlay before stream resolution completes; unresolved items remain presentation-only and are never inserted into the playable engine queue.
- CI can validate widget logic and builds, but frame pacing, peak RSS and repeated physical touch interactions still require an Android device run. RSS is not a frame-timing metric.

## 1. System topology

PocketLink is an Android-first Flutter application with a native Android implementation exposed through the local `pocketlink_saf` Flutter plugin.

```text
Flutter application
  app bootstrap and composition
  feature screens and presentation state
  shared infrastructure (network, settings, logging, navigation)
          |
          | documented Flutter platform-channel/plugin contract
          v
pocketlink_saf Flutter package
          |
          v
Native Android host
  HTTP server and route handlers
  authentication and network access policy
  internal storage and SAF operations
  persistent file/media indexing
  foreground host and media services

server/ = legacy FastAPI / Termux compatibility code; not the active native host.
```

The Flutter client may connect to a PocketLink host over the documented HTTP API. The local plugin is the Android implementation boundary for hosting and Android storage access. These are separate communication paths and must not be conflated.

## 2. Current repository layout

The repository is already organized into a top-level Flutter client, a local native plugin, documentation, and legacy compatibility code:

- `clients/flutter/lib/main.dart`: process entry point and initialization.
- `clients/flutter/lib/app.dart`: application composition, theme, and app-level listeners.
- `clients/flutter/lib/core/`: shared networking, settings, storage, logging, navigation, and reusable widgets.
- `clients/flutter/lib/features/`: connection, diagnostics, downloads, files, home, library, media, search, settings, storage, and transfers.
- `clients/flutter/packages/pocketlink_saf/`: Flutter plugin contract and native Android implementation.
- `docs/API_CONTRACT.md`: active native-host HTTP API contract.
- `server/`: legacy FastAPI/Termux SAF compatibility helpers only.

The current code is not yet a strict data/domain/presentation architecture. Some feature screens and shared services still contain multiple responsibilities. The target below is a direction for extracting those responsibilities in small, behavior-preserving steps; it is not a claim that these layers already exist.

## 3. Dependency rules

These rules apply to new code immediately and to existing code as it is migrated.

1. **Composition belongs at the edge.** `main.dart` initializes process-wide facilities. `app.dart` composes application-level state, theme, navigation, and overlays. Feature implementation details should not be initialized from unrelated features.
2. **Presentation depends on contracts, not transport.** Screens and presentation controllers should consume feature-facing repositories or services. They should not construct Dio requests, parse raw HTTP response maps, or know Android channel method names.
3. **Data adapters own I/O.** HTTP, local persistence, platform channels, and filesystem interactions belong in data/service adapters. Domain-facing contracts should expose PocketLink concepts and typed results rather than Dio, JSON, or Android-specific objects.
4. **Core is infrastructure, not a dumping ground.** Keep code in `core` only when it is genuinely shared across features or is application infrastructure. Feature-specific behavior remains with its owning feature.
5. **Features own their state and rules.** A feature owns its models, validation, workflows, and presentation state unless the responsibility is demonstrably shared. Do not create generic abstractions for one caller.
6. **No private cross-feature imports.** A feature must not reach into another feature's private implementation. Cross-feature workflows use a small public contract, an app-level coordinator, or an existing stable shared service. Do not introduce a global event bus by default.
7. **Native Android owns Android capabilities.** SAF grants, Android storage operations, foreground services, native HTTP serving, native authentication, and native media/file indexing remain inside `pocketlink_saf`. Flutter calls documented plugin operations; it does not duplicate native filesystem access.
8. **The HTTP API is a versioned boundary.** Client and host behavior must follow `docs/API_CONTRACT.md`. API response changes require compatible parsing and contract tests. The legacy FastAPI helpers are not an alternate production backend for the native host.
9. **Avoid service-locator expansion.** Existing singletons are migration constraints, not a mandate to add more. Introduce explicit dependencies at natural construction boundaries when doing so improves ownership and testability. Do not add a DI framework solely to replace singleton syntax.
10. **Preserve user-visible behavior during structural work.** UI layout, navigation, settings defaults, media playback, original-byte streaming, file operations, and transfer behavior remain unchanged unless a separate feature request explicitly authorizes a behavior change.

## 4. Target feature shape

When a feature is refactored, use only the layers it needs. Do not create empty folders or boilerplate classes to satisfy a template.

```text
features/<feature>/
  domain/          # stable concepts, rules, and repository contracts
  data/            # HTTP/platform/persistence adapters and DTO mapping
  presentation/    # screens, widgets, controllers/notifiers
```

Suggested ownership:

| Area | Owns |
| --- | --- |
| connection | Server profiles, connection lifecycle, authentication flow, connection state |
| files | Internal file browsing and file operations |
| storage | Storage sources, volume selection, SAF-facing host setup presentation |
| media | Media catalog views, playback orchestration, player presentation |
| downloads | Download queue and download execution |
| transfers | Transfer history and cross-operation transfer coordination |
| library | Photo/library browsing and favorites |
| search | Search experience and query coordination across public feature contracts |
| settings | Settings presentation and user preference grouping |
| diagnostics | Diagnostic collection and export |
| home | Dashboard composition and navigation entry points; not ownership of every feature's business logic |

The table defines ownership, not permission to move every existing file immediately. Existing shared state or service ownership must be traced before extraction.

## 5. Shared infrastructure ownership

Keep shared infrastructure narrow and explicit:

- **Networking:** transport configuration, authentication headers, timeouts, retry policy, request concurrency, in-flight deduplication, and low-level error translation.
- **Logging/diagnostics:** structured logging, redaction, diagnostic lifecycle, and export policy.
- **Settings persistence:** storage adapters and backward-compatible key migration. Feature preference semantics should be grouped by domain as settings are extracted.
- **Navigation:** app routes, shell-level navigation policy, and shared page transitions.
- **Storage utilities:** only cross-feature primitives; Android SAF implementation stays in the native plugin.

A shared service must document its owner, lifecycle, concurrency assumptions, and shutdown behavior. A singleton must not silently become the owner of unrelated feature state.

## 6. Native plugin boundaries

The `pocketlink_saf` package owns the Flutter-to-Android contract and Android implementation. Its responsibilities include:

- SAF permission and persisted tree-grant handling.
- Internal and external storage operations.
- Native HTTP server, route dispatch, request parsing, and response streaming.
- Optional read-only WebDAV service with a compatibility adapter on the native HTTP listener (`8000/TCP`) and an independently managed dedicated listener (`8081/TCP`). Both reuse the existing authentication and peer-network policies, canonical storage resolution, SAF volume access, and original-file streaming operations. WebDAV is disabled by default and does not widen ordinary LAN access.
- Authentication and peer-network policy.
- Host foreground service lifecycle.
- Persistent file/media index and its database.
- Native media metadata and playback service integration.

Keep database schema and persistence responsibilities in `MediaIndexDatabase.kt`; scanner orchestration must not duplicate its SQL ownership. Preserve serialized database access and lifecycle safeguards when changing the scanner. Do not move Android storage operations into Dart or create a second host implementation.

## 7. Migration sequence and acceptance criteria

Refactoring is incremental. Each milestone is a separate, reviewable change and must leave the application buildable.

1. **Build reproducibility:** pin the Flutter toolchain and commit the generated dependency lockfile. Enforce lockfile use in CI.
2. **Architecture baseline:** maintain this document and update it when real ownership boundaries change.
3. **HTTP client separation:** characterize current `ServerApi` behavior, then separate transport/policy, response models, and feature-facing operations without changing endpoints or semantics.
4. **Settings separation:** inventory keys, defaults, migrations, and consumers before extracting preference domains. Preserve existing stored values and defaults.
5. **Media index separation:** trace scanner lifecycle, scheduling, status snapshots, cancellation, and database access. Keep `MediaIndexDatabase` as the persistence owner.
6. **Files and storage separation:** isolate presentation state from file/storage operations while preserving path, volume, permission, and error behavior.
7. **Media separation:** isolate catalog, playback orchestration, and presentation without interrupting background audio or changing original-byte streaming.
8. **Downloads and transfers:** clarify queue ownership, persistence, retry, cancellation, and progress reporting.
9. **Dead-code/dependency review:** remove only items proven unused after static and dynamic/reference checks.
10. **Regression verification:** run Flutter analysis/tests, native unit and instrumentation tests, Android release build, and relevant manual device checks.

A milestone is complete only when its scope is documented, relevant tests pass, CI is green, and the diff contains no unrelated UI or behavior changes. If validation cannot run, report that limitation rather than claiming success.

## 8. Required review checklist

Before merging a structural change, verify:

- [ ] The change has one clear ownership destination.
- [ ] No new dependency from a lower-level layer to presentation code is introduced.
- [ ] No feature imports another feature's private implementation.
- [ ] Platform-channel and HTTP contracts remain compatible or are explicitly versioned.
- [ ] Existing settings keys, defaults, and migration behavior are preserved.
- [ ] Async work has explicit ownership, cancellation, and error handling.
- [ ] Database operations retain their serialization and lifecycle guarantees.
- [ ] No upload/download size cap or media transcoding behavior is introduced as part of refactoring.
- [ ] UI, navigation, Liquid Glass, and playback behavior are unchanged unless separately requested.
- [ ] Tests cover the extracted boundary and the full CI workflow passes.

## 9. Related documentation

- [Native Android API contract](API_CONTRACT.md)
- [Read-only WebDAV server](WEBDAV_SERVER.md)
- [Host control centre navigation and readiness](HOST_CONTROL_CENTER.md)
- [Host control centre navigation and readiness](HOST_CONTROL_CENTER.md)
- [Repository README](../README.md)
## 10. Media overlay and network-stream lifecycle

The Flutter media queue is app-scoped. PersistentAudioPlayer owns the MPV player and queue; GlobalMediaOverlay owns the mini-player/expanded-player presentation. A music queue must retain one NowPlayingScreen state for the lifetime of that active queue, including brief native playlist transitions where the current item may be temporarily unavailable. The expanded screen is kept offstage while collapsed rather than conditionally recreated for open/close animation frames.

The MPV engine configures HTTP demuxer recovery before the first queue is opened:

- FFmpeg reconnect on network errors and streamed connections, with a five-second maximum reconnect delay.
- A 32 MiB demuxer cache and 20-second readahead window.

These settings improve recovery from transient HTTP interruptions; they do not guarantee that every CDN response is resumable. Playback errors remain observable and must not be converted into successful completion without a verified recovery. Long-form stream seek/reconnect behavior and Android memory use require physical-device validation.

Discover alternate-resolver recovery is bound to the failed queue selection: queue session, index, stable track identity, playlist transition, and explicit skip generation must still match after resolution and again inside the serialized queue mutation. A stale resolver result is discarded rather than reopening an earlier track. A successful refresh also preserves the resolver's allowlisted playback headers (including User-Agent, Accept-Language, Referer and Origin) when replacing the queue item. This protects user-initiated next/previous and queue replacement; it does not replace device-level playback validation.

Discover home-feed requests are deduplicated by region across concurrently mounted Discover screens. A fresh cache snapshot remains the first-render source; only stale snapshots or explicit refreshes should start a network refresh. Diagnostic events include the Discover screen instance, region, cache staleness, and whether a refresh was explicitly forced so a fresh-cache reload can be traced to its caller.

Standalone Discover is opened over the Connection route without a dashboard route in the stack. Its Return to Home action must therefore pop to the root route (`Route.isFirst`); dashboard-hosted screens continue to pop to the named dashboard route. The shared popover waits for its popup route to finish before dispatching the selected action. GlobalMediaOverlay remains outside the Navigator; its expanded-player subtree is offstage while closed, so route navigation must not manipulate or dismiss the media overlay.

The Flutter decoded image cache is capped at 45 MiB. DiscoverThumbnail decodes artwork with explicit `cacheWidth`/`cacheHeight` hints and maintains a separate bounded 24 MiB encoded-byte LRU cache. These limits reduce image-cache pressure but do not bound total process RSS, GPU textures, or native decoder allocations; Android profiling is still required.

GlobalMediaOverlay keeps the mini-player mounted while an active music queue exists, using the queue's current-index item as a temporary metadata fallback when the native player briefly reports no current item. Now Playing uses one shared AnimationController and one measured four-edge container transform: the Mini-Player pill is the origin when enabled, otherwise the dock's circular Now Playing button is the origin. The source bounds and corner radius interpolate to the full-screen bounds; the source is re-measured before close, with the dock's presentation translation removed so the return target remains stable. The dock translates out over the first 40% of the same progress value and returns symmetrically. The actual GlobalMiniPlayerBar is reparented into the clipped morph surface while open, so its keyed pill, artwork and controls are the container's collapsed content rather than a second static bar underneath. The card keeps an artwork-derived ambient surface and a shared opaque cover layer. The cover currently interpolates from the measured mini-player thumbnail bounds to an edge-to-edge hero target; it is not yet proven to track the intermediate card width correctly on device. The cover's internal bottom-alpha fade is disabled during the morph so the card clip, rather than an internal shader, owns the visible edge. The outer clip interpolates from the 22 dp mini-player radius to square full-screen edges. The background scrim reaches 45% opacity. Mini-player controls fade out by progress 0.28, and expanded controls begin at 0.36 and complete at 0.90, leaving a clean artwork-only handoff. The expanded NowPlayingScreen remains mounted inside a fixed full-screen OverflowBox and static RepaintBoundary, painted at a subtle 0.94-to-1.0 scale inside the moving clip; all backdrop blur is disabled for the expanded screen and both mini-player layers during the morph to reduce frame cost. The single controller uses a reversible 340 ms ease-out-cubic open / ease-in-out-cubic close transition, so a new open or close request takes ownership from the current progress instead of being ignored. Status-bar icon contrast switches from the artwork palette after the morph passes 85%. An interrupted close can be reversed without allowing the stale close completion to unmount the reopened sheet.

Now Playing's shared artwork uses the moving card's full width throughout the transition and resolves to an edge-to-edge hero rectangle at the measured expanded-art height; the centered square card is not used as the morph destination. The shared artwork image uses gapless decoded-image replacement and a bottom fade into the track palette. The mini-player text/transport layer fades out by progress 0.28; expanded controls begin at 0.36 and complete by 0.90, with no separate duplicate text/control overlay during the handoff. The expanded hero and shared artwork decode at 640 px; Discover shelf thumbnails decode at 320 px, and the global decoded-image cache is bounded to 45 MiB and 90 entries. These are decoded-image/cache budgets, not a hard process-RSS ceiling. Now Playing gesture arbitration uses a single-pointer 8 dp axis lock: the first movement of at least 8 dp locks the pointer: downward movement locks vertical when `abs(dy) >= abs(dx) * 0.85`, otherwise horizontal movement remains a track swipe. A release commits dismissal below 0.78 progress or above 220 px/s downward velocity. Pointer cancellation ends an active dismissal. No delayed settle watchdog is used; interrupted gestures settle through the controller's current-progress transition. The shared artwork layer remains visible throughout the container morph, including both endpoints, while the mini-player text and transport elements hand off to the expanded controls. The overlay is removed only after the close animation reaches its collapsed endpoint.

Discover feed diagnostics count unique playable video IDs across shelf tracks and playable items, separately reporting playable item counts.

mpv's FFmpeg HTTP options include `reconnect_at_eof=1`. Discover stream error handling recognizes both premature stream ends and TLS `unexpected EOF while reading` errors, then routes them through the existing single alternate-resolver retry path. This improves recovery but cannot guarantee uninterrupted playback when the upstream resolver or CDN remains unavailable.


Dashboard refreshes use one screen-owned cancellation token for the storage-volume snapshot and bounded recent-file scan; navigating away from Home cancels both queued and in-flight requests. The authentication root probe does not retry connection-timeout failures, avoiding a second five-second wait on an unreachable route while preserving retries for transient HTTP responses.


Discover uses the original full-bleed animated hero carousel without the Gacha slide or its random-selection behavior. Pages are built only from the active music item, real playable spotlight/feed tracks, an artist fallback when no playable track exists, and the saved Speed Dial collection when populated. The carousel supports manual swiping, five-second auto-advance while Discover is visible and at the top of the feed, paused while the Now Playing overlay is opening or expanded, page indicators, and lightweight artwork/text parallax; auto-advance pauses while the app is backgrounded, another route is active, the user is dragging, or Discover motion is disabled. The radial ShaderMask wipe is intentionally not restored, avoiding the earlier hard-edge/crease rendering risk. Speed Dial remains a real saved-track collection with its own collection view; Gacha and its random-roll UI remain removed. Recently Played and Made for You remain separate data-backed shelves, while upstream feed shelves and mood/genre browsing remain intact.


#### Full-width Now Playing morph artwork

The shared Now Playing artwork interpolates from the current morph card rectangle to the full-width hero rectangle. It must not interpolate from the measured square mini-player thumbnail: that produces a partial-width cover and exposes the ambient card gradient as a vertical strip during the transition. The mini-player thumbnail measurement remains available only as a signal for shared-artwork handoff; it is not the morph geometry origin. The outer card continues to own its four-edge rectangle and corner-radius interpolation.


#### Discover pending-selection presentation

Discover publishes a lightweight pending `MediaQueueItem` presentation record before resolving a remote stream. `PersistentAudioPlayer.presentationItem` prefers that record for Now Playing metadata while `currentItem` and the native engine queue remain unchanged. This lets an already-active Now Playing surface switch title, artwork, and lyric identity immediately without attempting to play an unresolved URL or interrupting the previous audio. A successful `openQueue` clears the pending record as the resolved queue is published; `failQueueSelection` clears only the still-current selection. Queue-session checks prevent older resolver requests from replacing a newer selection. On cold start, where there is no active queue to present, the overlay opens immediately with a temporary presentation-only item while resolution continues.


#### Cold-start Discover playback and resolver diagnostics

A Discover selection publishes its presentation-only track record before stream extraction and opens the global Now Playing surface even when the engine queue is empty. The morph surface uses that pending record as its temporary one-item presentation queue; it does not pass an unresolved URL to MPV/PAC or mark playback as active. The transport remains in its selection-loading state until a resolved source is accepted by `openQueue`. On success, the resolved queue replaces the temporary presentation; on failure, the matching pending selection is cleared and the existing playable queue is preserved.

The Android Discover resolver includes phase timings in its result metadata: InnerTubeX resolution, NewPipe initialization and stream extraction, Player API resolution when attempted, and total native resolver duration. Flutter logs these under `discover_resolver.native_timings_ms` alongside the end-to-end method-channel duration. The automatic and NewPipe-first profiles try NewPipeExtractor before InnerTubeX because the supplied device trace showed a 20.4-second InnerTubeX attempt followed by a 9.1-second NewPipe extraction. Player-API-first starts with the YouTube Player API. All profiles retain the remaining resolvers as fallbacks; this changes resolver priority, not the audio quality-selection policy. Recheck cold and warm starts across multiple networks before further tuning.

The YouTube Player API fallback tracks unusable responses per client profile. After two consecutive failures or responses with no usable direct streams, that profile is skipped for 30 seconds; a usable response clears its failure history. Cooldowns are process-local and independent per profile, so one blocked client does not suppress the others or NewPipe, and every profile becomes eligible again after its cooldown. This is a bounded retry optimization, not a permanent client disablement.

InnerTubeX v0.14.0 remains an independent direct-audio resolver. Resolver order is profile-aware: Automatic and NewPipe-first try NewPipeExtractor, then InnerTubeX, then the YouTube Player API; Player-API-first tries the Player API, then InnerTubeX, then NewPipeExtractor. Legacy settings values are normalized at the native boundary. The Android adapter requests direct audio only and applies a process-local two-failure/30-second cooldown to InnerTubeX. The Player API fallback retains its per-client cooldowns.

The initial InnerTubeX adapter requests audio-only direct streams and disables HLS, SABR, progressive video and bounded-range-only clients because PocketLink's current remote playback contract is a direct URL plus HTTP headers handled by MPV. The adapter forwards only User-Agent, Accept, Accept-Language, Referer and Origin headers; it rejects non-HTTPS or non-googlevideo media URLs and never forwards cookies or authorization headers. Extractor-provided expiry is passed to the bounded in-memory stream cache. No PO-token/BotGuard provider, WebView, authenticated YouTube session, SABR transport or custom range-segment transport is included. The cipher path uses the library's QuackJS dependency. Resolver timings are recorded separately as `innertubex_ms`; the selected resolver profile determines fallback order.

Successful audio-only stream URLs are cached in memory by video ID, normalized quality, region and resolver profile. The cache is bounded to 64 entries, requires the URL to expose an `expire` query parameter, and evicts entries 30 seconds before that expiry. It does not persist signed URLs, cache progressive video fallbacks, or cache URLs without a verifiable expiry. The resolver remains single-worker; queued repeat requests can use the completed cache entry, but this is not parallel in-flight request coalescing. No HEAD/GET preflight is performed because CDN URL probes can reject requests that normal playback accepts.

### Optional LAN media protocols

- DLNA/UPnP is a separately opted-in, read-only LAN service. SSDP discovery uses UDP 1900 and the ContentDirectory/media HTTP endpoint uses TCP 8200. It serves indexed Music, Videos, and Photos through the existing storage and byte-range response adapters.
- The DLNA listener has its own private-LAN peer allow-list. It does not use or weaken the authenticated native API's loopback/Tailscale policy on port 8000.
- Controlled file share URLs remain on the native listener under `/share/<token>`; only the bearer-token resource bypasses Host password authentication, and it still passes the listener peer policy. Public use requires a configured local tunnel.
- SMB3 remains a separate protocol/runtime integration and must not be represented as available until its server process, lifecycle, authentication, resource limits, and client interoperability tests are present.

- Optional pre-transcoding uses AndroidX Media3 Transformer with device codecs. It writes bounded H.264/AAC MP4 cache files in app-private storage and is disabled by default. It is an asynchronous conversion job, not a real-time streaming transcoder; DLNA currently advertises original media resources only.

## 11. Application Hosting ownership

Application Hosting is a separate native-host feature under the `pocketlink_saf` plugin. Its current foundation consists of:

- `HostingModels.kt`: runtime/source identifiers, lifecycle transitions, bounded resource policy and environment-key/value validation.
- `HostingRegistry.kt`: dedicated `pocketlink_hosting.db` SQLite registry for app metadata; it does not share the media index database.
- `HostingApiRoutes.kt`: narrow authenticated registry endpoints, dispatched by `NativeApiServer.kt` only for `/api/hosting/` requests.
- `BridgeService.kt`: closes the hosting registry with the native API server lifecycle.
- Flutter `features/hosting/`: draft registry screen, using the existing authenticated `ServerApi` transport.

The current API only creates, lists, reads and deletes draft metadata. It does not execute application code or expose application ingress. Runtime packs, source acquisition, build execution, process management, deployment releases and gateway routing must be added behind separate tested boundaries. See [Application Hosting specification](APP_HOSTING.md).
