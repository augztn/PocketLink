# PocketLink Application Hosting

**Status:** Approved implementation specification; implementation is incremental.
**Target branch:** `testing-ground`
**Platform baseline:** Android-first; a separate Linux Hosting Agent is implemented for Linux servers, while native Android hosting remains incremental.
**Compatibility requirement:** Existing PocketLink host, storage, media, WebDAV, DLNA, Tailscale, Cloudflare, AI, and MCP behavior must remain intact.

This document describes the complete target. An item is not considered implemented merely because it appears here or in the API proposal. The capability manifest and runtime status must advertise only behavior present in the installed host build.

## 1. Goals

Provide a self-hosted application deployment manager integrated into PocketLink:

- Node.js, Python, Go, PHP, Bun, Deno, and static-site applications.
- Git, ZIP, and local-directory deployment sources.
- Reproducible build pipelines, build logs, dependency/build caches, and cancellation.
- Application lifecycle management, release history, health checks, staging, and rollback.
- Private-by-default reverse-proxy routing, custom domains, and HTTPS.
- Per-application configuration, secrets, persistent data, logs, metrics, backups, workers, scheduled jobs, and templates.
- Authenticated management API and approval-scoped MCP tools.
- A portable platform adapter so Linux hosting can be added without changing the public control-plane contract.

## 2. Non-goals and safety boundaries

- Do not replace or reconfigure the existing `NativeApiServer`, `BridgeService`, `SafHttpServer`, WebDAV, DLNA, or media pipeline.
- Do not expose port 8000 or the PocketLink management API as an application ingress port.
- Do not grant build scripts PocketLink passwords, tunnel credentials, SAF grants, app-private directories, or host-management capabilities.
- Do not claim Docker-grade isolation on Android. Android process separation and filesystem sandboxing are not equivalent to Linux namespaces, cgroups, seccomp, or containers.
- Do not silently execute an uploaded archive or repository during import. Acquisition, inspection, build, and activation are distinct user-visible stages.
- Do not automatically publish an application to LAN, Tailscale, Cloudflare, or the public internet. New applications are private until an explicit exposure configuration is saved.
- Do not bundle large runtime distributions into the base PocketLink APK. Runtime packs are optional, versioned, architecture-specific and independently removable when unused.
- Do not use arbitrary shell commands through the existing native API or expose an unrestricted host terminal.

## 3. Existing architecture and integration points

The active host is the native Android plugin at:

`clients/flutter/packages/pocketlink_saf/android/src/main/kotlin/io/github/augztn/pocketlink/ssdbridge/`

The current native HTTP server performs peer-policy checks and password/session authentication before dispatching authenticated API routes. New hosting routes must be dispatched only after that existing authentication boundary.

Relevant existing components:

- `NativeApiServer.kt`: authenticated HTTP route dispatch. Add a narrow hosting route delegate; do not turn this file into the hosting implementation.
- `NativeCapabilities.kt`: advertises implemented capabilities only. Add `hosting.apps` only when its routes are actually usable.
- `BridgeService.kt`: owns host listener lifecycle. Hosting process lifecycle must be separately owned and must not prevent the existing API/file listeners from starting.
- `NativeDiagnostics.kt`: safe lifecycle/build/runtime events. Never log secrets, raw environment values, repository credentials, full private URLs, or arbitrary build output without redaction.
- `clients/flutter/lib/core/network/server_api.dart`: existing client transport and authentication. Add typed hosting methods through existing conventions.
- `clients/flutter/lib/core/navigation/pocketlink_navigation.dart` and the existing host/module navigation composition: add the Application Hosting entry without changing existing route behavior.
- `docs/API_CONTRACT.md`: document only endpoints that are implemented and tested.

The legacy `server/` FastAPI/Termux code is not the active Android host and must not become a second production control plane.

## 4. Target module boundaries

Keep the platform-neutral model and orchestration separate from Android process details.

```text
Flutter Hosting feature
  dashboard, app list, deployment wizard, logs, settings
  typed Hosting API client
          |
          | authenticated native HTTP API
          v
Native hosting control plane
  app registry / validation / deployment coordinator
  release state machine / permissions / audit events
          |
          +-- source acquisition (Git / ZIP / local import)
          +-- build scheduler and bounded cache
          +-- runtime pack registry
          +-- application gateway and route registry
          +-- health / metrics / backup / scheduler
          |
          v
PlatformHostAdapter
  Android: app-private workspace + supported Android executables
  Linux: process isolation + cgroups/namespaces where available
```

The adapter contract must not expose Android `Context`, Android `File` internals, or Linux-only concepts to the control plane. It should express operations such as prepare workspace, resolve runtime, start process, stop process, inspect process, and remove workspace.

Do not add empty abstraction layers. Introduce each interface alongside its first real caller and test.

## 5. Core domain model

### Application

- `id`: generated opaque identifier; never use a user-supplied name as a filesystem path.
- `name`: validated display name.
- `slug`: normalized unique route identifier.
- `source`: source type and non-secret origin metadata.
- `runtime`: runtime family, pinned runtime version and architecture.
- `commands`: validated build/start command configuration.
- `working_directory`: normalized path within the application's workspace.
- `environment_ref`: reference to encrypted environment storage; never return values in list/detail APIs.
- `resource_policy`: memory, CPU/process, disk, build-time and concurrency limits.
- `exposure`: private by default; explicit LAN/Tailscale/custom-domain policy.
- `desired_state`: stopped or running.
- `observed_state`: draft, queued, building, built, starting, healthy, unhealthy, stopped, failed, or deleting.
- timestamps and last failure category.

### Deployment and release

Each deployment records an immutable source revision, runtime version, build configuration digest, build log reference, artifact digest, status, health result, and timestamps. A successful deployment creates a release. The active release changes only after the new release passes validation and the configured health check.

Rollback switches the active release to an existing verified artifact. It must not rebuild old source implicitly.

### State transitions

```text
draft -> queued -> acquiring -> building -> built
  ^         |          |          |          |
  |         +----------+----------+----------+
  |                    failure/cancel
  |
built -> starting -> health_check -> healthy
                    |               |
                    +-> failed      +-> active release
healthy -> stopping -> stopped
healthy -> unhealthy -> restart policy -> health_check
any non-deleting state -> deleting -> deleted
```

