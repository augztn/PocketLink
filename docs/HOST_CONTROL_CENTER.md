# PocketLink Host Control Centre

**Status:** Current Flutter Host navigation and presentation contract  
**Owner:** PocketLink Host experience

## Navigation

The Host has three persistent destinations, in this order:

1. **Overview** — Host lifecycle, readiness, connection summary, quick actions and diagnostics guidance.
2. **Modules** — A two-column directory of seven independently managed Host modules.
3. **Settings** — Host-wide preferences, shortcuts to the owning modules, diagnostics and About.

Setup is the first module detail view: **Modules → Server Setup**. It is not a separate bottom-navigation destination.

## Modules directory

The Modules destination contains seven cards:

| Module | Responsibility |
| --- | --- |
| Server Setup | Guided first-run configuration, storage readiness, authentication and server control |
| File Server | File API, bridge and storage-access health for connected clients; lifecycle controls are in Server Setup |
| Media Library | Indexing controls and media-index status |
| Local AI | GGUF inventory, model operations and inference runtime |
| Storage | Internal/removable volumes, folder access and AI model storage location |
| Remote Access | Cloudflare tunnel and private-network access |
| MCP Integration | MCP server, compatible client pairing and access management |

Selecting a card opens its dedicated detail view. Advanced configuration and operational controls stay on that detail view rather than expanding the directory into a long page. The directory and each detail view retain independent scroll positions.

## Server Setup

Server Setup contains the guided setup categories:

- **Storage & Permissions:** Android storage permissions, background-activity guidance and a shortcut to Modules → Storage.
- **Security & Authentication:** native server password setup and update.
- **Server Control:** existing Host start/stop controls.
- **Network & Remote Access:** shortcut to Modules → Remote Access.
- **MCP & Integrations:** shortcut to Modules → MCP Integration.

Configuration remains owned by its operational module; shortcuts do not create duplicate controls.

## Readiness semantics

Local Host readiness is independent from optional remote connectivity and MCP integration.

Storage access is ready when at least one supported source is authorized:
- Internal storage access is granted.
- A discovered removable volume is selected.
- A supported legacy removable-volume selection is present.

An approved removable volume satisfies the storage prerequisite even when Android-wide internal storage access is not granted. The Overview status must describe that distinction accurately; it must not report an internal-storage permission warning as a Host-wide blocker when removable storage is already selected.

Remote access and MCP are optional. Their absence must not prevent local Host readiness.

## Lifecycle cleanup

When Host is removed from the widget tree, it unregisters its app-lifecycle observer and global Back dispatcher, clears the native storage method-call handler, cancels the Cloudflare status poll, and disposes its page and text controllers. This prevents a closed Host route from retaining resources or consuming Back events intended for the Client.

## Refresh behavior

The Overview refreshes core Host status and the configuration needed for its readiness display. Service-specific data is loaded when the corresponding module detail opens:
- Media Library status and indexing preferences.
- Local AI model inventory and runtime state.
- Remote Access configuration and tunnel status.
- MCP clients and MCP server state.

This avoids initializing every service workflow when the user only opens Overview. Explicit refresh actions remain available within module details where implemented.

## UI constraints

- Preserve PocketLink's AMOLED-first theme and existing typography/color tokens.
- Use a two-column Modules grid with consistent card geometry.
- Keep the primary navigation limited to Overview, Modules and Settings.
- Preserve all existing module actions and platform-channel contracts.
- Do not add placeholder controls or imply that optional integrations are required.
