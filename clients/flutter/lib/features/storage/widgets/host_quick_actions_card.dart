import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/glass_primitives.dart';

class HostQuickActionsCard extends StatelessWidget {
  const HostQuickActionsCard({
    required this.onManageStorage,
    required this.onSecuritySettings,
    super.key,
  });

  final VoidCallback onManageStorage;
  final VoidCallback onSecuritySettings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return GlassSurface(
      tier: GlassTier.standard,
      enableBlur: false,
      radius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Quick actions',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Jump directly to the controls you need.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onManageStorage,
                icon: const Icon(Icons.storage_outlined, size: 18),
                label: const Text('Manage storage'),
              ),
              OutlinedButton.icon(
                onPressed: onSecuritySettings,
                icon: const Icon(Icons.lock_outline_rounded, size: 18),
                label: const Text('Security settings'),
              ),
            ],
          ),
        ],
        ),
      ),
    );
  }
}
