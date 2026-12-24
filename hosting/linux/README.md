## PocketLink Linux Hosting Agent

A standalone Linux control plane for authenticated static website hosting. The API binds to loopback by default through Compose; place a TLS reverse proxy or VPN in front of it.

### Install

Requirements: Linux x86_64/ARM64 and Docker Compose v2.

1. Copy .env.example to .env.
2. Generate POCKETLINK_HOSTING_TOKEN with a cryptographically secure random value.
3. Generate POCKETLINK_HOSTING_FERNET_KEY with Python cryptography Fernet.generate_key().
4. Restrict .env to owner read/write, then run docker compose up -d --build.
5. Verify GET http://127.0.0.1:8090/health.

All /api routes require Authorization: Bearer TOKEN. The API supports app registration, static ZIP deploy, five-release retention, rollback and Fernet-encrypted secrets. ZIP archives are checked for traversal, symlinks, file count, expansion size and root index.html. Site URLs are /sites/{slug}/.

### Runtime and security boundary

Telegram bot records and Node/Python runtime selections are accepted as metadata, but execution is deliberately disabled. The /start endpoint returns HTTP 501. Do not claim 24/7 bot hosting or dynamic website hosting from this build. A separate rootless worker is required with per-workload isolation, resource quotas, network policy, image allowlists, restart supervision and log collection. Custom domains and automatic HTTPS require reverse-proxy configuration. Keep this agent private; do not expose it directly to the public internet.
