import 'package:material_ui/material_ui.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';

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
  bool _loading = true, _busy = false;
  String? _error, _busyApp;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final config = await _api.loadConfig();
      if (!mounted) return;
      setState(() => _config = config);
      if (config != null) await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _message(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map && data['detail'] is String) return data['detail'] as String;
      return error.message ?? 'Linux Hosting Agent request failed.';
    }
    return error.toString();
  }

  Future<void> _refresh() async {
    final config = _config;
    if (config == null) return;
    setState(() { _loading = true; _error = null; });
    try {
      final values = await Future.wait([
        _api.capabilities(config),
        _api.applications(config),
      ]);
      if (!mounted) return;
      setState(() {
        _capabilities = values[0] as Map<String, dynamic>;
        _apps = values[1] as List<Map<String, dynamic>>;
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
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
            const Text('Use a private HTTPS ingress or Tailscale HTTPS proxy. The agent API must not be exposed directly to the public internet.'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final value = endpoint.text.trim();
              final existing = await _api.loadConfig();
              final secret = token.text.trim().isEmpty ? existing?.token ?? '' : token.text.trim();
              if (!LinuxHostingAgentApi.isValidEndpoint(value) || secret.length < 32) return;
              Navigator.pop(dialogContext, LinuxHostingAgentConfig(endpoint: value, token: secret));
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    endpoint.dispose();
    token.dispose();
    if (result == null || !mounted) return;
    setState(() { _busy = true; _error = null; });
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
      _toast('Linux Hosting Agent connected.');
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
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

  void _toast(String value) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> _create() async {
    final config = _config;
    if (config == null) return;
    final name = TextEditingController();
    final slug = TextEditingController();
    String runtime = 'static';
    String kind = 'website';
    bool slugEdited = false;
    final runtimes = <String>[
      'static',
      if (_capabilities['node_runtime'] == true) 'node',
      if (_capabilities['python_runtime'] == true) 'python',
      if (_capabilities['go_runtime'] == true) 'go',
      if (_capabilities['php_runtime'] == true) 'php',
      if (_capabilities['bun_runtime'] == true) 'bun',
      if (_capabilities['deno_runtime'] == true) 'deno',
    ];
    final dynamicRuntimes = runtimes.where((value) => value != 'static').toList(growable: false);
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
                onChanged: (value) {
                  if (!slugEdited) {
                    slug.text = value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')
                        .replaceAll(RegExp(r'^-+|-+
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: slug,
                decoration: const InputDecoration(labelText: 'Slug'),
                onChanged: (_) => slugEdited = true,
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'Application type'),
                items: const [
                  DropdownMenuItem(value: 'website', child: Text('Website')),
                  if (dynamicRuntimes.isNotEmpty)
                    DropdownMenuItem(value: 'telegram_bot', child: Text('Telegram bot')),
                ],
                onChanged: (value) => update(() {
                  kind = value ?? 'website';
                  if (kind == 'telegram_bot' && runtime == 'static') runtime = dynamicRuntimes.first;
                }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: runtime,
                decoration: const InputDecoration(labelText: 'Runtime'),
                items: [
                  for (final value in runtimes.where((item) => kind != 'telegram_bot' || item != 'static'))
                    DropdownMenuItem(value: value, child: Text(value.toUpperCase())),
                ],
                onChanged: (value) => update(() => runtime = value ?? runtime),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final appName = name.text.trim();
                final appSlug = slug.text.trim();
                if (appName.isEmpty || appName.length > 64 ||
                    !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$').hasMatch(appSlug)) return;
                Navigator.pop(dialogContext, {'name': appName, 'slug': appSlug, 'runtime': runtime, 'kind': kind});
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
    try {
      await _api.createApplication(config, name: result['name']!, slug: result['slug']!,
          runtime: result['runtime']!, kind: result['kind']!);
      await _refresh();
      if (mounted) _toast('Linux application created.');
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  Future<void> _deploy(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final id = app['id'] as String;
    final selected = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['zip']);
    final path = selected?.path;
    if (path == null || path.isEmpty || !mounted) return;
    setState(() => _busyApp = id);
    try {
      await _api.deployArchive(config, appId: id, archivePath: path, isStatic: app['runtime'] == 'static');
      await _refresh();
      if (mounted) _toast('Deployment built and activated.');
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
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
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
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
            const Text('A signing secret is generated and shown once. Add the URL and secret in GitHub Settings → Webhooks using application/json and SHA-256.'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (repository.text.trim().isEmpty || branch.text.trim().isEmpty) return;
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
      final url = Uri.parse(config.endpoint).resolve(configured['webhook_url'] as String).toString();
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('GitHub webhook secret'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                const Text('Copy both values now. The signing secret cannot be retrieved again. Configure GitHub to send push events with application/json.'),
                const SizedBox(height: 12),
                const Text('PAYLOAD URL'),
                SelectableText(url),
                const SizedBox(height: 12),
                const Text('SECRET'),
                SelectableText(configured['secret'] as String,
                    style: const TextStyle(fontFamily: 'monospace')),
              ]),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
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
        builder: (context) => AlertDialog(
          title: Text('${app['name']} · Logs'),
          content: SizedBox(
            width: 560,
            height: 360,
            child: SingleChildScrollView(
              child: SelectableText(value.isEmpty ? 'No logs available.' : value,
                  style: const TextStyle(fontFamily: 'monospace')),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.dns_rounded),
            const SizedBox(width: 8),
            Expanded(child: Text('Linux Hosting Agent', style: Theme.of(context).textTheme.titleMedium)),
            if (config != null)
              IconButton(tooltip: 'Refresh Linux apps', onPressed: _loading ? null : _refresh,
                  icon: const Icon(Icons.refresh_rounded)),
            IconButton(tooltip: config == null ? 'Connect agent' : 'Agent settings',
                onPressed: _busy ? null : _configure, icon: const Icon(Icons.settings_ethernet_rounded)),
          ]),
          Text(config == null ? 'Connect a separate Linux host to deploy websites and supervised workloads.' : config.endpoint,
              style: TextStyle(color: colors.onSurfaceVariant)),
          if (config == null)
            Align(alignment: Alignment.centerLeft,
              child: TextButton.icon(onPressed: _configure, icon: const Icon(Icons.link_rounded), label: const Text('Connect agent')))
          else ...[
            const SizedBox(height: 8),
            if (_error != null)
              Text(_error!, style: TextStyle(color: colors.error)),
            if (_loading)
              const LinearProgressIndicator()
            else ...[
              Text('RUNTIMES · ${['node','python','go','php'].where((key) => _capabilities['${key}_runtime'] == true).map((e) => e.toUpperCase()).join(' · ')}',
                  style: Theme.of(context).textTheme.labelSmall),
              const SizedBox(height: 8),
              Row(children: [
                FilledButton.tonalIcon(onPressed: _create, icon: const Icon(Icons.add_rounded), label: const Text('New app')),
                const Spacer(),
                TextButton(onPressed: _disconnect, child: const Text('Disconnect')),
              ]),
              if (_apps.isEmpty)
                const Padding(padding: EdgeInsets.all(12), child: Text('No Linux applications yet.'))
              else
                for (final app in _apps)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(app['kind'] == 'telegram_bot' ? Icons.smart_toy_outlined : Icons.web_rounded),
                    title: Text(app['name'] as String? ?? 'Application'),
                    subtitle: Text('${(app['runtime'] as String? ?? 'unknown').toUpperCase()} · ${(app['state'] as String? ?? 'unknown').toUpperCase()}'),
                    trailing: Wrap(spacing: 0, children: [
                      IconButton(tooltip: 'Deploy ZIP', onPressed: _busyApp == app['id'] ? null : () => _deploy(app),
                          icon: _busyApp == app['id'] ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.upload_file_rounded)),
                      IconButton(tooltip: 'Configure GitHub push deployment',
                          onPressed: () => _configureWebhook(app),
                          icon: const Icon(Icons.webhook_rounded)),
                      if (app['runtime'] != 'static') ...[
                        IconButton(tooltip: 'Start', onPressed: () => _action(app, 'start'), icon: const Icon(Icons.play_arrow_rounded)),
                        IconButton(tooltip: 'Stop', onPressed: () => _action(app, 'stop'), icon: const Icon(Icons.stop_rounded)),
                        IconButton(tooltip: 'Restart', onPressed: () => _action(app, 'restart'), icon: const Icon(Icons.restart_alt_rounded)),
                        IconButton(tooltip: 'Logs', onPressed: () => _logs(app), icon: const Icon(Icons.article_outlined)),
                      ],
                    ]),
                  ),
          ],
        ]),
      ),
    );
  }
}
), '');
                  }
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: slug,
                decoration: const InputDecoration(labelText: 'Slug'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'Application type'),
                items: const [
                  DropdownMenuItem(value: 'website', child: Text('Website')),
                  if (dynamicRuntimes.isNotEmpty)
                    DropdownMenuItem(value: 'telegram_bot', child: Text('Telegram bot')),
                ],
                onChanged: (value) => update(() {
                  kind = value ?? 'website';
                  if (kind == 'telegram_bot' && runtime == 'static') runtime = dynamicRuntimes.first;
                }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: runtime,
                decoration: const InputDecoration(labelText: 'Runtime'),
                items: [
                  for (final value in runtimes.where((item) => kind != 'telegram_bot' || item != 'static'))
                    DropdownMenuItem(value: value, child: Text(value.toUpperCase())),
                ],
                onChanged: (value) => update(() => runtime = value ?? runtime),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final appName = name.text.trim();
                final appSlug = slug.text.trim();
                if (appName.isEmpty || appName.length > 64 ||
                    !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$').hasMatch(appSlug)) return;
                Navigator.pop(dialogContext, {'name': appName, 'slug': appSlug, 'runtime': runtime, 'kind': kind});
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
    try {
      await _api.createApplication(config, name: result['name']!, slug: result['slug']!,
          runtime: result['runtime']!, kind: result['kind']!);
      await _refresh();
      if (mounted) _toast('Linux application created.');
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  Future<void> _deploy(Map<String, dynamic> app) async {
    final config = _config;
    if (config == null) return;
    final id = app['id'] as String;
    final selected = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['zip']);
    final path = selected?.path;
    if (path == null || path.isEmpty || !mounted) return;
    setState(() => _busyApp = id);
    try {
      await _api.deployArchive(config, appId: id, archivePath: path, isStatic: app['runtime'] == 'static');
      await _refresh();
      if (mounted) _toast('Deployment built and activated.');
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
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
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busyApp = null);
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
        builder: (context) => AlertDialog(
          title: Text('${app['name']} · Logs'),
          content: SizedBox(
            width: 560,
            height: 360,
            child: SingleChildScrollView(
              child: SelectableText(value.isEmpty ? 'No logs available.' : value,
                  style: const TextStyle(fontFamily: 'monospace')),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.dns_rounded),
            const SizedBox(width: 8),
            Expanded(child: Text('Linux Hosting Agent', style: Theme.of(context).textTheme.titleMedium)),
            if (config != null)
              IconButton(tooltip: 'Refresh Linux apps', onPressed: _loading ? null : _refresh,
                  icon: const Icon(Icons.refresh_rounded)),
            IconButton(tooltip: config == null ? 'Connect agent' : 'Agent settings',
                onPressed: _busy ? null : _configure, icon: const Icon(Icons.settings_ethernet_rounded)),
          ]),
          Text(config == null ? 'Connect a separate Linux host to deploy websites and supervised workloads.' : config.endpoint,
              style: TextStyle(color: colors.onSurfaceVariant)),
          if (config == null)
            Align(alignment: Alignment.centerLeft,
              child: TextButton.icon(onPressed: _configure, icon: const Icon(Icons.link_rounded), label: const Text('Connect agent')))
          else ...[
            const SizedBox(height: 8),
            if (_error != null)
              Text(_error!, style: TextStyle(color: colors.error)),
            if (_loading)
              const LinearProgressIndicator()
            else ...[
              Text('RUNTIMES · ${['node','python','go','php'].where((key) => _capabilities['${key}_runtime'] == true).map((e) => e.toUpperCase()).join(' · ')}',
                  style: Theme.of(context).textTheme.labelSmall),
              const SizedBox(height: 8),
              Row(children: [
                FilledButton.tonalIcon(onPressed: _create, icon: const Icon(Icons.add_rounded), label: const Text('New app')),
                const Spacer(),
                TextButton(onPressed: _disconnect, child: const Text('Disconnect')),
              ]),
              if (_apps.isEmpty)
                const Padding(padding: EdgeInsets.all(12), child: Text('No Linux applications yet.'))
              else
                for (final app in _apps)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(app['kind'] == 'telegram_bot' ? Icons.smart_toy_outlined : Icons.web_rounded),
                    title: Text(app['name'] as String? ?? 'Application'),
                    subtitle: Text('${(app['runtime'] as String? ?? 'unknown').toUpperCase()} · ${(app['state'] as String? ?? 'unknown').toUpperCase()}'),
                    trailing: Wrap(spacing: 0, children: [
                      IconButton(tooltip: 'Deploy ZIP', onPressed: _busyApp == app['id'] ? null : () => _deploy(app),
                          icon: _busyApp == app['id'] ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.upload_file_rounded)),
                      if (app['runtime'] != 'static') ...[
                        IconButton(tooltip: 'Start', onPressed: () => _action(app, 'start'), icon: const Icon(Icons.play_arrow_rounded)),
                        IconButton(tooltip: 'Stop', onPressed: () => _action(app, 'stop'), icon: const Icon(Icons.stop_rounded)),
                        IconButton(tooltip: 'Restart', onPressed: () => _action(app, 'restart'), icon: const Icon(Icons.restart_alt_rounded)),
                        IconButton(tooltip: 'Logs', onPressed: () => _logs(app), icon: const Icon(Icons.article_outlined)),
                      ],
                    ]),
                  ),
          ],
        ]),
      ),
    );
  }
}
