import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/shared/status_pill.dart';
import 'host_service_status_row.dart';

class HostStatusCard extends StatelessWidget {
  const HostStatusCard({
    required this.statusLoaded,
    required this.running,
    required this.apiRunning,
    required this.serverPasswordConfigured,
    required this.bridgeRunning,
    required this.internalGranted,
    required this.storageReady,
    required this.removableStorageReady,
    required this.usbStatus,
    required this.selectedVolumeCount,
    required this.detectedVolumeCount,
    required this.refreshing,
    required this.busy,
    required this.statusCheckedLabel,
    required this.onRefresh,
    super.key,
  });

  final bool statusLoaded;
  final bool running;
  final bool apiRunning;
  final bool serverPasswordConfigured;
  final bool bridgeRunning;
  final bool internalGranted;
  final bool storageReady;
  final bool removableStorageReady;
  final String usbStatus;
  final int selectedVolumeCount;
  final int detectedVolumeCount;
  final bool refreshing;
  final bool busy;
  final String statusCheckedLabel;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final servicesReady = running && apiRunning && bridgeRunning;
    final servicesPartiallyAvailable =
        running && (apiRunning || bridgeRunning) && !servicesReady;
    final readinessLabel = !statusLoaded
        ? 'Checking'
        : !serverPasswordConfigured
            ? 'Needs setup'
            : servicesPartiallyAvailable
                ? 'Partial'
                : !servicesReady
                    ? 'Stopped'
                    : !storageReady
                        ? 'Storage needed'
                        : 'Ready';
    final readinessDescription = !statusLoaded
        ? 'Checking the Android host service.'
        : !serverPasswordConfigured
            ? 'Set a native server password before accepting client connections.'
            : servicesPartiallyAvailable
                ? 'The Host is partially available. One listener is running while the other is unavailable.'
                : !servicesReady
                    ? 'Configuration is present; start the host service to accept connections.'
                    : !storageReady
                        ? 'Host services are running, but file access needs an approved storage source.'
                        : 'Required host services and access checks are ready.';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Host readiness',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              PocketLinkStatusPill(
                label: readinessLabel,
                granted: statusLoaded &&
                    serverPasswordConfigured &&
                    storageReady &&
                    servicesReady,
              ),
              const SizedBox(width: 2),
              IconButton(
                tooltip: 'Refresh host status',
                onPressed: refreshing || busy ? null : onRefresh,
                icon: refreshing
                    ? const SizedBox(
                        width: 19,
                        height: 19,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          Text(
            readinessDescription,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          if (!statusLoaded)
            const LinearProgressIndicator()
          else ...[
            HostServiceStatusRow(
              label: 'Host service',
              value: running ? 'Running' : 'Stopped',
              ready: running,
              neutral: !running,
            ),
            HostServiceStatusRow(
              label: 'Native server API',
              value: apiRunning
                  ? 'Running'
                  : serverPasswordConfigured
                      ? 'Stopped'
                      : 'Password not set',
              ready: apiRunning,
              neutral: !running && !serverPasswordConfigured,
            ),
            HostServiceStatusRow(
              label: 'Android storage bridge',
              value: bridgeRunning ? 'Running' : 'Stopped',
              ready: bridgeRunning,
              neutral: !running,
            ),
            HostServiceStatusRow(
              label: 'Storage access',
              value: internalGranted
                  ? 'Internal access granted'
                  : storageReady
                      ? 'Approved removable storage selected'
                      : 'Access required',
              ready: storageReady,
              neutral: storageReady && !internalGranted,
            ),
            HostServiceStatusRow(
              label: 'USB / external drives',
              value: usbStatus,
              ready: removableStorageReady,
              neutral: detectedVolumeCount == 0 && !removableStorageReady,
            ),
          ],
          const SizedBox(height: 6),
          Text(
            statusCheckedLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
