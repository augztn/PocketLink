# PocketLink Reference Adaptation Backlog

**Status:** Tracked implementation backlog; not a claim that the listed work is complete.
**Working branch:** `testing-ground`
**References reviewed:** [PlinkNext](https://github.com/nightx24/PlinkNext) and [HomeDroid](https://github.com/sudiptacmd/homedroid).

This backlog records ideas and capabilities worth adapting to PocketLink. It does not authorize copying source code, replacing existing PocketLink services, or changing protected branches. Adapt behavior to PocketLink's architecture and preserve its existing host, media, network, and authentication paths.

## Compatibility invariants

- Keep the existing PocketLink native HTTP/API service on port `8000`.
- Keep the standalone Linux Hosting Agent separate on port `8090`.
- Do not replace WebDAV, DLNA, media indexing/playback, Tailscale, Cloudflare, MCP, or Local AI implementations with reference-project code.
- Keep Android and Linux as separate execution backends. Linux binaries and containers are not Android runtime packs.
- Android baseline remains Android 11 or newer. Do not weaken Android executable-memory or app sandbox protections to enable runtime execution.
- Keep capability responses truthful. A draft's runtime label is not proof that a runtime can build or execute.
- Keep deployments private until an explicit domain/ingress configuration is saved.
- Never expose plaintext secrets through list, detail, log, or diagnostics endpoints.

## Adaptation matrix

| Capability | Reference value | PocketLink status | Next action |
|---|---|---|---|
| Host dashboard and module navigation | PlinkNext | Existing PocketLink host UI; adaptation should be selective | Reconcile module navigation only where a concrete usability gap exists |
| Cloudflare tunnel and pairing diagnostics | PlinkNext | Existing PocketLink Cloudflare/Tailscale paths | Improve diagnostics and state reporting without replacing tunnel services |
| WebDAV and media metadata | PlinkNext | Existing PocketLink WebDAV/media services | Validate client interoperability and metadata correctness |
| Backup scheduling and archive validation | PlinkNext | Not confirmed complete in this hosting slice | Design backup/restore for hosting data and encryption keys |
| Static ZIP deployment | HomeDroid-style hosting | Implemented on Linux agent | Retain tests and immutable release/rollback semantics |
| Public GitHub deployment | HomeDroid-style hosting | Implemented for public repositories | Add signed push webhook and branch-pinned auto-deploy |
| Node.js workloads | HomeDroid-style hosting | Implemented on Linux rootless Podman | Validate on a real supported Linux host |
| Python workloads | HomeDroid-style hosting | Implemented on Linux rootless Podman | Validate wheels, startup, shutdown and bot examples on host |
| Telegram bot workload metadata/execution | Both concepts, distinct purposes | Linux agent can supervise user-supplied Node/Python bot source; it does not generate bot logic | Add explicit polling/webhook examples and operational health checks |
| Go runtime | HomeDroid | Implemented in Linux agent; host validation pending | Validate static binary build, startup, shutdown and sample server on host |
| PHP runtime | HomeDroid | Implemented in Linux agent; PHP CLI server is low-concurrency | Validate entrypoints and decide whether FPM is required for target load |
| Bun and Deno | HomeDroid | Implemented in Linux agent; host validation pending | Validate pinned images, dependency cache, build/start and bot examples on a real host |
| GitHub push webhook | HomeDroid | Implemented for configured public repositories; SQLite-backed single-process worker | Dedicated Caddy webhook-only hostname and single-worker deployment requirement |
| Configurable build pipelines | HomeDroid | Versioned `.pocketlink/pipeline.json` with runtime-specific allow-listed install/test/build/compile/cache operations; arbitrary shell rejected; last 20 build results persist bounded output | Add build cancellation and host-test each pipeline |
| Release history and rollback | HomeDroid-style hosting | Static and dynamic history/rollback APIs; last 10 dynamic source snapshots retained and prior active release restored when new startup fails | HTTP readiness checks gate dynamic promotion; last 20 build runs persist bounded success/failure output; host recovery tests remain |
| Domain routing and HTTPS | HomeDroid | Caddy integration exists but live DNS/ACME validation is outstanding | Add domain ownership verification, safe reload and certificate failure reporting |
| Flutter dashboard to Linux agent | PocketLink integration requirement | Integrated: secure endpoint/token pairing, capability-aware app creation, ZIP deployment, lifecycle/runtime logs, persisted build history, encrypted environment-secret management and GitHub webhook setup | Validate remote access through private HTTPS ingress and test on a real Linux host |
| SSH/SFTP | HomeDroid | Missing | Implement restricted per-app SFTP only after enforceable identity/filesystem isolation and audit controls |
| Private GitHub repositories | HomeDroid-style deployment | Missing | Add narrowly scoped credentials with encrypted storage and redacted diagnostics |
| Production host operations | PocketLink deployment requirement | Not performed | Run host-level Podman, cgroup, DNS, Caddy, TLS, backup and recovery acceptance tests |

## Ordered implementation plan and acceptance gates

### P0 — Deployment integrity and source automation

1. GitHub webhook registration now generates a one-time signing secret stored encrypted in the webhook table; configure the matching GitHub webhook URL and secret manually.
2. `X-Hub-Signature-256` is validated against the exact raw request body using constant-time comparison.
3. The endpoint accepts only push events for the configured repository and branch; unexpected repositories and invalid signatures are rejected, and other branches are ignored.
4. `X-GitHub-Delivery` identifiers are deduplicated in SQLite. Failed deliveries can be retried by GitHub using the same delivery ID.
5. A SQLite-backed single-process worker claims queued jobs after the webhook response, persists processing/completed/failed states, deduplicates deliveries, and requeues interrupted jobs on startup. History is bounded to 500 completed/failed deliveries per app. Validate crash recovery and GitHub retries on a real host.
6. Keep public GitHub archive acquisition restricted to HTTPS GitHub/codeload hosts and bounded downloads.

**Acceptance:** invalid signatures never trigger network fetch/build; wrong branch/repository never deploy; duplicate delivery IDs are idempotent; worker failures remain visible; no secret appears in API responses or logs.

### P1 — Runtime expansion on Linux

1. Go support now uses a pinned major/minor builder image, a `go.mod` + `main.go` contract and a static binary; host-level compatibility and image-digest pinning remain to be validated.
2. PHP support now validates `index.php`/`public/index.php` for websites and `bot.php`/`main.php` for bots. The built-in PHP server is a low-concurrency mode; evaluate FPM before production/high-throughput use.
3. Bun and Deno now have separate images, source contracts, capability flags and tests. Validate image availability and runtime behavior on the supported Linux host.
4. Keep build and runtime images distinct where practical. Pin major/minor versions and allow controlled upgrades.
5. Add runtime-specific capability fields. A runtime is available only when its image can be pulled and the runner can execute its validated contract.

**Acceptance:** each runtime has build validation, sample workload tests, bounded resources, clean stop/restart, bounded logs, secret injection tests and an explicit unsupported-feature list. No runtime is advertised merely because its image name is configured.

### P2 — Build pipeline and release model

1. A versioned `.pocketlink/pipeline.json` now selects runtime-specific allow-listed build/test operations; no arbitrary shell command is accepted.
2. Node/Bun dependency install, optional tests/build and production pruning; Go test/compile; Python dependency install/bytecode validation; Deno dependency cache/tests; and PHP entrypoint validation are implemented as named operations.
3. Bound duration, memory, CPU, PIDs, output size and artifact size; build cancellation now signals the active build, kills its named rootless Podman container, records `cancelled`, and removes temporary source files. Cancellation is available only while a build is running.
4. Pipeline configuration is versioned and validated; persistent build logs, source commit, runtime image digest and detailed build status remain outstanding.
5. Promote only after the replacement process starts successfully. The previous dynamic release remains active until startup succeeds and is restarted if replacement startup fails; HTTP readiness checks are implemented for website workloads; deeper custom health probes and host recovery tests remain outstanding.
6. Roll back by selecting a previously verified release, not by rebuilding untrusted source.

**Acceptance:** failed builds do not replace the active release; cancellation removes temporary containers/files; logs are bounded and redact configured secrets; release metadata survives agent restart. Build cancellation has focused unit coverage; host-level interruption and recovery still require validation.

### P3 — Flutter integration and domain lifecycle

1. A typed Flutter client now connects to the separate Linux agent; do not route Linux-agent traffic through the Android port-8000 service as if it were the same API.
2. Endpoint/token pairing is implemented and stores credentials with Flutter secure storage.
3. Runtime capabilities drive app-creation choices; the UI reports connection/authentication errors and does not expose unsupported runtime choices.
4. Caddy obtains an ACME certificate for the dedicated webhook hostname and app domains, which verifies DNS control. The webhook hostname is path-restricted and cannot collide with an app domain.
5. Write Caddy configuration atomically, validate it before reload, and report reload/certificate errors.
6. Keep Caddy ingress on 80/443 and the management agent private on 8090. The optional `POCKETLINK_GITHUB_WEBHOOK_DOMAIN` exposes only `/webhooks/github/*`; all other paths return 404.

**Acceptance:** dashboard can list/create/deploy/control apps on a paired agent; token rotation/revocation works; domain ownership is proven; failed Caddy validation leaves the last valid config active.

### P4 — Restricted SSH/SFTP

Do not implement unrestricted SSH or a general host shell. First establish per-application OS identities or an equivalently enforceable isolation boundary. Then implement public-key-only authentication, key revocation, app-rooted SFTP, bounded sessions, connection limits, audit events, idle timeouts and shutdown cleanup.

**Acceptance:** traversal and symlink escape tests pass; a user cannot read another app or host files; revoked keys fail immediately; no shell/port-forwarding/tunnelling capability is granted; audit logs contain no private key material.

### P5 — PocketLink host/media adaptations

1. Improve Cloudflare/Tailscale connection diagnostics using existing service state.
2. Validate WebDAV behavior against Android file managers, VLC/Kodi/Jellyfin, desktop clients and Smart TVs.
3. Improve media metadata/indexing only where tests show a concrete compatibility gap.
4. Add hosting-aware backup/restore with explicit handling for the encrypted secret key and Caddy certificate state.
5. Keep media, networking and hosting service lifecycles independent so a hosting failure cannot prevent port 8000 or file/media services from starting.

## Licensing and provenance

- HomeDroid declares GPL-3.0. Any direct code adaptation must comply with its license and applicable distribution obligations.
- The PlinkNext repository did not expose a license in the reviewed root listing. Public visibility alone does not grant permission to copy its source.
- Prefer independent implementations based on documented behavior and PocketLink's existing interfaces unless source licensing and provenance have been verified.
- Credit the reference projects in documentation where their ideas materially informed an implementation. Do not copy project branding, assets or code without the required rights.

## Completion tracking

Update this document when a feature is implemented and tested. Use these statuses consistently:

- **Implemented:** code exists and focused automated tests pass.
- **Integrated:** the real PocketLink UI/API path is connected and tested.
- **Host-validated:** exercised on a supported real Linux host with the required OS services.
- **Production-ready:** operational, security, backup/restore and failure-recovery acceptance gates pass.

A feature must not be marked complete solely because its API model, UI label, Docker image, or documentation exists.
