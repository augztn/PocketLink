// SPDX-License-Identifier: GPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Summarizes the Host's existing media-index database and scan state.
class HostMediaLibraryOverviewCard extends StatelessWidget {
  const HostMediaLibraryOverviewCard({required this.status, super.key});

  final Map<String, dynamic> status;

  String _count(String key) {
    final value = status[key];
    return value is num ? value.toInt().toString() : '—';
  }

  String _bytes(String key) {
    final value = status[key];
    if (value is! num) return '—';
    final bytes = value.toInt();
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var amount = bytes.toDouble();
    var unit = -1;
    do {
      amount /= 1024;
      unit++;
    } while (amount >= 1024 && unit < units.length - 1);
    return '${amount.toStringAsFixed(amount >= 10 ? 0 : 1)} ${units[unit]}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final state = status['state']?.toString() ?? 'unknown';
    final volumes = status['volumes'];
    final sourceCount = volumes is List ? volumes.length : 0;
    final lastSuccess = status['last_successful_at'];
    final lastSuccessLabel = lastSuccess is num && lastSuccess > 0
        ? DateTime.fromMillisecondsSinceEpoch(lastSuccess.toInt()).toLocal().toString().substring(0, 16)
        : 'No completed scan recorded';

    Widget metric(String label, String value, IconData icon) => Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: colors.primary),
        const SizedBox(height: 6),
        Text(value, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
        Text(label, style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
      ]),
    );

    return Card(child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.dashboard_outlined),
          const SizedBox(width: 9),
          Expanded(child: Text('Library Overview', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: (state == 'complete' || state == 'idle' ? colors.primary : colors.tertiary).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(state.replaceAll('_', ' ').toUpperCase(),
              style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          metric('MEDIA ITEMS', _count('media_count'), Icons.perm_media_outlined),
          metric('PHOTOS', _count('photo_count'), Icons.image_outlined),
          metric('VIDEOS', _count('video_count'), Icons.movie_outlined),
          metric('MUSIC', _count('music_count'), Icons.music_note_outlined),
        ]),
        const SizedBox(height: 14),
        Divider(color: colors.outlineVariant),
        Row(children: [
          metric('INDEXED FILES', _count('regular_file_count'), Icons.folder_outlined),
          metric('SCANNED SOURCES', sourceCount.toString(), Icons.storage_outlined),
          metric('MEDIA SIZE', _bytes('media_bytes'), Icons.sd_storage_outlined),
        ]),
        const SizedBox(height: 12),
        Text('Last successful scan: $lastSuccessLabel',
          style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        if (state == 'scanning') ...[
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
          const SizedBox(height: 4),
          Text('Indexing is running. Counts may change until the scan completes.',
            style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
        ],
      ]),
    ));
  }
}