All transitions are persisted before externally visible side effects where possible. Startup recovery must reconcile persisted intent with actual processes and release directories. Duplicate requests must be idempotent using deployment IDs/request IDs.

## 6.1 Configurable Linux workload health probes

Dynamic Linux websites support a per-application HTTP readiness probe. The authenticated API exposes:

- `GET /api/apps/{id}/health-check`: read the configured probe or defaults.
- `PUT /api/apps/{id}/health-check`: configure the path, optional exact expected status, per-request timeout, and startup deadline.
- `DELETE /api/apps/{id}/health-check`: restore the default probe.

The default remains `GET /`, accepts HTTP 200–499, uses a 1-second request timeout, and allows 20 seconds for startup. A configured exact status must be between 200 and 499. Request timeout is bounded to 0.2–5 seconds and startup timeout to 1–120 seconds. Paths are relative URL paths beginning with one slash; absolute URLs, query/fragment syntax, backslashes, and dot segments are rejected.

Probes are sent only to the workload's loopback-published port, use a no-redirect HTTP opener, and do not accept a redirect as success when an exact status is configured. Settings apply on the next start or restart; changing them does not interrupt an already-running workload. Telegram bot process checks are unchanged. Static sites do not have process health probes. Dynamic containers use Podman's `unless-stopped` restart policy, so an exited process is restarted automatically unless the owner manually stopped it. The configured HTTP probe is startup readiness. Dynamic websites can additionally opt in to continuous HTTP health recovery through `GET/PUT /api/apps/{id}/health-recovery`. Recovery is disabled by default, probes only an already-running website on its loopback-published port, requires 2–10 consecutive failures, uses a 15–300 second interval and a 60–3600 second cooldown, and is capped at three restart attempts per hour. Manually stopped workloads are never started by this worker. A failed recovery is recorded and is retried only after the cooldown and within the hourly attempt budget. Static sites and Telegram bot workloads cannot enable HTTP recovery.

## 6. Runtime support contract

The UI must distinguish **available**, **installable**, **unsupported on this device**, and **not installed**. Runtime names alone do not imply executable availability.

| Runtime | Required support | Android constraints |
|---|---|---|
| Node.js | Pinned runtime packs, npm/pnpm/yarn, start command, health check | Requires ABI-matched Android/bionic build and validated native modules |
| Python | Pinned interpreter, isolated venv, pip, ASGI/WSGI launch | Requires Android-compatible interpreter and wheels; arbitrary Linux wheels are not compatible |
| Go | Build source for target Android ABI or run a compatible prebuilt binary | Build toolchain is large; prefer remote/CI build or verified target binaries on low-memory phones |
| PHP | Pinned PHP CLI and PHP-FPM-compatible serving model | Requires Android-compatible PHP build and validated extensions |
| Static | Serve immutable generated files through the application gateway | No executable runtime required |

Runtime packs must include publisher/source, version, supported ABI, checksum/signature verification, license notices, install size, unpacked size, and health probe. Runtime acquisition must reject path traversal, archive symlinks escaping the runtime root, oversized expansion, duplicate paths, and unexpected executable permissions.

A runtime is marked available only after checksum verification, extraction validation, and a successful version probe. Do not ship fake runtimes or report an unavailable runtime as supported.

For Android, validate at minimum `arm64-v8a`; other ABIs are advertised only after CI/device verification. The runtime manager must enforce memory-aware concurrency and allow the host owner to disable individual runtime packs.

Linux backend acceptance includes process isolation, resource controls, filesystem restrictions, network policy, and safe cleanup. It is a later platform backend, not a claim that the Android backend has container-grade isolation.

### Linux Hosting Agent (implemented as a separate service)

A Linux Hosting Agent now exists under `hosting/linux/`. It is a separate FastAPI control plane and is not the Flutter Linux plugin or the Android `NativeApiServer`. Its API listens on loopback port 8090 by default; Android's existing management API remains on port 8000. See [hosting/linux/README.md](../hosting/linux/README.md) for deployment prerequisites, environment configuration, endpoints, SFTP operation, and security boundaries.

Implemented Linux capabilities include:

- Authenticated application registry and static ZIP/public-GitHub deployments.
- Dynamic Node.js, Python, Go, PHP, Bun, and Deno workloads, plus Telegram-bot workload types, executed in rootless Podman containers rather than inside the FastAPI process.
- Bounded build pipelines, build logs, cancellation, persisted build history, GitHub push webhooks, and deployment recovery.
- Start, stop, restart, observed status, logs, release history, and rollback.
- Encrypted application secrets, private-by-default workload ports, custom-domain routing through Caddy, and optional automatic HTTPS.
- A separately isolated, opt-in SFTP service with jailed accounts and read-only-by-default access.

The Linux agent is **not** equivalent to a fully hardened multi-tenant PaaS. It assumes a dedicated unprivileged Podman account and protected Podman socket; build containers require network access for dependency acquisition. PHP's built-in server is for low-concurrency personal hosting. Public exposure requires correct DNS, firewall, Caddy, and host hardening. See the Linux agent security section for explicit limits.

The Flutter Client Explore and Android Host Modules Database Manager entries open the paired Linux Hosting Agent panel; each deployed dynamic application's operations menu includes its SQLite database manager. The browser Explore entry provides the same create/list/delete workflow through the authenticated Host proxy. The Flutter Linux application currently acts as a client for the separate agent; it is not itself a Linux host daemon. Do not describe the Linux AppImage as hosting workloads locally unless a local service lifecycle and packaging path is separately implemented and verified.

### Android hosting remains a separate implementation track

The Linux agent does not establish Android runtime support. Android runtime availability must be verified against Android-compatible binaries, ABI, filesystem execution policy, memory limits, and device behavior. Do not stage Linux runtime archives on Android or advertise Node/Python/Go/PHP/Bun/Deno as available merely because the Linux agent supports them.

The Android implementation must remain independent: Android's W^X and embedded-runtime constraints do not become permission to execute staged files, and Linux process execution must not be reused on Android.

## 7. Source acquisition and build pipeline

