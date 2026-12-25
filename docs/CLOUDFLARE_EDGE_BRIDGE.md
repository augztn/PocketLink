# Cloudflare Edge Bridge

PocketLink's Cloudflare Edge Bridge exposes the native Android host through an HTTPS Worker without opening an inbound port on the user's router or installing a native `cloudflared` binary on Android.

## Connection methods and defaults

- **Tailscale is the default connection method.** Its existing private-network setup and behaviour remain unchanged.
- **Cloudflare Permanent Connect is optional.** It uses the deployed PocketLink Worker and Durable Object relay described below.
- **Cloudflare Quick Connect is optional.** It runs the official `cloudflared` executable built for the installed Android ABI (`arm64-v8a` or `x86_64`) to create a temporary, account-free Quick Tunnel. PocketLink publishes the returned `trycloudflare.com` hostname only after a public `/health` request reaches this device and confirms the native API identity. A fabricated hostname is never accepted.

Starting, stopping or configuring either Cloudflare mode must not stop, reset or reconfigure Tailscale. All methods use the same PocketLink server authentication; the native server password remains required for client access.

## Connection modes

### Permanent Connect

Deploy the PocketLink Worker and Durable Object once, configure `TUNNEL_SECRET`, and save the Worker URL and matching secret in PocketLink. The Android host maintains an authenticated outbound WebSocket to the Worker. The URL remains stable while the Worker deployment and host configuration remain available.

### Quick Connect

Quick Connect uses the official `cloudflared tunnel --url http://127.0.0.1:8000` connector, built from the upstream Cloudflare source for Android ARM64 and x86_64, then packaged in the matching Android ABI directories. It requires no Cloudflare account or domain. PocketLink reads the URL emitted by the process and does not display it until an HTTPS request to that public URL returns the expected native `/health` identity. Stopping the host service stops the process; restarting creates a new hostname. The existing native server username and password still protect browser login and API/file routes.

The bundled `cloudflared` runtime is built from Cloudflare release `2026.11.2` under Apache-2.0. The upstream licence text is included in the Android package assets and the third-party inventory. Quick Connect supports Android ARM64 and x86_64 builds; `armeabi-v7a`, 32-bit `x86`, and other ABIs remain unsupported and can use Permanent Connect or Tailscale.

## Architecture

1. The Android host runs the native PocketLink API on loopback port 8000.
2. The host opens an outbound WSS connection to the user's Cloudflare Worker at `/__pocketlink_tunnel`.
3. The Worker authenticates the host using the `TUNNEL_SECRET` Cloudflare secret.
4. The Worker forwards browser/client HTTPS requests to the connected host over that WebSocket.
5. The Android host forwards each request only to `http://127.0.0.1:8000`; it never accepts a user-supplied upstream host.
6. The native API applies its normal HTTP Basic authentication to file and API routes.

The existing Tailscale route remains independent. Cloudflare traffic reaches the native API from loopback, so the existing cleartext peer policy is not widened to LAN or public peers.

## One-time deployment

Requirements: a Cloudflare account with Workers and Durable Objects enabled, Node.js 20+, npm, and Wrangler.

From the repository:

```sh
cd cloudflare/worker
npm install
npx wrangler login
npx wrangler deploy
```

Generate a tunnel secret in PocketLink Host Setup → Security → Cloudflare remote access. Copy it and configure the Worker secret:

```sh
npx wrangler secret put TUNNEL_SECRET
```

Paste the exact same value into the Cloudflare secret prompt. Do not put the secret in source control, `wrangler.toml`, a public URL, a QR code, or a PocketLink connection link.

Copy the deployed `workers.dev` URL into the Worker URL field in PocketLink and save. Start the local host service, then start the Cloudflare tunnel. The UI reports CONNECTED only after the host WebSocket opens and the Worker successfully proxies a `/health` request to the Android API, which must return the expected PocketLink service identity. Copy the public URL and open it in a browser; sign in using the PocketLink server username and password.

For future deployments, run `npx wrangler deploy` from the same directory. Durable Object migration metadata is in `wrangler.toml`.

## Secret handling

