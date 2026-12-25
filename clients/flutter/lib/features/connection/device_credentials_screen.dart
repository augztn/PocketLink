import 'package:material_ui/material_ui.dart';
import 'package:dio/dio.dart';

import '../../core/network/server_api.dart';

class DeviceCredentialsScreen extends StatefulWidget {
  const DeviceCredentialsScreen({required this.api, super.key});

  final ServerApi api;

  @override
  State<DeviceCredentialsScreen> createState() => _DeviceCredentialsScreenState();
}

class _DeviceCredentialsScreenState extends State<DeviceCredentialsScreen> {
  List<ApiDeviceCredential> _devices = const [];
  bool _loading = true;
  String? _error;
  final Set<String> _revoking = {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final devices = await widget.api.listDeviceCredentials();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is DioException && error.response?.statusCode == 403
            ? 'Device credentials must be managed with the server password or a browser session.'
            : 'Could not load device credentials. Check the server connection and try again.';
        _loading = false;
      });
    }
  }

  Future<void> _revoke(ApiDeviceCredential device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revoke device access?'),
        content: Text(
          '“' + device.label + '” will lose API access immediately. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _revoking.add(device.id));
    try {
      final revoked = await widget.api.revokeDeviceCredential(device.id);
      if (!mounted) return;
      if (!revoked) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This device credential was already revoked.')),
        );
      }
      await _refresh();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not revoke this device credential.')),
      );
    } finally {
      if (mounted) setState(() => _revoking.remove(device.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Device access'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.shield_outlined, size: 36),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _refresh,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                )
              : _devices.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.devices_other_rounded, size: 40),
                            const SizedBox(height: 12),
                            Text('No device credentials', style: theme.textTheme.titleMedium),
                            const SizedBox(height: 6),
                            Text(
                              'A credential is created automatically when this client connects with the server password.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: _devices.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final device = _devices[index];
                          final revoking = _revoking.contains(device.id);
                          return Card(
                            child: ListTile(
                              leading: const CircleAvatar(
                                child: Icon(Icons.devices_rounded),
                              ),
                              title: Text(device.label),
                              subtitle: Text(
                                'Created: ' + device.createdAt.toLocal().toString(),
                                maxLines: 2,
                              ),
                              trailing: revoking
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : IconButton(
                                      tooltip: 'Revoke device access',
                                      onPressed: () => _revoke(device),
                                      icon: const Icon(Icons.block_rounded),
                                    ),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
