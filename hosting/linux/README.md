# PocketLink Linux Hosting Agent

The Linux agent provides authenticated static hosting and an isolated Node.js, Python, Go, PHP, Bun and Deno workload runner. Telegram bots run as supervised dynamic-runtime containers. Dynamic workloads are never executed in the FastAPI control-plane process.

## Host prerequisites

- Linux x86_64 or ARM64 with cgroups v2, user namespaces, and rootless Podman.
- Docker Compose v2 for the control plane and Caddy.
- `openssh-client` (`ssh`, `ssh-keyscan`, `ssh-keygen`) for host-key verification and the optional SSH PTY smoke test.
- A dedicated, unprivileged host account for Podman. Do not use root's Podman socket.
- A stable absolute data directory, shared between this agent and the rootless Podman service.
- For automatic HTTPS: public DNS A/AAAA records pointing at this host and inbound TCP 80/443 allowed.

Install Podman and create a dedicated runner account (example UID 1001):

```sh
sudo useradd --create-home --uid 1001 --user-group pocketlink-runner
sudo usermod --add-subuids 100000-165535 pocketlink-runner
sudo usermod --add-subgids 100000-165535 pocketlink-runner
sudo loginctl enable-linger pocketlink-runner
sudo -iu pocketlink-runner podman system migrate
sudo -iu pocketlink-runner systemctl --user enable --now podman.socket
```

Confirm the socket, then use its actual path and group ID in `.env`:

```sh
PODMAN_SOCKET=/run/user/1001/podman/podman.sock
stat -c '%g' "$PODMAN_SOCKET"
```

The runner account should have no SSH keys, cloud credentials, or unrelated user data in its home directory. Access to its Podman socket permits management of that account's rootless containers; protect the socket and agent API token.

## Configure and start

```sh
sudo mkdir -p /srv/pocketlink/hosting-data
sudo chown 1001:1001 /srv/pocketlink/hosting-data
cp .env.example .env
openssl rand -hex 32
python -c 'from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())'
```

Set the generated values in `.env`. Set `POCKETLINK_HOSTING_HOST_DATA` to the same absolute path as the host directory, `POCKETLINK_PODMAN_SOCKET` to the dedicated runner socket, and `PODMAN_SOCKET_GID` to the socket's group ID.

```sh
docker compose up -d --build
curl http://127.0.0.1:8090/health
```

Caddy uses host networking and listens on TCP 80/443. The hosting API remains bound to loopback on port 8090. The same-origin management dashboard is served at `http://127.0.0.1:8090/` (or `/dashboard`) and is included in the hosting-agent image. Open it through a trusted private HTTPS ingress or Tailscale path; connect with the API bearer token. The dashboard keeps the token in page memory only and clears it when disconnected or reloaded. The Flutter Linux Hosting Agent panel also has an Open web dashboard shortcut. The browser dashboard supports application creation, ZIP/GitHub deployments, lifecycle controls, logs/build history, metrics, secrets, custom domains, webhook setup, deployment history and backups. It does not provide arbitrary host shell access; use the separately restricted workload terminal in the authenticated Flutter client. Set `POCKETLINK_GITHUB_WEBHOOK_DOMAIN` to a dedicated DNS hostname such as `hooks.example.com`; point its A/AAAA records to this host. Caddy then exposes only `/webhooks/github/*` on that hostname and returns 404 for every other path. This permits signed GitHub deliveries without publishing the management API. The Flutter agent URL must still use a private HTTPS ingress; never expose port 8090 directly.


## Validate a deployed Linux host

Run the read-only host checks from the checked-out `hosting/linux` directory after configuring `.env` and starting Compose:

```sh
python3 -m app.host_validation
```

The validator checks required configuration without printing secret values, Compose interpolation, the configured rootless Podman socket and cgroups v2, the local agent health/capabilities API, and the SSH/SFTP TCP listeners. It compares the SSH Ed25519 key presented on the network with the fingerprint returned by the authenticated agent API. It does not start, stop, rebuild, or modify containers, workloads, keys, or data.