Supported source types:

1. Git repository + selected branch/tag/commit + optional subdirectory.
2. ZIP upload.
3. Local project import through a user-selected directory/document provider.

Git credentials are scoped to a single source connection and stored separately from application environment variables. Prefer short-lived read-only tokens or deploy keys. Never embed credentials in clone URLs, logs, command arguments, diagnostics, or deployment metadata.

Pipeline stages:

1. Validate request, source type, quotas and destination.
2. Acquire source into a fresh temporary workspace.
3. Validate archive/repository paths and reject traversal, unsafe links and special files.
4. Resolve the manifest and selected runtime; show detected commands for user confirmation.
5. Restore a cache only when the runtime version, lockfile digest, OS/ABI and build configuration match.
6. Run dependency/build/test commands under a restricted environment, bounded output, timeout and resource budget.
7. Produce an immutable artifact and digest.
8. Start the candidate release on an internal-only port.
9. Run health checks and smoke tests.
10. Atomically update active release and gateway routing only after success.
11. Retain a bounded number of previous releases; clean temporary workspaces and failed artifacts safely.

Builds must be cancellable. Cancellation must stop the process tree, close streams, release scheduler permits, and clean temporary files without deleting the last known-good release.

### Cache correctness

Cache keys include runtime pack digest, target ABI/OS, dependency lockfile digest, build command/config digest and relevant toolchain versions. Never reuse a cache across incompatible runtime/ABI boundaries. Cache eviction is size-bounded and never removes an artifact referenced by an active or retained release.

## 8. Process and resource management

Each app receives an app-private root with separate source, build, releases, data, logs and temporary directories. Validate canonical paths at every filesystem boundary. Do not trust slugs or source archive entries as path segments.

The process manager must:

- Start processes without a shell where possible; otherwise use a fixed, audited command interpreter and strict argument handling.
- Use an explicit environment allow-list. Secrets are passed only to the target process and never to build logs or diagnostics.
- Track process identity and generation to avoid killing unrelated/reused PIDs.
- Bound stdout/stderr capture, rotate logs, and redact secret values before persistence.
- Enforce per-app memory/disk/process/time limits where the platform can actually enforce them.
- Detect process exit and distinguish expected stop, crash, OOM, permission failure and host shutdown.
- Stop child processes and descendants; clean up listeners and temporary resources.
- Treat Android Doze, OEM background restrictions and user force-stop as availability constraints. Never promise 24/7 uptime on a mobile device.

A resource limit that Android cannot enforce must be labelled advisory, not presented as hard isolation.

## 8A. Workspace console, terminal and SSH

The Android Host currently provides a restricted per-application workspace console at:

`POST /api/hosting/apps/{id}/terminal`

Supported operations are `help`, `pwd`, `ls`, `find`, `cat`, `head`, `tail`, `stat`, `mkdir`, `touch`, and `write`. `find` searches bounded filename fragments; `head` and `tail` return at most 20 lines; `stat` reports metadata without following paths outside the workspace. They are implemented as bounded filesystem operations rooted at `filesDir/hosting/{appId}/workspace`; they do not invoke a shell or execute uploaded application code. Paths are relative, canonicalized, and checked against traversal and symlink escape. Text reads and writes are capped at 32 KiB and directory listings at 200 entries. This is a workspace console, **not a general-purpose terminal** and not a build runner.

A full interactive terminal requires a platform process adapter with argument-vector execution, explicit command policy, per-app identity, process-tree cleanup, bounded output, timeouts, and enforceable resource controls. Android must not advertise Linux/container isolation or unrestricted shell access.

The Linux Hosting Agent now provides a separate, opt-in SFTP service on TCP 8022. It supports jailed per-account file transfer, read-only-by-default access, server-enforced write permissions, host-key pinning, public-key registration/revocation, and key-only authentication after the first public key is added. Password-only accounts remain supported for migration compatibility. The SFTP service does not provide a shell, command execution, SCP, PTY, or port forwarding. It uses its own container and data volume, separate from the Podman socket and application secrets. See `hosting/linux/README.md` for setup and security constraints.

The Android Host does not currently provide an SSH or SFTP server. The Linux Hosting Agent now has a separate authenticated WebSocket workload terminal for dynamic applications. Each connection receives a disposable, network-isolated Podman session container with the selected application's source mounted read-only and persistent `/data` mounted writable; it receives no application secrets, host filesystem, Podman socket, or host shell. The API enforces a four-session concurrency ceiling, 15-minute input-idle timeout, 4 MiB output ceiling, 64 KiB per-frame and 1 MiB cumulative input limits, bounded terminal dimensions, disconnect cleanup, and startup cleanup of orphaned terminal containers. This WebSocket workload terminal is separate from the restricted app-scoped SSH terminal on TCP 8023; SFTP remains transfer-only. The Flutter client now uses the MIT-licensed xterm2 terminal emulator with ANSI/VT rendering, interactive keyboard input, scrollback, selection and automatic PTY resize. Full-screen application compatibility still depends on the utilities and terminal support present in each runtime image. Real-host interactive, resize, and disconnect validation remain pending.

Android SSH remains unimplemented. Any future Android SSH terminal must satisfy these separate acceptance requirements:

- A separate, opt-in listener; never reuse HTTP 8000 or WebDAV 8081.
- Public-key authentication only for terminal access; private keys never leave the client.
- Key add/list/revoke operations, per-application authorization scopes, and auditable authentication events.
- A terminal session must execute inside the selected application's isolated workload, never in the hosting-agent or Android host process.
- No host shell, Podman socket access, cross-application filesystem access, or port forwarding from a terminal session.
- Connection and idle-session limits, process-tree cleanup, bounded output, command/session timeouts, and clean shutdown.
- Optional Tailscale-only binding/policy; no Cloudflare Quick Tunnel exposure.
- The Linux implementation is delivered by the separate Hosting Agent. Android terminal execution requires a separately validated Android process/runtime adapter and must not claim Linux/container isolation.

Do not advertise SSH terminal availability until the session isolation and lifecycle tests pass on the target platform.

## 9. Application gateway, domains and HTTPS

