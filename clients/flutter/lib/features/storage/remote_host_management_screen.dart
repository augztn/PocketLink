import 'package:flutter/material.dart';

import '../../core/network/server_api.dart';
import '../files/file_manager_screen.dart';
import '../files/documents_browser_screen.dart';
import '../library/photo_gallery_screen.dart';
import '../media/media_browser_screen.dart';
import '../media/discover/discover_screen.dart';
import '../media/media_library_catalog.dart';
import '../search/search_screen.dart';
import '../storage/storage_browser_screen.dart';
import '../hosting/application_hosting_screen.dart';
import '../ai/host_ai_model_manager_screen.dart';

class RemoteHostManagementScreen extends StatelessWidget {
  const RemoteHostManagementScreen({
    required this.api,
    this.onHome,
    super.key,
  });

  final ServerApi api;
  final VoidCallback? onHome;

  void _open(BuildContext context, Widget screen) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  Widget _entry(BuildContext context, String title, String subtitle,
      IconData icon, VoidCallback onTap) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onTap,
      ),
    );
  }

  String _sectionTitle(String section) => switch (section) {
        'overview' => 'Host Overview',
        'webdav' => 'WebDAV',
        'media' => 'Media Server',
        'cloudflare' => 'Remote Access',
        'mcp' => 'MCP Integration',
        'diagnostics' => 'Diagnostics',
        'storage' => 'Host Storage',
        _ => 'Host Services',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: onHome ?? () => Navigator.maybePop(context),
        ),
        title: const Text('Remote Host'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Text('Browse and manage features provided by the connected Host.',
              style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 14),
          _entry(context, 'Discover', 'Explore available media and sources',
              Icons.explore_rounded, () => _open(context, DiscoverScreen(api: api))),
          _entry(context, 'Photos', 'Browse photos stored on the Host',
              Icons.photo_library_rounded, () => _open(context, PhotoGalleryScreen(api: api))),
          _entry(context, 'Videos', 'Browse Host videos',
              Icons.play_circle_fill_rounded, () => _open(context, MediaBrowserScreen(api: api, type: MediaLibraryType.video))),
          _entry(context, 'Music', 'Browse Host music and albums',
              Icons.headphones_rounded, () => _open(context, MediaBrowserScreen(api: api, type: MediaLibraryType.music))),
          _entry(context, 'Documents', 'Browse Host documents',
              Icons.description_rounded, () => _open(context, DocumentsBrowserScreen(api: api))),
          _entry(context, 'Files', 'Browse Host folders and files',
              Icons.folder_rounded, () => _open(context, FileManagerScreen(api: api))),
          _entry(context, 'Search', 'Search content on the Host',
              Icons.search_rounded, () => _open(context, SearchScreen(api: api))),
          _entry(context, 'Storage', 'Browse Host storage',
              Icons.storage_rounded, () => _open(context, StorageBrowserScreen(api: api))),
          _entry(context, 'WebDAV', 'Configure Host WebDAV sharing',
              Icons.folder_shared_outlined, () => _open(context, _RemoteHostServicesScreen(api: api, section: 'webdav'))),
          _entry(context, 'Media Server', 'Manage DLNA, transcoding and indexing',
              Icons.cast_connected_rounded, () => _open(context, _RemoteHostServicesScreen(api: api, section: 'media'))),
          _entry(context, 'Remote Access', 'Manage Cloudflare connectivity',
              Icons.public_rounded, () => _open(context, _RemoteHostServicesScreen(api: api, section: 'cloudflare'))),
          _entry(context, 'MCP Integration', 'Manage paired MCP clients and approvals',
              Icons.hub_outlined, () => _open(context, _RemoteHostServicesScreen(api: api, section: 'mcp'))),
          _entry(context, 'Diagnostics', 'View Host operational events',
              Icons.receipt_long_outlined, () => _open(context, _RemoteHostServicesScreen(api: api, section: 'diagnostics'))),
          _entry(context, 'Host Overview', 'View connected Host health and storage status',
              Icons.monitor_heart_outlined, () => _open(context, _RemoteHostServicesScreen(api: api, section: 'overview'))),
          _entry(context, 'Local AI', 'Manage Host AI models',
              Icons.memory_rounded, () => _open(context, HostAiModelManagerScreen(api: api))),
          _entry(context, 'Application Hosting', 'Manage hosted apps and deployments',
              Icons.apps_rounded, () => _open(context, ApplicationHostingScreen(api: api))),
        ],
      ),
    );
  }
}