- PocketLink generates 32 random bytes and encodes them as a URL-safe Base64 string.
- The Android host stores the secret encrypted with AES-GCM using a key held by Android Keystore.
- The Worker stores the corresponding value as a Cloudflare encrypted secret named `TUNNEL_SECRET`.
- The secret is sent only in the outbound TLS WebSocket upgrade header. It is not included in the public URL or proxy request frames.
- Rotating the secret requires updating both sides. Generate a new value in PocketLink, update the Worker with `npx wrangler secret put TUNNEL_SECRET`, then save and restart the tunnel.

The Cloudflare Worker URL is public. Treat the PocketLink server password as a separate credential and use a unique password of at least 12 characters. Never send the tunnel secret to a client device.

## Security boundaries

- The relay's upstream is hard-coded to Android loopback; incoming paths cannot select arbitrary hosts.
- Worker authentication uses a constant-time comparison for equal-length tunnel secrets.
- Request headers that can spoof client IPs or alter HTTP transport are stripped. Android also strips hop-by-hop and content-length headers before making its local request.
- The host accepts only known HTTP methods, validates request paths and header sizes, and limits concurrent proxy work.
- API/file routes remain protected by PocketLink Basic authentication or a short-lived HttpOnly browser session. The browser shell, login form, health probe, and `GET /api/auth/config` are public by design. The auth-config response exposes only the configured username needed to render the browser login form; password verification remains on the native Host API.
- Permanent Connect rejects browser requests whose `Origin` does not exactly match the Worker origin, before reading or forwarding their bodies. It then strips `Origin` from the forwarded headers. Quick Connect does not pass through the Worker, so the native API independently rejects browser requests carrying `Sec-Fetch-Site: cross-site`. Browser sessions use an HttpOnly, SameSite=Strict cookie. These controls reduce CSRF exposure without requiring native clients to send browser-only headers; they do not replace authentication.
- The authenticated `/api/auth/devices` endpoint manages up to 128 revocable device credentials. After a client successfully authenticates with the host password, the Flutter client automatically provisions a per-device `plk_...` Bearer token and stores it using Flutter Secure Storage; subsequent saved sessions use that token. On a revoked-token response, the client falls back to the stored host password, and a manual reconnect provisions a replacement. From the saved server profile menu, open **Device access** to list labels/creation times and revoke individual devices. The management API is `GET /api/auth/devices`, `POST /api/auth/devices?label=Living-room-TV`, and `DELETE /api/auth/devices?id=<id>`; only the full token is returned at issuance. A device token cannot issue or revoke other tokens. Only SHA-256 digests are persisted on the host; revocation takes effect on the next request. Tokens currently have the same full API permissions as the host account, have no expiry, and do not support per-token scopes. Existing Basic and legacy host-password Bearer authentication remain supported.
- Optional Cloudflare Access is supported on a **separate browser hostname** attached to the same Worker/Durable Object. Keep the API/tunnel hostname configured in PocketLink outside Access so the Android WebSocket and native clients remain compatible. Set Worker variables `ACCESS_HOSTNAME`, `CF_ACCESS_TEAM_DOMAIN`, and `CF_ACCESS_AUD`; the Worker validates the `Cf-Access-Jwt-Assertion` RS256 signature and issuer, audience, expiry and not-before claims for browser requests to that hostname. Access variables are fail-closed when the browser hostname is enabled but configuration is incomplete. In Cloudflare Zero Trust, create a self-hosted Access application for the browser hostname and attach the same Worker to both hostnames. Native clients must use the API/tunnel hostname and PocketLink device Bearer credentials; do not embed Access service-token secrets in the app. See `cloudflare/worker/README.md` for deployment steps.
- Tailscale's peer policy is unchanged; no public or ordinary LAN cleartext peers are added.

A Cloudflare URL is reachable from the public internet. The Worker secret authenticates the host agent, not the browser user. The server password is what protects file and API access. Keep both credentials private, monitor host diagnostics, and stop the tunnel when remote access is not needed.

## Cost and usage

