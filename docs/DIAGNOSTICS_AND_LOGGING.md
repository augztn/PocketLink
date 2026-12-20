# PocketLink Diagnostics and Logging

## Where logs are stored

PocketLink keeps a private, rotating diagnostic log in the application's support directory. The Flutter log is written to `pocketlink.log`; the previous rotated file is `pocketlink.log.1`. Android native diagnostics are maintained separately by the native diagnostics collector.

The logger rotates automatically to bound storage use. The Diagnostics screen shows the combined local log size and can clear both Flutter and Android native logs.

## Export or save a report

Open **Settings → Diagnostics**.

- **Generate & share log file** creates a sanitized text report and opens the Android share sheet.
- **Save to device storage** opens Android's system document picker. Choose a folder or storage provider and confirm the filename to save the report as a `.txt` file.
- **Refresh log size** refreshes the combined local size.
- **Clear logs** permanently clears the local Flutter and Android native diagnostic history after confirmation.

The save action uses Android's `ACTION_CREATE_DOCUMENT` document picker and writes through the selected `content://` URI. It does not request broad storage permissions and does not assume a public Downloads path. Cancelling the picker leaves the local diagnostic history unchanged.

The temporary report generated for saving is deleted after the document picker completes. The destination file is the user's explicit choice.

## Report contents and limits

The report includes:
- Capture time, session ID, session start and uptime.
- Platform, OS and Dart runtime details.
- Logger write-failure and dropped-event counters.
- Current Flutter session events.
- Available Android native diagnostics.
- Retained rotated Flutter events when space remains.

Exports are capped at 2 MiB. The exporter prioritizes the active session's newest complete events and keeps complete diagnostic records when applying the size limit.

## Privacy

Diagnostic fields and text are sanitized before persistence or export. Sensitive values such as passwords, credentials, tokens, authentication headers, search text, filenames, media titles, server addresses, IP addresses and private filesystem paths are redacted. Operational metadata and device/runtime details may remain.

Review every exported report before sending it to another person. Do not include server passwords, private keys or other secrets in a bug report.

## Implementation references

- Flutter diagnostics UI: `clients/flutter/lib/features/diagnostics/diagnostics_screen.dart`
- Logger, sanitizer and report builder: `clients/flutter/lib/core/logging/app_logger.dart`
- Android document-picker bridge: `clients/flutter/packages/pocketlink_saf/android/src/main/kotlin/io/github/augztn/pocketlink/ssdbridge/PocketLinkSafPlugin.kt`
- Method channel: `pocketlink/saf`
- Save method: `saveDiagnosticFile`

The save-to-storage picker is currently exposed on Android. The existing share action remains available on supported platforms.
