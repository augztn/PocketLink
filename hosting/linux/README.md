# PocketLink Linux Hosting Agent

A standalone Linux control plane for authenticated static website deployment. It runs as an unprivileged container and binds to loopback only. Put a TLS reverse proxy or private VPN in front of it.

## Install

Requirements: Linux x86_64/ARM64 and Docker Compose v2.

1. Copy .env.example to .env.
2. Generate a long random API token, for example: `openssl rand -hex 32`.
3. Generate an encryption key with `python -c 'from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())'`.
4. Set `POCKETLINK_HOSTING_TOKEN` and `POCKETLINK_HOSTING_SECRET_KEY` in `.env`; set file permissions to 600. Back up the encryption key separately. Losing it makes stored secrets unrecoverable.
5. Run `docker compose up -d --build`.
6. Verify `curl http://127.0.0.1:8090/health`.
7. Check container readiness with `docker compose ps`; the health probe checks the API, persistent storage writability, and SQLite integrity when a database exists.

## API

All /api routes require `Authorization: Bearer TOKEN`. GET /api/capabilities returns the authenticated feature manifest; it advertises static hosting and public GitHub deployment, and explicitly reports dynamic runtimes, Telegram bots, custom domains and automatic HTTPS as unavailable. POST /api/apps creates an app record. GET /api/apps/{id}/secrets lists secret names only; POST /api/apps/{id}/secrets with a JSON name/value stores or replaces an encrypted secret; DELETE /api/apps/{id}/secrets/{name} removes it. Secret names must match the environment-variable naming convention. Values are encrypted at rest with Fernet and are never returned by the API. Limits are 128 secrets per app, 16 KiB per value and 256 KiB aggregate plaintext per app. POST /api/apps/{id}/deploy accepts a static-site ZIP containing root index.html. POST /api/apps/{id}/deploy/github accepts a public GitHub repository URL and branch, downloads its archive over HTTPS, strips the repository root directory, and deploys the root index.html. Both deployment endpoints return `deployment.site_path` (for example `/sites/my-site/`) so clients can construct the published URL from the hosting server's public origin. Private repositories and credentials are not supported. GET /api/apps lists apps. DELETE /api/apps/{id} removes an app, its release records and its stored files. GET /api/apps/{id}/deployments lists releases. POST /api/apps/{id}/rollback with a release_id restores a retained release. Static sites are served at /sites/{slug}/. Five releases are retained.

Deployment HTTP request bodies are capped at 65 MiB before multipart parsing, and ZIP file payloads are limited to 64 MiB. Extraction rejects traversal paths, symlinks, duplicate paths and file/directory conflicts, and limits expansion to 512 MiB and 10,000 entries.

## Runtime status and security boundary

This version deploys and serves static websites only, from ZIP uploads or public GitHub branches. Telegram bot records and Node/Python runtime metadata may be created, and write-only encrypted secret storage is available when POCKETLINK_HOSTING_SECRET_KEY is configured, but /start intentionally returns HTTP 501. Secret storage does not execute bots, poll Telegram, inject credentials into a process, or provide process supervision. No user-supplied code is executed. Do not represent this as Telegram bot hosting, dynamic website hosting, custom-domain management, or automatic HTTPS. Those require a separate rootless workload runner, runtime lifecycle supervision, log collection, per-workload CPU/memory/PID/network controls and a TLS reverse-proxy integration.

## Container hardening

The container runs as UID 10001, drops Linux capabilities, enables no-new-privileges, uses a read-only root filesystem and a bounded temporary filesystem. Compose applies a 768 MiB memory limit, 1.5 CPU limit and 128-process limit. The container health probe checks the HTTP liveness endpoint, verifies that app/site/state storage is writable, and runs SQLite quick_check when the state database exists. These limits apply to the hosting control plane only; they are not per-workload isolation and do not make dynamic code execution safe.

Keep the control plane private. Do not publish port 8090 directly or expose it through a public tunnel without TLS and access controls. Back up the named Docker volume.
