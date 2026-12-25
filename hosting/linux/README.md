# PocketLink Linux Hosting Agent

A standalone Linux control plane for authenticated static website deployment. It runs as an unprivileged container and binds to loopback only. Put a TLS reverse proxy or private VPN in front of it.

## Install

Requirements: Linux x86_64/ARM64 and Docker Compose v2.

1. Copy .env.example to .env.
2. Generate a long random token, for example: `openssl rand -hex 32`.
3. Put that value in POCKETLINK_HOSTING_TOKEN and set file permissions to 600.
4. Run `docker compose up -d --build`.
5. Verify `curl http://127.0.0.1:8090/health`.
6. Check container readiness with `docker compose ps`; the health probe checks the API, persistent storage writability, and SQLite integrity when a database exists.

## API

All /api routes require `Authorization: Bearer TOKEN`. GET /api/capabilities returns the authenticated feature manifest; it advertises static hosting and public GitHub deployment, and explicitly reports dynamic runtimes, Telegram bots, custom domains and automatic HTTPS as unavailable. POST /api/apps creates an app record. POST /api/apps/{id}/deploy accepts a static-site ZIP containing root index.html. POST /api/apps/{id}/deploy/github accepts a public GitHub repository URL and branch, downloads its archive over HTTPS, strips the repository root directory, and deploys the root index.html. Both deployment endpoints return `deployment.site_path` (for example `/sites/my-site/`) so clients can construct the published URL from the hosting server's public origin. Private repositories and credentials are not supported. GET /api/apps lists apps. DELETE /api/apps/{id} removes an app, its release records and its stored files. GET /api/apps/{id}/deployments lists releases. POST /api/apps/{id}/rollback with a release_id restores a retained release. Static sites are served at /sites/{slug}/. Five releases are retained.

Deployment HTTP request bodies are capped at 65 MiB before multipart parsing, and ZIP file payloads are limited to 64 MiB. Extraction rejects traversal paths, symlinks, duplicate paths and file/directory conflicts, and limits expansion to 512 MiB and 10,000 entries.

## Runtime status and security boundary

This version deploys and serves static websites only, from ZIP uploads or public GitHub branches. Telegram bot records and Node/Python runtime metadata may be created, but /start intentionally returns HTTP 501. No user-supplied code is executed. Do not represent this as Telegram bot hosting, dynamic website hosting, custom-domain management, or automatic HTTPS. Those require a separate rootless workload runner, runtime lifecycle supervision, log collection, per-workload CPU/memory/PID/network controls and a TLS reverse-proxy integration.

## Container hardening

The container runs as UID 10001, drops Linux capabilities, enables no-new-privileges, uses a read-only root filesystem and a bounded temporary filesystem. Compose applies a 768 MiB memory limit, 1.5 CPU limit and 128-process limit. The container health probe checks the HTTP liveness endpoint, verifies that app/site/state storage is writable, and runs SQLite quick_check when the state database exists. These limits apply to the hosting control plane only; they are not per-workload isolation and do not make dynamic code execution safe.

Keep the control plane private. Do not publish port 8090 directly or expose it through a public tunnel without TLS and access controls. Back up the named Docker volume.