To additionally test an actual app-scoped interactive SSH session, use an application slug and the private key corresponding to a public key registered for that app:

```sh
python3 -m app.host_validation --app-slug my-app --identity ~/.ssh/pocketlink_app_ed25519
```

This optional check requires the host key fingerprint to match first. It requests a PTY and sends only the shell built-in `exit`; it does not issue an SSH exec request. OpenSSH must already trust the key via the validator's fingerprint check. Keep port 8090 private and run the validator on the hosting host. The API token is sent only to loopback over HTTP; `--host` selects the SSH/TCP target, not the API address.

## API

All `/api` routes require `Authorization: Bearer TOKEN`.

- Metrics are collected independently by the `metrics-collector` sidecar every 60 seconds (configurable with `POCKETLINK_METRICS_INTERVAL_SECONDS`). It samples only active dynamic workloads through the authenticated internal agent API, persists bounded history (up to 1,440 samples per app), and continues even when no client opens the metrics panel. The sidecar mounts the state directory read-only and does not receive the Podman socket.
- `GET /api/capabilities`: reports static hosting, runner availability, Telegram bot support, persistent per-app data, bounded workload metrics history and resource alerts, custom domains, HTTPS and whether the public GitHub webhook ingress is configured.
- Workload automation: `GET/POST /api/apps/{id}/schedules` lists or creates persistent interval schedules for dynamic workload `start`, `stop`, and `restart`; `PATCH /api/apps/{id}/schedules/{schedule_id}` enables/disables a schedule and `DELETE` removes it. Intervals are 300 seconds to 30 days. The scheduler runs in a dedicated background worker, claims due records transactionally, records the last outcome, and resumes enabled schedules after agent restarts. Static sites cannot have process schedules. Restored backups preserve schedule definitions but restore them disabled, so an imported app cannot unexpectedly start or stop on a saved timer. This is interval-based scheduling, not cron syntax.
- `GET /api/apps/{id}/alerts?limit=50`: returns up to 100 recent CPU/memory threshold events, including active and resolved alerts. CPU or memory at/above 90% for three consecutive samples opens an alert; it resolves when that metric falls below 80%. Alert history is retained to 100 events per app. Evaluation runs with each metrics sample, so it does not depend on the Flutter panel being open.
- `GET /api/apps/{id}/backup`: download a complete app backup ZIP containing deployment source/releases, persistent `/data`, app metadata/configuration, resource limits, HTTP health-check and opt-in health-recovery settings, metrics/alerts, and encrypted secret/webhook records and app-scoped SSH public-key registrations. Dynamic workloads must be stopped before backup; the API rejects a running workload to avoid capturing changing persistent data. The SSH host private key and hosting encryption key are not included. Backups can only be restored when the original `POCKETLINK_HOSTING_SECRET_KEY` is configured.
- `POST /api/apps/restore`: restore a PocketLink backup ZIP as the original app ID. Restore validates archive paths, size limits, format and encrypted credentials before importing. It never overwrites an existing app or storage directory; dynamic workloads are restored stopped and must be started explicitly. Maximum expanded storage is 512 MiB and 10,000 filesystem entries.
- `POST /api/apps`: create an app. `kind` is `website` or `telegram_bot`; `runtime` is `static`, `node`, `python`, `go`, `php`, `bun`, or `deno`.
- Static sites: `POST /api/apps/{id}/deploy` with ZIP containing root `index.html`; or `POST /api/apps/{id}/deploy/github` with a GitHub repository URL and branch. Dynamic workloads: `POST /api/apps/{id}/deploy/source` with a ZIP; or `POST /api/apps/{id}/deploy/source/github` with a GitHub repository URL and branch. Both GitHub deployment endpoints accept an optional `access_token` JSON field for private repositories. Use a fine-grained GitHub token restricted to that repository with Contents: read-only permission (or a classic token with the minimum private-repository read scope). The token is accepted for that deployment request only, is redacted from model representations, is not stored in the database, and is sent only over HTTPS to `github.com` and its validated `codeload.github.com` archive redirect. Never place it in the repository URL, query string, webhook payload, or logs. Omit `access_token` for public repositories. Deployment builds in a rootless, resource-limited container and starts the workload. Website releases are promoted only after a local HTTP readiness check; 4xx responses count as a listening server, while 5xx/connection failures retry for up to 20 seconds.
- Node.js: ZIP must contain `package.json` with `scripts.start`. Optional `scripts.build` runs after installing build dependencies; dev dependencies are pruned before runtime. The app must listen on `0.0.0.0:$PORT` (8080).
- Bun: ZIP must contain `package.json` with `scripts.start`. Optional `scripts.build` runs in the bounded build container; dev dependencies are pruned before runtime. The app must listen on `0.0.0.0:$PORT` (8080).
- Deno: ZIP must contain `main.ts` (or `bot.ts` for a bot). Dependencies are cached into the workspace during build; runtime uses cached modules and explicit network, environment and workspace-read permissions. Websites must listen on `0.0.0.0:$PORT` (8080).
- Python website: ZIP must contain `main.py`; it must bind `0.0.0.0:$PORT`. Optional dependencies go in `requirements.txt`.
- Go website: ZIP must contain `go.mod` and `main.go`; the agent builds a CGO-disabled Linux binary. The server must bind `0.0.0.0:$PORT`.
- PHP website: ZIP must contain `index.php` or `public/index.php`. The agent validates the front controller and serves it with PHP CLI on `0.0.0.0:$PORT`. This single-process built-in server is intended for low-concurrency personal hosting, not high-throughput production traffic.
- Python Telegram bot: provide `bot.py` (or `main.py`) and optional `requirements.txt`; implement Telegram polling/webhook handling in the application.
- Node.js Telegram bot: provide `package.json` with `scripts.start`.
- Go Telegram bot: provide `go.mod` and `main.go`; implement Telegram polling/webhook behavior in the application.
- Bun Telegram bot: provide `package.json` with `scripts.start`.
- Deno Telegram bot: provide `bot.ts` or `main.ts`.
- PHP Telegram bot: provide `bot.php` or `main.php`; implement Telegram polling/webhook behavior in the application.
- Secrets: `POST /api/apps/{id}/secrets` with JSON `{"name":"TELEGRAM_BOT_TOKEN","value":"..." }`; `GET` returns names only; `DELETE` removes a secret. Values are Fernet-encrypted at rest and injected into the workload environment at start. Do not print secrets in application logs.
- Restricted SFTP: a separate `sftp-agent` container listens on TCP 8022 only after enabled in the Flutter Linux Hosting panel or through `POST /api/sftp/enable`. The listener is disabled by default. Manage it with `GET /api/sftp/status`, `GET /api/sftp/users`, `POST /api/sftp/users`, `PATCH /api/sftp/users/{username}`, and `DELETE /api/sftp/users/{username}`. User creation accepts a 16–128 character bootstrap password and an optional `writable` flag; accounts default to read-only. Manage public keys with `GET/POST /api/sftp/users/{username}/keys` and revoke an individual key with `DELETE /api/sftp/users/{username}/keys/{key_id}`. Supported key formats are Ed25519, RSA and ECDSA OpenSSH public keys. Adding the first public key permanently switches that account to public-key-only authentication; removing all keys does not silently re-enable password authentication. Keep an authorized public key registered to retain access. Password-only accounts created before key enrollment remain supported for backward compatibility. Private keys never leave the client. Each account is jailed to its own `sftp/users/{username}` directory. Write access is enforced by the SFTP protocol handler, including file-open flags, writes, rename, delete, links, directory changes and attribute updates. Disabling an account revokes its access on subsequent SFTP operations. SSH shell, exec, SCP, PTY and TCP/Unix forwarding are not provided. The SFTP process has a separate container and receives only the SFTP data volume, not the Podman socket, application secrets or deployment source trees.
- Persistent application data: each dynamic workload receives a dedicated writable `/data` mount and `POCKETLINK_DATA_DIR=/data`. The host-side directory is stored under `app-data/{id}/`, separate from immutable deployment source, and survives stop, restart, redeploy, and rollback. Applications should store databases, uploads, and durable state there rather than in `/workspace` or `/tmp`. Deleting an application removes its persistent data directory; export or back up the data before deletion when it must be retained. The container root filesystem and deployment source remain read-only.
- Telegram bot startup is supervised: the agent confirms the container process remains running before marking the deployment active; immediate exits and restart loops fail deployment instead of being reported as healthy. Bot logs remain available through the normal workload logs endpoint.
- Workload terminal: `GET` is not used; connect by WebSocket to `/api/apps/{id}/terminal` with the normal `Authorization: Bearer TOKEN` handshake header. The endpoint is available only when `GET /api/capabilities` reports `workload_terminal: true` and the selected dynamic workload is running. Each connection gets a disposable, network-isolated Podman container using the workload runtime image, with `/workspace` read-only and that app's `/data` writable; no app environment secrets, host filesystem, Podman socket, host shell, or port forwarding are exposed. Sessions are limited to four concurrent connections, 256 MiB RAM, 1 CPU, 64 PIDs, 15 minutes without input, 64 KiB per input frame, 1 MiB total input and 4 MiB total output. Resize uses bounded row/column values. Disconnect removes the session container; startup removes stale labelled sessions. The Flutter panel uses xterm2 for ANSI/VT terminal rendering, interactive input, scrollback and PTY resize. Full-screen tool compatibility depends on the runtime image and remains subject to real-host validation. The WebSocket terminal is separate from SSH on TCP 8023; SFTP remains file-transfer-only. Terminal stale-session recovery assumes the agent runs as a single Uvicorn worker.
- Lifecycle: `POST /api/apps/{id}/start`, `stop`, or `restart`; `GET /api/apps/{id}/status`, `logs?tail=200`, and `builds` for the last 20 persisted build records (success/failure and bounded output). Cancel an active build with `POST /api/apps/{id}/builds/{build_id}/cancel`; the agent terminates the named rootless Podman build container and records `cancelled`. The acknowledgement confirms the cancellation request; build history confirms completion. If the hosting agent restarts during a build, startup recovery marks stale builds as failed and attempts to remove their named orphan build containers. `GET /api/apps/{id}/deployments` lists static or dynamic releases; `POST /api/apps/{id}/rollback` restores a prior static release or starts a prior dynamic source snapshot. The previous active dynamic release is retained until the replacement starts successfully; the last 10 dynamic releases are kept.
- GitHub push automation: `POST /api/apps/{id}/webhook` configures a public repository/branch and returns a one-time signing secret. Register the returned URL in GitHub as a push webhook using `application/json` and `sha256` HMAC. Delivery status is available from `GET /api/apps/{id}/webhook`; `DELETE` revokes the endpoint. Invalid signatures and repositories are rejected, non-configured branches are ignored, and delivery IDs are deduplicated. Reconfiguring or revoking a webhook cancels queued or fetched deliveries that have not entered deployment; a deployment already in progress completes before the change request returns. A SQLite-backed worker processes jobs outside the request path and requeues interrupted jobs on agent startup; pending work is bounded to 100 deliveries per app and 500 globally, with HTTP 429 returned when capacity is reached so GitHub can retry. Completed/failed history is bounded to 500 entries per app. Set `POCKETLINK_GITHUB_WEBHOOK_DOMAIN` to receive deliveries over the dedicated Caddy webhook-only hostname.
- Domains: `POST /api/apps/{id}/domain` with JSON `{"domain":"app.example.com"}`; `DELETE /api/apps/{id}/domain`. Caddy obtains and renews certificates automatically after DNS and network validation. The hostname must point to this host.