The gateway is separate from the management API listener and routes only to registered application ports bound to loopback. It must not proxy arbitrary user-supplied destinations.

Initial exposure modes:

- Private device-only.
- Private LAN, explicitly enabled.
- Tailscale-only, explicitly enabled.
- Custom domain through a separately configured ingress provider.
- Public exposure only through an explicitly configured and authenticated tunnel/provider.

Domain ownership verification is required before certificate issuance or public routing. HTTPS private keys are stored in app-private encrypted storage, never in app settings JSON or logs. Certificate issuance/renewal failures must leave the previous valid route intact.

Cloudflare integration must reuse an explicit tunnel capability with narrow origin routing; it must not silently route all PocketLink API traffic or publish port 8000. Tailscale exposure must use the user's existing access policy and must not bypass host authentication for management endpoints.

The Android implementation must validate whether the gateway can bind the requested ports and whether background lifecycle permits it. Unsupported exposure modes remain disabled with a clear explanation.

## 10. Configuration, data and secrets

- Environment variable names must match a strict identifier grammar and have size/count limits.
- Secret values are write-only in management APIs. Responses expose names and whether a value is configured, never the value.
- Store secrets encrypted using Android Keystore-backed encryption on Android; use an OS-backed secret store or protected file/key integration on Linux.
- Never store plaintext secrets in SharedPreferences, logs, crash reports, exported backups, or build cache.
- Persistent application data is separate from immutable release artifacts.
- Backups include app metadata and selected persistent data; secret export is opt-in and separately protected.
- Restore validates paths and application IDs before writing any data.

## 11. Management API proposal