class _RemoteHostServicesScreen extends StatefulWidget {
  const _RemoteHostServicesScreen({
    required this.api,
    required this.section,
  });

  final ServerApi api;
  final String section;

  @override
  State<_RemoteHostServicesScreen> createState() =>
      _RemoteHostManagementScreenState();
}

class _RemoteHostManagementScreenState
    extends State<_RemoteHostServicesScreen> {
  String _sectionTitle(String section) => switch (section) {
        'overview' => 'Host Overview',
        'webdav' => 'WebDAV',
        'media' => 'Media Server',
        'cloudflare' => 'Remote Access',
        'mcp' => 'MCP Integration',
        'diagnostics' => 'Diagnostics',
        'storage' => 'Host Storage',
        _ => 'Host Services',
      };
  HostSystemTelemetry? _telemetry;
  Map<String, dynamic>? _webDav;
  Map<String, dynamic>? _dlna;
  Map<String, dynamic>? _transcoding;
  Map<String, dynamic>? _index;
  List<StorageVolume> _volumes = const [];
  List<MediaIndexSource> _sources = const [];
  Map<String, dynamic>? _cloudflare;
  Map<String, dynamic>? _mcp;
  List<Map<String, dynamic>> _diagnostics = const [];
  final TextEditingController _workerUrlController = TextEditingController();
  final TextEditingController _tunnelSecretController = TextEditingController();
  String _tunnelMode = 'permanent';
  bool _tunnelAutoStart = false;
  final Set<String> _busy = {};
  final Map<String, String> _errors = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _workerUrlController.dispose();
    _tunnelSecretController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    await Future.wait([
      _loadSection('overview', () async {
        _telemetry = await widget.api.systemTelemetry();
      }),
      _loadSection('webdav', () async {
        _webDav = await widget.api.hostWebDavSettings();
      }),
      _loadSection('dlna', () async {
        _dlna = await widget.api.hostDlnaSettings();
      }),
      _loadSection('transcoding', () async {
        _transcoding = await widget.api.hostTranscodingSettings();
      }),
      _loadSection('index', () async {
        _index = await widget.api.hostAutomaticIndexSettings();
      }),
      _loadSection('storage', () async {
        _volumes = await widget.api.listStorageVolumes();
      }),
      _loadSection('sources', () async {
        _sources = await widget.api.mediaIndexSources();
      }),
      _loadSection('cloudflare', () async {
        _cloudflare = await widget.api.remoteCloudflareSettings();
        _workerUrlController.text = _cloudflare?['worker_url']?.toString() ?? '';
        _tunnelMode = _cloudflare?['mode']?.toString() == 'quick' ? 'quick' : 'permanent';
        _tunnelAutoStart = _cloudflare?['auto_start'] == true;
      }),
      _loadSection('mcp', () async {
        _mcp = await widget.api.remoteMcpManagement();
      }),
      _loadSection('diagnostics', () async {
        _diagnostics = await widget.api.remoteHostDiagnostics();
      }),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadSection(
    String key,
    Future<void> Function() load,
  ) async {
    try {
      await load();
      _errors.remove(key);
    } catch (error) {
      _errors[key] = _friendlyError(error);
    }
  }

  String _friendlyError(Object error) {
    final text = error.toString();
    if (text.contains('404')) return 'This Host build does not expose this setting yet.';
    if (text.contains('401') || text.contains('403')) {
      return 'The Host rejected this request. Reconnect with an authorized account.';
    }
    return 'Could not communicate with the Host. Check the connection and retry.';
  }

  Future<void> _mutate(
    String key,
    Future<Map<String, dynamic>> Function() action,
    void Function(Map<String, dynamic>) apply,
  ) async {
    if (_busy.contains(key)) return;
    setState(() {
      _busy.add(key);
      _errors.remove(key);
    });
    try {
      final result = await action();
      if (mounted) setState(() => apply(result));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${_title(key)} updated on Host.')),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _errors[key] = _friendlyError(error));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update ${_title(key)}.')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(key));
    }
  }

  String _title(String key) => switch (key) {
        'webdav' => 'WebDAV',
        'dlna' => 'DLNA',
        'transcoding' => 'Transcoding',
        'index' => 'Media indexing',
        _ => 'Host settings',
      };

  Future<bool> _confirm(String title, String message, String action) async {
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  Widget _section({
    required String title,
    required String description,
    required String key,
    required Widget child,
    IconData icon = Icons.tune_rounded,
  }) {
    final error = _errors[key];
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title,
                      style: Theme.of(context).textTheme.titleMedium),
                ),
                if (_busy.contains(key))
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(description,
                style: Theme.of(context).textTheme.bodySmall),
            if (error != null) ...[
              const SizedBox(height: 10),
              Text(error,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }

  Widget _switch({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text(subtitle),
      value: value,
      onChanged: _busy.isNotEmpty ? null : onChanged,
    );
  }

  Widget _overview() {
    final telemetry = _telemetry;
    if (telemetry == null) {
      return _section(
        title: 'Host overview',
        description: 'Live device health from the connected Host.',
        key: 'overview',
        icon: Icons.monitor_heart_outlined,
        child: const Text('Host telemetry is unavailable.'),
      );
    }
    String percent(double? value) =>
        value == null ? 'Unavailable' : '${value.toStringAsFixed(0)}%';
    return _section(
      title: 'Host overview',
      description:
          '${telemetry.manufacturer ?? ''} ${telemetry.deviceModel ?? 'Connected device'} · Android ${telemetry.androidVersion ?? 'unknown'}',
      key: 'overview',
      icon: Icons.monitor_heart_outlined,
      child: Column(
        children: [
          _metric('CPU', percent(telemetry.cpuUsagePercent)),
          _metric('Memory', percent(telemetry.memoryUsagePercent)),
          _metric('Storage', percent(telemetry.storageUsagePercent)),
          _metric('Battery', telemetry.batteryPercent == null
              ? 'Unavailable'
              : '${telemetry.batteryPercent}% · ${telemetry.batteryStatus}'),
        ],
      ),
    );
  }

  Widget _metric(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );

  Widget _webDavSection() {
    final settings = _webDav;
    return _section(
      title: 'WebDAV',
      description:
          'Control the Host file-sharing listener. Writable access allows remote clients to create, upload, rename and delete files.',
      key: 'webdav',
      icon: Icons.folder_shared_outlined,
      child: settings == null
          ? const Text('WebDAV settings could not be loaded.')
          : Column(
              children: [
                _switch(
                  title: 'Enable WebDAV',
                  subtitle: 'Listener port ${settings['port'] ?? 8081}',
                  value: settings['enabled'] == true,
                  onChanged: (value) => _mutate(
                    'webdav',
                    () => widget.api.updateHostWebDavSettings(
                      enabled: value,
                      readEnabled: settings['read_enabled'] != false,
                      writeEnabled: settings['write_enabled'] == true,
                    ),
                    (result) => _webDav = result,
                  ),
                ),
                _switch(
                  title: 'Allow remote reads',
                  subtitle: 'List and download shared files.',
                  value: settings['read_enabled'] != false,
                  onChanged: (value) => _mutate(
                    'webdav',
                    () => widget.api.updateHostWebDavSettings(
                      enabled: settings['enabled'] == true,
                      readEnabled: value,
                      writeEnabled: settings['write_enabled'] == true,
                    ),
                    (result) => _webDav = result,
                  ),
                ),
                _switch(
                  title: 'Allow remote writes',
                  subtitle: 'Uploads, folder creation, rename and delete.',
                  value: settings['write_enabled'] == true,
                  onChanged: (value) async {
                    if (value &&
                        !await _confirm(
                          'Enable writable WebDAV?',
                          'Remote clients with Host credentials will be able to modify shared files. Only enable this on trusted networks.',
                          'Enable writes',
                        )) {
                      return;
                    }
                    if (!mounted) return;
                    await _mutate(
                      'webdav',
                      () => widget.api.updateHostWebDavSettings(
                        enabled: settings['enabled'] == true,
                        readEnabled: settings['read_enabled'] != false,
                        writeEnabled: value,
                      ),
                      (result) => _webDav = result,
                    );
                  },
                ),
                if (settings['running'] == true)
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Chip(label: Text('Running')),
                  ),
              ],
            ),
    );
  }

  Widget _dlnaSection() {
    final settings = _dlna;
    return _section(
      title: 'DLNA / UPnP',
      description:
          'Make Host media discoverable by compatible TVs and media players on the local network.',
      key: 'dlna',
      icon: Icons.cast_connected_rounded,
      child: settings == null
          ? const Text('DLNA settings could not be loaded.')
          : Column(
              children: [
                _switch(
                  title: 'Enable DLNA server',
                  subtitle:
                      'HTTP port ${settings['port'] ?? 8200} · discovery UDP ${settings['discovery_port'] ?? 1900}',
                  value: settings['enabled'] == true,
                  onChanged: (value) async {
                    if (value &&
                        !await _confirm(
                          'Enable DLNA?',
                          'This advertises the Host media library to devices on the local network.',
                          'Enable DLNA',
                        )) {
                      return;
                    }
                    if (!mounted) return;
                    await _mutate(
                      'dlna',
                      () => widget.api.updateHostDlnaSettings(enabled: value),
                      (result) => _dlna = result,
                    );
                  },
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Access: ${settings['access'] ?? 'private LAN'}'),
                ),
              ],
            ),
    );
  }

  Widget _transcodingSection() {
    final settings = _transcoding;
    return _section(
      title: 'Media transcoding',
      description:
          'Optional H.264/AAC MP4 conversion for clients that cannot play an original file.',
      key: 'transcoding',
      icon: Icons.video_settings_outlined,
      child: settings == null
          ? const Text('Transcoding settings could not be loaded.')
          : Column(
              children: [
                _switch(
                  title: 'Enable transcoding',
                  subtitle:
                      'Uses Host CPU, memory and storage. Jobs are bounded by Host policy.',
                  value: settings['enabled'] == true,
                  onChanged: (value) async {
                    if (value &&
                        !await _confirm(
                          'Enable transcoding?',
                          'Transcoding can increase CPU load, battery use and storage consumption on the Host.',
                          'Enable',
                        )) {
                      return;
                    }
                    if (!mounted) return;
                    await _mutate(
                      'transcoding',
                      () => widget.api.updateHostTranscodingSettings(
                          enabled: value),
                      (result) => _transcoding = result,
                    );
                  },
                ),
                _metric('Maximum concurrent jobs',
                    '${settings['max_concurrent_jobs'] ?? 1}'),
                _metric('Maximum input',
                    '${settings['max_input_bytes'] ?? 'Host limited'} bytes'),
              ],
            ),
    );
  }

  Widget _indexSection() {
    final settings = _index;
    return _section(
      title: 'Media Library indexing',
      description:
          'Configure automatic scans and scan triggers on the Host. Source selection and Android storage grants remain Host-owned.',
      key: 'index',
      icon: Icons.library_music_outlined,
      child: settings == null
          ? const Text('Index settings could not be loaded.')
          : Column(
              children: [
                _switch(
                  title: 'Automatic scanning',
                  subtitle: 'Periodically reconcile the media index.',
                  value: settings['enabled'] != false,
                  onChanged: (value) => _saveIndex(settings, enabled: value),
                ),
                _switch(
                  title: 'Scan on Host startup',
                  subtitle: 'Refresh the index when the Host service starts.',
                  value: settings['scan_on_startup'] != false,
                  onChanged: (value) =>
                      _saveIndex(settings, scanOnStartup: value),
                ),
                _switch(
                  title: 'Scan when storage changes',
                  subtitle: 'Refresh after removable storage changes.',
                  value: settings['scan_on_storage_change'] != false,
                  onChanged: (value) =>
                      _saveIndex(settings, scanOnStorageChange: value),
                ),
                if (_sources.isNotEmpty) ...[
                  const Divider(height: 24),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Indexed storage sources',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  ..._sources.map((source) => SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(source.volume),
                        subtitle: Text(source.available
                            ? 'Available · ${source.state}'
                            : 'Unavailable · reconnect or grant access on Host'),
                        value: source.enabled,
                        onChanged: source.available && _busy.isEmpty
                            ? (value) => _toggleSource(source, value)
                            : null,
                      )),
                ],
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy.isEmpty
                        ? () async {
                            try {
                              await widget.api.startMediaIndexScan();
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Host media scan requested.')),
                                );
                              }
                            } catch (_) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Could not start Host media scan.')),
                                );
                              }
                            }
                          }
                        : null,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Scan Host library now'),
                  ),
                ),
                DropdownButtonFormField<int>(
                  value: ((settings['interval_minutes'] as num?)?.toInt() ??
                          60)
                      .clamp(15, 1440)
                      .toInt(),
                  decoration:
                      const InputDecoration(labelText: 'Scan interval'),
                  items: const [15, 30, 60, 120, 360, 720, 1440]
                      .map((value) => DropdownMenuItem(
                            value: value,
                            child: Text(value < 60
                                ? '$value minutes'
                                : value % 60 == 0
                                    ? '${value ~/ 60} hours'
                                    : '$value minutes'),
                          ))
                      .toList(),
                  onChanged: _busy.isNotEmpty
                      ? null
                      : (value) {
                          if (value != null) {
                            _saveIndex(settings, intervalMinutes: value);
                          }
                        },
                ),
              ],
            ),
    );
  }

  Future<void> _toggleSource(MediaIndexSource source, bool enabled) async {
    if (_busy.contains('sources')) return;
    setState(() => _busy.add('sources'));
    try {
      final updated = await widget.api.updateMediaIndexSource(
        volume: source.volume,
        enabled: enabled,
      );
      if (mounted) setState(() => _sources = updated);
    } catch (error) {
      if (mounted) {
        setState(() => _errors['sources'] = _friendlyError(error));
      }
    } finally {
      if (mounted) setState(() => _busy.remove('sources'));
    }
  }

  Future<void> _saveIndex(
    Map<String, dynamic> current, {
    bool? enabled,
    bool? scanOnStartup,
    bool? scanOnStorageChange,
    int? intervalMinutes,
  }) async {
    final next = <String, dynamic>{
      ...current,
      'enabled': enabled ?? current['enabled'] != false,
      'scan_on_startup':
          scanOnStartup ?? current['scan_on_startup'] != false,
      'scan_on_storage_change':
          scanOnStorageChange ?? current['scan_on_storage_change'] != false,
      'interval_minutes':
          intervalMinutes ?? (current['interval_minutes'] as num?)?.toInt() ?? 60,
    };
    await _mutate(
      'index',
      () => widget.api.updateHostAutomaticIndexSettings(
        enabled: next['enabled'] == true,
        intervalMinutes: next['interval_minutes'] as int,
        scanOnStartup: next['scan_on_startup'] == true,
        scanOnStorageChange: next['scan_on_storage_change'] == true,
      ),
      (result) => _index = result,
    );
  }


  Widget _diagnosticsSection() => _section(
        title: 'Host diagnostics',
        description:
            'Latest redacted operational events from the Host. The journal is bounded and sensitive values and private paths are filtered before storage.',
        key: 'diagnostics',
        icon: Icons.receipt_long_outlined,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('${_diagnostics.length} recent events'),
                const Spacer(),
                TextButton.icon(
                  onPressed: _busy.isEmpty
                      ? () async {
                          try {
                            final items = await widget.api.remoteHostDiagnostics();
                            if (mounted) setState(() => _diagnostics = items);
                          } catch (error) {
                            if (mounted) setState(() => _errors['diagnostics'] = _friendlyError(error));
                          }
                        }
                      : null,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Refresh'),
                ),
                IconButton(
                  tooltip: 'Clear diagnostic journal',
                  onPressed: _busy.isEmpty && _diagnostics.isNotEmpty
                      ? () async {
                          if (!await _confirm(
                            'Clear Host diagnostics?',
                            'This deletes the retained diagnostic journal on the Host.',
                            'Clear logs',
                          )) return;
                          if (!mounted) return;
                          await _mutate(
                            'diagnostics',
                            () async {
                              await widget.api.clearRemoteHostDiagnostics();
                              return {'cleared': true};
                            },
                            (_) => _diagnostics = const [],
                          );
                        }
                      : null,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ],
            ),
            if (_diagnostics.isEmpty)
              const Text('No retained diagnostic events.')
            else
              ..._diagnostics.reversed.take(20).map((event) {
                final level = event['level']?.toString() ?? 'INFO';
                final time = event['timestamp'] is num
                    ? DateTime.fromMillisecondsSinceEpoch(
                        (event['timestamp'] as num).toInt())
                    : null;
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    level == 'ERROR' ? Icons.error_outline_rounded :
                    level == 'WARN' ? Icons.warning_amber_rounded :
                    Icons.info_outline_rounded,
                    color: level == 'ERROR'
                        ? Theme.of(context).colorScheme.error
                        : null,
                  ),
                  title: Text(event['message']?.toString() ?? 'Host event'),
                  subtitle: Text(
                    '${time?.toLocal().toString().substring(0, 19) ?? 'Unknown time'} · ${event['component'] ?? event['category'] ?? 'system'}',
                  ),
                  trailing: Text(level, style: Theme.of(context).textTheme.labelSmall),
                );
              }),
          ],
        ),
      );

  Future<void> _saveCloudflare() async {
    await _mutate(
      'cloudflare',
      () => widget.api.saveRemoteCloudflareSettings(
        mode: _tunnelMode,
        workerUrl: _workerUrlController.text.trim(),
        secret: _tunnelSecretController.text,
        autoStart: _tunnelAutoStart,
      ),
      (result) {
        _cloudflare = result;
        _tunnelSecretController.clear();
      },
    );
  }

  Future<void> _refreshMcp() async {
    final result = await widget.api.remoteMcpManagement();
    if (mounted) setState(() => _mcp = result);
  }

  Widget _cloudflareSection() {
    final config = _cloudflare;
    final status = config?['status'] is Map
        ? Map<String, dynamic>.from(config!['status'] as Map)
        : const <String, dynamic>{};
    return _section(
      title: 'Cloudflare remote access',
      description:
          'Configure Quick Connect or your permanent Cloudflare Worker tunnel. Tunnel secrets are write-only and are never returned to the Client.',
      key: 'cloudflare',
      icon: Icons.public_rounded,
      child: config == null
          ? const Text('Cloudflare controls are unavailable on this Host build.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<String>(
                  value: _tunnelMode,
                  decoration: const InputDecoration(labelText: 'Connection mode'),
                  items: const [
                    DropdownMenuItem(value: 'permanent', child: Text('Permanent Connect')),
                    DropdownMenuItem(value: 'quick', child: Text('Quick Connect')),
                  ],
                  onChanged: _busy.isEmpty
                      ? (value) => setState(() => _tunnelMode = value ?? 'permanent')
                      : null,
                ),
                if (_tunnelMode == 'permanent') ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _workerUrlController,
                    decoration: const InputDecoration(
                      labelText: 'Cloudflare Worker URL',
                      hintText: 'https://your-worker.example.workers.dev',
                    ),
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _tunnelSecretController,
                    obscureText: true,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: config['has_secret'] == true
                          ? 'Replace tunnel secret (optional)'
                          : 'Tunnel secret',
                      helperText: config['has_secret'] == true
                          ? 'Leave blank to keep the currently saved secret.'
                          : 'Generate and enter the same secret configured in your Worker.',
                    ),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Start tunnel automatically'),
                    value: _tunnelAutoStart,
                    onChanged: _busy.isEmpty
                        ? (value) => setState(() => _tunnelAutoStart = value)
                        : null,
                  ),
                ],
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: _busy.isEmpty ? _saveCloudflare : null,
                        child: const Text('Save configuration'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _busy.isEmpty
                          ? () async {
                              final active = status['running'] == true ||
                                  status['connected'] == true ||
                                  status['state'] == 'CONNECTING';
                              if (active &&
                                  !await _confirm(
                                    'Stop Cloudflare access?',
                                    'Remote access through this tunnel will be interrupted.',
                                    'Stop tunnel',
                                  )) return;
                              if (!mounted) return;
                              await _mutate(
                                'cloudflare',
                                active
                                    ? widget.api.stopRemoteCloudflare
                                    : widget.api.startRemoteCloudflare,
                                (result) => _cloudflare = {
                                  ...(_cloudflare ?? const <String, dynamic>{}),
                                  'status': result,
                                },
                              );
                              await _refreshMcp();
                            }
                          : null,
                      child: Text(
                          status['running'] == true || status['connected'] == true ||
                                  status['state'] == 'CONNECTING'
                              ? 'Stop'
                              : 'Start'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _metric('State', status['state']?.toString() ?? 'Unknown'),
                if (status['publicUrl'] != null)
                  SelectableText('Public URL: ${status['publicUrl']}'),
                if (status['lastError'] != null)
                  Text(status['lastError'].toString(),
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                if (config['has_secret'] == true)
                  const Text('A tunnel secret is saved on Host. Its value cannot be read remotely.'),
              ],
            ),
    );
  }

  Widget _mcpSection() {
    final data = _mcp;
    final status = data?['status'] is Map
        ? Map<String, dynamic>.from(data!['status'] as Map)
        : const <String, dynamic>{};
    final clients = (data?['clients'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
    final pending = (data?['pending_approvals'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
    return _section(
      title: 'MCP integration',
      description:
          'Manage the Host MCP endpoint, paired client access and pending approval requests.',
      key: 'mcp',
      icon: Icons.hub_outlined,
      child: data == null
          ? const Text('MCP administration is unavailable on this Host build.')
          : Column(
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Enable MCP server'),
                  subtitle: Text('${status['endpointPath'] ?? '/mcp'} · port ${status['port'] ?? 8000}'),
                  value: status['enabled'] == true,
                  onChanged: _busy.isEmpty
                      ? (value) async {
                          if (value &&
                              !await _confirm(
                                'Enable MCP server?',
                                'Paired MCP clients will be able to connect using their existing credentials and granted scopes.',
                                'Enable MCP',
                              )) return;
                          if (!mounted) return;
                          await _mutate(
                            'mcp',
                            () => widget.api.setRemoteMcpEnabled(value),
                            (_) {},
                          );
                          await _refreshMcp();
                        }
                      : null,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Paired clients (${clients.length})',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (clients.isEmpty)
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('No paired MCP clients'),
                    subtitle: Text('Pair new clients from the Host device.'),
                  ),
                ...clients.map((client) {
                  final id = client['id']?.toString() ?? '';
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(client['label']?.toString() ?? 'MCP client'),
                    subtitle: Text((client['scopes'] as List<dynamic>? ?? const []).join(', ')),
                    trailing: IconButton(
                      tooltip: 'Revoke client',
                      icon: const Icon(Icons.person_remove_alt_1_outlined),
                      onPressed: _busy.isEmpty
                          ? () async {
                              if (!await _confirm(
                                'Revoke MCP client?',
                                'This immediately invalidates its bearer token and removes its pending approvals.',
                                'Revoke',
                              )) return;
                              if (!mounted) return;
                              await _mutate(
                                'mcp',
                                () async => {
                                  'revoked': await widget.api.revokeRemoteMcpClient(id),
                                },
                                (_) {},
                              );
                              await _refreshMcp();
                            }
                          : null,
                    ),
                  );
                }),
                const Divider(),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Pending approvals (${pending.length})',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (pending.isEmpty)
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('No pending requests'),
                  ),
                ...pending.map((request) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(request['tool_name']?.toString() ?? 'MCP request'),
                      subtitle: Text('Client: ${request['client_id'] ?? 'unknown'}'),
                      trailing: IconButton(
                        tooltip: 'Reject request',
                        icon: const Icon(Icons.block_rounded),
                        onPressed: _busy.isEmpty
                            ? () async {
                                final id = request['id']?.toString() ?? '';
                                await _mutate(
                                  'mcp',
                                  () async => {
                                    'rejected': await widget.api.rejectRemoteMcpApproval(id),
                                  },
                                  (_) {},
                                );
                                await _refreshMcp();
                              }
                            : null,
                      ),
                    )),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'New client pairing and approval of sensitive operations remain Host-device actions.',
                  ),
                ),
              ],
            ),
    );
  }

  Widget _storageSection() => _section(
        title: 'Host storage',
        description:
            'Inspect storage volumes and current access state. Granting or replacing Android folder permissions must be done on the Host.',
        key: 'storage',
        icon: Icons.storage_rounded,
        child: _volumes.isEmpty
            ? const Text('No removable storage volumes are currently reported.')
            : Column(
                children: _volumes
                    .map((volume) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(volume.available
                              ? Icons.usb_rounded
                              : Icons.usb_off_rounded),
                          title: Text(volume.name),
                          subtitle: Text(
                              '${volume.available ? 'Available' : 'Unavailable'} · ${volume.writable ? 'Writable' : 'Read-only'}'),
                          trailing: const Icon(Icons.info_outline_rounded),
                        ))
                    .toList(growable: false),
              ),
      );

  Widget _localOnlySection() => Card(
        margin: const EdgeInsets.only(bottom: 14),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Host-device actions',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              const Text(
                'Android storage/USB permissions, SAF folder grants, background execution exemptions and OS-level service permissions require interaction on the Host device. Host login credential rotation and stopping the core Host service remain in the local Server Setup flow because a remote change can invalidate the Client\'s active connection. Cloudflare tunnel configuration is now remotely manageable above.',
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.memory_rounded),
                title: const Text('Local AI models'),
                subtitle: const Text(
                    'Manage Host GGUF models, runtime settings and model downloads.'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => HostAiModelManagerScreen(api: widget.api),
                  ),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.apps_rounded),
                title: const Text('Application Hosting'),
                subtitle: const Text(
                    'Manage hosted sites, deployments, secrets and backups.'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        ApplicationHostingScreen(api: widget.api),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.maybePop(context),
        ),
        title: Text(_sectionTitle(widget.section)),
        actions: [
          IconButton(
            tooltip: 'Refresh Host settings',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  Text(
                    'Changes are sent to the connected Host and saved there.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 14),
                  if (widget.section == 'overview') _overview(),
                  if (widget.section == 'webdav') _webDavSection(),
                  if (widget.section == 'media') ...[
                    _dlnaSection(),
                    _transcodingSection(),
                    _indexSection(),
                  ],
                  if (widget.section == 'cloudflare') _cloudflareSection(),
                  if (widget.section == 'mcp') _mcpSection(),
                  if (widget.section == 'diagnostics') _diagnosticsSection(),
                  if (widget.section == 'storage') _storageSection(),
                ],
              ),
            ),
    );
  }
}
