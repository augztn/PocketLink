// SPDX-License-Identifier: GPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Displays real scanner diagnostics from the Host media-index status payload.
class HostMediaLibraryIssuesCard extends StatelessWidget {
  const HostMediaLibraryIssuesCard({
    required this.status,
    required this.retryBusy,
    required this.scanning,
    required this.onRetry,
    super.key,
  });

  final bool retryBusy;
  final bool scanning;
  final VoidCallback onRetry;

  final Map<String, dynamic> status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final skipped = (status['skipped_items'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
    final history = (status['scan_history'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
    final volumes = (status['volumes'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
    final lastError = status['last_error']?.toString().trim();
    final hasError = lastError != null && lastError.isNotEmpty;
    final unavailable = volumes.where((item) =>
        item['state']?.toString() == 'unavailable' ||
        item['state']?.toString() == 'permission_required' ||
        item['error'] != null).toList(growable: false);
    final issueCount = skipped.length + unavailable.length + (hasError ? 1 : 0);

    Widget sectionLabel(String value) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 7),
      child: Text(value.toUpperCase(), style: theme.textTheme.labelSmall?.copyWith(
        color: colors.primary, fontWeight: FontWeight.w800, letterSpacing: 0.8,
      )),
    );

    Widget detailLine(String title, String detail, {IconData icon = Icons.info_outline_rounded}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 17, color: colors.onSurfaceVariant),
            const SizedBox(width: 9),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(detail, style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
            ])),
          ]),
        );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.rule_folder_outlined),
            const SizedBox(width: 9),
            Expanded(child: Text('Library Issues', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
            Text('$issueCount', style: theme.textTheme.titleMedium?.copyWith(
              color: issueCount > 0 ? colors.error : colors.primary,
              fontWeight: FontWeight.w800,
            )),
          ]),
          const SizedBox(height: 4),
          Text(issueCount == 0
              ? 'No current scan issues are reported by the Host.'
              : 'Issues and skipped items reported by the latest Host scan.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
          if (hasError) ...[
            sectionLabel('Latest scan error'),
            detailLine('Host scanner', lastError, icon: Icons.error_outline_rounded),
          ],
          if (unavailable.isNotEmpty) ...[
            sectionLabel('Source availability'),
            for (final source in unavailable.take(8))
              detailLine(
                source['volume']?.toString() ?? 'Storage source',
                source['error']?.toString() ?? source['state']?.toString() ?? 'Unavailable',
                icon: Icons.storage_rounded,
              ),
          ],
          if (skipped.isNotEmpty) ...[
            sectionLabel('Skipped files · ${skipped.length}'),
            for (final item in skipped.take(12))
              detailLine(
                item['path']?.toString() ?? 'Unknown path',
                '${item['volume'] ?? 'internal'} · ${item['reason'] ?? 'No reason reported'}',
                icon: Icons.file_present_outlined,
              ),
            if (skipped.length > 12)
              Text('${skipped.length - 12} more skipped items are not shown.',
                style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
          ],
          if (history.isNotEmpty) ...[
            sectionLabel('Recent scan history'),
            for (final entry in history.take(5))
              detailLine(
                '${entry['trigger'] ?? 'Scan'} · ${entry['state'] ?? 'unknown'}',
                '${entry['scanned'] ?? 0} scanned · ${entry['skipped'] ?? 0} skipped · ${entry['duration_ms'] ?? 0} ms',
                icon: Icons.history_rounded,
              ),
          ],
          if (issueCount > 0) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: retryBusy || scanning ? null : onRetry,
                icon: retryBusy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.restart_alt_rounded),
                label: Text(retryBusy ? 'Retrying failed items…' : 'Retry failed indexing work'),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Retries saved scanner checkpoints and deferred folders; it does not remove existing catalog entries.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
          if (issueCount == 0 && history.isEmpty)
            Text('Scan history will appear after the Host records a completed scan.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        ]),
      ),
    );
  }
}
