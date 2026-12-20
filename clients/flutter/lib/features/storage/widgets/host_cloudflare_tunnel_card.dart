// SPDX-License-Identifier: GPL-3.0-only
import 'package:material_ui/material_ui.dart';

class HostCloudflareTunnelCard extends StatelessWidget {
  const HostCloudflareTunnelCard({
    required this.workerUrlController,
    required this.secretController,
    required this.mode,
    required this.configured,
    required this.autoStart,
    required this.obscureSecret,
    required this.busy,
    required this.status,
    required this.onModeChanged,
    required this.onAutoStartChanged,
    required this.onToggleSecretVisibility,
    required this.onGenerateSecret,
    required this.onSave,
    required this.onStart,
    required this.onStop,
    required this.onCopySecret,
    required this.onCopyUrl,
    super.key,
  });

  final TextEditingController workerUrlController;
  final TextEditingController secretController;
  final String mode;
  final bool configured;
  final bool autoStart;
  final bool obscureSecret;
  final bool busy;
  final Map<String, dynamic> status;
  final ValueChanged<String> onModeChanged;
  final ValueChanged<bool> onAutoStartChanged;
  final VoidCallback onToggleSecretVisibility;
  final VoidCallback onGenerateSecret;
  final VoidCallback onSave;
  final VoidCallback onStart;
  final VoidCallback onStop;
  final VoidCallback onCopySecret;
  final VoidCallback onCopyUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeMode = status['mode']?.toString();
    final modeMismatch = activeMode != null && activeMode != mode;
    final state = status['state']?.toString() ?? 'STOPPED';
    final connected = status['connected'] == true;
    final connecting = state == 'CONNECTING';
    final running = status['running'] == true;
    final publicUrl = modeMismatch ? '' : status['publicUrl']?.toString() ?? '';
    final candidateUrl = modeMismatch ? '' : status['candidateUrl']?.toString() ?? '';
    final displayUrl = publicUrl.isNotEmpty ? publicUrl : candidateUrl;
    final unverifiedUrl = publicUrl.isEmpty && candidateUrl.isNotEmpty;
    final error = status['lastError']?.toString();
    final quick = mode == 'quick';
    final activeModeLabel = activeMode == 'quick' ? 'Quick' : 'Permanent';
    final stateLabel = modeMismatch
        ? running
            ? '$activeModeLabel active'
            : state == 'ERROR'
                ? '$activeModeLabel error'
                : '$activeModeLabel stopped'
        : connected
            ? 'Link working'
            : connecting
                ? 'Verifying link'
                : state == 'ERROR'
                    ? 'Link not working'
                    : 'Stopped';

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
              Icon(Icons.cloud_outlined, color: colors.primary, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Cloudflare remote access',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text('Optional remote access. Tailscale remains the default connection.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                  ],
                ),
              ),
              _StateLabel(
                label: stateLabel,
                color: running && modeMismatch || connected
                    ? colors.primary
                    : state == 'ERROR'
                        ? colors.error
                        : colors.onSurfaceVariant,
              ),
            ],
          ),
          const SizedBox(height: 14),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment<String>(
                value: 'permanent',
                label: Text('Permanent Connect'),
                icon: Icon(Icons.link_rounded),
              ),
              ButtonSegment<String>(
                value: 'quick',
                label: Text('Quick Connect'),
                icon: Icon(Icons.bolt_rounded),
              ),
            ],
            selected: {mode},
            showSelectedIcon: false,
            onSelectionChanged: busy ? null : (selection) => onModeChanged(selection.first),
          ),
          const SizedBox(height: 12),
          if (quick) ...[
            Text(
              'No Cloudflare account or domain required. PocketLink starts the official cloudflared Quick Tunnel and receives a temporary trycloudflare.com link. The link changes whenever the tunnel restarts.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.4),
            ),
          ] else ...[
            Text(
              'Deploy the PocketLink Worker from cloudflare/worker once. Set its TUNNEL_SECRET to the same secret saved below. Permanent Connect keeps a stable Worker address.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: workerUrlController,
              enabled: !busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Cloudflare Worker URL',
                hintText: 'https://pocketlink-relay.example.workers.dev',
                prefixIcon: Icon(Icons.link_rounded),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: secretController,
              enabled: !busy,
              obscureText: obscureSecret,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: configured ? 'Tunnel secret (saved encrypted)' : 'Tunnel secret',
                hintText: 'Generate a unique secret',
                prefixIcon: const Icon(Icons.key_rounded),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: obscureSecret ? 'Show secret' : 'Hide secret',
                  onPressed: onToggleSecretVisibility,
                  icon: Icon(obscureSecret ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : onGenerateSecret,
                  icon: const Icon(Icons.key_rounded, size: 17),
                  label: const Text('Generate secret'),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: secretController,
                  builder: (context, value, _) => OutlinedButton.icon(
                    onPressed: busy || value.text.isEmpty ? null : onCopySecret,
                    icon: const Icon(Icons.copy_rounded, size: 17),
                    label: const Text('Copy secret'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Start tunnel with host service'),
              subtitle: const Text('Reconnect automatically when PocketLink host starts.'),
              value: autoStart,
              onChanged: busy ? null : onAutoStartChanged,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: busy ? null : onSave,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('Save Cloudflare settings'),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : (modeMismatch ? onStart : running ? onStop : onStart),
                  icon: Icon(
                    modeMismatch
                        ? Icons.swap_horiz_rounded
                        : running
                            ? Icons.stop_rounded
                            : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(
                    modeMismatch
                        ? 'Switch to ${quick ? 'Quick' : 'Permanent'} Connect'
                        : running
                            ? 'Stop tunnel'
                            : 'Start tunnel',
                  ),
                ),
              ),
              if (displayUrl.isNotEmpty) ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: unverifiedUrl ? 'Copy unverified temporary URL' : 'Copy verified public login URL',
                  onPressed: onCopyUrl,
                  icon: const Icon(Icons.copy_rounded),
                ),
              ],
            ],
          ),
          if (quick && connecting) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Generating temporary link and verifying remote access. This can take a little time on slower networks.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (displayUrl.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              unverifiedUrl ? 'Unverified temporary link' : 'Host device link',
              style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 3),
            SelectableText(displayUrl, style: theme.textTheme.bodySmall?.copyWith(color: colors.primary)),
            if (unverifiedUrl) ...[
              const SizedBox(height: 4),
              Text(
                'Cloudflare assigned this hostname, but PocketLink has not verified public access. It may not resolve on the current network yet.',
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error, height: 1.35),
              ),
            ],
          ],
          if (error != null && error.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(error, style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
          ],
          const SizedBox(height: 8),
          Text(
            quick
                ? 'The public link is shown only after the remote PocketLink health check succeeds. Sign in with the Native server username and password configured above.'
                : 'The tunnel secret is stored encrypted with Android Keystore. The public Worker URL still requires your Native server username and password.',
            style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant, height: 1.35),
          ),
        ],
      ),
    );
  }
}

class _StateLabel extends StatelessWidget {
  const _StateLabel({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
        ),
      );
}