## Per-application resource limits

Dynamic workloads inherit the host-wide ceilings by default. Configure a lower per-application ceiling with the authenticated API:

```sh
curl -X PUT http://127.0.0.1:8090/api/apps/APP_ID/resource-limits \
  -H "Authorization: Bearer $POCKETLINK_HOSTING_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"memory_mib":256,"cpu_cores":0.5,"pids":64}'
curl http://127.0.0.1:8090/api/apps/APP_ID/resource-limits \
  -H "Authorization: Bearer $POCKETLINK_HOSTING_TOKEN"
```

Values are memory in MiB, CPU cores (fractional values supported), and maximum process count. Minimums are 64 MiB, 0.1 CPU and 16 PIDs. Values cannot exceed host-wide `POCKETLINK_WORKLOAD_MEMORY`, `POCKETLINK_WORKLOAD_CPUS` and `POCKETLINK_WORKLOAD_PIDS` ceilings. Existing applications without an override retain host defaults. Limits persist in SQLite and are enforced by Podman on the next start, redeploy or restart; saving a limit does not interrupt an already-running workload. Restart recreates the container so saved limits take effect. Use authenticated `DELETE /api/apps/{id}/resource-limits` to remove an override and restore current host defaults. Static applications do not have process limits.

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/api/apps/{id}/resource-limits` | Read effective limits, configured state and host ceilings. |
| PUT | `/api/apps/{id}/resource-limits` | Persist bounded per-application limits. JSON: `memory_mib`, `cpu_cores`, `pids`. |
| DELETE | `/api/apps/{id}/resource-limits` | Remove the override and restore host defaults. |


## Restricted SSH workload terminal

The hosting-agent SSH listener is a separate interactive terminal service on TCP 8023. It does not provide a host login. Register up to 50 app-scoped OpenSSH public keys through `GET/POST /api/apps/{id}/terminal/ssh-keys` and revoke keys with `DELETE /api/apps/{id}/terminal/ssh-keys/{key_id}`. The SSH username is the application slug. Connect with `ssh -p 8023 <app-slug>@<host>` after publishing the port on a trusted interface. `GET /api/capabilities` reports `ssh_terminal`, `ssh_terminal_port` and the persistent host-key fingerprint. The host key is stored at `state/ssh-terminal-host-ed25519`; preserve it when migrating the data directory and verify its fingerprint before first use.

Authentication is public-key-only. Each SSH session must request a PTY and an interactive shell. Exec/command requests, SFTP/SCP subsystems, TCP/UNIX forwarding, agent forwarding and X11 forwarding are rejected. A session attaches to a disposable Podman container using the app runtime image, `/workspace` read-only and that app's `/data` writable. It does not receive workload secrets, the host filesystem, Podman socket or host shell. Sessions share the four-session terminal concurrency limit and use the same 256 MiB, 1 CPU and 64 PID terminal-container bounds. Input is limited to 1 MiB per session, output to 4 MiB, and idle input timeout to 15 minutes. Key revocation blocks subsequent authentication; disconnecting a session removes its disposable container. SSH port publication defaults to loopback; use Tailscale or a trusted LAN firewall for remote access.

## Restricted SFTP

The SFTP service is a separate minimal container and a separate TCP service; it does not change the Android host API on port 8000, the Linux management API on port 8090, WebDAV, browser media, or existing workload ports. The hosting-agent image includes AsyncSSH 2.24.2 and cryptography 48.0.1 for the app-scoped SSH terminal. The SFTP sidecar independently pins the same SSH/crypto versions. It is installed by the current Compose stack but its listener is disabled until explicitly enabled.

Update the Linux stack after pulling the new version:

```sh
docker compose up -d --build hosting-agent sftp-agent
```

Both SSH-related services default to loopback-only host bindings:

```dotenv
POCKETLINK_SFTP_PUBLISH_ADDRESS=127.0.0.1
POCKETLINK_SFTP_HOST_PORT=8022
POCKETLINK_SFTP_PUBLIC_HOST=
POCKETLINK_SSH_TERMINAL_PUBLISH_ADDRESS=127.0.0.1
POCKETLINK_SSH_TERMINAL_HOST_PORT=8023
```

The SSH workload terminal is part of the hosting-agent and listens on container TCP 8023. It is independent of SFTP on TCP 8022. Bind the host port to the Linux host's Tailscale interface address for remote private-network access; do not publish either service to the public internet.

Set `POCKETLINK_SFTP_HOST_PORT` to change the host-side port; the Flutter panel reads the published port from the hosting API. `POCKETLINK_SFTP_PUBLIC_HOST` is the address displayed to users and should be set to the host's Tailscale MagicDNS name or another trusted hostname.

To allow clients on a Tailscale network, bind the published port to the Linux host's Tailscale interface address using `POCKETLINK_SFTP_PUBLISH_ADDRESS` and recreate the SFTP service. Alternatively, bind to all host interfaces only when the host firewall explicitly restricts TCP 8022 to trusted LAN/Tailscale sources. Do not expose TCP 8022 directly to the public internet. Cloudflare HTTP tunnels do not carry the SFTP protocol; use Tailscale or a trusted LAN path.

Create accounts from PocketLink → Linux Hosting Agent → SFTP access. A 16–128 character password is used to bootstrap legacy password login; it is stored as a salted scrypt hash and shown only once. New accounts are read-only. Add an OpenSSH public key in the account's key manager to switch it permanently to key-only authentication. Supported public-key algorithms are Ed25519, RSA and ECDSA. The private key remains on the client. Removing a key does not restore password login; register a replacement key before revoking the last working key. Enable uploads per account only when needed. Each account has an independent home directory and cannot browse another account or the host filesystem. Deleting an account permanently deletes its SFTP home directory and files.

The SFTP host key is generated once and persisted at `sftp/ssh_host_ed25519_key`. Preserve this file when backing up or migrating the SFTP service so clients do not see an unexpected host-key change. Verify the host key fingerprint on first connection using a trusted channel. The SFTP service has no shell, command execution, SCP, PTY, or forwarding support. Its management endpoints require the same bearer token as the Linux Hosting Agent API.

## Security and limits

Workloads run in rootless Podman containers with a non-root UID, read-only root filesystem, read-only source mount, dropped Linux capabilities, no-new-privileges, isolated network namespace, temporary no-exec storage, and configurable memory/CPU/PID limits. Build containers have bounded memory/CPU/PIDs and network access for dependency installation. The API uses an encrypted write-only secret store; decrypted values are only supplied to the runtime at process creation.

Default runtime limits are 512 MiB memory, 1 CPU, and 128 PIDs per workload. Build limits are 1 GiB memory, 2 CPUs, and 256 PIDs. ZIP uploads are capped at 64 MiB and expanded source at 512 MiB/10,000 entries. Logs return at most 500 lines and 64 KiB.

Builds may include an optional `.pocketlink/pipeline.json` with `{"version":1,"steps":["install_dependencies","test","build","prune_dev_dependencies"]}` for Node/Bun, `["test","compile"]` for Go, `["install_dependencies","compile_bytecode"]` for Python, or `["cache_dependencies","test"]` for Deno. Only runtime-specific named operations are accepted; arbitrary shell commands, unknown steps, duplicate steps and unsafe ordering are rejected. Pipeline configuration is versioned and bounded to 16 KiB/eight steps. This is not an unrestricted host shell, general-purpose SSH bastion, private GitHub importer, multi-worker distributed scheduler, or multi-tenant hostile-code platform. The rootless Podman account and its socket are a critical trust boundary. Keep it dedicated, unprivileged, and free of unrelated host data. Validate host cgroup/user-namespace configuration before production use.

## Backups and operations

Back up the entire data directory and the Fernet key separately. Loss of the key makes stored secrets unrecoverable. Caddy certificate state is held in the Compose `caddy-data` volume. To inspect:

```sh
docker compose ps
docker compose logs --tail=200 hosting-agent caddy
```

The Linux agent is connected to the Flutter Application Hosting screen through a separate secure endpoint/token profile. The Android port-8000 host API remains independent.
