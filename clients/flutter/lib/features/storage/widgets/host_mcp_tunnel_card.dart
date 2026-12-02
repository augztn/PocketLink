// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter/material.dart';

class HostMcpTunnelCard extends StatefulWidget {
  const HostMcpTunnelCard({
    required this.status,
    required this.tunnelIdController,
    required this.apiKeyController,
    required this.busy,
    required this.error,
    required this.onConfigure,
    required this.onRefresh,
    required this.onEnabledChanged,
    required this.onClear,
    super.key,
  });

  final Map<String, dynamic> status;
  final TextEditingController tunnelIdController;
  final TextEditingController apiKeyController;
  final bool busy;
  final String? error;
  final VoidCallback onConfigure;
  final VoidCallback onRefresh;
  final ValueChanged<bool> onEnabledChanged;
  final VoidCallback onClear;

  @override
  State<HostMcpTunnelCard> createState() => _HostMcpTunnelCardState();
}

class _HostMcpTunnelCardState extends State<HostMcpTunnelCard> {
  bool _obscureKey = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final configured = widget.status['configured'] == true;
    final enabled = widget.status['enabled'] == true;
    final state = widget.status['state']?.toString() ?? 'stopped';
    final connected = state == 'connected';
    final stateColor = connected
        ? Colors.green
        : (state == 'auth_failed' || state == 'tunnel_not_found' ? colors.error : colors.onSurfaceVariant);
    final lastCallMillis = (widget.status['lastCallAtMillis'] as num?)?.toInt() ?? 0;
    final lastError = widget.status['lastError']?.toString() ?? '';
    final requestsHandled = (widget.status['requestsHandled'] as num?)?.toInt() ?? 0;

    return Material(
      color: Colors.transparent,
      child: Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.cloud_sync_rounded, color: colors.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text('ChatGPT Secure MCP Tunnel',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            ),
            IconButton(
              tooltip: 'Refresh tunnel status',
              onPressed: widget.busy ? null : widget.onRefresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ]),
          Text(
            'Connects outbound to OpenAI over HTTPS. PocketLink does not expose an inbound public port. The runtime key is encrypted with Android Keystore. The remote tunnel is read-only; sensitive and destructive tools are not exposed.',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.4),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: widget.tunnelIdController,
            enabled: !widget.busy,
            autocorrect: false,
            textCapitalization: TextCapitalization.none,
            decoration: const InputDecoration(
              labelText: 'Tunnel ID',
              hintText: 'tunnel_…',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: widget.apiKeyController,
            enabled: !widget.busy,
            obscureText: _obscureKey,
            autocorrect: false,
            textCapitalization: TextCapitalization.none,
            decoration: InputDecoration(
              labelText: 'Runtime API key',
              hintText: 'Paste the tunnel runtime key',
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: IconButton(
                tooltip: _obscureKey ? 'Show key' : 'Hide key',
                onPressed: widget.busy ? null : () => setState(() => _obscureKey = !_obscureKey),
                icon: Icon(_obscureKey ? Icons.visibility_rounded : Icons.visibility_off_rounded),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: widget.busy ? null : widget.onConfigure,
              icon: const Icon(Icons.verified_user_outlined),
              label: const Text('Save and verify credentials'),
            ),
          ),
          if (widget.busy) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
          if (widget.error != null && widget.error!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(widget.error!, style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
          ],
          const Divider(height: 24),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable ChatGPT connection'),
            subtitle: Text(configured ? 'Tunnel state: $state' : 'Save and verify credentials first'),
            value: enabled,
            onChanged: widget.busy || !configured ? null : widget.onEnabledChanged,
          ),
          Row(children: [
            Icon(
              connected ? Icons.check_circle_rounded : Icons.info_outline_rounded,
              size: 18,
              color: stateColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                connected ? 'Connected · waiting for ChatGPT requests' : 'Status: $state',
                style: theme.textTheme.bodySmall?.copyWith(color: stateColor),
              ),
            ),
          ]),
          if (lastError.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Last issue: $lastError',
                style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
          ],
          if (requestsHandled > 0) ...[
            const SizedBox(height: 4),
            Text('Requests handled: $requestsHandled',
                style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
          ],
          if (lastCallMillis > 0) ...[
            const SizedBox(height: 4),
            Text(
              'Last request: ${DateTime.fromMillisecondsSinceEpoch(lastCallMillis).toLocal()}',
              style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ],
          if (configured) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: widget.busy ? null : widget.onClear,
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('Clear tunnel credentials'),
              ),
            ),
          ],
        ],
      ),
      ),
    );
  }
}