The relay uses a SQLite-backed Durable Object, which is available on Cloudflare Workers Free and Paid plans. Cloudflare currently lists 100,000 Durable Object requests per day and 13,000 GB-seconds per day in the Free plan; HTTP requests and WebSocket messages count toward the request allocation. Exceeding Free limits can cause operations to fail, while Paid usage is metered beyond included allocations. The hibernation API and automatic ping/pong response reduce idle duration usage, but actual cost depends on traffic, active transfer time and current Cloudflare pricing. Review the [official Workers pricing](https://developers.cloudflare.com/workers/platform/pricing/) before deployment.

## WebDAV routing

Permanent Connect forwards authenticated WebDAV `PROPFIND` requests, including the `Depth` and XML request headers/body, to the existing native Host API on port `8000`. The same public hostname is used for both WebDAV namespaces: `/dav/` for internal shared storage and `/dav-volumes/<VOLUME_ID>/` for user-granted SAF volumes. The Worker forwards these paths unchanged; it does not rewrite the SAF route to `/dav/`. No second Cloudflare tunnel or separate hostname is created. Obtain the exact SAF volume ID from the authenticated `GET /api/storage/volumes` response. The native WebDAV service must still be enabled in Host → Modules → WebDAV. The current native WebDAV implementation remains read-only: `OPTIONS`, `PROPFIND`, `GET`, and `HEAD` are supported. Writable WebDAV operations are not enabled by the relay and must not be treated as available. Quick Connect forwards through `cloudflared` to the same Host API paths.

## Current limitations

- Request bodies are capped at 4 MiB because the current host protocol sends each request body in one WebSocket message. Large uploads are not yet supported through this relay. Large browser uploads are rejected with HTTP 413. Local and Tailscale transfers are unaffected.
- Response bodies are streamed in 48 KiB chunks, including file downloads and range responses.
- Each connected host supports up to 8 in-flight Worker requests; the Android proxy executor is bounded to 8 active requests and 32 queued requests.
- A proxied request has a 60-second Worker deadline.
- Each Worker deployment currently supports one active PocketLink host connection. Deploy a separate Worker for each host device; a second host connecting to the same Worker replaces the first host session.
- The relay does not provide user identity, file storage, or a separate authorization layer. It forwards requests to the existing PocketLink API.
- A Worker deployment is required only for Permanent Connect. The app does not create Cloudflare resources automatically because that would require a Cloudflare account API token and explicit account authorization.
- Quick Connect is supported on Android `arm64-v8a` and `x86_64` builds that include the matching bundled connector. `armeabi-v7a`, 32-bit `x86`, and other ABIs are not currently packaged. Cloudflare Quick Tunnels are intended for testing and development, have no uptime guarantee, change hostname on restart, cap at 200 in-flight requests, and do not support Server-Sent Events.

## Troubleshooting

| Symptom | Likely cause | Action |
|---|---|---|
| Worker returns 503 host offline | Host service stopped or WSS tunnel disconnected | Start the host service and Edge Bridge; check diagnostics |
| Host reports 401 | Worker and Android tunnel secrets differ | Update both sides with the same secret |
| Host reports 404 | Worker code not deployed or wrong URL | Deploy from `cloudflare/worker` and verify the URL |
| Host remains CONNECTING | Network blocks WSS, Worker deployment is unavailable, or service not ready | Check internet access, Worker deployment and host service state |
| Quick Connect takes a long time after showing a `trycloudflare.com` URL | The hostname may not yet be published in Cloudflare DNS (a known Quick Tunnel provisioning delay), the active network resolver may not resolve it, or the health endpoint may be temporarily unreachable | Do not stop/restart Quick Connect just to retry DNS: restarting creates a new temporary hostname and restarts the wait. Keep the current tunnel running; PocketLink retries DNS-related health checks every 30 seconds. Inspect `reason`, `error_type`, `error_message`, and `verification_elapsed_ms` in PocketLink diagnostics. The URL remains hidden until the public PocketLink health check succeeds. |
| Upload returns 413 | Request body exceeds 4 MiB | Use Tailscale/local access for large uploads until chunked upload relay is implemented |
| Browser shows login but files fail | Server password invalid or storage permission unavailable | Re-enter the PocketLink server password and check host storage status |

## Validation

The Worker protocol helpers are covered by `npm test` in `cloudflare/worker`. Native URL/path/header validation is covered by Kotlin unit tests in the `pocketlink_saf` Android module. CI runs both the Worker tests and native Android unit tests.
