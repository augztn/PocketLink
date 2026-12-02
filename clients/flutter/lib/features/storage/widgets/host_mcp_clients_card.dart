// SPDX-License-Identifier: GPL-3.0-only
import 'package:material_ui/material_ui.dart';

class HostMcpClientsCard extends StatelessWidget {
  const HostMcpClientsCard({
    required this.clients,
    required this.busy,
    required this.error,
    required this.serverEnabled,
    required this.serverBusy,
    required this.serverError,
    required this.onServerEnabledChanged,
    required this.onRefresh,
    required this.onPair,
    required this.onRotate,
    required this.onRevoke,
    super.key,
  });

  final List<Map<String, dynamic>> clients;
  final bool busy;
  final String? error;
  final bool serverEnabled;
  final bool serverBusy;
  final String? serverError;
  final ValueChanged<bool> onServerEnabledChanged;
  final VoidCallback onRefresh;
  final VoidCallback onPair;
  final ValueChanged<String> onRotate;
  final ValueChanged<String> onRevoke;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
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
          Row(children: [
            Icon(Icons.devices_other_rounded, color: colors.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text('MCP server',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            ),
            IconButton(
              tooltip: 'Refresh paired clients',
              onPressed: busy ? null : onRefresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ]),
          Text(
            'PocketLink exposes a standard MCP Streamable HTTP endpoint. Pair any MCP-compatible client; each client gets its own scoped bearer token.',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.4),
          ),
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable MCP server'),
            subtitle: Text(serverEnabled
                ? 'Enabled · authenticated paired clients can connect'
                : 'Off by default · pair at least one client before enabling'),
            value: serverEnabled,
            onChanged: serverBusy || clients.isEmpty ? null : onServerEnabledChanged,
          ),
          if (serverBusy) const LinearProgressIndicator(),
          if (serverError != null && serverError!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(serverError!, style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
            ),
          const SizedBox(height: 8),
          Text('Endpoint on this device', style: theme.textTheme.labelLarge),
          const Text('http://127.0.0.1:8000/mcp', style: TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 6),
          Text('Endpoint from another device on your Tailscale network', style: theme.textTheme.labelLarge),
          const Text('http://<Host-Tailscale-IP>:8000/mcp', style: TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 6),
          Text(
            'Transport: Streamable HTTP · Authorization: Bearer token. Cleartext access is restricted to this device and Tailscale peers; ordinary LAN peers are blocked.',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.4),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: busy ? null : onPair,
              icon: const Icon(Icons.add_link_rounded),
              label: const Text('Pair a client'),
            ),
          ),
          if (busy) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
          if (error != null && error!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(error!, style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
          ],
          if (!busy && clients.isEmpty) ...[
            const SizedBox(height: 14),
            Text('No MCP clients are paired.',
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
          ],
          for (final client in clients) ...[
            const Divider(height: 20),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.devices_rounded, color: colors.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(client['label']?.toString() ?? 'Unnamed client',
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(
                    (client['scopes'] as List<dynamic>? ?? const []).join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(height: 2),
                  Text('Paired ${_formatDate(client['createdAtMillis'])}',
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
                  Text(client['id']?.toString() ?? '',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
                ]),
              ),
              PopupMenuButton<String>(
                enabled: !busy,
                tooltip: 'Client actions',
                onSelected: (action) {
                  final id = client['id']?.toString() ?? '';
                  if (id.isEmpty) return;
                  if (action == 'rotate') onRotate(id);
                  if (action == 'revoke') onRevoke(id);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rotate', child: Text('Rotate token')),
                  PopupMenuItem(value: 'revoke', child: Text('Revoke client')),
                ],
              ),
            ]),
          ],
        ],
      ),
    );
  }

  String _formatDate(dynamic value) {
    final milliseconds = value is num ? value.toInt() : int.tryParse(value?.toString() ?? '');
    if (milliseconds == null || milliseconds <= 0) return 'unknown';
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }
}
