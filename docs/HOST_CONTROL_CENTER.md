# PocketLink Host Control Centre

**Status:** Current Flutter Host navigation and presentation contract  
**Owner:** PocketLink Host experience

## Navigation

The Host uses four persistent destinations:

1. **Overview** — Host lifecycle, readiness, connection summary, quick actions and diagnostics guidance.
2. **Setup** — Guided configuration for storage permissions, authentication, server startup, optional remote access and MCP integration.
3. **Services** — A compact two-column directory of independently managed Host capabilities.
4. **Settings** — General behavior, security shortcuts, network shortcuts, diagnostics and About.

Setup remains a first-class destination. It is not a service card and does not replace the dedicated service management screens.

## Services directory

The Services destination contains six cards:

| Service | Responsibility |
| --- | --- |
| File Server | Start/stop the Host file server and review availability |
| Media Library | Indexing controls and media-index status |
| Local AI | GGUF inventory, model operations and inference runtime |
| Storage | Internal/removable volumes, folder access and AI model storage location |
| Remote Access | Cloudflare tunnel and private-network access |
| MCP Integration | MCP server, compatible client pairing and access management |

Selecting a card opens its dedicated detail view. Advanced configuration and operational controls stay on that detail view rather than expanding the directory into a long page.

## Readiness semantics

Local Host readiness is independent from optional remote connectivity and MCP integration.

Storage access is ready when at least one supported source is authorized:
- Internal storage access is granted.
- A discovered removable volume is selected.
- A supported legacy removable-volume selection is present.

An approved removable volume satisfies the storage prerequisite even when Android-wide internal storage access is not granted. The Overview status must describe that distinction accurately; it must not report an internal-storage permission warning as a Host-wide blocker when removable storage is already selected.

Remote access and MCP are optional. Their absence must not prevent local Host readiness.

## Refresh behavior

The Overview refreshes core Host status and the configuration needed for its readiness display. Service-specific data is loaded when the corresponding detail screen is opened:
- Media Library status and indexing preferences.
- Local AI model inventory and runtime state.
- Remote Access configuration and tunnel status.
- MCP clients and MCP server state.

This avoids initializing every service workflow when the user only opens Overview. Explicit refresh actions remain available within service details where implemented.

## UI constraints

- Preserve PocketLink's AMOLED-first theme and existing typography/color tokens.
- Use a two-column Services grid with consistent card geometry.
- Keep the primary navigation limited to the four destinations above.
- Preserve all existing service actions and platform-channel contracts.
- Do not add placeholder controls or imply that optional integrations are required.
