import 'package:material_ui/material_ui.dart';

import 'host_setup_section_title.dart';

class HostStorageOverviewCard extends StatelessWidget {
  const HostStorageOverviewCard({
    required this.internalAccessGranted,
    required this.statusLoaded,
    required this.modelDirectory,
    required this.models,
    required this.modelInventoryLoaded,
    required this.onCopyPath,
    required this.onOpenAiServices,
    super.key,
  });

  final bool internalAccessGranted;
  final bool statusLoaded;
  final String modelDirectory;
  final List<Map<String, dynamic>> models;
  final bool modelInventoryLoaded;
  final VoidCallback onCopyPath;
  final VoidCallback onOpenAiServices;

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = bytes / 1024;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final totalBytes = models.fold<int>(
      0,
      (total, model) => total + ((model['size_bytes'] as num?)?.toInt() ?? 0),
    );
    final verifiedCount = models.where((model) => model['valid_gguf'] == true).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const HostSetupSectionTitle(
          title: 'Internal storage',
          subtitle: 'PocketLink shared folders and locally stored AI model files.',
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.phone_android_rounded, color: colors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Internal shared storage',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ),
                  Text(
                    !statusLoaded
                        ? 'Checking'
                        : internalAccessGranted
                            ? 'Available'
                            : 'Access needed',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: !statusLoaded
                          ? colors.onSurfaceVariant
                          : internalAccessGranted
                              ? colors.primary
                              : colors.error,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Icon(Icons.folder_copy_outlined, color: colors.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('PocketLink / AI Models', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          Text(
                            'Internal storage/$modelDirectory',
                            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copy AI Models folder path',
                      onPressed: onCopyPath,
                      icon: const Icon(Icons.copy_rounded, size: 18),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: _Metric(label: 'GGUF files', value: modelInventoryLoaded ? models.length.toString() : '—')),
                  Expanded(child: _Metric(label: 'Verified', value: modelInventoryLoaded ? verifiedCount.toString() : '—')),
                  Expanded(child: _Metric(label: 'Total size', value: modelInventoryLoaded ? _formatBytes(totalBytes) : '—')),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: onOpenAiServices,
                  icon: const Icon(Icons.psychology_alt_rounded, size: 18),
                  label: const Text('Manage AI models in Modules'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 2),
        Text(label, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
      ],
    );
  }
}
