# PocketLink Linux Hosting Agent

The Linux agent provides authenticated static hosting and an isolated Node.js, Python, Go, PHP, Bun and Deno workload runner. Telegram bots run as supervised dynamic-runtime containers. Dynamic workloads are never executed in the FastAPI control-plane process.

## Host prerequisites

- Linux x86_64 or ARM64 with cgroups v2, user namespaces, and rootless Podman.
- Docker Compose v2 for the control plane and Caddy.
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

Caddy uses host networking and listens on TCP 80/443. The hosting API remains bound to loopback on port 8090. Set `POCKETLINK_GITHUB_WEBHOOK_DOMAIN` to a dedicated DNS hostname such as `hooks.example.com`; point its A/AAAA records to this host. Caddy then exposes only `/webhooks/github/*` on that hostname and returns 404 for every other path. This permits signed GitHub deliveries without publishing the management API. The Flutter agent URL must still use a private HTTPS ingress; never expose port 8090 directly.

## API

All `/api` routes require `Authorization: Bearer TOKEN`.

- `GET /api/capabilities`: reports static hosting, runner availability, Telegram bot support, custom domains, HTTPS and whether the public GitHub webhook ingress is configured.
- `POST /api/apps`: create an app. `kind` is `website` or `telegram_bot`; `runtime` is `static`, `node`, `python`, `go`, `php`, `bun`, or `deno`.
- Static sites: `POST /api/apps/{id}/deploy` with ZIP containing root `index.html`; or `POST /api/apps/{id}/deploy/github` with a public GitHub repository URL and branch.
- Dynamic workloads: `POST /api/apps/{id}/deploy/source` with a ZIP; or `POST /api/apps/{id}/deploy/source/github` with public GitHub repository URL and branch. Deployment builds in a rootless, resource-limited container and starts the workload. Website releases are promoted only after a local HTTP readiness check; 4xx responses count as a listening server, while 5xx/connection failures retry for up to 20 seconds.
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
- Lifecycle: `POST /api/apps/{id}/start`, `stop`, or `restart`; `GET /api/apps/{id}/status`, `logs?tail=200`, and `builds` for the last 20 persisted build records (success/failure and bounded output). Cancel an active build with `POST /api/apps/{id}/builds/{build_id}/cancel`; the agent terminates the named rootless Podman build container and records `cancelled`. The acknowledgement confirms the cancellation request; build history confirms completion. If the hosting agent restarts during a build, startup recovery marks stale builds as failed and attempts to remove their named orphan build containers. `GET /api/apps/{id}/deployments` lists static or dynamic releases; `POST /api/apps/{id}/rollback` restores a prior static release or starts a prior dynamic source snapshot. The previous active dynamic release is retained until the replacement starts successfully; the last 10 dynamic releases are kept.
- GitHub push automation: `POST /api/apps/{id}/webhook` configures a public repository/branch and returns a one-time signing secret. Register the returned URL in GitHub as a push webhook using `application/json` and `sha256` HMAC. Delivery status is available from `GET /api/apps/{id}/webhook`; `DELETE` revokes the endpoint. Invalid signatures and repositories are rejected, non-configured branches are ignored, and delivery IDs are deduplicated. A SQLite-backed worker processes jobs outside the request path and requeues interrupted jobs on agent startup; completed/failed history is bounded to 500 entries per app. Set `POCKETLINK_GITHUB_WEBHOOK_DOMAIN` to receive deliveries over the dedicated Caddy webhook-only hostname.
- Domains: `POST /api/apps/{id}/domain` with JSON `{"domain":"app.example.com"}`; `DELETE /api/apps/{id}/domain`. Caddy obtains and renews certificates automatically after DNS and network validation. The hostname must point to this host.

## Security and limits

Workloads run in rootless Podman containers with a non-root UID, read-only root filesystem, read-only source mount, dropped Linux capabilities, no-new-privileges, isolated network namespace, temporary no-exec storage, and configurable memory/CPU/PID limits. Build containers have bounded memory/CPU/PIDs and network access for dependency installation. The API uses an encrypted write-only secret store; decrypted values are only supplied to the runtime at process creation.

Default runtime limits are 512 MiB memory, 1 CPU, and 128 PIDs per workload. Build limits are 1 GiB memory, 2 CPUs, and 256 PIDs. ZIP uploads are capped at 64 MiB and expanded source at 512 MiB/10,000 entries. Logs return at most 500 lines and 64 KiB.

Builds may include an optional `.pocketlink/pipeline.json` with `{"version":1,"steps":["install_dependencies","test","build","prune_dev_dependencies"]}` for Node/Bun, `["test","compile"]` for Go, `["install_dependencies","compile_bytecode"]` for Python, or `["cache_dependencies","test"]` for Deno. Only runtime-specific named operations are accepted; arbitrary shell commands, unknown steps, duplicate steps and unsafe ordering are rejected. Pipeline configuration is versioned and bounded to 16 KiB/eight steps. This is not a general shell, SSH/SFTP service, private GitHub importer, multi-worker distributed scheduling, or multi-tenant hostile-code platform. The rootless Podman account and its socket are a critical trust boundary. Keep it dedicated, unprivileged, and free of unrelated host data. Validate host cgroup/user-namespace configuration before production use.

## Backups and operations

Back up the entire data directory and the Fernet key separately. Loss of the key makes stored secrets unrecoverable. Caddy certificate state is held in the Compose `caddy-data` volume. To inspect:

```sh
docker compose ps
docker compose logs --tail=200 hosting-agent caddy
```

The Linux agent is connected to the Flutter Application Hosting screen through a separate secure endpoint/token profile. The Android port-8000 host API remains independent.
