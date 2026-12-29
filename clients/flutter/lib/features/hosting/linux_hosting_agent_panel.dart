import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart';
import 'package:xterm2/flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'linux_hosting_agent_api.dart';

class LinuxHostingAgentPanel extends StatefulWidget {
  const LinuxHostingAgentPanel({super.key});

  @override
  State<LinuxHostingAgentPanel> createState() => _LinuxHostingAgentPanelState();
}

class _LinuxHostingAgentPanelState extends State<LinuxHostingAgentPanel> {
  final _api = LinuxHostingAgentApi();
  LinuxHostingAgentConfig? _config;
  Map<String, dynamic> _capabilities = const {};
  List<Map<String, dynamic>> _apps = const [];
  bool _loading = true;
  bool _busy = false;
  String? _busyApp;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  String _errorText(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] is String) {
        return data['detail'] as String;
      }
      return error.message ?? 'Linux Hosting Agent request failed.';
    }
    return error.toString();
  }

  void _notify(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _initialize() async {
    try {
      final config = await _api.loadConfig();
      if (!mounted) return;
      setState(() => _config = config);
      if (config != null) await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    final config = _config;
    if (config == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final values = await Future.wait<Object>([
        _api.capabilities(config),
        _api.applications(config),
      ]);
      if (!mounted) return;
      setState(() {
        _capabilities = values[0] as Map<String, dynamic>;
        _apps = values[1] as List<Map<String, dynamic>>;
      });
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _configure() async {
    final endpoint = TextEditingController(text: _config?.endpoint ?? '');
    final token = TextEditingController();
    final result = await showDialog<LinuxHostingAgentConfig>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Connect Linux Hosting Agent'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: endpoint,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Agent HTTPS URL',
                hintText: 'https://hosting.example.com',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: token,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Bearer API token',
                helperText: 'Leave blank to keep the saved token.',
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Use a private HTTPS ingress or Tailscale HTTPS proxy. Do not expose the management API directly to the public internet.',
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final current = await _api.loadConfig();
              final secret = token.text.trim().isEmpty
                  ? current?.token ?? ''
                  : token.text.trim();
              final address = endpoint.text.trim();
              if (!LinuxHostingAgentApi.isValidEndpoint(address) ||
                  secret.length < 32) {
                return;
              }
              Navigator.pop(
                dialogContext,
                LinuxHostingAgentConfig(endpoint: address, token: secret),
              );
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    endpoint.dispose();
    token.dispose();
    if (result == null || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final capabilities = await _api.capabilities(result);
      final apps = await _api.applications(result);
      await _api.saveConfig(endpoint: result.endpoint, token: result.token);
      if (!mounted) return;
      setState(() {
        _config = result;
        _capabilities = capabilities;
        _apps = apps;
        _loading = false;
      });
      _notify('Linux Hosting Agent connected.');
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }


  Future<void> _manageDomain(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null || app['kind'] == 'telegram_bot') return;
    final controller = TextEditingController();
    try {
      final action = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Custom domain · ${app['name'] ?? 'Website'}'),
          content: TextField(
            controller: controller,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Public domain',
              hintText: 'app.example.com',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'cancel'),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'remove'),
              child: const Text('Remove domain'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, 'save'),
              child: const Text('Save domain'),
            ),
          ],
        ),
      );
      if (action == null || action == 'cancel' || !mounted) return;
      setState(() => _busyApp = app['id'] as String);
      if (action == 'remove') {
        await _api.removeDomain(config, app['id'] as String);
        if (mounted) _notify('Custom domain removed.');
      } else {
        final result = await _api.configureDomain(
          config,
          appId: app['id'] as String,
          domain: controller.text,
        );
        if (mounted) _notify('Domain configured: ${result['https_url'] ?? controller.text}');
      }
      await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      controller.dispose();
      if (mounted) setState(() => _busyApp = null);
    }
  }

  Future<void> _deploymentHistory(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final items = await _api.deploymentHistory(config, app['id'] as String);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Deployment history · ${app['name'] ?? 'Application'}'),
          content: SizedBox(
            width: 560,
            child: items.isEmpty
                ? const Text('No deployments are recorded yet.')
                : ListView.builder(
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final id = item['id']?.toString() ?? '';
                      final active = item['active'] == true;
                      final created = item['created'];
                      final date = created is num
                          ? DateTime.fromMillisecondsSinceEpoch(created.toInt() * 1000).toLocal().toString()
                          : 'Unknown date';
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('${active ? 'ACTIVE · ' : ''}${id.length > 12 ? id.substring(0, 12) : id}'),
                        subtitle: Text('${item['state'] ?? item['runtime'] ?? 'release'} · $date'),
                        trailing: active
                            ? const Icon(Icons.check_circle_outline)
                            : IconButton(
                                tooltip: 'Roll back to this deployment',
                                icon: const Icon(Icons.restore_rounded),
                                onPressed: id.isEmpty ? null : () async {
                                  final confirm = await showDialog<bool>(
                                    context: dialogContext,
                                    builder: (confirmContext) => AlertDialog(
                                      title: const Text('Roll back deployment?'),
                                      content: const Text('The selected release will become active. The current deployment will be replaced.'),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(confirmContext, false), child: const Text('Cancel')),
                                        FilledButton(onPressed: () => Navigator.pop(confirmContext, true), child: const Text('Roll back')),
                                      ],
                                    ),
                                  );
                                  if (confirm != true || !mounted) return;
                                  try {
                                    await _api.rollback(config, appId: app['id'] as String, releaseId: id);
                                    if (mounted) Navigator.pop(dialogContext);
                                    await _refresh();
                                    if (mounted) _notify('Deployment rollback completed.');
                                  } catch (error) {
                                    if (mounted) setState(() => _error = _errorText(error));
                                  }
                                },
                              ),
                      );
                    },
                  ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _showAlerts(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final items = await _api.alerts(config, app['id'] as String);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Workload alerts · ${app['name'] ?? 'Application'}'),
          content: SizedBox(
            width: 520,
            child: items.isEmpty
                ? const Text('No workload alerts recorded.')
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final item in items)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            item['status'] == 'resolved' ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                          ),
                          title: Text('${item['metric'] ?? 'resource'} · ${item['status'] ?? 'unknown'}'),
                          subtitle: Text('Observed ${item['observed_value'] ?? '—'}% · started ${item['started_at'] ?? '—'} · resolved ${item['resolved_at'] ?? '—'}'),
                        ),
                    ],
                  ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _downloadAppBackup(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final bytes = await _api.downloadBackup(config, app['id'] as String);
      if (!mounted) return;
      final name = 'pocketlink-${app['slug'] ?? app['id']}-backup.zip';
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save PocketLink application backup',
        fileName: name,
        type: FileType.custom,
        allowedExtensions: const ['zip'],
        bytes: Uint8List.fromList(bytes),
      );
      if (mounted && saved != null) _notify('Backup saved.');
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _deleteHostedApp(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final confirmation = TextEditingController();
    final slug = app['slug'] as String? ?? '';
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Delete hosted application?'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This permanently removes ${app['name']}, its deployments, workload data, secrets, schedules, domain and stored backups. This cannot be undone.',
                ),
                const SizedBox(height: 12),
                Text('Type "$slug" to confirm.'),
                const SizedBox(height: 8),
                TextField(
                  controller: confirmation,
                  autofocus: true,
                  autocorrect: false,
                  onChanged: (_) => update(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Application slug',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: confirmation.text.trim() == slug && slug.isNotEmpty
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              child: const Text('Delete permanently'),
            ),
          ],
        ),
      ),
    );
    confirmation.dispose();
    if (approved != true || !mounted) return;
    setState(() {
      _busy = true;
      _busyApp = app['id'] as String;
    });
    try {
      await _api.deleteApplication(config, app['id'] as String);
      if (!mounted) return;
      _notify('Application deleted.');
      await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyApp = null;
        });
      }
    }
  }

  Future<void> _openWebDashboard() async {
    final endpoint = _config?.endpoint;
    if (endpoint == null) return;
    try {
      final opened = await launchUrl(
        Uri.parse('$endpoint/dashboard'),
        mode: LaunchMode.externalApplication,
      );
      if (!opened && mounted) {
        _notify('Could not open the Linux Hosting web dashboard.');
      }
    } catch (error) {
      if (mounted) {
        _notify('Could not open the Linux Hosting web dashboard: $error');
      }
    }
  }

  Future<void> _disconnect() async {
    await _api.disconnect();
    if (!mounted) return;
    setState(() {
      _config = null;
      _apps = const [];
      _capabilities = const {};
      _error = null;
    });
  }

  Future<void> _create() async {
    final config = _config;
    if (config == null) return;
    final name = TextEditingController();
    final slug = TextEditingController();
    final runtimes = <String>[
      'static',
      if (_capabilities['node_runtime'] == true) 'node',
      if (_capabilities['python_runtime'] == true) 'python',
      if (_capabilities['go_runtime'] == true) 'go',
      if (_capabilities['php_runtime'] == true) 'php',
      if (_capabilities['bun_runtime'] == true) 'bun',
      if (_capabilities['deno_runtime'] == true) 'deno',
    ];
    final dynamicRuntimes =
        runtimes.where((value) => value != 'static').toList(growable: false);
    String runtime = 'static';
    String kind = 'website';

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('New Linux application'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Application name'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: slug,
                decoration: const InputDecoration(labelText: 'URL slug'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'Application type'),
                items: [
                  const DropdownMenuItem(value: 'website', child: Text('Website')),
                  if (dynamicRuntimes.isNotEmpty)
                    const DropdownMenuItem(value: 'telegram_bot', child: Text('Telegram bot')),
                ],
                onChanged: (value) => update(() {
                  kind = value ?? 'website';
                  if (kind == 'telegram_bot' && runtime == 'static') {
                    runtime = dynamicRuntimes.first;
                  }
                }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: runtime,
                decoration: const InputDecoration(labelText: 'Runtime'),
                items: [
                  for (final value in runtimes.where(
                    (item) => kind != 'telegram_bot' || item != 'static',
                  ))
                    DropdownMenuItem(value: value, child: Text(value.toUpperCase())),
                ],
                onChanged: (value) => update(() => runtime = value ?? runtime),
              ),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final appName = name.text.trim();
                final appSlug = slug.text.trim();
                final validSlug = RegExp(
                  r'^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$',
                ).hasMatch(appSlug);
                if (appName.isEmpty ||
                    appName.length > 64 ||
                    !validSlug ||
                    (kind == 'telegram_bot' && runtime == 'static')) {
                  return;
                }
                Navigator.pop(dialogContext, {
                  'name': appName,
                  'slug': appSlug,
                  'runtime': runtime,
                  'kind': kind,
                });
              },
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    name.dispose();
    slug.dispose();
    if (result == null || !mounted) return;

    setState(() => _busy = true);
    try {
      await _api.createApplication(
        config,
        name: result['name']!,
        slug: result['slug']!,
        runtime: result['runtime']!,
        kind: result['kind']!,
      );
      await _refresh();
      if (mounted) _notify('Linux application created.');
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deploy(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final id = app['id'] as String;
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = picked?.path;
    if (path == null || path.isEmpty || !mounted) return;

    setState(() => _busyApp = id);
    try {
      await _api.deployArchive(
        config,
        appId: id,
        archivePath: path,
        isStatic: app['runtime'] == 'static',
      );
      await _refresh();
      if (mounted) _notify('Deployment built and activated.');
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
    }
  }


  Future<void> _deployGitHub(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    final repository = TextEditingController();
    final branch = TextEditingController(text: 'main');
    final token = TextEditingController();
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Deploy from GitHub'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: repository,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Repository URL',
                hintText: 'https://github.com/owner/repository',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: branch,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Branch'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: token,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Private repository token (optional)',
                helperText: 'Fine-grained token: repository Contents read-only. Used once; never saved.',
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (repository.text.trim().isEmpty || branch.text.trim().isEmpty) return;
              Navigator.pop(dialogContext, {
                'repository': repository.text.trim(),
                'branch': branch.text.trim(),
                'token': token.text.trim(),
              });
            },
            child: const Text('Deploy'),
          ),
        ],
      ),
    );
    repository.dispose();
    branch.dispose();
    token.dispose();
    if (result == null || !mounted) return;

    setState(() { _busyApp = appId; _error = null; });
    try {
      await _api.deployGitHub(
        config,
        appId: appId,
        repositoryUrl: result['repository']!,
        branch: result['branch']!,
        accessToken: result['token'],
        isStatic: app['runtime'] == 'static',
      );
      await _refresh();
      if (mounted) _notify('GitHub deployment built and activated.');
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
    }
  }


  Future<void> _restoreBackup() async {
    final config = _config;
    if (config == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Restore application backup?'),
        content: const Text(
          'The backup must use the same hosting encryption key. Restore never overwrites an existing app. Dynamic workloads will be restored stopped and must be started manually.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = picked?.path;
    if (path == null || path.isEmpty || !mounted) return;
    setState(() { _busy = true; _error = null; });
    try {
      final restored = await _api.restoreBackup(config, archivePath: path);
      await _refresh();
      if (mounted) {
        _notify('Restored ${restored['name'] ?? 'application'}. Dynamic workloads remain stopped until started.');
      }
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _action(Map<String, dynamic> app, String action) async {
    final config = _config;
    if (config == null) return;
    final id = app['id'] as String;
    setState(() => _busyApp = id);
    try {
      await _api.lifecycle(config, appId: id, action: action);
      await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
    }
  }


  Future<void> _manageDatabases(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    final name = TextEditingController();
    List<Map<String, dynamic>> databases;
    try {
      databases = await _api.databases(config, appId);
    } catch (error) {
      if (mounted) _notify(_errorText(error));
      return;
    }
    if (!mounted) return;
    var busy = false;
    String? failure;
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, updateDialog) => AlertDialog(
            title: Text('${app['name']} · SQLite databases'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Databases are stored under the application persistent /data/databases directory. Stop the workload before deleting a database.'),
                    const SizedBox(height: 12),
                    if (databases.isEmpty) const Text('No SQLite databases created.'),
                    for (final database in databases)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.storage_rounded),
                        title: Text('${database['name']}.sqlite3'),
                        subtitle: Text('${database['size_bytes'] ?? 0} bytes'),
                        trailing: IconButton(
                          tooltip: 'Delete database',
                          onPressed: busy ? null : () async {
                            final confirmed = await showDialog<bool>(
                              context: dialogContext,
                              builder: (confirmContext) => AlertDialog(
                                title: const Text('Delete SQLite database?'),
                                content: Text('Permanently delete ${database['name']}.sqlite3? The application must be stopped.'),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(confirmContext, false), child: const Text('Cancel')),
                                  FilledButton(onPressed: () => Navigator.pop(confirmContext, true), child: const Text('Delete')),
                                ],
                              ),
                            );
                            if (confirmed != true) return;
                            updateDialog(() { busy = true; failure = null; });
                            try {
                              await _api.deleteDatabase(config, appId: appId, name: database['name'] as String);
                              databases = await _api.databases(config, appId);
                            } catch (error) {
                              failure = _errorText(error);
                            } finally {
                              updateDialog(() => busy = false);
                            }
                          },
                          icon: const Icon(Icons.delete_outline_rounded),
                        ),
                      ),
                    if (failure != null)
                      Text(failure!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    const SizedBox(height: 8),
                    TextField(
                      controller: name,
                      maxLength: 48,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'New database name',
                        hintText: 'appdata',
                        helperText: 'Lowercase letters, digits, _ and -; starts with a letter.',
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed: busy ? null : () async {
                          final databaseName = name.text.trim();
                          if (!RegExp(r'^[a-z][a-z0-9_-]{0,47}
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    final name = TextEditingController();
    final value = TextEditingController();
    try {
      final initialNames = await _api.secretNames(config, appId);
      if (!mounted) return;
      final names = List<String>.from(initialNames);
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, updateDialog) => AlertDialog(
            title: Text('${app['name']} · Environment secrets'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Values are encrypted at rest and never returned by the API. Restart the workload after changing a secret so the new environment is applied.'),
                  const SizedBox(height: 12),
                  if (names.isEmpty)
                    const Text('No secrets configured.')
                  else
                    SizedBox(
                      height: 120,
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final secretName in names)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(secretName, style: const TextStyle(fontFamily: 'monospace')),
                              trailing: IconButton(
                                tooltip: 'Delete secret',
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: () async {
                                  try {
                                    await _api.deleteSecret(config, appId: appId, name: secretName);
                                    updateDialog(() => names.remove(secretName));
                                  } catch (error) {
                                    if (mounted) setState(() => _error = _errorText(error));
                                  }
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  const Divider(),
                  TextField(
                    controller: name,
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Environment variable name',
                      hintText: 'TELEGRAM_BOT_TOKEN',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: value,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'Secret value'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Done'),
              ),
              FilledButton(
                onPressed: () async {
                  try {
                    final secretName = name.text.trim().toUpperCase();
                    await _api.putSecret(
                      config,
                      appId: appId,
                      name: secretName,
                      value: value.text,
                    );
                    updateDialog(() {
                      if (!names.contains(secretName)) names.add(secretName);
                      names.sort();
                      value.clear();
                    });
                    if (mounted) _notify('Secret saved. Restart the workload to apply it.');
                  } catch (error) {
                    if (mounted) setState(() => _error = _errorText(error));
                  }
                },
                child: const Text('Save secret'),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      name.dispose();
      value.dispose();
    }
  }


  Future<void> _manageHealthCheck(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null || app['runtime'] == 'static') return;
    final appId = app['id'] as String;
    final path = TextEditingController();
    final expectedStatus = TextEditingController();
    final requestTimeout = TextEditingController();
    final startupTimeout = TextEditingController();
    try {
      final initial = await _api.healthCheck(config, appId);
      final health = Map<String, dynamic>.from(initial['health_check'] as Map);
      final configured = initial['configured'] == true;
      path.text = health['path'] as String? ?? '/';
      expectedStatus.text = health['expected_status']?.toString() ?? '';
      requestTimeout.text = '${health['request_timeout_seconds'] ?? 1}';
      startupTimeout.text = '${health['startup_timeout_seconds'] ?? 20}';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app['name']} · Health check'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('The agent probes this path on the private workload port before marking a website ready. Settings apply on the next start or restart. Redirects are not followed.'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: path,
                    decoration: const InputDecoration(
                      labelText: 'HTTP path',
                      hintText: '/health/ready',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: expectedStatus,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Expected HTTP status (optional)',
                      helperText: '200–499; empty accepts any response below 500',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: requestTimeout,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Request timeout (seconds)',
                      helperText: '0.2–5 seconds',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: startupTimeout,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Startup deadline (seconds)',
                      helperText: '1–120 seconds',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            if (configured)
              TextButton(
                onPressed: () async {
                  try {
                    await _api.resetHealthCheck(config, appId);
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) _notify('Default HTTP health check restored.');
                  } catch (error) {
                    if (mounted) _notify(_errorText(error));
                  }
                },
                child: const Text('Restore defaults'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final statusText = expectedStatus.text.trim();
                final status = statusText.isEmpty ? null : int.tryParse(statusText);
                final requestSeconds = double.tryParse(requestTimeout.text.trim());
                final startupSeconds = double.tryParse(startupTimeout.text.trim());
                if ((statusText.isNotEmpty && status == null) ||
                    requestSeconds == null ||
                    startupSeconds == null) {
                  _notify('Enter valid status and timeout values.');
                  return;
                }
                try {
                  await _api.updateHealthCheck(
                    config,
                    appId: appId,
                    path: path.text.trim(),
                    expectedStatus: status,
                    requestTimeoutSeconds: requestSeconds,
                    startupTimeoutSeconds: startupSeconds,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                  if (mounted) _notify('Health check saved. Restart the workload to apply it.');
                } catch (error) {
                  if (mounted) _notify(_errorText(error));
                }
              },
              child: const Text('Save health check'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      path.dispose();
      expectedStatus.dispose();
      requestTimeout.dispose();
      startupTimeout.dispose();
    }
  }


  Future<void> _manageResourceLimits(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null || app['runtime'] == 'static') return;
    final appId = app['id'] as String;
    final memory = TextEditingController();
    final cpu = TextEditingController();
    final pids = TextEditingController();
    try {
      final initial = await _api.resourceLimits(config, appId);
      final limits = Map<String, dynamic>.from(initial['limits'] as Map);
      final ceilings = Map<String, dynamic>.from(initial['host_ceilings'] as Map);
      final configured = initial['configured'] == true;
      memory.text = '${limits['memory_mib']}';
      cpu.text = '${limits['cpu_cores']}';
      pids.text = '${limits['pids']}';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app['name']} · Resource limits'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Limits are saved per application and applied the next time the workload starts, is redeployed, or is restarted. Saving does not interrupt a running workload.'),
                const SizedBox(height: 12),
                TextField(
                  controller: memory,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Memory (MiB)',
                    helperText: '64–${ceilings['memory_mib']} MiB',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: cpu,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'CPU cores',
                    helperText: '0.1–${ceilings['cpu_cores']} cores',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: pids,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Maximum processes (PIDs)',
                    helperText: '16–${ceilings['pids']} processes',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (configured)
              TextButton(
                onPressed: () async {
                  try {
                    await _api.resetResourceLimits(config, appId);
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) _notify('Host resource defaults restored. Restart the workload to apply them.');
                  } catch (error) {
                    if (mounted) _notify(_errorText(error));
                  }
                },
                child: const Text('Use host defaults'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final memoryMib = int.tryParse(memory.text.trim());
                final cpuCores = double.tryParse(cpu.text.trim());
                final processLimit = int.tryParse(pids.text.trim());
                if (memoryMib == null || cpuCores == null || processLimit == null) {
                  _notify('Enter valid numeric resource limits.');
                  return;
                }
                try {
                  await _api.updateResourceLimits(
                    config,
                    appId: appId,
                    memoryMib: memoryMib,
                    cpuCores: cpuCores,
                    pids: processLimit,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                  if (mounted) _notify('Resource limits saved. Restart the workload to apply them.');
                } catch (error) {
                  if (mounted) _notify(_errorText(error));
                }
              },
              child: const Text('Save limits'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      memory.dispose();
      cpu.dispose();
      pids.dispose();
    }
  }

  Future<void> _buildLogs(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      var builds = await _api.builds(config, app['id'] as String);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: Text('${app['name']} · Build history'),
            content: SizedBox(
              width: 560,
              height: 380,
              child: builds.isEmpty
                  ? const Text('No builds recorded.')
                  : ListView(
                      children: [
                        for (final build in builds)
                          ExpansionTile(
                            leading: Icon(
                              build['status'] == 'succeeded'
                                  ? Icons.check_circle_rounded
                                  : build['status'] == 'failed'
                                      ? Icons.error_outline_rounded
                                      : build['status'] == 'cancelled'
                                          ? Icons.cancel_outlined
                                          : Icons.hourglass_top_rounded,
                              color: build['status'] == 'failed'
                                  ? Theme.of(context).colorScheme.error
                                  : null,
                            ),
                            title: Text('${(build['status'] as String? ?? 'unknown').toUpperCase()} · ${build['runtime'] ?? ''}'),
                            subtitle: Text(DateTime.fromMillisecondsSinceEpoch(
                              ((build['created'] as num?)?.toInt() ?? 0) * 1000,
                            ).toLocal().toString()),
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: SelectableText(
                                  build['log'] as String? ?? '',
                                  style: const TextStyle(fontFamily: 'monospace'),
                                ),
                              ),
                              if (build['status'] == 'building')
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 8,
                                    right: 8,
                                    bottom: 8,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton.icon(
                                      icon: const Icon(Icons.cancel_outlined),
                                      label: const Text('Cancel build'),
                                      onPressed: () async {
                                        final buildId = build['id'];
                                        if (buildId is! String) return;
                                        try {
                                          await _api.cancelBuild(
                                            config,
                                            appId: app['id'] as String,
                                            buildId: buildId,
                                          );
                                          final refreshed = await _api.builds(
                                            config,
                                            app['id'] as String,
                                          );
                                          if (dialogContext.mounted) {
                                            setDialogState(() => builds = refreshed);
                                          }
                                          if (mounted) {
                                            _notify('Build cancellation requested.');
                                          }
                                        } catch (error) {
                                          if (mounted) {
                                            _notify(_errorText(error));
                                          }
                                        }
                                      },
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _manageSshTerminalKeys(Map<String, dynamic> app) async {
    final config = _config;
    final appId = app['id'] as String?;
    if (config == null || appId == null) return;
    final publicKey = TextEditingController();
    List<Map<String, dynamic>> keys = const [];
    Map<String, dynamic> details = const {};
    try {
      details = await _api.terminalSshKeys(config, appId);
      keys = (details['items'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    } catch (error) {
      if (mounted) _notify(_errorText(error));
      publicKey.dispose();
      return;
    }
    if (!mounted) {
      publicKey.dispose();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) {
          final username = details['username'] as String? ?? app['slug'] as String? ?? 'app';
          final port = details['port'] as int? ?? 8023;
          final host = Uri.parse(config.endpoint).host;
          final fingerprint =
              _capabilities['ssh_terminal_host_key_fingerprint'] as String?;
          return AlertDialog(
            title: Text('SSH terminal · ${app['name'] ?? 'Application'}'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Key-only access to this application’s isolated terminal. '
                    'Exec commands, SFTP/SCP and port forwarding are disabled.',
                  ),
                  const SizedBox(height: 10),
                  SelectableText('ssh -p $port $username@$host'),
                  if (fingerprint != null && fingerprint.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SelectableText('Host key: $fingerprint'),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: publicKey,
                    minLines: 2,
                    maxLines: 4,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'OpenSSH public key',
                      hintText: 'ssh-ed25519 AAAA…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonalIcon(
                      onPressed: _busy ? null : () async {
                        try {
                          await _api.addTerminalSshKey(
                            config,
                            appId: appId,
                            publicKey: publicKey.text,
                          );
                          final refreshed = await _api.terminalSshKeys(config, appId);
                          update(() {
                            details = refreshed;
                            keys = (refreshed['items'] as List? ?? const [])
                                .whereType<Map>()
                                .map((item) => Map<String, dynamic>.from(item))
                                .toList();
                            publicKey.clear();
                          });
                        } catch (error) {
                          if (dialogContext.mounted) {
                            ScaffoldMessenger.of(dialogContext).showSnackBar(
                              SnackBar(content: Text(_errorText(error))),
                            );
                          }
                        }
                      },
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Register key'),
                    ),
                  ),
                  const Divider(height: 20),
                  Text('REGISTERED KEYS · ${keys.length}'),
                  const SizedBox(height: 6),
                  if (keys.isEmpty)
                    const Text('No SSH keys registered.')
                  else
                    SizedBox(
                      height: 180,
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: keys.length,
                        itemBuilder: (context, index) {
                          final key = keys[index];
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(key['fingerprint'] as String? ?? 'SSH key'),
                            subtitle: Text(
                              '${key['key_type'] ?? 'key'} · added ${key['created'] ?? ''}',
                            ),
                            trailing: IconButton(
                              tooltip: 'Revoke key',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: _busy ? null : () async {
                                try {
                                  await _api.deleteTerminalSshKey(
                                    config,
                                    appId: appId,
                                    keyId: key['id'] as String,
                                  );
                                  update(() => keys = keys
                                      .where((item) => item['id'] != key['id'])
                                      .toList());
                                } catch (error) {
                                  if (dialogContext.mounted) {
                                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                                      SnackBar(content: Text(_errorText(error))),
                                    );
                                  }
                                }
                              },
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    publicKey.dispose();
  }

  Future<void> _terminal(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    WebSocket? socket;
    StreamSubscription<dynamic>? subscription;
    StateSetter? updateDialog;
    var closed = false;
    final terminal = Terminal(maxLines: 10000);
    final outputBytes = StreamController<List<int>>();
    final decodedOutput = outputBytes.stream
        .transform(Utf8Decoder(allowMalformed: true))
        .listen(terminal.write);

    try {
      socket = await _api.connectTerminal(config, appId: appId);
      terminal.onOutput = (data) {
        final activeSocket = socket;
        if (activeSocket == null || activeSocket.readyState != WebSocket.open) {
          return;
        }
        final bytes = utf8.encode(data);
        const frameLimit = 32 * 1024;
        for (var offset = 0; offset < bytes.length; offset += frameLimit) {
          final end = offset + frameLimit < bytes.length
              ? offset + frameLimit
              : bytes.length;
          activeSocket.add(bytes.sublist(offset, end));
        }
      };
      terminal.onResize = (columns, rows, pixelWidth, pixelHeight) {
        final activeSocket = socket;
        if (activeSocket != null && activeSocket.readyState == WebSocket.open) {
          activeSocket.add(jsonEncode({
            'type': 'resize',
            'rows': rows.clamp(2, 200).toInt(),
            'columns': columns.clamp(2, 400).toInt(),
          }));
        }
      };

      subscription = socket.listen(
        (event) {
          if (event is List<int>) {
            outputBytes.add(event);
          } else if (event is String) {
            try {
              final message = jsonDecode(event);
              if (message is Map && message['type'] == 'ready') {
                terminal.write('\\r\\n[Connected to isolated workload terminal]\\r\\n');
                socket?.add(jsonEncode({
                  'type': 'resize',
                  'rows': terminal.viewHeight.clamp(2, 200).toInt(),
                  'columns': terminal.viewWidth.clamp(2, 400).toInt(),
                }));
              } else if (message is Map && message['type'] == 'exit') {
                terminal.write('\\r\\n[Shell exited: ${message['code']}]\\r\\n');
              }
            } catch (_) {
              terminal.write(event);
            }
          }
          updateDialog?.call(() {});
        },
        onError: (Object error) {
          terminal.write('\\r\\n[Terminal error: ${_errorText(error)}]\\r\\n');
          updateDialog?.call(() {});
        },
        onDone: () {
          closed = true;
          terminal.write('\\r\\n[Terminal connection closed]\\r\\n');
          updateDialog?.call(() {});
        },
      );

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            updateDialog = setDialogState;
            return AlertDialog(
              title: Text('${app['name']} · Workload Terminal'),
              content: SizedBox(
                width: MediaQuery.of(dialogContext).size.width * 0.9,
                height: MediaQuery.of(dialogContext).size.height * 0.72,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.circle,
                          size: 9,
                          color: closed ? Colors.redAccent : Colors.greenAccent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            closed ? 'Disconnected' : 'Isolated container · /workspace read-only · /data writable',
                            style: Theme.of(dialogContext).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          color: const Color(0xFF000000),
                          child: TerminalView(
                            terminal,
                            autofocus: true,
                            autoResize: true,
                            theme: TerminalThemes.whiteOnBlack,
                            textStyle: const TerminalStyle(
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Input is confined to this workload container. Installed shell tools depend on its runtime image.',
                      style: Theme.of(dialogContext).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close terminal'),
                ),
              ],
            );
          },
        ),
      );
    } catch (error) {
      if (mounted) _notify('Terminal unavailable: ${_errorText(error)}');
    } finally {
      updateDialog = null;
      terminal.onOutput = null;
      terminal.onResize = null;
      await subscription?.cancel();
      await outputBytes.close();
      await decodedOutput.asFuture<void>();
      if (socket != null) {
        try {
          await socket.close(WebSocketStatus.normalClosure);
        } catch (_) {}
      }
    }
  }

  Future<void> _logs(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final value = await _api.logs(config, app['id'] as String);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app['name']} · Logs'),
          content: SizedBox(
            width: 560,
            height: 360,
            child: SingleChildScrollView(
              child: SelectableText(
                value.isEmpty ? 'No logs available.' : value,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  String _scheduleIntervalLabel(int seconds) {
    if (seconds % 86400 == 0) return 'every ${seconds ~/ 86400} day(s)';
    if (seconds % 3600 == 0) return 'every ${seconds ~/ 3600} hour(s)';
    if (seconds % 60 == 0) return 'every ${seconds ~/ 60} minute(s)';
    return 'every $seconds seconds';
  }

  Future<void> _manageSchedules(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    try {
      var schedules = await _api.schedules(config, appId);
      if (!mounted) return;
      var action = 'restart';
      var intervalSeconds = 3600;
      var busy = false;
      String? error;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text('Automation · ${app['name'] ?? 'Application'}'),
            content: SizedBox(
              width: 560,
              height: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Schedules repeat at the selected interval. Start is idempotent, stop leaves an app stopped, and restart recreates its workload. Minimum interval: 5 minutes.',
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: action,
                          decoration: const InputDecoration(labelText: 'Action'),
                          items: const [
                            DropdownMenuItem(value: 'start', child: Text('Start')),
                            DropdownMenuItem(value: 'stop', child: Text('Stop')),
                            DropdownMenuItem(value: 'restart', child: Text('Restart')),
                          ],
                          onChanged: busy ? null : (value) {
                            if (value != null) setDialogState(() => action = value);
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: intervalSeconds,
                          decoration: const InputDecoration(labelText: 'Interval'),
                          items: const [
                            DropdownMenuItem(value: 300, child: Text('5 minutes')),
                            DropdownMenuItem(value: 900, child: Text('15 minutes')),
                            DropdownMenuItem(value: 1800, child: Text('30 minutes')),
                            DropdownMenuItem(value: 3600, child: Text('1 hour')),
                            DropdownMenuItem(value: 21600, child: Text('6 hours')),
                            DropdownMenuItem(value: 86400, child: Text('1 day')),
                            DropdownMenuItem(value: 604800, child: Text('7 days')),
                          ],
                          onChanged: busy ? null : (value) {
                            if (value != null) setDialogState(() => intervalSeconds = value);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: busy ? null : () async {
                        setDialogState(() { busy = true; error = null; });
                        try {
                          await _api.createSchedule(
                            config,
                            appId: appId,
                            action: action,
                            intervalSeconds: intervalSeconds,
                          );
                          schedules = await _api.schedules(config, appId);
                        } catch (failure) {
                          error = _errorText(failure);
                        } finally {
                          if (dialogContext.mounted) setDialogState(() => busy = false);
                        }
                      },
                      icon: const Icon(Icons.add_alarm_rounded),
                      label: const Text('Add schedule'),
                    ),
                  ),
                  if (busy) const LinearProgressIndicator(),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  const Divider(height: 20),
                  Expanded(
                    child: schedules.isEmpty
                        ? const Center(child: Text('No schedules configured.'))
                        : ListView.separated(
                            itemCount: schedules.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final schedule = schedules[index];
                              final nextRun = (schedule['next_run'] as num?)?.toInt();
                              final nextRunLabel = nextRun == null
                                  ? 'Next run unavailable'
                                  : 'Next: ${DateTime.fromMillisecondsSinceEpoch(nextRun * 1000).toLocal()}';
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text('${(schedule['action'] as String? ?? 'action').toUpperCase()} · ${_scheduleIntervalLabel((schedule['interval_seconds'] as num?)?.toInt() ?? 0)}'),
                                subtitle: Text('$nextRunLabel\nLast: ${schedule['last_status'] ?? 'pending'}${schedule['last_error'] == null ? '' : ' · ${schedule['last_error']}'}'),
                                isThreeLine: schedule['last_error'] != null,
                                leading: Switch(
                                  value: schedule['enabled'] == true,
                                  onChanged: busy ? null : (enabled) async {
                                    setDialogState(() { busy = true; error = null; });
                                    try {
                                      await _api.setScheduleEnabled(
                                        config,
                                        appId: appId,
                                        scheduleId: schedule['id'] as String,
                                        enabled: enabled,
                                      );
                                      schedules = await _api.schedules(config, appId);
                                    } catch (failure) {
                                      error = _errorText(failure);
                                    } finally {
                                      if (dialogContext.mounted) setDialogState(() => busy = false);
                                    }
                                  },
                                ),
                                trailing: IconButton(
                                  tooltip: 'Delete schedule',
                                  onPressed: busy ? null : () async {
                                    setDialogState(() { busy = true; error = null; });
                                    try {
                                      await _api.deleteSchedule(
                                        config,
                                        appId: appId,
                                        scheduleId: schedule['id'] as String,
                                      );
                                      schedules = await _api.schedules(config, appId);
                                    } catch (failure) {
                                      error = _errorText(failure);
                                    } finally {
                                      if (dialogContext.mounted) setDialogState(() => busy = false);
                                    }
                                  },
                                  icon: const Icon(Icons.delete_outline_rounded),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    } catch (failure) {
      if (mounted) setState(() => _error = _errorText(failure));
    }
  }

  Future<void> _metricsHistory(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final appId = app['id'] as String;
      await _api.metrics(config, appId);
      final values = await Future.wait<Object>([
        _api.metricsHistory(config, appId, limit: 60),
        _api.metricsAlerts(config, appId, limit: 50),
      ]);
      final samples = values[0] as List<Map<String, dynamic>>;
      final alerts = values[1] as List<Map<String, dynamic>>;
      if (!mounted) return;
      String percent(dynamic value) => value is num ? value.toStringAsFixed(1) + '%' : '—';
      String mib(dynamic value) => value is num
          ? (value / (1024 * 1024)).toStringAsFixed(1) + ' MiB'
          : '—';
      String bytes(dynamic value) {
        if (value is! num) return '—';
        const units = ['B', 'KiB', 'MiB', 'GiB'];
        var amount = value.toDouble();
        var unit = 0;
        while (amount >= 1024 && unit < units.length - 1) {
          amount /= 1024;
          unit++;
        }
        return amount.toStringAsFixed(1) + ' ' + units[unit];
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Metrics history · ' + (app['name'] as String? ?? 'Application')),
          content: SizedBox(
            width: 560,
            height: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (alerts.isNotEmpty) ...[
                  Text('Resource alerts', style: Theme.of(dialogContext).textTheme.titleSmall),
                  SizedBox(
                    height: 112,
                    child: ListView(
                      children: [
                        for (final alert in alerts.take(2))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              alert['status'] == 'active' ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
                              color: alert['status'] == 'active' ? Theme.of(dialogContext).colorScheme.error : null,
                            ),
                            title: Text('${(alert['metric'] as String? ?? 'resource').toUpperCase()} ${alert['status'] == 'active' ? 'above threshold' : 'alert resolved'}'),
                            subtitle: Text('Peak ${percent(alert['observed_value'])} · threshold ${percent(alert['threshold_percent'])}'),
                          ),
                      ],
                    ),
                  ),
                  const Divider(),
                ],
                Text('Metrics history', style: Theme.of(dialogContext).textTheme.titleSmall),
                Expanded(
                  child: samples.isEmpty
                    ? const Center(child: Text('No metrics samples yet. The collector records active workloads automatically at its configured interval (60 seconds by default).'))
                    : ListView.separated(
                    itemCount: samples.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final sample = samples[index];
                      final timestamp = (sample['sampled_at'] as num?)?.toInt() ?? 0;
                      final used = sample['memory_usage_bytes'];
                      final total = sample['memory_limit_bytes'];
                      return ListTile(
                        dense: true,
                        title: Text(DateTime.fromMillisecondsSinceEpoch(
                          timestamp * 1000,
                        ).toLocal().toString()),
                        subtitle: Text(
                          'CPU ' + percent(sample['cpu_percent']) +
                          ' · RAM ' + mib(used) + ' / ' + mib(total) +
                          ' · PIDs ' + (sample['process_count']?.toString() ?? '—'),
                        ),
                        trailing: Text(
                          '↓ ' + bytes(sample['network_rx_bytes']) + '\n↑ ' + bytes(sample['network_tx_bytes']),
                          textAlign: TextAlign.end,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _manageSftp() async {
    final config = _config;
    if (config == null) return;
    try {
      var status = await _api.sftpStatus(config);
      var users = await _api.sftpUsers(config);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, updateDialog) {
            Future<void> refresh() async {
              try {
                final values = await Future.wait<Object>([
                  _api.sftpStatus(config),
                  _api.sftpUsers(config),
                ]);
                if (!dialogContext.mounted) return;
                updateDialog(() {
                  status = values[0] as Map<String, dynamic>;
                  users = values[1] as List<Map<String, dynamic>>;
                });
              } catch (error) {
                if (mounted) _notify(_errorText(error));
              }
            }

            Future<void> addUser() async {
              final username = TextEditingController();
              final password = TextEditingController();
              var writable = false;
              final draft = await showDialog<Map<String, Object?>>(
                context: dialogContext,
                builder: (createContext) => StatefulBuilder(
                  builder: (createContext, updateCreate) => AlertDialog(
                    title: const Text('Create SFTP account'),
                    content: SizedBox(
                      width: 420,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextField(
                            controller: username,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'Username',
                              helperText: '3–32 lowercase letters, digits, "_" or "-".',
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: password,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'Password',
                              helperText: 'Use at least 16 characters.',
                            ),
                          ),
                          const SizedBox(height: 8),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: writable,
                            onChanged: (value) => updateCreate(() => writable = value),
                            title: const Text('Allow uploads and changes'),
                            subtitle: const Text('Off by default: read-only access.'),
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(createContext),
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        onPressed: () {
                          Navigator.pop(createContext, {
                            'username': username.text.trim(),
                            'password': password.text,
                            'writable': writable,
                          });
                        },
                        child: const Text('Create account'),
                      ),
                    ],
                  ),
                ),
              );
              username.dispose();
              password.dispose();
              if (draft == null || !dialogContext.mounted) return;
              try {
                final created = await _api.createSftpUser(
                  config,
                  username: draft['username']! as String,
                  password: draft['password']! as String,
                  writable: draft['writable']! as bool,
                );
                await refresh();
                if (!dialogContext.mounted) return;
                final host = (status['host'] as String? ?? '').trim();
                final port = status['port'] ?? 8022;
                await showDialog<void>(
                  context: dialogContext,
                  builder: (credentialContext) => AlertDialog(
                    title: const Text('SFTP account created'),
                    content: SizedBox(
                      width: 480,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('Copy the password now. It is not stored in readable form and cannot be retrieved later.'),
                            const SizedBox(height: 12),
                            const Text('SERVER'),
                            SelectableText('sftp://${host.isEmpty ? "your-host-or-tailscale-ip" : host}:$port'),
                            const SizedBox(height: 8),
                            const Text('USERNAME'),
                            SelectableText(created['username'] as String),
                            const SizedBox(height: 8),
                            const Text('PASSWORD'),
                            SelectableText(draft['password']! as String),
                            const SizedBox(height: 8),
                            Text(
                              created['writable'] == 1
                                  ? 'This account can upload and modify files.'
                                  : 'This account is read-only.',
                            ),
                          ],
                        ),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(credentialContext),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                );
              } catch (error) {
                if (dialogContext.mounted) _notify(_errorText(error));
              }
            }

            Future<void> manageKeys(String username) async {
              final publicKey = TextEditingController();
              var keys = <Map<String, dynamic>>[];
              try {
                keys = await _api.sftpUserKeys(config, username: username);
              } catch (error) {
                publicKey.dispose();
                if (dialogContext.mounted) _notify(_errorText(error));
                return;
              }
              if (!dialogContext.mounted) {
                publicKey.dispose();
                return;
              }
              await showDialog<void>(
                context: dialogContext,
                builder: (keyContext) => StatefulBuilder(
                  builder: (keyContext, updateKeys) => AlertDialog(
                    title: Text('SSH keys · $username'),
                    content: SizedBox(
                      width: 520,
                      height: 420,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Generate a key with: ssh-keygen -t ed25519 -C "pocketlink". Paste the resulting .pub file contents here. Ed25519, RSA (2048-bit minimum) and ECDSA are supported. The private key stays on your client and must never be uploaded.',
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: publicKey,
                            minLines: 2,
                            maxLines: 4,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'OpenSSH public key',
                              hintText: 'ssh-ed25519 AAAA…',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: FilledButton.icon(
                              onPressed: () async {
                                try {
                                  await _api.addSftpUserKey(
                                    config,
                                    username: username,
                                    publicKey: publicKey.text.trim(),
                                  );
                                  publicKey.clear();
                                  final refreshed = await _api.sftpUserKeys(
                                    config,
                                    username: username,
                                  );
                                  if (keyContext.mounted) {
                                    updateKeys(() => keys = refreshed);
                                    await refresh();
                                  }
                                } catch (error) {
                                  if (keyContext.mounted) _notify(_errorText(error));
                                }
                              },
                              icon: const Icon(Icons.key_rounded),
                              label: const Text('Add key'),
                            ),
                          ),
                          const Divider(),
                          const Text('REGISTERED KEYS'),
                          const SizedBox(height: 6),
                          Expanded(
                            child: keys.isEmpty
                                ? const Center(child: Text('No SSH keys registered.'))
                                : ListView(
                                    children: [
                                      for (final key in keys)
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          title: Text(key['key_type'] as String? ?? 'SSH key'),
                                          subtitle: SelectableText(
                                            key['fingerprint'] as String? ?? '',
                                          ),
                                          trailing: IconButton(
                                            tooltip: 'Revoke key',
                                            icon: const Icon(Icons.delete_outline_rounded),
                                            onPressed: () async {
                                              try {
                                                await _api.deleteSftpUserKey(
                                                  config,
                                                  username: username,
                                                  keyId: key['id'] as String,
                                                );
                                                final refreshed = await _api.sftpUserKeys(
                                                  config,
                                                  username: username,
                                                );
                                                if (keyContext.mounted) {
                                                  updateKeys(() => keys = refreshed);
                                                  await refresh();
                                                }
                                              } catch (error) {
                                                if (keyContext.mounted) _notify(_errorText(error));
                                              }
                                            },
                                          ),
                                        ),
                                    ],
                                  ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Security: adding the first key permanently switches this account to public-key authentication. Removing every key does not restore password login; add a replacement key to regain access.',
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(keyContext),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                ),
              );
              publicKey.dispose();
            }

            Future<void> removeUser(String username) async {
              final confirmed = await showDialog<bool>(
                context: dialogContext,
                builder: (confirmContext) => AlertDialog(
                  title: Text('Delete SFTP account "$username"?'),
                  content: const Text('This revokes access and permanently deletes this account’s SFTP home directory and its files.'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(confirmContext, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(confirmContext, true),
                      child: const Text('Delete account and files'),
                    ),
                  ],
                ),
              );
              if (confirmed != true) return;
              try {
                await _api.deleteSftpUser(config, username: username);
                await refresh();
              } catch (error) {
                if (dialogContext.mounted) _notify(_errorText(error));
              }
            }

            return AlertDialog(
              title: const Text('Restricted SFTP service'),
              content: SizedBox(
                width: 560,
                height: 440,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status['listening'] == true
                          ? 'Listening on port ${status['port'] ?? 8022}'
                          : status['online'] == true
                              ? 'Service process online · listener stopped'
                              : 'SFTP sidecar is offline. Update the Linux Compose stack to install it.',
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'sftp://${(status['host'] as String? ?? '').isEmpty ? "your-host-or-tailscale-ip" : status['host']}:${status['port'] ?? 8022}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (status['error'] is String && (status['error'] as String).isNotEmpty)
                      Text(
                        status['error'] as String,
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    if (status['host_key_fingerprint'] is String)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: SelectableText(
                          'SSH host key · ${status['host_key_fingerprint']}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    const SizedBox(height: 6),
                    const Text(
                      'Each account is jailed to its own folder. Shell, command execution and SSH port forwarding are disabled. New accounts are read-only.',
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: status['enabled'] == true,
                      onChanged: _busy ? null : (enabled) async {
                        try {
                          await _api.setSftpEnabled(config, enabled: enabled);
                          await refresh();
                        } catch (error) {
                          if (dialogContext.mounted) _notify(_errorText(error));
                        }
                      },
                      title: const Text('Enable SFTP listener'),
                      subtitle: const Text('Separate service on TCP port 8022.'),
                    ),
                    Row(
                      children: [
                        Text('ACCOUNTS · ${users.length}'),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: addUser,
                          icon: const Icon(Icons.person_add_alt_1_rounded),
                          label: const Text('Add account'),
                        ),
                      ],
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: users.isEmpty
                          ? const Center(child: Text('No SFTP accounts configured.'))
                          : ListView(
                              children: [
                                for (final user in users)
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(user['username'] as String? ?? 'Unknown'),
                                    subtitle: Text(
                                      '${user['enabled'] == 1 ? "Enabled" : "Disabled"} · ${user['writable'] == 1 ? "Read/write" : "Read-only"} · ${user['key_auth_required'] == 1 ? "SSH key only" : "Password until key added"}',
                                    ),
                                    trailing: Wrap(
                                      spacing: 0,
                                      children: [
                                        IconButton(
                                          tooltip: 'Manage SSH public keys',
                                          onPressed: () => manageKeys(user['username'] as String),
                                          icon: const Icon(Icons.key_rounded),
                                        ),
                                        IconButton(
                                          tooltip: user['enabled'] == 1
                                              ? 'Disable account'
                                              : 'Enable account',
                                          onPressed: () async {
                                            try {
                                              await _api.updateSftpUser(
                                                config,
                                                username: user['username'] as String,
                                                enabled: user['enabled'] != 1,
                                              );
                                              await refresh();
                                            } catch (error) {
                                              if (dialogContext.mounted) _notify(_errorText(error));
                                            }
                                          },
                                          icon: Icon(
                                            user['enabled'] == 1
                                                ? Icons.lock_open_rounded
                                                : Icons.lock_outline_rounded,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: user['writable'] == 1
                                              ? 'Make read-only'
                                              : 'Allow uploads',
                                          onPressed: () async {
                                            try {
                                              await _api.updateSftpUser(
                                                config,
                                                username: user['username'] as String,
                                                writable: user['writable'] != 1,
                                              );
                                              await refresh();
                                            } catch (error) {
                                              if (dialogContext.mounted) _notify(_errorText(error));
                                            }
                                          },
                                          icon: Icon(
                                            user['writable'] == 1
                                                ? Icons.edit_rounded
                                                : Icons.visibility_rounded,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Delete account and files',
                                          onPressed: () => removeUser(user['username'] as String),
                                          icon: const Icon(Icons.delete_outline_rounded),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _configureWebhook(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final repository = TextEditingController();
    final branch = TextEditingController(text: 'main');
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${app['name']} · GitHub push deploy'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: repository,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Public GitHub repository URL',
                hintText: 'https://github.com/owner/repository',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: branch,
              decoration: const InputDecoration(labelText: 'Deploy branch'),
            ),
            const SizedBox(height: 8),
            if (_capabilities['github_webhooks'] != true)
              Text(
                'Public delivery is not enabled. Set POCKETLINK_GITHUB_WEBHOOK_DOMAIN and DNS on the Linux host first.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const Text(
              'A signing secret is generated and shown once. Add the URL and secret in GitHub Settings → Webhooks using application/json and SHA-256.',
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (repository.text.trim().isEmpty ||
                  branch.text.trim().isEmpty) {
                return;
              }
              Navigator.pop(dialogContext, {
                'repository': repository.text.trim(),
                'branch': branch.text.trim(),
              });
            },
            child: const Text('Generate webhook'),
          ),
        ],
      ),
    );
    repository.dispose();
    branch.dispose();
    if (result == null || !mounted) return;

    try {
      final configured = await _api.configureWebhook(
        config,
        appId: app['id'] as String,
        repositoryUrl: result['repository']!,
        branch: result['branch']!,
      );
      if (!mounted) return;
      final webhookUrl = Uri.parse(config.endpoint)
          .resolve(configured['webhook_url'] as String)
          .toString();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('GitHub webhook secret'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Copy both values now. The signing secret cannot be retrieved again. Configure GitHub to send push events with application/json.',
                  ),
                  const SizedBox(height: 12),
                  const Text('PAYLOAD URL'),
                  SelectableText(webhookUrl),
                  const SizedBox(height: 12),
                  const Text('SECRET'),
                  SelectableText(
                    configured['secret'] as String,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final colors = Theme.of(context).colorScheme;
    final runtimes = ['node', 'python', 'go', 'php', 'bun', 'deno']
        .where((runtime) => _capabilities['${runtime}_runtime'] == true)
        .map((runtime) => runtime.toUpperCase())
        .toList(growable: false);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.dns_rounded),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Linux Hosting Agent',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (config != null)
                  IconButton(
                    tooltip: 'Open web dashboard',
                    onPressed: _busy ? null : _openWebDashboard,
                    icon: const Icon(Icons.open_in_browser_rounded),
                  ),
                if (config != null)
                  IconButton(
                    tooltip: 'Refresh Linux apps',
                    onPressed: _loading ? null : _refresh,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                IconButton(
                  tooltip: config == null ? 'Connect agent' : 'Agent settings',
                  onPressed: _busy ? null : _configure,
                  icon: const Icon(Icons.settings_ethernet_rounded),
                ),
              ],
            ),
            Text(
              config == null
                  ? 'Connect a separate Linux host to deploy websites and supervised workloads.'
                  : config.endpoint,
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            if (config == null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _configure,
                  icon: const Icon(Icons.link_rounded),
                  label: const Text('Connect agent'),
                ),
              )
            else ...[
              const SizedBox(height: 8),
              if (_error != null)
                Text(_error!, style: TextStyle(color: colors.error)),
              if (_loading)
                const LinearProgressIndicator()
              else ...[
                Text(
                  'RUNTIMES · ${runtimes.join(' · ')}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : _create,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('New app'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _manageSftp,
                      icon: const Icon(Icons.folder_shared_outlined),
                      label: const Text('SFTP access'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _restoreBackup,
                      icon: const Icon(Icons.settings_backup_restore_rounded),
                      label: const Text('Restore backup'),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _busy ? null : _disconnect,
                      child: const Text('Disconnect'),
                    ),
                  ],
                ),
                if (_apps.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('No Linux applications yet.'),
                  )
                else
                  for (final app in _apps)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        app['kind'] == 'telegram_bot'
                            ? Icons.smart_toy_outlined
                            : Icons.web_rounded,
                      ),
                      title: Text(app['name'] as String? ?? 'Application'),
                      subtitle: Text(
                        '${(app['runtime'] as String? ?? 'unknown').toUpperCase()} · ${(app['state'] as String? ?? 'unknown').toUpperCase()}',
                      ),
                      trailing: Wrap(
                        spacing: 0,
                        children: [
                          PopupMenuButton<String>(
                            tooltip: 'All application operations',
                            enabled: !_busy && _busyApp != app['id'],
                            onSelected: (action) {
                              switch (action) {
                                case 'domain': _manageDomain(app); break;
                                case 'history': _deploymentHistory(app); break;
                                case 'alerts': _showAlerts(app); break;
                                case 'backup': _downloadAppBackup(app); break;
                                case 'delete': _deleteHostedApp(app); break;
                                case 'databases': _manageDatabases(app); break;
                                case 'schedules': _manageSchedules(app); break;
                                case 'metrics_history': _metricsHistory(app); break;
                                case 'health': _manageHealthCheck(app); break;
                                case 'limits': _manageResourceLimits(app); break;
                                case 'webhook': _configureWebhook(app); break;
                                case 'terminal': _terminal(app); break;
                                case 'ssh_keys': _manageSshTerminalKeys(app); break;
                                case 'start': _action(app, 'start'); break;
                                case 'stop': _action(app, 'stop'); break;
                                case 'restart': _action(app, 'restart'); break;
                                case 'builds': _buildLogs(app); break;
                                case 'logs': _logs(app); break;
                              }
                            },
                            itemBuilder: (context) {
                              final isDynamicRuntime = app['runtime'] != 'static';
                              return [
                                if (app['kind'] != 'telegram_bot')
                                  const PopupMenuItem(value: 'domain', child: ListTile(leading: Icon(Icons.language_rounded), title: Text('Custom domain / HTTPS'))),
                                const PopupMenuItem(value: 'history', child: ListTile(leading: Icon(Icons.history_rounded), title: Text('Deployment history / rollback'))),
                                const PopupMenuItem(value: 'webhook', child: ListTile(leading: Icon(Icons.webhook_rounded), title: Text('GitHub push deployment'))),
                                const PopupMenuItem(value: 'backup', child: ListTile(leading: Icon(Icons.archive_outlined), title: Text('Download backup'))),
                                if (isDynamicRuntime) ...[
                                  const PopupMenuDivider(),
                                  const PopupMenuItem(value: 'start', child: ListTile(leading: Icon(Icons.play_arrow_rounded), title: Text('Start workload'))),
                                  const PopupMenuItem(value: 'stop', child: ListTile(leading: Icon(Icons.stop_rounded), title: Text('Stop workload'))),
                                  const PopupMenuItem(value: 'restart', child: ListTile(leading: Icon(Icons.restart_alt_rounded), title: Text('Restart workload'))),
                                  const PopupMenuItem(value: 'logs', child: ListTile(leading: Icon(Icons.article_outlined), title: Text('Runtime logs'))),
                                  const PopupMenuItem(value: 'builds', child: ListTile(leading: Icon(Icons.build_circle_outlined), title: Text('Build history'))),
                                  const PopupMenuItem(value: 'health', child: ListTile(leading: Icon(Icons.health_and_safety_outlined), title: Text('HTTP health check'))),
                                  const PopupMenuItem(value: 'limits', child: ListTile(leading: Icon(Icons.tune_rounded), title: Text('Resource limits'))),
                                  const PopupMenuItem(value: 'databases', child: ListTile(leading: Icon(Icons.storage_rounded), title: Text('SQLite databases'))),
                                  const PopupMenuItem(value: 'schedules', child: ListTile(leading: Icon(Icons.schedule_rounded), title: Text('Automation schedules'))),
                                  const PopupMenuItem(value: 'alerts', child: ListTile(leading: Icon(Icons.notifications_active_outlined), title: Text('Workload alerts'))),
                                  const PopupMenuItem(value: 'metrics_history', child: ListTile(leading: Icon(Icons.monitor_heart_outlined), title: Text('Metrics history'))),
                                  if (_capabilities['workload_terminal'] == true)
                                    const PopupMenuItem(value: 'terminal', child: ListTile(leading: Icon(Icons.terminal_rounded), title: Text('Restricted terminal'))),
                                  if (_capabilities['ssh_terminal'] == true)
                                    const PopupMenuItem(value: 'ssh_keys', child: ListTile(leading: Icon(Icons.key_outlined), title: Text('Terminal SSH keys'))),
                                ],
                                const PopupMenuDivider(),
                                const PopupMenuItem(value: 'delete', child: ListTile(leading: Icon(Icons.delete_forever_outlined), title: Text('Delete application'))),
                              ];
                            },
                          ),
                          IconButton(
                            tooltip: 'Deploy ZIP',
                            onPressed: _busyApp == app['id'] || _busy
                                ? null
                                : () => _deploy(app),
                            icon: _busyApp == app['id']
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.upload_file_rounded),
                          ),
                          IconButton(
                            tooltip: 'Deploy from GitHub',
                            onPressed: _busyApp == app['id'] || _busy
                                ? null
                                : () => _deployGitHub(app),
                            icon: const Icon(Icons.cloud_upload_outlined),
                          ),
                          IconButton(
                            tooltip: 'Manage environment secrets',
                            onPressed: _busy ? null : () => _manageSecrets(app),
                            icon: const Icon(Icons.key_rounded),
                          ),

                        ],
                      ),
                    ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
).hasMatch(databaseName)) {
                            updateDialog(() => failure = 'Enter a valid database name.');
                            return;
                          }
                          updateDialog(() { busy = true; failure = null; });
                          try {
                            await _api.createDatabase(config, appId: appId, name: databaseName);
                            name.clear();
                            databases = await _api.databases(config, appId);
                          } catch (error) {
                            failure = _errorText(error);
                          } finally {
                            updateDialog(() => busy = false);
                          }
                        },
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('Create database'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [TextButton(onPressed: busy ? null : () => Navigator.pop(dialogContext), child: const Text('Close'))],
          ),
        ),
      );
    } finally {
      name.dispose();
    }
  }
  Future<void> _manageSecrets(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    final name = TextEditingController();
    final value = TextEditingController();
    try {
      final initialNames = await _api.secretNames(config, appId);
      if (!mounted) return;
      final names = List<String>.from(initialNames);
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, updateDialog) => AlertDialog(
            title: Text('${app['name']} · Environment secrets'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Values are encrypted at rest and never returned by the API. Restart the workload after changing a secret so the new environment is applied.'),
                  const SizedBox(height: 12),
                  if (names.isEmpty)
                    const Text('No secrets configured.')
                  else
                    SizedBox(
                      height: 120,
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final secretName in names)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(secretName, style: const TextStyle(fontFamily: 'monospace')),
                              trailing: IconButton(
                                tooltip: 'Delete secret',
                                icon: const Icon(Icons.delete_outline_rounded),
                                onPressed: () async {
                                  try {
                                    await _api.deleteSecret(config, appId: appId, name: secretName);
                                    updateDialog(() => names.remove(secretName));
                                  } catch (error) {
                                    if (mounted) setState(() => _error = _errorText(error));
                                  }
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  const Divider(),
                  TextField(
                    controller: name,
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Environment variable name',
                      hintText: 'TELEGRAM_BOT_TOKEN',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: value,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: 'Secret value'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Done'),
              ),
              FilledButton(
                onPressed: () async {
                  try {
                    final secretName = name.text.trim().toUpperCase();
                    await _api.putSecret(
                      config,
                      appId: appId,
                      name: secretName,
                      value: value.text,
                    );
                    updateDialog(() {
                      if (!names.contains(secretName)) names.add(secretName);
                      names.sort();
                      value.clear();
                    });
                    if (mounted) _notify('Secret saved. Restart the workload to apply it.');
                  } catch (error) {
                    if (mounted) setState(() => _error = _errorText(error));
                  }
                },
                child: const Text('Save secret'),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      name.dispose();
      value.dispose();
    }
  }


  Future<void> _manageHealthCheck(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null || app['runtime'] == 'static') return;
    final appId = app['id'] as String;
    final path = TextEditingController();
    final expectedStatus = TextEditingController();
    final requestTimeout = TextEditingController();
    final startupTimeout = TextEditingController();
    try {
      final initial = await _api.healthCheck(config, appId);
      final health = Map<String, dynamic>.from(initial['health_check'] as Map);
      final configured = initial['configured'] == true;
      path.text = health['path'] as String? ?? '/';
      expectedStatus.text = health['expected_status']?.toString() ?? '';
      requestTimeout.text = '${health['request_timeout_seconds'] ?? 1}';
      startupTimeout.text = '${health['startup_timeout_seconds'] ?? 20}';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app['name']} · Health check'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('The agent probes this path on the private workload port before marking a website ready. Settings apply on the next start or restart. Redirects are not followed.'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: path,
                    decoration: const InputDecoration(
                      labelText: 'HTTP path',
                      hintText: '/health/ready',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: expectedStatus,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Expected HTTP status (optional)',
                      helperText: '200–499; empty accepts any response below 500',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: requestTimeout,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Request timeout (seconds)',
                      helperText: '0.2–5 seconds',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: startupTimeout,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Startup deadline (seconds)',
                      helperText: '1–120 seconds',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            if (configured)
              TextButton(
                onPressed: () async {
                  try {
                    await _api.resetHealthCheck(config, appId);
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) _notify('Default HTTP health check restored.');
                  } catch (error) {
                    if (mounted) _notify(_errorText(error));
                  }
                },
                child: const Text('Restore defaults'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final statusText = expectedStatus.text.trim();
                final status = statusText.isEmpty ? null : int.tryParse(statusText);
                final requestSeconds = double.tryParse(requestTimeout.text.trim());
                final startupSeconds = double.tryParse(startupTimeout.text.trim());
                if ((statusText.isNotEmpty && status == null) ||
                    requestSeconds == null ||
                    startupSeconds == null) {
                  _notify('Enter valid status and timeout values.');
                  return;
                }
                try {
                  await _api.updateHealthCheck(
                    config,
                    appId: appId,
                    path: path.text.trim(),
                    expectedStatus: status,
                    requestTimeoutSeconds: requestSeconds,
                    startupTimeoutSeconds: startupSeconds,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                  if (mounted) _notify('Health check saved. Restart the workload to apply it.');
                } catch (error) {
                  if (mounted) _notify(_errorText(error));
                }
              },
              child: const Text('Save health check'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      path.dispose();
      expectedStatus.dispose();
      requestTimeout.dispose();
      startupTimeout.dispose();
    }
  }


  Future<void> _manageResourceLimits(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null || app['runtime'] == 'static') return;
    final appId = app['id'] as String;
    final memory = TextEditingController();
    final cpu = TextEditingController();
    final pids = TextEditingController();
    try {
      final initial = await _api.resourceLimits(config, appId);
      final limits = Map<String, dynamic>.from(initial['limits'] as Map);
      final ceilings = Map<String, dynamic>.from(initial['host_ceilings'] as Map);
      final configured = initial['configured'] == true;
      memory.text = '${limits['memory_mib']}';
      cpu.text = '${limits['cpu_cores']}';
      pids.text = '${limits['pids']}';
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app['name']} · Resource limits'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Limits are saved per application and applied the next time the workload starts, is redeployed, or is restarted. Saving does not interrupt a running workload.'),
                const SizedBox(height: 12),
                TextField(
                  controller: memory,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Memory (MiB)',
                    helperText: '64–${ceilings['memory_mib']} MiB',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: cpu,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: 'CPU cores',
                    helperText: '0.1–${ceilings['cpu_cores']} cores',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: pids,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Maximum processes (PIDs)',
                    helperText: '16–${ceilings['pids']} processes',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (configured)
              TextButton(
                onPressed: () async {
                  try {
                    await _api.resetResourceLimits(config, appId);
                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                    if (mounted) _notify('Host resource defaults restored. Restart the workload to apply them.');
                  } catch (error) {
                    if (mounted) _notify(_errorText(error));
                  }
                },
                child: const Text('Use host defaults'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final memoryMib = int.tryParse(memory.text.trim());
                final cpuCores = double.tryParse(cpu.text.trim());
                final processLimit = int.tryParse(pids.text.trim());
                if (memoryMib == null || cpuCores == null || processLimit == null) {
                  _notify('Enter valid numeric resource limits.');
                  return;
                }
                try {
                  await _api.updateResourceLimits(
                    config,
                    appId: appId,
                    memoryMib: memoryMib,
                    cpuCores: cpuCores,
                    pids: processLimit,
                  );
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                  if (mounted) _notify('Resource limits saved. Restart the workload to apply them.');
                } catch (error) {
                  if (mounted) _notify(_errorText(error));
                }
              },
              child: const Text('Save limits'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    } finally {
      memory.dispose();
      cpu.dispose();
      pids.dispose();
    }
  }

  Future<void> _buildLogs(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      var builds = await _api.builds(config, app['id'] as String);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: Text('${app['name']} · Build history'),
            content: SizedBox(
              width: 560,
              height: 380,
              child: builds.isEmpty
                  ? const Text('No builds recorded.')
                  : ListView(
                      children: [
                        for (final build in builds)
                          ExpansionTile(
                            leading: Icon(
                              build['status'] == 'succeeded'
                                  ? Icons.check_circle_rounded
                                  : build['status'] == 'failed'
                                      ? Icons.error_outline_rounded
                                      : build['status'] == 'cancelled'
                                          ? Icons.cancel_outlined
                                          : Icons.hourglass_top_rounded,
                              color: build['status'] == 'failed'
                                  ? Theme.of(context).colorScheme.error
                                  : null,
                            ),
                            title: Text('${(build['status'] as String? ?? 'unknown').toUpperCase()} · ${build['runtime'] ?? ''}'),
                            subtitle: Text(DateTime.fromMillisecondsSinceEpoch(
                              ((build['created'] as num?)?.toInt() ?? 0) * 1000,
                            ).toLocal().toString()),
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: SelectableText(
                                  build['log'] as String? ?? '',
                                  style: const TextStyle(fontFamily: 'monospace'),
                                ),
                              ),
                              if (build['status'] == 'building')
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 8,
                                    right: 8,
                                    bottom: 8,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: TextButton.icon(
                                      icon: const Icon(Icons.cancel_outlined),
                                      label: const Text('Cancel build'),
                                      onPressed: () async {
                                        final buildId = build['id'];
                                        if (buildId is! String) return;
                                        try {
                                          await _api.cancelBuild(
                                            config,
                                            appId: app['id'] as String,
                                            buildId: buildId,
                                          );
                                          final refreshed = await _api.builds(
                                            config,
                                            app['id'] as String,
                                          );
                                          if (dialogContext.mounted) {
                                            setDialogState(() => builds = refreshed);
                                          }
                                          if (mounted) {
                                            _notify('Build cancellation requested.');
                                          }
                                        } catch (error) {
                                          if (mounted) {
                                            _notify(_errorText(error));
                                          }
                                        }
                                      },
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _manageSshTerminalKeys(Map<String, dynamic> app) async {
    final config = _config;
    final appId = app['id'] as String?;
    if (config == null || appId == null) return;
    final publicKey = TextEditingController();
    List<Map<String, dynamic>> keys = const [];
    Map<String, dynamic> details = const {};
    try {
      details = await _api.terminalSshKeys(config, appId);
      keys = (details['items'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    } catch (error) {
      if (mounted) _notify(_errorText(error));
      publicKey.dispose();
      return;
    }
    if (!mounted) {
      publicKey.dispose();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) {
          final username = details['username'] as String? ?? app['slug'] as String? ?? 'app';
          final port = details['port'] as int? ?? 8023;
          final host = Uri.parse(config.endpoint).host;
          final fingerprint =
              _capabilities['ssh_terminal_host_key_fingerprint'] as String?;
          return AlertDialog(
            title: Text('SSH terminal · ${app['name'] ?? 'Application'}'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Key-only access to this application’s isolated terminal. '
                    'Exec commands, SFTP/SCP and port forwarding are disabled.',
                  ),
                  const SizedBox(height: 10),
                  SelectableText('ssh -p $port $username@$host'),
                  if (fingerprint != null && fingerprint.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SelectableText('Host key: $fingerprint'),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: publicKey,
                    minLines: 2,
                    maxLines: 4,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'OpenSSH public key',
                      hintText: 'ssh-ed25519 AAAA…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonalIcon(
                      onPressed: _busy ? null : () async {
                        try {
                          await _api.addTerminalSshKey(
                            config,
                            appId: appId,
                            publicKey: publicKey.text,
                          );
                          final refreshed = await _api.terminalSshKeys(config, appId);
                          update(() {
                            details = refreshed;
                            keys = (refreshed['items'] as List? ?? const [])
                                .whereType<Map>()
                                .map((item) => Map<String, dynamic>.from(item))
                                .toList();
                            publicKey.clear();
                          });
                        } catch (error) {
                          if (dialogContext.mounted) {
                            ScaffoldMessenger.of(dialogContext).showSnackBar(
                              SnackBar(content: Text(_errorText(error))),
                            );
                          }
                        }
                      },
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Register key'),
                    ),
                  ),
                  const Divider(height: 20),
                  Text('REGISTERED KEYS · ${keys.length}'),
                  const SizedBox(height: 6),
                  if (keys.isEmpty)
                    const Text('No SSH keys registered.')
                  else
                    SizedBox(
                      height: 180,
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: keys.length,
                        itemBuilder: (context, index) {
                          final key = keys[index];
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(key['fingerprint'] as String? ?? 'SSH key'),
                            subtitle: Text(
                              '${key['key_type'] ?? 'key'} · added ${key['created'] ?? ''}',
                            ),
                            trailing: IconButton(
                              tooltip: 'Revoke key',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: _busy ? null : () async {
                                try {
                                  await _api.deleteTerminalSshKey(
                                    config,
                                    appId: appId,
                                    keyId: key['id'] as String,
                                  );
                                  update(() => keys = keys
                                      .where((item) => item['id'] != key['id'])
                                      .toList());
                                } catch (error) {
                                  if (dialogContext.mounted) {
                                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                                      SnackBar(content: Text(_errorText(error))),
                                    );
                                  }
                                }
                              },
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    publicKey.dispose();
  }

  Future<void> _terminal(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    WebSocket? socket;
    StreamSubscription<dynamic>? subscription;
    StateSetter? updateDialog;
    var closed = false;
    final terminal = Terminal(maxLines: 10000);
    final outputBytes = StreamController<List<int>>();
    final decodedOutput = outputBytes.stream
        .transform(Utf8Decoder(allowMalformed: true))
        .listen(terminal.write);

    try {
      socket = await _api.connectTerminal(config, appId: appId);
      terminal.onOutput = (data) {
        final activeSocket = socket;
        if (activeSocket == null || activeSocket.readyState != WebSocket.open) {
          return;
        }
        final bytes = utf8.encode(data);
        const frameLimit = 32 * 1024;
        for (var offset = 0; offset < bytes.length; offset += frameLimit) {
          final end = offset + frameLimit < bytes.length
              ? offset + frameLimit
              : bytes.length;
          activeSocket.add(bytes.sublist(offset, end));
        }
      };
      terminal.onResize = (columns, rows, pixelWidth, pixelHeight) {
        final activeSocket = socket;
        if (activeSocket != null && activeSocket.readyState == WebSocket.open) {
          activeSocket.add(jsonEncode({
            'type': 'resize',
            'rows': rows.clamp(2, 200).toInt(),
            'columns': columns.clamp(2, 400).toInt(),
          }));
        }
      };

      subscription = socket.listen(
        (event) {
          if (event is List<int>) {
            outputBytes.add(event);
          } else if (event is String) {
            try {
              final message = jsonDecode(event);
              if (message is Map && message['type'] == 'ready') {
                terminal.write('\\r\\n[Connected to isolated workload terminal]\\r\\n');
                socket?.add(jsonEncode({
                  'type': 'resize',
                  'rows': terminal.viewHeight.clamp(2, 200).toInt(),
                  'columns': terminal.viewWidth.clamp(2, 400).toInt(),
                }));
              } else if (message is Map && message['type'] == 'exit') {
                terminal.write('\\r\\n[Shell exited: ${message['code']}]\\r\\n');
              }
            } catch (_) {
              terminal.write(event);
            }
          }
          updateDialog?.call(() {});
        },
        onError: (Object error) {
          terminal.write('\\r\\n[Terminal error: ${_errorText(error)}]\\r\\n');
          updateDialog?.call(() {});
        },
        onDone: () {
          closed = true;
          terminal.write('\\r\\n[Terminal connection closed]\\r\\n');
          updateDialog?.call(() {});
        },
      );

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            updateDialog = setDialogState;
            return AlertDialog(
              title: Text('${app['name']} · Workload Terminal'),
              content: SizedBox(
                width: MediaQuery.of(dialogContext).size.width * 0.9,
                height: MediaQuery.of(dialogContext).size.height * 0.72,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.circle,
                          size: 9,
                          color: closed ? Colors.redAccent : Colors.greenAccent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            closed ? 'Disconnected' : 'Isolated container · /workspace read-only · /data writable',
                            style: Theme.of(dialogContext).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          color: const Color(0xFF000000),
                          child: TerminalView(
                            terminal,
                            autofocus: true,
                            autoResize: true,
                            theme: TerminalThemes.whiteOnBlack,
                            textStyle: const TerminalStyle(
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Input is confined to this workload container. Installed shell tools depend on its runtime image.',
                      style: Theme.of(dialogContext).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close terminal'),
                ),
              ],
            );
          },
        ),
      );
    } catch (error) {
      if (mounted) _notify('Terminal unavailable: ${_errorText(error)}');
    } finally {
      updateDialog = null;
      terminal.onOutput = null;
      terminal.onResize = null;
      await subscription?.cancel();
      await outputBytes.close();
      await decodedOutput.asFuture<void>();
      if (socket != null) {
        try {
          await socket.close(WebSocketStatus.normalClosure);
        } catch (_) {}
      }
    }
  }

  Future<void> _logs(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final value = await _api.logs(config, app['id'] as String);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app['name']} · Logs'),
          content: SizedBox(
            width: 560,
            height: 360,
            child: SingleChildScrollView(
              child: SelectableText(
                value.isEmpty ? 'No logs available.' : value,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  String _scheduleIntervalLabel(int seconds) {
    if (seconds % 86400 == 0) return 'every ${seconds ~/ 86400} day(s)';
    if (seconds % 3600 == 0) return 'every ${seconds ~/ 3600} hour(s)';
    if (seconds % 60 == 0) return 'every ${seconds ~/ 60} minute(s)';
    return 'every $seconds seconds';
  }

  Future<void> _manageSchedules(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final appId = app['id'] as String;
    try {
      var schedules = await _api.schedules(config, appId);
      if (!mounted) return;
      var action = 'restart';
      var intervalSeconds = 3600;
      var busy = false;
      String? error;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text('Automation · ${app['name'] ?? 'Application'}'),
            content: SizedBox(
              width: 560,
              height: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Schedules repeat at the selected interval. Start is idempotent, stop leaves an app stopped, and restart recreates its workload. Minimum interval: 5 minutes.',
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: action,
                          decoration: const InputDecoration(labelText: 'Action'),
                          items: const [
                            DropdownMenuItem(value: 'start', child: Text('Start')),
                            DropdownMenuItem(value: 'stop', child: Text('Stop')),
                            DropdownMenuItem(value: 'restart', child: Text('Restart')),
                          ],
                          onChanged: busy ? null : (value) {
                            if (value != null) setDialogState(() => action = value);
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: intervalSeconds,
                          decoration: const InputDecoration(labelText: 'Interval'),
                          items: const [
                            DropdownMenuItem(value: 300, child: Text('5 minutes')),
                            DropdownMenuItem(value: 900, child: Text('15 minutes')),
                            DropdownMenuItem(value: 1800, child: Text('30 minutes')),
                            DropdownMenuItem(value: 3600, child: Text('1 hour')),
                            DropdownMenuItem(value: 21600, child: Text('6 hours')),
                            DropdownMenuItem(value: 86400, child: Text('1 day')),
                            DropdownMenuItem(value: 604800, child: Text('7 days')),
                          ],
                          onChanged: busy ? null : (value) {
                            if (value != null) setDialogState(() => intervalSeconds = value);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: busy ? null : () async {
                        setDialogState(() { busy = true; error = null; });
                        try {
                          await _api.createSchedule(
                            config,
                            appId: appId,
                            action: action,
                            intervalSeconds: intervalSeconds,
                          );
                          schedules = await _api.schedules(config, appId);
                        } catch (failure) {
                          error = _errorText(failure);
                        } finally {
                          if (dialogContext.mounted) setDialogState(() => busy = false);
                        }
                      },
                      icon: const Icon(Icons.add_alarm_rounded),
                      label: const Text('Add schedule'),
                    ),
                  ),
                  if (busy) const LinearProgressIndicator(),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  const Divider(height: 20),
                  Expanded(
                    child: schedules.isEmpty
                        ? const Center(child: Text('No schedules configured.'))
                        : ListView.separated(
                            itemCount: schedules.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final schedule = schedules[index];
                              final nextRun = (schedule['next_run'] as num?)?.toInt();
                              final nextRunLabel = nextRun == null
                                  ? 'Next run unavailable'
                                  : 'Next: ${DateTime.fromMillisecondsSinceEpoch(nextRun * 1000).toLocal()}';
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text('${(schedule['action'] as String? ?? 'action').toUpperCase()} · ${_scheduleIntervalLabel((schedule['interval_seconds'] as num?)?.toInt() ?? 0)}'),
                                subtitle: Text('$nextRunLabel\nLast: ${schedule['last_status'] ?? 'pending'}${schedule['last_error'] == null ? '' : ' · ${schedule['last_error']}'}'),
                                isThreeLine: schedule['last_error'] != null,
                                leading: Switch(
                                  value: schedule['enabled'] == true,
                                  onChanged: busy ? null : (enabled) async {
                                    setDialogState(() { busy = true; error = null; });
                                    try {
                                      await _api.setScheduleEnabled(
                                        config,
                                        appId: appId,
                                        scheduleId: schedule['id'] as String,
                                        enabled: enabled,
                                      );
                                      schedules = await _api.schedules(config, appId);
                                    } catch (failure) {
                                      error = _errorText(failure);
                                    } finally {
                                      if (dialogContext.mounted) setDialogState(() => busy = false);
                                    }
                                  },
                                ),
                                trailing: IconButton(
                                  tooltip: 'Delete schedule',
                                  onPressed: busy ? null : () async {
                                    setDialogState(() { busy = true; error = null; });
                                    try {
                                      await _api.deleteSchedule(
                                        config,
                                        appId: appId,
                                        scheduleId: schedule['id'] as String,
                                      );
                                      schedules = await _api.schedules(config, appId);
                                    } catch (failure) {
                                      error = _errorText(failure);
                                    } finally {
                                      if (dialogContext.mounted) setDialogState(() => busy = false);
                                    }
                                  },
                                  icon: const Icon(Icons.delete_outline_rounded),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    } catch (failure) {
      if (mounted) setState(() => _error = _errorText(failure));
    }
  }

  Future<void> _metricsHistory(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    try {
      final appId = app['id'] as String;
      await _api.metrics(config, appId);
      final values = await Future.wait<Object>([
        _api.metricsHistory(config, appId, limit: 60),
        _api.metricsAlerts(config, appId, limit: 50),
      ]);
      final samples = values[0] as List<Map<String, dynamic>>;
      final alerts = values[1] as List<Map<String, dynamic>>;
      if (!mounted) return;
      String percent(dynamic value) => value is num ? value.toStringAsFixed(1) + '%' : '—';
      String mib(dynamic value) => value is num
          ? (value / (1024 * 1024)).toStringAsFixed(1) + ' MiB'
          : '—';
      String bytes(dynamic value) {
        if (value is! num) return '—';
        const units = ['B', 'KiB', 'MiB', 'GiB'];
        var amount = value.toDouble();
        var unit = 0;
        while (amount >= 1024 && unit < units.length - 1) {
          amount /= 1024;
          unit++;
        }
        return amount.toStringAsFixed(1) + ' ' + units[unit];
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Metrics history · ' + (app['name'] as String? ?? 'Application')),
          content: SizedBox(
            width: 560,
            height: 380,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (alerts.isNotEmpty) ...[
                  Text('Resource alerts', style: Theme.of(dialogContext).textTheme.titleSmall),
                  SizedBox(
                    height: 112,
                    child: ListView(
                      children: [
                        for (final alert in alerts.take(2))
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              alert['status'] == 'active' ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
                              color: alert['status'] == 'active' ? Theme.of(dialogContext).colorScheme.error : null,
                            ),
                            title: Text('${(alert['metric'] as String? ?? 'resource').toUpperCase()} ${alert['status'] == 'active' ? 'above threshold' : 'alert resolved'}'),
                            subtitle: Text('Peak ${percent(alert['observed_value'])} · threshold ${percent(alert['threshold_percent'])}'),
                          ),
                      ],
                    ),
                  ),
                  const Divider(),
                ],
                Text('Metrics history', style: Theme.of(dialogContext).textTheme.titleSmall),
                Expanded(
                  child: samples.isEmpty
                    ? const Center(child: Text('No metrics samples yet. The collector records active workloads automatically at its configured interval (60 seconds by default).'))
                    : ListView.separated(
                    itemCount: samples.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final sample = samples[index];
                      final timestamp = (sample['sampled_at'] as num?)?.toInt() ?? 0;
                      final used = sample['memory_usage_bytes'];
                      final total = sample['memory_limit_bytes'];
                      return ListTile(
                        dense: true,
                        title: Text(DateTime.fromMillisecondsSinceEpoch(
                          timestamp * 1000,
                        ).toLocal().toString()),
                        subtitle: Text(
                          'CPU ' + percent(sample['cpu_percent']) +
                          ' · RAM ' + mib(used) + ' / ' + mib(total) +
                          ' · PIDs ' + (sample['process_count']?.toString() ?? '—'),
                        ),
                        trailing: Text(
                          '↓ ' + bytes(sample['network_rx_bytes']) + '\n↑ ' + bytes(sample['network_tx_bytes']),
                          textAlign: TextAlign.end,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _manageSftp() async {
    final config = _config;
    if (config == null) return;
    try {
      var status = await _api.sftpStatus(config);
      var users = await _api.sftpUsers(config);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, updateDialog) {
            Future<void> refresh() async {
              try {
                final values = await Future.wait<Object>([
                  _api.sftpStatus(config),
                  _api.sftpUsers(config),
                ]);
                if (!dialogContext.mounted) return;
                updateDialog(() {
                  status = values[0] as Map<String, dynamic>;
                  users = values[1] as List<Map<String, dynamic>>;
                });
              } catch (error) {
                if (mounted) _notify(_errorText(error));
              }
            }

            Future<void> addUser() async {
              final username = TextEditingController();
              final password = TextEditingController();
              var writable = false;
              final draft = await showDialog<Map<String, Object?>>(
                context: dialogContext,
                builder: (createContext) => StatefulBuilder(
                  builder: (createContext, updateCreate) => AlertDialog(
                    title: const Text('Create SFTP account'),
                    content: SizedBox(
                      width: 420,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextField(
                            controller: username,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'Username',
                              helperText: '3–32 lowercase letters, digits, "_" or "-".',
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: password,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'Password',
                              helperText: 'Use at least 16 characters.',
                            ),
                          ),
                          const SizedBox(height: 8),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: writable,
                            onChanged: (value) => updateCreate(() => writable = value),
                            title: const Text('Allow uploads and changes'),
                            subtitle: const Text('Off by default: read-only access.'),
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(createContext),
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        onPressed: () {
                          Navigator.pop(createContext, {
                            'username': username.text.trim(),
                            'password': password.text,
                            'writable': writable,
                          });
                        },
                        child: const Text('Create account'),
                      ),
                    ],
                  ),
                ),
              );
              username.dispose();
              password.dispose();
              if (draft == null || !dialogContext.mounted) return;
              try {
                final created = await _api.createSftpUser(
                  config,
                  username: draft['username']! as String,
                  password: draft['password']! as String,
                  writable: draft['writable']! as bool,
                );
                await refresh();
                if (!dialogContext.mounted) return;
                final host = (status['host'] as String? ?? '').trim();
                final port = status['port'] ?? 8022;
                await showDialog<void>(
                  context: dialogContext,
                  builder: (credentialContext) => AlertDialog(
                    title: const Text('SFTP account created'),
                    content: SizedBox(
                      width: 480,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('Copy the password now. It is not stored in readable form and cannot be retrieved later.'),
                            const SizedBox(height: 12),
                            const Text('SERVER'),
                            SelectableText('sftp://${host.isEmpty ? "your-host-or-tailscale-ip" : host}:$port'),
                            const SizedBox(height: 8),
                            const Text('USERNAME'),
                            SelectableText(created['username'] as String),
                            const SizedBox(height: 8),
                            const Text('PASSWORD'),
                            SelectableText(draft['password']! as String),
                            const SizedBox(height: 8),
                            Text(
                              created['writable'] == 1
                                  ? 'This account can upload and modify files.'
                                  : 'This account is read-only.',
                            ),
                          ],
                        ),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(credentialContext),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                );
              } catch (error) {
                if (dialogContext.mounted) _notify(_errorText(error));
              }
            }

            Future<void> manageKeys(String username) async {
              final publicKey = TextEditingController();
              var keys = <Map<String, dynamic>>[];
              try {
                keys = await _api.sftpUserKeys(config, username: username);
              } catch (error) {
                publicKey.dispose();
                if (dialogContext.mounted) _notify(_errorText(error));
                return;
              }
              if (!dialogContext.mounted) {
                publicKey.dispose();
                return;
              }
              await showDialog<void>(
                context: dialogContext,
                builder: (keyContext) => StatefulBuilder(
                  builder: (keyContext, updateKeys) => AlertDialog(
                    title: Text('SSH keys · $username'),
                    content: SizedBox(
                      width: 520,
                      height: 420,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Generate a key with: ssh-keygen -t ed25519 -C "pocketlink". Paste the resulting .pub file contents here. Ed25519, RSA (2048-bit minimum) and ECDSA are supported. The private key stays on your client and must never be uploaded.',
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: publicKey,
                            minLines: 2,
                            maxLines: 4,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'OpenSSH public key',
                              hintText: 'ssh-ed25519 AAAA…',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: FilledButton.icon(
                              onPressed: () async {
                                try {
                                  await _api.addSftpUserKey(
                                    config,
                                    username: username,
                                    publicKey: publicKey.text.trim(),
                                  );
                                  publicKey.clear();
                                  final refreshed = await _api.sftpUserKeys(
                                    config,
                                    username: username,
                                  );
                                  if (keyContext.mounted) {
                                    updateKeys(() => keys = refreshed);
                                    await refresh();
                                  }
                                } catch (error) {
                                  if (keyContext.mounted) _notify(_errorText(error));
                                }
                              },
                              icon: const Icon(Icons.key_rounded),
                              label: const Text('Add key'),
                            ),
                          ),
                          const Divider(),
                          const Text('REGISTERED KEYS'),
                          const SizedBox(height: 6),
                          Expanded(
                            child: keys.isEmpty
                                ? const Center(child: Text('No SSH keys registered.'))
                                : ListView(
                                    children: [
                                      for (final key in keys)
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          title: Text(key['key_type'] as String? ?? 'SSH key'),
                                          subtitle: SelectableText(
                                            key['fingerprint'] as String? ?? '',
                                          ),
                                          trailing: IconButton(
                                            tooltip: 'Revoke key',
                                            icon: const Icon(Icons.delete_outline_rounded),
                                            onPressed: () async {
                                              try {
                                                await _api.deleteSftpUserKey(
                                                  config,
                                                  username: username,
                                                  keyId: key['id'] as String,
                                                );
                                                final refreshed = await _api.sftpUserKeys(
                                                  config,
                                                  username: username,
                                                );
                                                if (keyContext.mounted) {
                                                  updateKeys(() => keys = refreshed);
                                                  await refresh();
                                                }
                                              } catch (error) {
                                                if (keyContext.mounted) _notify(_errorText(error));
                                              }
                                            },
                                          ),
                                        ),
                                    ],
                                  ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Security: adding the first key permanently switches this account to public-key authentication. Removing every key does not restore password login; add a replacement key to regain access.',
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(keyContext),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                ),
              );
              publicKey.dispose();
            }

            Future<void> removeUser(String username) async {
              final confirmed = await showDialog<bool>(
                context: dialogContext,
                builder: (confirmContext) => AlertDialog(
                  title: Text('Delete SFTP account "$username"?'),
                  content: const Text('This revokes access and permanently deletes this account’s SFTP home directory and its files.'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(confirmContext, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(confirmContext, true),
                      child: const Text('Delete account and files'),
                    ),
                  ],
                ),
              );
              if (confirmed != true) return;
              try {
                await _api.deleteSftpUser(config, username: username);
                await refresh();
              } catch (error) {
                if (dialogContext.mounted) _notify(_errorText(error));
              }
            }

            return AlertDialog(
              title: const Text('Restricted SFTP service'),
              content: SizedBox(
                width: 560,
                height: 440,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      status['listening'] == true
                          ? 'Listening on port ${status['port'] ?? 8022}'
                          : status['online'] == true
                              ? 'Service process online · listener stopped'
                              : 'SFTP sidecar is offline. Update the Linux Compose stack to install it.',
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'sftp://${(status['host'] as String? ?? '').isEmpty ? "your-host-or-tailscale-ip" : status['host']}:${status['port'] ?? 8022}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (status['error'] is String && (status['error'] as String).isNotEmpty)
                      Text(
                        status['error'] as String,
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    if (status['host_key_fingerprint'] is String)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: SelectableText(
                          'SSH host key · ${status['host_key_fingerprint']}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    const SizedBox(height: 6),
                    const Text(
                      'Each account is jailed to its own folder. Shell, command execution and SSH port forwarding are disabled. New accounts are read-only.',
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: status['enabled'] == true,
                      onChanged: _busy ? null : (enabled) async {
                        try {
                          await _api.setSftpEnabled(config, enabled: enabled);
                          await refresh();
                        } catch (error) {
                          if (dialogContext.mounted) _notify(_errorText(error));
                        }
                      },
                      title: const Text('Enable SFTP listener'),
                      subtitle: const Text('Separate service on TCP port 8022.'),
                    ),
                    Row(
                      children: [
                        Text('ACCOUNTS · ${users.length}'),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: addUser,
                          icon: const Icon(Icons.person_add_alt_1_rounded),
                          label: const Text('Add account'),
                        ),
                      ],
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: users.isEmpty
                          ? const Center(child: Text('No SFTP accounts configured.'))
                          : ListView(
                              children: [
                                for (final user in users)
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(user['username'] as String? ?? 'Unknown'),
                                    subtitle: Text(
                                      '${user['enabled'] == 1 ? "Enabled" : "Disabled"} · ${user['writable'] == 1 ? "Read/write" : "Read-only"} · ${user['key_auth_required'] == 1 ? "SSH key only" : "Password until key added"}',
                                    ),
                                    trailing: Wrap(
                                      spacing: 0,
                                      children: [
                                        IconButton(
                                          tooltip: 'Manage SSH public keys',
                                          onPressed: () => manageKeys(user['username'] as String),
                                          icon: const Icon(Icons.key_rounded),
                                        ),
                                        IconButton(
                                          tooltip: user['enabled'] == 1
                                              ? 'Disable account'
                                              : 'Enable account',
                                          onPressed: () async {
                                            try {
                                              await _api.updateSftpUser(
                                                config,
                                                username: user['username'] as String,
                                                enabled: user['enabled'] != 1,
                                              );
                                              await refresh();
                                            } catch (error) {
                                              if (dialogContext.mounted) _notify(_errorText(error));
                                            }
                                          },
                                          icon: Icon(
                                            user['enabled'] == 1
                                                ? Icons.lock_open_rounded
                                                : Icons.lock_outline_rounded,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: user['writable'] == 1
                                              ? 'Make read-only'
                                              : 'Allow uploads',
                                          onPressed: () async {
                                            try {
                                              await _api.updateSftpUser(
                                                config,
                                                username: user['username'] as String,
                                                writable: user['writable'] != 1,
                                              );
                                              await refresh();
                                            } catch (error) {
                                              if (dialogContext.mounted) _notify(_errorText(error));
                                            }
                                          },
                                          icon: Icon(
                                            user['writable'] == 1
                                                ? Icons.edit_rounded
                                                : Icons.visibility_rounded,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Delete account and files',
                                          onPressed: () => removeUser(user['username'] as String),
                                          icon: const Icon(Icons.delete_outline_rounded),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  Future<void> _configureWebhook(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final repository = TextEditingController();
    final branch = TextEditingController(text: 'main');
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${app['name']} · GitHub push deploy'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: repository,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Public GitHub repository URL',
                hintText: 'https://github.com/owner/repository',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: branch,
              decoration: const InputDecoration(labelText: 'Deploy branch'),
            ),
            const SizedBox(height: 8),
            if (_capabilities['github_webhooks'] != true)
              Text(
                'Public delivery is not enabled. Set POCKETLINK_GITHUB_WEBHOOK_DOMAIN and DNS on the Linux host first.',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const Text(
              'A signing secret is generated and shown once. Add the URL and secret in GitHub Settings → Webhooks using application/json and SHA-256.',
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (repository.text.trim().isEmpty ||
                  branch.text.trim().isEmpty) {
                return;
              }
              Navigator.pop(dialogContext, {
                'repository': repository.text.trim(),
                'branch': branch.text.trim(),
              });
            },
            child: const Text('Generate webhook'),
          ),
        ],
      ),
    );
    repository.dispose();
    branch.dispose();
    if (result == null || !mounted) return;

    try {
      final configured = await _api.configureWebhook(
        config,
        appId: app['id'] as String,
        repositoryUrl: result['repository']!,
        branch: result['branch']!,
      );
      if (!mounted) return;
      final webhookUrl = Uri.parse(config.endpoint)
          .resolve(configured['webhook_url'] as String)
          .toString();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('GitHub webhook secret'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Copy both values now. The signing secret cannot be retrieved again. Configure GitHub to send push events with application/json.',
                  ),
                  const SizedBox(height: 12),
                  const Text('PAYLOAD URL'),
                  SelectableText(webhookUrl),
                  const SizedBox(height: 12),
                  const Text('SECRET'),
                  SelectableText(
                    configured['secret'] as String,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _errorText(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final colors = Theme.of(context).colorScheme;
    final runtimes = ['node', 'python', 'go', 'php', 'bun', 'deno']
        .where((runtime) => _capabilities['${runtime}_runtime'] == true)
        .map((runtime) => runtime.toUpperCase())
        .toList(growable: false);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.dns_rounded),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Linux Hosting Agent',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (config != null)
                  IconButton(
                    tooltip: 'Open web dashboard',
                    onPressed: _busy ? null : _openWebDashboard,
                    icon: const Icon(Icons.open_in_browser_rounded),
                  ),
                if (config != null)
                  IconButton(
                    tooltip: 'Refresh Linux apps',
                    onPressed: _loading ? null : _refresh,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                IconButton(
                  tooltip: config == null ? 'Connect agent' : 'Agent settings',
                  onPressed: _busy ? null : _configure,
                  icon: const Icon(Icons.settings_ethernet_rounded),
                ),
              ],
            ),
            Text(
              config == null
                  ? 'Connect a separate Linux host to deploy websites and supervised workloads.'
                  : config.endpoint,
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            if (config == null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _configure,
                  icon: const Icon(Icons.link_rounded),
                  label: const Text('Connect agent'),
                ),
              )
            else ...[
              const SizedBox(height: 8),
              if (_error != null)
                Text(_error!, style: TextStyle(color: colors.error)),
              if (_loading)
                const LinearProgressIndicator()
              else ...[
                Text(
                  'RUNTIMES · ${runtimes.join(' · ')}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _busy ? null : _create,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('New app'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _manageSftp,
                      icon: const Icon(Icons.folder_shared_outlined),
                      label: const Text('SFTP access'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _restoreBackup,
                      icon: const Icon(Icons.settings_backup_restore_rounded),
                      label: const Text('Restore backup'),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _busy ? null : _disconnect,
                      child: const Text('Disconnect'),
                    ),
                  ],
                ),
                if (_apps.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('No Linux applications yet.'),
                  )
                else
                  for (final app in _apps)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        app['kind'] == 'telegram_bot'
                            ? Icons.smart_toy_outlined
                            : Icons.web_rounded,
                      ),
                      title: Text(app['name'] as String? ?? 'Application'),
                      subtitle: Text(
                        '${(app['runtime'] as String? ?? 'unknown').toUpperCase()} · ${(app['state'] as String? ?? 'unknown').toUpperCase()}',
                      ),
                      trailing: Wrap(
                        spacing: 0,
                        children: [
                          PopupMenuButton<String>(
                            tooltip: 'All application operations',
                            enabled: !_busy && _busyApp != app['id'],
                            onSelected: (action) {
                              switch (action) {
                                case 'domain': _manageDomain(app); break;
                                case 'history': _deploymentHistory(app); break;
                                case 'alerts': _showAlerts(app); break;
                                case 'backup': _downloadAppBackup(app); break;
                                case 'delete': _deleteHostedApp(app); break;
                                case 'schedules': _manageSchedules(app); break;
                                case 'metrics_history': _metricsHistory(app); break;
                                case 'health': _manageHealthCheck(app); break;
                                case 'limits': _manageResourceLimits(app); break;
                                case 'webhook': _configureWebhook(app); break;
                                case 'terminal': _terminal(app); break;
                                case 'ssh_keys': _manageSshTerminalKeys(app); break;
                                case 'start': _action(app, 'start'); break;
                                case 'stop': _action(app, 'stop'); break;
                                case 'restart': _action(app, 'restart'); break;
                                case 'builds': _buildLogs(app); break;
                                case 'logs': _logs(app); break;
                              }
                            },
                            itemBuilder: (context) {
                              final isDynamicRuntime = app['runtime'] != 'static';
                              return [
                                if (app['kind'] != 'telegram_bot')
                                  const PopupMenuItem(value: 'domain', child: ListTile(leading: Icon(Icons.language_rounded), title: Text('Custom domain / HTTPS'))),
                                const PopupMenuItem(value: 'history', child: ListTile(leading: Icon(Icons.history_rounded), title: Text('Deployment history / rollback'))),
                                const PopupMenuItem(value: 'webhook', child: ListTile(leading: Icon(Icons.webhook_rounded), title: Text('GitHub push deployment'))),
                                const PopupMenuItem(value: 'backup', child: ListTile(leading: Icon(Icons.archive_outlined), title: Text('Download backup'))),
                                if (isDynamicRuntime) ...[
                                  const PopupMenuDivider(),
                                  const PopupMenuItem(value: 'start', child: ListTile(leading: Icon(Icons.play_arrow_rounded), title: Text('Start workload'))),
                                  const PopupMenuItem(value: 'stop', child: ListTile(leading: Icon(Icons.stop_rounded), title: Text('Stop workload'))),
                                  const PopupMenuItem(value: 'restart', child: ListTile(leading: Icon(Icons.restart_alt_rounded), title: Text('Restart workload'))),
                                  const PopupMenuItem(value: 'logs', child: ListTile(leading: Icon(Icons.article_outlined), title: Text('Runtime logs'))),
                                  const PopupMenuItem(value: 'builds', child: ListTile(leading: Icon(Icons.build_circle_outlined), title: Text('Build history'))),
                                  const PopupMenuItem(value: 'health', child: ListTile(leading: Icon(Icons.health_and_safety_outlined), title: Text('HTTP health check'))),
                                  const PopupMenuItem(value: 'limits', child: ListTile(leading: Icon(Icons.tune_rounded), title: Text('Resource limits'))),
                                  const PopupMenuItem(value: 'schedules', child: ListTile(leading: Icon(Icons.schedule_rounded), title: Text('Automation schedules'))),
                                  const PopupMenuItem(value: 'alerts', child: ListTile(leading: Icon(Icons.notifications_active_outlined), title: Text('Workload alerts'))),
                                  const PopupMenuItem(value: 'metrics_history', child: ListTile(leading: Icon(Icons.monitor_heart_outlined), title: Text('Metrics history'))),
                                  if (_capabilities['workload_terminal'] == true)
                                    const PopupMenuItem(value: 'terminal', child: ListTile(leading: Icon(Icons.terminal_rounded), title: Text('Restricted terminal'))),
                                  if (_capabilities['ssh_terminal'] == true)
                                    const PopupMenuItem(value: 'ssh_keys', child: ListTile(leading: Icon(Icons.key_outlined), title: Text('Terminal SSH keys'))),
                                ],
                                const PopupMenuDivider(),
                                const PopupMenuItem(value: 'delete', child: ListTile(leading: Icon(Icons.delete_forever_outlined), title: Text('Delete application'))),
                              ];
                            },
                          ),
                          IconButton(
                            tooltip: 'Deploy ZIP',
                            onPressed: _busyApp == app['id'] || _busy
                                ? null
                                : () => _deploy(app),
                            icon: _busyApp == app['id']
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.upload_file_rounded),
                          ),
                          IconButton(
                            tooltip: 'Deploy from GitHub',
                            onPressed: _busyApp == app['id'] || _busy
                                ? null
                                : () => _deployGitHub(app),
                            icon: const Icon(Icons.cloud_upload_outlined),
                          ),
                          IconButton(
                            tooltip: 'Manage environment secrets',
                            onPressed: _busy ? null : () => _manageSecrets(app),
                            icon: const Icon(Icons.key_rounded),
                          ),

                        ],
                      ),
                    ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
