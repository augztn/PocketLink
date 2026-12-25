# PocketLink Cloudflare Relay

The relay exposes the PocketLink host through a Cloudflare Worker and Durable Object. The Android host initiates an outbound authenticated WebSocket to Cloudflare; the Worker forwards HTTPS requests over that socket to the host's loopback API. No inbound port forwarding is required.

## Requirements

- A Cloudflare account with Workers and Durable Objects enabled.
- Node.js 20 or newer and npm.
- The PocketLink Android host build containing the matching Edge Bridge client.

## Deploy once

From this directory:

```sh
npm install
npx wrangler login
npx wrangler deploy
npx wrangler secret put TUNNEL_SECRET
```

Generate a random secret of at least 32 characters before setting it. Enter the exact same secret in PocketLink Host Setup. Do not commit it, put it in `wrangler.toml`, or share it in a connection link.

After deployment, copy the `workers.dev` URL printed by Wrangler into PocketLink Host Setup. Start the PocketLink storage service, then start Cloudflare Edge Bridge. The client connects to that HTTPS URL using the normal PocketLink server username and password.

## Current relay limits

- Request bodies are currently limited to 4 MiB because the current host WebSocket protocol sends each request body in a single frame. Large uploads are not yet supported through this relay.
- Up to 8 HTTP requests may be in flight per host connection.
- A host request has a 60-second idle timeout; active response streams extend the deadline as chunks arrive.
- Responses are streamed in 48 KiB chunks with one-chunk-at-a-time browser-demand flow control.
- The relay is not a file store. All data remains on the Android host.

Do not expose this URL or tunnel secret publicly. The HTTPS endpoint is reachable from the internet; PocketLink authentication remains required for API and file operations. The Worker rejects cross-origin browser requests and strips the Origin header before forwarding. Quick Connect has a separate native Fetch Metadata check for browser requests marked `Sec-Fetch-Site: cross-site`. These are CSRF mitigations, not replacements for authentication. Use a long, unique server password and keep the host Android device updated.

## Optional Cloudflare Access for browser UI

Cloudflare Access is supported as an additional identity gate for a dedicated browser hostname. Use two hostnames attached to this same Worker and Durable Object namespace:

- **API/tunnel hostname**: the URL configured in PocketLink Host Setup. Keep this hostname outside Cloudflare Access so the Android host WebSocket and native clients can continue using PocketLink authentication.
- **Browser hostname**: a separate custom hostname attached to this Worker and protected by a Cloudflare Access self-hosted application. Browser users open this hostname and authenticate with the Access identity provider before the Worker accepts browser requests.

Set the following non-secret Worker variables in `wrangler.toml` or the Cloudflare dashboard:

- `ACCESS_HOSTNAME`: exact browser hostname, e.g. `browser.example.com` (hostname only).
- `CF_ACCESS_TEAM_DOMAIN`: Access team domain, e.g. `example.cloudflareaccess.com`.
- `CF_ACCESS_AUD`: the application AUD tag from the Access application details.

The Worker validates the `Cf-Access-Jwt-Assertion` RS256 signature against the team's published signing keys and checks issuer, audience, expiry and not-before claims. Signing keys are cached briefly. Browser requests to the configured browser hostname fail closed if the Access variables are incomplete or the assertion is invalid. The API/tunnel hostname is not gated by this browser-only check.

In Cloudflare Zero Trust:
1. Create a self-hosted Access application for the browser hostname.
2. Add the intended identity policy (for example, allow only your email or identity-provider group).
3. Attach the same Worker to both the API/tunnel hostname and browser hostname. Keep the browser hostname out of PocketLink Host Setup; only the API/tunnel hostname belongs there.
4. Set the three Worker variables above and deploy with `npx wrangler deploy`.
5. Verify the browser hostname redirects unauthenticated users to Access login, then loads PocketLink after login. Verify the API hostname still accepts the host WebSocket and native PocketLink clients.

Do not put an Access service-token secret in the Android app. Native clients continue using their revocable PocketLink device Bearer credentials or existing server credentials. Access protects the browser hostname only; it does not replace PocketLink API authentication.

## Development

```sh
npm test
npx wrangler dev
```

This relay source is GPL-3.0-only as first-party PocketLink code. Cloudflare's runtime and services remain governed by their own terms.