All management routes require the existing Host authentication and network access policy. Request/response schemas must be versioned before public release. These are proposed routes, not implemented endpoints until listed in the capability manifest.

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/hosting/status` | Host hosting readiness, platform and resource summary |
| GET/POST | `/api/hosting/apps` | List/create applications |
| GET/PATCH/DELETE | `/api/hosting/apps/{id}` | Read/update/delete app metadata |
| POST | `/api/hosting/apps/{id}/deployments` | Queue a deployment |
| GET | `/api/hosting/apps/{id}/deployments` | Deployment history |
| GET | `/api/hosting/deployments/{id}` | Deployment state and safe metadata |
| POST | `/api/hosting/deployments/{id}/cancel` | Cancel a build/deployment |
| POST | `/api/hosting/apps/{id}/start` | Start active release |
| POST | `/api/hosting/apps/{id}/stop` | Stop app |
| POST | `/api/hosting/apps/{id}/restart` | Restart app |
| POST | `/api/hosting/apps/{id}/rollback` | Activate a retained release |
| GET | `/api/hosting/apps/{id}/logs` | Bounded, redacted log tail |
| GET/PUT | `/api/hosting/apps/{id}/environment` | Write-only secret configuration |
| GET/PUT | `/api/hosting/apps/{id}/resources` | Resource policy |
| GET/PUT | `/api/hosting/apps/{id}/domains` | Private routes and custom domains |
| GET/POST | `/api/hosting/runtimes` | Runtime availability and installable packs |
| POST | `/api/hosting/runtimes/{id}/install` | Install a verified runtime pack |
| GET | `/api/hosting/metrics` | Aggregate host/app metrics |

Use HTTP 202 for accepted asynchronous jobs, 409 for invalid state transitions/conflicts, 413 for size/quota rejection, 422 for invalid configuration, and 503 when the required platform runtime is unavailable. Never return stack traces, secrets, filesystem absolute paths or raw process environments.

## 12. Dashboard requirements

The Hosting module includes:

- Overview: host readiness, running apps, resource pressure, recent deployments and failures.
- Applications: status, runtime, source, active release, exposure and resource summary.
- Create flow: source selection, runtime detection, build/start configuration, resource policy and private-by-default exposure.
- Application detail: deployments, logs, environment, domains, persistent data, metrics, backup and settings.
- Runtime manager: installed/available/installable status, version, ABI, size, verification and uninstall eligibility.
- Build activity: stage, elapsed time, bounded log output, cancel and actionable failure.
- Deployment history: immutable commit/artifact references, health result and rollback.
- Settings: build concurrency, cache budget, workspace quota, retention, notification and background behavior.

Use existing PocketLink visual primitives and navigation patterns. Do not redesign unrelated screens or add an unbounded live log stream.

## 13. Advanced services

These are part of the target but must be added only after the core process and security model is proven:

- SQLite support as an app-local database first.
- PostgreSQL and Redis as optional platform services only where the host can safely run and maintain them.
- Background workers and scheduled tasks with separate resource quotas.
- Private app-to-app networking with explicit allow rules.
- Templates from a curated, integrity-checked catalog.
- Deployment webhooks with signature verification and replay protection.
- Notifications for build failures, crashes and certificate expiry.
- Request, bandwidth and uptime analytics with bounded retention.
- Backups and restore drills.
- Restricted per-app diagnostics console; no unrestricted host shell.
- MCP tools for read status/listing and approval-gated deploy/start/stop/rollback/domain changes.

Do not install a database server, cache daemon or runtime merely because an app manifest requests one. Service installation is a separate owner-approved operation.

## 14. Test and validation strategy

### Unit tests

- Slug, environment, source URL, command and resource-policy validation.
- ZIP path traversal, symlink and archive-bomb rejection.
- Git credential redaction and URL normalization.
- Runtime pack checksum, ABI and extraction validation.
- State transition and idempotency rules.
- Cache key separation and active-artifact retention.
- Log redaction, truncation and rotation.
- Release activation/rollback transaction behavior.
- Domain normalization and route allow-list validation.

### Integration tests

- Create/list/update/delete app.
- Import safe and unsafe archives.
- Build success, build failure, timeout and cancellation.
- Start/stop/crash/restart and host process recovery.
- Health-check-gated activation and rollback.
- Authenticated API enforcement and rate limiting.
- Private-by-default route behavior.
- Existing file, media, WebDAV, DLNA and MCP regressions.

### Device tests

- arm64 runtime compatibility on a physical Android 11+ device.
- Low-memory behavior with existing media services active.
- Screen-off, Doze, network change and host service restart.
- Storage pressure and cache eviction.
- Process cleanup after force-stop and reboot.

### CI

Run focused hosting tests when hosting code changes, plus existing native unit tests and Flutter analysis/tests for touched client code. Run Android build validation for native/plugin changes. Preserve existing Android and Linux AppImage release jobs. Do not add instrumentation suites to every routine CI run if they materially increase the normal feedback loop; keep them as an explicit validation lane.

## 15. Delivery sequence and completion gates

1. **Foundation:** domain models, persistence, platform adapter contract, validation, diagnostics and API tests.
2. **Static hosting:** app registry, static artifact serving, private routes and full lifecycle. This proves gateway and release semantics without native runtime packs.
3. **Runtime pack manager:** verified, ABI-specific install/inspect/remove and capability reporting.
4. **Go:** verified target binary execution and/or bounded source build strategy.
5. **Node.js:** Android-compatible runtime pack, package manager and native-module compatibility tests.
6. **Python:** Android-compatible interpreter, venv and wheel compatibility tests.
7. **PHP:** Android-compatible CLI/FPM execution and extension compatibility tests.
8. **Git/ZIP/local deployment:** source acquisition, credentials, validation and build pipeline.
9. **Release operations:** history, staging, health checks, rollback and retention.
10. **Gateway/domains/HTTPS:** private routing first, then explicitly configured LAN/Tailscale/provider ingress.
11. **Operations:** metrics, notifications, backup/restore, workers and schedules.
12. **Templates/MCP/Linux backend:** after core security and process lifecycle are validated.

A runtime is complete only when a real sample application builds or imports, starts, passes a health check, serves requests, stops cleanly, restarts after host recovery, and has automated tests on the advertised ABI. No placeholder success states.

A milestone is complete only when its tests pass, its API contract and capability manifest are synchronized, documentation is updated, and existing PocketLink regression checks pass. The complete feature is not complete until every required runtime and deployment workflow above passes these gates.

## Telegram bot workload

Telegram bots are a first-class workload type, distinct from websites. The application registry stores `workload_type=telegram_bot` separately from the selected language runtime. Existing records migrate additively to `workload_type=web`; no application records are dropped.

The intended bot deployment modes are:

- **Long polling:** the bot initiates outbound requests to Telegram and receives updates without an inbound public endpoint. This is the preferred first mode for private PocketLink hosts.
- **Webhook:** Telegram sends updates to a verified HTTPS endpoint. This requires a working public ingress route, secret-token validation, request-size/rate limits and webhook lifecycle management.

A bot runtime is not available merely because a draft is labelled Telegram bot or a language runtime is selected. Execution requires a proven runtime adapter, per-app process supervision, crash recovery, bounded logs, secret storage for bot tokens, persistent app data, graceful shutdown and host lifecycle handling. Bot tokens must be write-only secrets, never source labels, ordinary environment echoes or logs.

The first bot milestone should be Python long-polling on a validated host backend, followed by Node.js and webhook support only after the runtime and ingress layers pass their own security and availability gates. Android must not promise 24/7 operation: foreground-service, Doze, OEM background limits, force-stop and reboot recovery must be explicit in status. Linux process supervision is a separate backend.

Current implementation: the workload type can be selected and persisted on an application draft. No Telegram API client, bot process, polling loop, webhook endpoint, runtime execution or secret management is implemented yet.

## 16. Current implementation status

Implemented foundation on `testing-ground`:

- Native runtime/source/state/workload models and bounded environment/resource validation.
- Persistent web/Telegram-bot workload metadata, including an additive schema migration that defaults existing applications to web.
- Persistent application metadata registry in a dedicated app-private SQLite database.
- Authenticated list/create/detail/delete API for application records.
- Authenticated multipart ZIP deployment for static applications, immutable release extraction, SQLite release history and active-release selection.
- Authenticated static asset serving under `/api/hosting/apps/{id}/site/{path}` with canonical-path containment, MIME mapping, `nosniff`, private no-store caching and HEAD support.
- Retained release history with active-release indicators and authenticated rollback to a previously installed release.
- App deletion removes its release metadata and app-private release files.
- Capability-manifest entry that explicitly limits the advertised feature to registry operations.
- Flutter Application Hosting screen for creating, listing and deleting draft records.
- Authenticated per-application workspace console with bounded `help`, `pwd`, `ls`, `find`, `cat`, `head`, `tail`, `stat`, `mkdir`, `touch` and `write` operations. Filename search is limited to 1,000 visited entries, 100 results and 12 directory levels. It is a file-management console, not a shell; it never executes uploaded code or starts processes.
- Per-application environment secret storage encrypted with an AES-256-GCM key held by Android Keystore. Secret files are stored under Android no-backup storage, bound to the application ID as authenticated additional data, and never returned by the API; clients receive secret names only. Values are limited by the existing environment validation policy and can be replaced or deleted.
- Bounded ZIP archive installer that extracts an untrusted static site into an immutable release directory without executing it.
- Checksum-pinned, ABI-specific runtime-pack staging primitive with bounded archive/expanded sizes, path-conflict and traversal rejection, and app-private staging. Staged entrypoints are deliberately not marked executable because Android blocks direct execution from writable app-home storage. It does not execute a pack or mark a runtime available.
- Static release asset resolver with canonical-path containment, traversal/backslash rejection, readable-file checks, and MIME mappings for common web assets.

Android-specific remaining work: trusted runtime-pack catalog and download sources, runtime version probes, Go/Node.js/Python/PHP execution, build execution, process lifecycle, Git/local source acquisition, general-purpose reverse proxy, custom domains, HTTPS integration for hosted apps, secret injection into runtime processes, hosted-app backups, workers and templates. ZIP static deployments are the only working Android deployment type. Static content is served only through the authenticated native API listener; it is not publicly exposed or independently domain-routed. The dashboard explicitly labels unavailable operations. A runtime identifier accepted on draft creation is metadata only and does not mean that runtime is installed or executable. The separate Linux Hosting Agent has its own implemented dynamic-runtime, SFTP, resource-limit, deployment and monitoring capabilities; see the Linux progress section below.

The foundation has not been declared production-ready until native and Flutter CI checks pass. Keep the capability manifest truthful throughout delivery.

### Environment secret storage

The authenticated routes `GET /api/hosting/apps/{id}/secrets`, `POST /api/hosting/apps/{id}/secrets` and `DELETE /api/hosting/apps/{id}/secrets/{key}` manage per-application environment secrets. Reads return key names only; plaintext values are never returned to the client. Secret names and values use the shared environment validation limits (128 entries, 16,384 characters per value and 256 KiB aggregate). Updating an existing key replaces its value.

On Android, values are encrypted with AES-256-GCM using a non-exportable Android Keystore key. The application ID is authenticated additional data, and encrypted files are kept in `noBackupFilesDir` so a device restore cannot silently restore ciphertext without its Keystore key. Removing an application removes its secret file. Plaintext is available only through the internal secret-store interface; no current runtime adapter consumes or injects these values yet.

### Workspace console and SSH/SFTP status

The Android host exposes an authenticated workspace console at `POST /api/hosting/apps/{id}/terminal`. Each application receives an app-private workspace under `filesDir/hosting/{appId}/workspace`. The command set is deliberately allow-listed: `help`, `pwd`, `ls`, `find`, `cat`, `head`, `tail`, `stat`, `mkdir`, `touch` and `write`. Text reads and writes are limited to 32 KiB; `head` and `tail` display at most 20 lines; directory listings are limited to 200 entries. Paths are relative, canonicalized and checked against the application workspace. Symlinks resolving outside the workspace are rejected.

The console does not invoke a shell, execute build scripts, run uploaded code, or provide process execution. Android capability reporting therefore returns `interactive_shell=false`, `process_execution=false`, `ssh=false` and `sftp=false`. The Flutter dashboard displays the host's reported reason when SSH is unavailable.

Android SSH/SFTP is not implemented. The separate Linux Hosting Agent does provide an opt-in SFTP service with independently jailed accounts, read-only-by-default access, password authentication and no shell, exec, SCP, PTY or forwarding. That service is not yet a per-application SFTP endpoint and does not make Android hosting SSH-capable. See `hosting/linux/README.md` for its isolation and operational limits.

### Static archive installer

The `StaticSiteArchiveInstaller` accepts only an archive already staged in app-private storage, extracts into a fresh per-release staging directory, verifies a root `index.html`, and atomically promotes the completed tree into an immutable release directory. It does not execute imported files. The authenticated deployment route accepts multipart form data with a `file` field, enforces the 32 MiB upload limit, installs the archive, persists release metadata, and selects the new release.

Current enforced limits are 32 MiB compressed archive, 128 MiB expanded content, 32 MiB per file, 2,000 entries, 240 path characters, and a maximum 100:1 declared compression ratio. It rejects absolute paths, traversal segments, backslashes, NULs, drive-qualified paths, duplicate entries, file/directory path conflicts, invalid identifiers, missing root index files, and attempts to overwrite an existing release. Extraction is streamed with a fixed 32 KiB buffer and failed staging directories are removed.

### Static asset resolver

`StaticSiteFileResolver` resolves a requested asset only within a selected release directory. It rejects dot-segment traversal, backslashes, NULs, overlong paths, unreadable/missing files and canonical paths that escape the release root (including symlinks resolving outside it). It maps common HTML, CSS, JavaScript, JSON, image, font, audio and video extensions to explicit content types and defaults unknown extensions to `application/octet-stream`.

The resolver is wired to authenticated GET/HEAD requests at `/api/hosting/apps/{id}/site/{path}`. The route selects the active release from the dedicated release database and serves only files that remain within that release directory. The route uses `Cache-Control: private, no-store` and `X-Content-Type-Options: nosniff`. The static app itself is not a separate unauthenticated website, and no custom-domain, public-tunnel or reverse-proxy route is created.


### Android runtime backend decision matrix

The Android and Linux backends are separate execution targets. A Linux/glibc runtime archive is not an Android runtime, and an Android-compatible shared library is not a drop-in Linux executable.

| Runtime | Android implementation direction | Current status and hard constraints |
| --- | --- | --- |
| Node.js | Investigate an Android/Bionic build embedded as APK-packaged native libraries, with a JNI lifecycle adapter and a managed event loop. | Not supported yet. Upstream Node.js documents Android as experimental. Do not ship a CLI binary extracted into app data or assume desktop npm native modules will work. |
| Python | Embed `libpython` and the standard library as APK-packaged native libraries/assets; invoke through JNI and the Python embedding API. | Not supported yet. Python's Android documentation specifies embedded mode; there is no standalone Python executable/REPL model. Android subprocess use is officially unsupported and `multiprocessing` is unavailable. |
| Go | Investigate a Go Android shared-library adapter (for example, a generated AAR/JNI bridge) with an explicit PocketLink server interface. | Not supported yet. `gomobile bind` creates an Android library for Go packages; it is not a generic launcher for arbitrary Go `main` programs. Build compatibility and network server lifecycle must be proven. |
| PHP | Investigate PHP's embedded SAPI compiled for Android/Bionic and called through JNI, with a PocketLink-owned request/response bridge. | Not supported yet. PHP documents an embed SAPI, but an Android build, extension ABI, request isolation and server integration are not yet validated. |

These are engineering directions, not commitments that upstream desktop distributions can be installed unchanged. Each runtime needs an ABI-specific APK-packaged native implementation, compatible dependent libraries, a verified version probe, bounded memory/CPU/request execution, cancellation and clean shutdown, plus an on-device integration test. Dynamic extensions and package installation must be constrained to compatible prebuilt artifacts; do not execute build outputs from writable app storage.

On Linux, a separate backend can use native executable runtimes and OS process supervision. It still needs per-app filesystem/network boundaries, resource limits, environment-secret handling, process-group cleanup and explicit capability reporting. Do not claim container-grade isolation unless a real isolation mechanism is enabled and tested.

### Android runtime execution constraint

The runtime-pack installer is a **verified staging mechanism**, not an executable runtime installer. PocketLink targets modern Android (API 30+). Android's target-SDK W^X policy prevents an app targeting API 29 or higher from directly invoking `execve()` on binaries extracted into its writable app-private home directory. Setting the POSIX executable bit does not bypass this restriction.

Consequences for the hosting roadmap:

- Never advertise a staged pack as installed, runnable, or available merely because extraction and SHA-256 verification succeeded.
- Do not lower PocketLink's target SDK or weaken its security posture to make arbitrary downloaded executables run.
- A viable Android runtime backend must use code delivered in the APK's native-library area, or an embedded runtime invoked through JNI. Its packaging, update, ABI, linker, and lifecycle behavior must be validated on physical Android 11+ devices; see the runtime backend decision matrix above.
- Python's supported Android integration is embedded mode; a conventional desktop-style `python` executable cannot be assumed.
- Runtime-specific package managers, native extensions, subprocess behavior, and app-data execution restrictions require separate compatibility tests.
- The current app-private installer remains useful for integrity-checked staging and inspection, but it is not the final runtime installation path.

The Linux backend may use a different process-launch strategy and must be implemented and validated independently. Android and Linux runtime capability reporting must remain platform-specific.


## 12. Implemented public GitHub static-site source (Android)

The Android host now supports deployment from a **public GitHub repository** for applications created with runtime `static` and source type `git`.

- Endpoint: `POST /api/hosting/apps/{id}/deployments/github`
- JSON body: `{"repository_url":"https://github.com/owner/repository","branch":"main"}`
- Only HTTPS `github.com` repository URLs are accepted. Credentials, custom ports, query strings, fragments, private repositories and non-GitHub hosts are rejected.
- The downloader uses bounded connect/read timeouts, a 32 MiB compressed archive limit, a 128 MiB expanded limit, a 32 MiB per-file limit, at most 2,000 entries, and a short redirect allowlist.
- The codeload wrapper directory is removed only after validating a single safe repository root. The existing ZIP installer then performs its own path, duplicate, size, compression-ratio and root `index.html` checks.
- Deployment uses the existing immutable release manager, activation, retention and rollback path. Temporary archives are deleted after use.
- Repository contents are **not executed**. This feature deploys static files only; it does not run build scripts or install dependencies.
- UI: static Git applications expose a GitHub deployment action and share deployment history/rollback with ZIP deployments.

The feature does not yet provide Git polling/webhooks, private-repository authentication, source credentials, build pipelines, or application runtime execution.


## Linux hosting agent progress (separate backend)

The standalone Linux agent under `hosting/linux/` now contains a rootless Podman workload runner for Node.js and Python websites and Telegram bot processes, in addition to the existing static-site deployment path.

Implemented in this revision:

- Dynamic ZIP deployment and public GitHub source deployment for Node.js, Python, Go, PHP, Bun and Deno workloads. Signed GitHub push webhooks now support branch-filtered deployment and delivery deduplication.
- Dependency installation in short-lived rootless build containers with bounded memory, CPU and PID limits.
- Workload start, stop, restart, status and bounded log APIs.
- Runtime secret decryption only at launch; secrets are passed through a mode-0600 environment file and remain write-only through the API.
- Runtime containers use the dedicated rootless runner identity inside a keep-id user namespace, a read-only root filesystem and source mount, a separate writable per-application `/data` volume, dropped capabilities, no-new-privileges, a separate network namespace, bounded memory/CPU/PIDs, and a no-exec temporary filesystem. Persistent data survives restart, redeploy and rollback; application deletion removes it.
- Website containers publish an ephemeral loopback-only host port. Caddy provides optional public domain routing and automatic ACME TLS; static sites are reverse-proxied to the agent.
- Static ZIP/GitHub deployment, release history, rollback and hardened static asset serving remain available.

Host setup is intentionally explicit. The agent requires a dedicated unprivileged host account running the rootless Podman socket, a shared host data bind mount, and a matching socket group. The Podman socket is a high-trust control boundary and must never belong to root or a general-purpose account. Caddy requires public DNS pointing to the host and inbound TCP 80/443. See `hosting/linux/README.md`.

Current runtime contract: Node.js/Bun source must include `package.json` with `scripts.start`; Deno source must include `main.ts`; Python websites must include `main.py`; Go source must include `go.mod` and `main.go`; PHP websites must include `index.php` or `public/index.php`. Python bots use `bot.py` or `main.py`; Go bots use `go.mod` and `main.go`; PHP bots use `bot.php` or `main.php`; Deno bots use `bot.ts` or `main.ts`. Web processes must bind `0.0.0.0:$PORT` (8080). Telegram bot code must implement its own Telegram polling or webhook behavior and read its token from an environment variable. The platform supervises the process; it does not generate bot logic.

The Linux Hosting Agent now exposes a separate restricted SSH terminal on TCP 8023 (SFTP remains TCP 8022). SSH uses app-scoped OpenSSH public keys, persistent host-key pinning, and the application slug as the SSH username. It accepts interactive PTY shell sessions only; password authentication, command/exec requests, SFTP/SCP subsystems, TCP/UNIX forwarding, agent forwarding and X11 forwarding are disabled. Each connection attaches to a disposable, network-isolated Podman terminal container with the same bounded resources and workspace/data mounts as the WebSocket terminal. The listener is published on loopback by default; set `POCKETLINK_SSH_TERMINAL_PUBLISH_ADDRESS` to a specific trusted interface when remote clients must connect, and protect the port with firewall/Tailscale policy. Register and revoke keys using `GET/POST/DELETE /api/apps/{id}/terminal/ssh-keys`; connect with `ssh -p 8023 <app-slug>@<host>`. Each app can register up to 50 public keys. The host key fingerprint is reported by `/api/capabilities`. The listener is distinct from both the browser/WebSocket terminal and the transfer-only SFTP service. End-to-end validation of terminal session startup, resize, disconnect cleanup, stale-session recovery, configurable health probes, and real hosting behavior on a Linux host with rootless Podman, public DNS, ACME reachability and real client connections remains outstanding. SFTP currently provides separate account-isolated home directories; it is not an application-directory SFTP mount. Private GitHub archive deployment, scheduled actions, independent workload metrics collection, resource-alert evaluation, and full Linux application backup/restore are implemented. Linux backups include application metadata, encrypted secrets/webhook credentials, app-scoped SSH public-key registrations, deployment and build history, schedules, workload source and persistent `/data`; restore requires the original hosting encryption key, refuses to overwrite an existing application or storage, and restores dynamic workloads stopped with schedules disabled. The Linux agent exposes persistent per-app data at `/data` and bounded metrics history/alerts; these features still require validation on the user's production host. Flutter includes a separate secure Linux-agent connection panel for app creation, ZIP/GitHub deployment, lifecycle/runtime logs, persisted build history, encrypted environment-secret management, GitHub webhook setup, scheduling, resource limits, SSH terminal key management and SFTP key management. Public push delivery requires `POCKETLINK_GITHUB_WEBHOOK_DOMAIN` and dedicated DNS; only the signed webhook route is exposed through Caddy. This code has not yet been validated against the user's production host. Do not claim production deployment or complete cross-platform hosting until those checks pass.


### Android static-site backup and restore

The Android host supports authenticated backup export and restore for an application's active static release:

- `GET /api/hosting/apps/{id}/backup` streams a ZIP backup of the active static release. The response includes `X-PocketLink-Backup-Files` and `X-PocketLink-Backup-Expanded-Bytes` metadata headers.
- `POST /api/hosting/apps/{id}/backup` accepts a multipart `file` field containing a ZIP backup and restores it as a new immutable deployment. The previous active release remains available through the existing rollback history.
- Flutter clients can call `downloadHostedApplicationBackup(appId:, savePath:)` and `restoreHostedApplicationBackup(appId:, archivePath:)`.

The backup contains the active release's regular files only. It excludes app secrets, registry metadata, persistent writable application data, runtime packs, logs and credentials. It rejects symbolic links and special files, requires a root `index.html`, limits the archive to 32 MiB, expanded content to 128 MiB and file count to 2,000. Restore passes through the existing bounded static archive installer; imported content is never executed.

This is static-release backup/restore, not a complete application backup system. It does not back up dynamic runtime state, application data volumes, secrets, schedules, or Linux-agent workloads. The export is streamed from app-private cache storage and is removed when the response stream closes. Users should store downloaded backups outside the device's cache and verify that the downloaded file is retained before deleting an older backup.

## Reference-project adaptation backlog

See [Reference Adaptation Backlog](REFERENCE_ADAPTATION_BACKLOG.md) for the tracked PlinkNext/HomeDroid feature matrix, implementation priorities, acceptance gates, compatibility invariants and licensing constraints.


## Per-application SQLite databases

The Linux Hosting Agent provides authenticated `GET /api/apps/{id}/databases`, `POST /api/apps/{id}/databases`, and `DELETE /api/apps/{id}/databases/{name}` operations for deployed dynamic workloads. Database names must start with a lowercase letter and contain only lowercase letters, digits, underscores, or hyphens (up to 48 characters); each database is stored as `/data/databases/{name}.sqlite3` inside that application's persistent data directory. Files are created with owner-only permissions, and the manager rejects symbolic-link storage paths. Listing reports names, file sizes, and modification times without exposing filesystem paths or database contents. Deletion is refused while the workload is running and requires the workload runner to confirm its stopped state. Static websites are not eligible. These are app-owned SQLite files, not access to PocketLink's internal hosting registry. The browser Explore → Database Manager uses the authenticated Host proxy; PostgreSQL and MySQL services are not provided. The same manager also provides `POST /api/apps/{id}/databases/{name}/query` for read-only SQL inspection. Only single-statement `SELECT` and `WITH` queries are accepted; SQLite opens the file in read-only mode and an authorizer denies writes and schema changes. Each query is limited to 2 seconds, 100 rows, 4,096 query characters and 256 KiB of serialized results. BLOB values are returned as at most 4 KiB of hexadecimal data with a truncation flag. This is an inspection console, not a migration or SQL administration interface. The authenticated `GET /api/apps/{id}/databases/{name}/schema` endpoint provides a read-only table/column browser. It returns up to 100 user tables and 200 columns per table, including declared type, primary-key/not-null flags and default values. Schema inspection is limited to 2 seconds and uses a narrowly scoped SQLite authorizer that permits only `PRAGMA table_info` for table names discovered in that database.


The Flutter hosting panel includes a read-only table browser. It loads the bounded schema endpoint, then reads a selected table using a quoted identifier and `SELECT ... LIMIT 100` through the existing read-only query endpoint. Results remain subject to the API's 2-second execution deadline and 256 KiB response cap. No write or arbitrary SQL editor is exposed by the table browser.
## Linux workload resource monitoring

The Linux Hosting Agent exposes an authenticated point-in-time sample at `GET /api/apps/{app_id}/metrics`. It reads the active workload's rootless Podman statistics without starting, stopping, or mutating the workload. The response includes CPU percentage, memory usage/limit/percentage, network receive/transmit bytes, block read/write bytes, process count, and a Unix sample timestamp. Fields unavailable from the installed Podman version are returned as `null`; a stopped workload returns `available: false`. A Podman/agent failure returns HTTP 503 rather than fabricated zero values.

Available samples returned by `GET /api/apps/{id}/metrics` are persisted and can be read from `GET /api/apps/{id}/metrics/history?limit=100&since=UNIX_SECONDS`. History is newest-first and bounded to 1,440 samples per application; a request can return at most 1,000 rows. Unavailable/stopped samples are not stored. Sampling is request-driven: a monitoring client must poll at a moderate interval. The agent does not yet run an independent collector or alerting service. The existing container CPU, memory, and PID limits remain the enforcement mechanism. Android static hosting does not expose this Linux endpoint and does not claim per-application process resource enforcement.


## Linux Hosting Agent per-application resource limits

The Linux Hosting Agent supports authenticated `GET /api/apps/{id}/resource-limits`, `PUT /api/apps/{id}/resource-limits`, and `DELETE /api/apps/{id}/resource-limits` for dynamic workloads. JSON values are `memory_mib`, `cpu_cores`, and `pids`. Limits are persisted per application, validated against host-wide workload ceilings, and applied by rootless Podman on the next start, redeploy, or restart. Existing applications without an override retain configured host defaults. DELETE removes the override and restores the current host defaults without interrupting a running workload. This API belongs to the Linux agent on port 8090; it does not add resource enforcement to Android hosting.
