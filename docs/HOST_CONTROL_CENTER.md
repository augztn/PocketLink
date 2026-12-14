# PocketLink Host Control Centre

**Status:** Current Flutter Host navigation and presentation contract  
**Owner:** PocketLink Host experience

## Navigation

The Host has three persistent destinations, in this order:

1. **Overview** — Host lifecycle, readiness, connection summary, quick actions and diagnostics guidance.
2. **Modules** — A two-column directory of five entries, with Files & Storage grouping Media Library and Storage Manager.
3. **Settings** — Host-wide preferences, shortcuts to the owning modules, diagnostics and About.

Setup is the first module detail view: **Modules → Server Setup**. It is not a separate bottom-navigation destination.

## Modules directory

The Modules destination contains five top-level entries:

| Entry | Responsibility |
| --- | --- |
| Server Setup | Guided first-run configuration, authentication and server lifecycle |
| Files & Storage | Parent group for Media Library and Storage Manager |
| Local AI | GGUF inventory, model operations, AI Model Storage and inference runtime |
| Remote Access | Cloudflare tunnel and private-network access |
| MCP Integration | MCP server, compatible client pairing and access management |

**Files & Storage** opens two dedicated destinations:
- **Media Library:** media indexing, scan status and indexing preferences.
- **Storage Manager:** internal storage permissions, background-access guidance, removable volumes and approved folder locations.

File Bridge is a service status, not a standalone settings module. Its availability is displayed inside Modules → Server Setup.

**AI Model Storage** is owned by Local AI. It shows the GGUF model directory, inventory, verification count and total model size. It is not part of general Storage Manager.

Selecting a destination opens its dedicated detail view. Advanced configuration and operational controls stay on that detail view rather than expanding the directory into a long page. The directory and each detail view retain independent scroll positions.

## Server Setup

Server Setup contains the guided setup categories:

- **Storage & Permissions:** storage readiness and a shortcut to Modules → Files & Storage → Storage Manager. Permission controls live in Storage Manager.
- **Security & Authentication:** configurable native server username plus password setup and update. Existing installations retain the default username `admin` until changed.
- **Server Control:** start/stop controls for the aggregate Android Host foreground service.
- **Startup:** persisted device-boot auto-start preference.
- **Network & Remote Access:** shortcut to Modules → Remote Access.
- **MCP & Integrations:** shortcut to Modules → MCP Integration.

Configuration remains owned by its operational module; shortcuts do not create duplicate controls.

## Readiness semantics

Local Host readiness is derived from independent checks for the Android Host service, native server API, File Bridge, server-password configuration and storage access. The UI reports each service separately and distinguishes a fully stopped Host from partial availability: if either configured listener remains active while the other is unavailable, the aggregate state is **Partial**, not **Stopped**. Storage limitations are reported separately from listener availability, so healthy listeners are not mislabeled as stopped when no storage source is authorized. An unavailable File Bridge must not be hidden by a healthy API state, or vice versa.

The native Host service can start when its bridge token or native server password is configured. Storage access is a separate capability check and must not disable server startup; file operations remain limited until an approved storage source is available.

Native API and File Bridge start, stop and recover independently. A failure in one listener does not tear down the other. The foreground Host service retains partial availability, retries only unavailable configured listeners with bounded backoff, and monitors NanoHTTPD listener liveness. The aggregate service is reported running while at least one listener remains active; the native error status identifies unavailable configured listeners.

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
- Use a two-column Modules grid with consistent card geometry; Files & Storage is one grouped entry with two distinct destinations.
- Keep the primary navigation limited to Overview, Modules and Settings.
- Preserve all existing module actions and platform-channel contracts.
- Do not add placeholder controls or imply that optional integrations are required.

## Media Library operations

Media Library uses the Host's shared media-indexing backend and catalog. Flutter and the Host web interface consume the same indexed inventory; clients do not maintain a second authoritative media database.

The Media Library detail view is organized around:
- **Library Overview:** indexed media counts and size, source count, scan state/progress and last successful scan.
- **Library Sources:** configured source availability, indexing health, last indexed time, source errors and recovery guidance. Reconnecting an unavailable source resumes from retained indexing checkpoints.
- **Indexing:** manual scan, progress, scan history, skipped-item diagnostics and automatic indexing preferences.
- **Metadata:** searchable and paginated Music, Video and Photos catalog entries, using metadata already indexed by the Host.
- **Library Issues:** failed or skipped work, source errors and retry of failed indexing work.
- **Library Settings:** automatic indexing behavior, including scheduler enablement, scan interval, startup scans and storage-change scans.

### Indexing and recovery behavior

Indexing is incremental and checkpointed. A retry resumes failed indexing work using the existing checkpoint state; it does not delete or rebuild the catalog. Retry is available only when there is indexing work to recover and is disabled while a scan is already active.

When a source becomes unavailable, its indexed records are retained and the source is reported as unavailable/stale. Removing or disabling a source does not delete the original media files. Reconnecting an enabled source allows indexing to resume.

Skipped items and source failures are surfaced with the diagnostic information supplied by the Host scanner. The UI must not imply that unsupported media formats were successfully indexed or decoded.
