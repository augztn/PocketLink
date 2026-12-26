// SPDX-License-Identifier: GPL-3.0-only
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

class HostMcpClientsCard extends StatelessWidget {
  const HostMcpClientsCard({
    required this.clients,
    required this.pendingApprovals,
    required this.onApproveApproval,
    required this.onRejectApproval,
    required this.busy,
    required this.error,
    required this.serverEnabled,
    required this.serverAddresses,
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
  final List<Map<String, dynamic>> pendingApprovals;
  final ValueChanged<String> onApproveApproval;
  final ValueChanged<String> onRejectApproval;
  final bool busy;
  final String? error;
  final bool serverEnabled;
  final List<String> serverAddresses;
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
          Material(
            color: Colors.transparent,
            child: SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable MCP server'),
            subtitle: Text(serverEnabled
                ? 'Enabled · authenticated paired clients can connect'
                : 'Off by default · pair at least one client before enabling'),
            value: serverEnabled,
            onChanged: serverBusy || (clients.isEmpty && !serverEnabled)
                ? null
                : onServerEnabledChanged,
            ),
          ),
          if (serverBusy) const LinearProgressIndicator(),
          if (serverError != null && serverError!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(serverError!, style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
            ),
          const SizedBox(height: 8),
          Text('Endpoint on this device', style: theme.textTheme.labelLarge),
          _endpointRow(context, 'http://127.0.0.1:8000/mcp'),
          const SizedBox(height: 8),
          Text('Endpoint from another device on your Tailscale network', style: theme.textTheme.labelLarge),
          if (serverAddresses.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'No Tailscale address detected. Connect Tailscale on the Host device, then refresh.',
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            )
          else
            for (final address in serverAddresses) ...[
              _endpointRow(context, 'http://${address.contains(':') ? '[$address]' : address}:8000/mcp'),
            ],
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
          if (pendingApprovals.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Pending owner approvals', style: theme.textTheme.titleSmall),
            for (final request in pendingApprovals) ...[
              const Divider(height: 16),
              Text(
                request['toolName']?.toString() ?? 'MCP action',
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              Text(
                'Client ${request['clientId'] ?? 'unknown'}',
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  request['arguments']?.toString() ?? '{}',
                  style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant),
                ),
              ),
              if (request['approved'] == true)
                Text(
                  'Approved once · waiting for client retry',
                  style: theme.textTheme.labelSmall?.copyWith(color: colors.primary),
                ),
              Row(children: [
                TextButton(
                  onPressed: busy || request['approved'] == true
                      ? null
                      : () => onRejectApproval(request['id'].toString()),
                  child: const Text('Reject'),
                ),
                const Spacer(),
                FilledButton.tonal(
                  onPressed: busy || request['approved'] == true
                      ? null
                      : () => onApproveApproval(request['id'].toString()),
                  child: const Text('Approve once'),
                ),
              ]),
            ],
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

  Widget _endpointRow(BuildContext context, String endpoint) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            endpoint,
            style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
          ),
        ),
        IconButton(
          tooltip: 'Copy MCP endpoint',
          visualDensity: VisualDensity.compact,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: endpoint));
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('MCP endpoint copied.'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          },
          icon: const Icon(Icons.copy_rounded, size: 18),
        ),
      ],
    );
  }

  String _formatDate(dynamic value) {
    final milliseconds = value is num ? value.toInt() : int.tryParse(value?.toString() ?? '');
    if (milliseconds == null || milliseconds <= 0) return 'unknown';
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }
}
