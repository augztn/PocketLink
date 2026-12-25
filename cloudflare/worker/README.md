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

PocketLink does not currently configure Cloudflare Access or inject Access service-token credentials into native clients. A blanket Access application on this hostname can block the Android host WebSocket and native API clients. Do not enable it without a tested policy that preserves the tunnel endpoint and the clients that need access.

## Development

```sh
npm test
npx wrangler dev
```

This relay source is GPL-3.0-only as first-party PocketLink code. Cloudflare's runtime and services remain governed by their own terms.
