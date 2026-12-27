import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import '../../core/network/server_api.dart';
import 'linux_hosting_agent_panel.dart';

class ApplicationHostingScreen extends StatefulWidget {
  const ApplicationHostingScreen({required this.api, super.key});
  final ServerApi api;
  @override
  State<ApplicationHostingScreen> createState() => _ApplicationHostingScreenState();
}

class _ApplicationHostingScreenState extends State<ApplicationHostingScreen> {
  List<HostedApplication> _apps = const [];
  bool _loading = true, _creating = false;
  String? _deployingAppId;
  String? _error;
  HostingAccessCapabilities? _accessCapabilities;
  Map<String, HostingRuntimeAvailability> _runtimeAvailability = const {
    'static': HostingRuntimeAvailability(id: 'static', available: true),
  };

  @override
  void initState() {
    super.initState();
    _refresh();
    _refreshAccessCapabilities();
    _refreshRuntimeAvailability();
  }

  Future<void> _refreshRuntimeAvailability() async {
    try {
      final runtimes = await widget.api.listHostingRuntimes();
      if (!mounted) return;
      setState(() => _runtimeAvailability = {
        for (final runtime in runtimes) runtime.id: runtime,
      });
    } catch (_) {
      // Older hosts may not expose the catalog. Keep static hosting as the
      // only safe option rather than assuming dynamic runtimes are runnable.
    }
  }

  Future<void> _refresh() async {
    setState(() { _loading = true; _error = null; });
    try {
      final result = await widget.api.listHostedApplications();
      if (mounted) setState(() => _apps = result);
    } on DioException catch (e) {
      if (mounted) setState(() => _error = _message(e));
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refreshAccessCapabilities() async {
    try {
      final result = await widget.api.getHostingAccessCapabilities();
      if (mounted) setState(() => _accessCapabilities = result);
    } catch (_) {
      // Older hosts may not expose the capability endpoint yet.
    }
  }

  String _message(DioException e) {
    final data = e.response?.data;
    if (data is Map && data['detail'] is String) return data['detail'] as String;
    return e.message ?? 'Hosting request failed.';
  }

  void _toast(String value) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(value)));

  Future<void> _create() async {
    final draft = await showDialog<_HostingDraft>(
      context: context,
      builder: (_) => _CreateHostingDraftDialog(runtimeAvailability: _runtimeAvailability));
    if (draft == null || !mounted) return;
    setState(() => _creating = true);
    try {
      await widget.api.createHostedApplication(name: draft.name, slug: draft.slug,
        runtime: draft.runtime, sourceType: draft.sourceType, sourceLabel: draft.label,
        workloadType: draft.workloadType);
      await _refresh();
      if (mounted) _toast('Application draft created.');
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }


  Future<void> _deploy(HostedApplication app) async {
    final result = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final archivePath = result?.path;
    if (archivePath == null || archivePath.isEmpty || !mounted) return;
    setState(() => _deployingAppId = app.id);
    try {
      await widget.api.deployStaticHostedApplication(
        appId: app.id,
        archivePath: archivePath,
      );
      await _refresh();
      if (mounted) _toast('Static site deployed and activated.');
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    } catch (e) {
      if (mounted) _toast(e.toString());
    } finally {
      if (mounted) setState(() => _deployingAppId = null);
    }
  }

  Future<void> _backup(HostedApplication app) async {
    setState(() => _deployingAppId = app.id);
    try {
      final bytes = await widget.api.downloadHostedApplicationBackup(appId: app.id);
      if (!mounted) return;
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save static site backup',
        fileName: 'pocketlink-${app.slug}-backup.zip',
        type: FileType.custom,
        allowedExtensions: const ['zip'],
        bytes: Uint8List.fromList(bytes),
      );
      if (saved != null && mounted) _toast('Static site backup saved.');
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    } catch (e) {
      if (mounted) _toast(e.toString());
    } finally {
      if (mounted) setState(() => _deployingAppId = null);
    }
  }

  Future<void> _restoreBackup(HostedApplication app) async {
    final result = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final archivePath = result?.path;
    if (archivePath == null || archivePath.isEmpty || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Restore static site backup?'),
        content: Text('The backup will become the active release for "${app.name}". The previous release will remain in deployment history for rollback.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Restore')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deployingAppId = app.id);
    try {
      await widget.api.restoreHostedApplicationBackup(appId: app.id, archivePath: archivePath);
      await _refresh();
      if (mounted) _toast('Static site backup restored as a new release.');
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    } catch (e) {
      if (mounted) _toast(e.toString());
    } finally {
      if (mounted) setState(() => _deployingAppId = null);
    }
  }

  Future<void> _deployGitHub(HostedApplication app) async {
    final repository = TextEditingController(text: app.sourceLabel ?? '');
    final branch = TextEditingController(text: 'main');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Deploy from GitHub'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: repository,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Public GitHub repository URL',
                hintText: 'https://github.com/owner/repository',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: branch,
              decoration: const InputDecoration(labelText: 'Branch', hintText: 'main'),
            ),
            const SizedBox(height: 8),
            const Text('Public repositories only. The selected branch must contain a root index.html. Imported files are not executed.'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext,
              repository.text.trim().isNotEmpty && branch.text.trim().isNotEmpty),
            child: const Text('Deploy'),
          ),
        ],
      ),
    );
    final repositoryUrl = repository.text.trim();
    final selectedBranch = branch.text.trim();
    repository.dispose();
    branch.dispose();
    if (confirmed != true || !mounted) return;
    setState(() => _deployingAppId = app.id);
    try {
      await widget.api.deployGitHubStaticHostedApplication(
        appId: app.id,
        repositoryUrl: repositoryUrl,
        branch: selectedBranch,
      );
      await _refresh();
      if (mounted) _toast('GitHub static site deployed and activated.');
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    } catch (e) {
      if (mounted) _toast(e.toString());
    } finally {
      if (mounted) setState(() => _deployingAppId = null);
    }
  }

  Future<void> _history(HostedApplication app) async {
    try {
      final releases = await widget.api.listHostedDeployments(app.id);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${app.name} · Deployments'),
          content: SizedBox(
            width: 440,
            height: 320,
            child: releases.isEmpty
                ? const Center(child: Text('No deployments yet.'))
                : ListView.separated(
                    itemCount: releases.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final release = releases[index];
                      final date = release.createdAt.toLocal().toString().split('.').first;
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          release.active ? Icons.check_circle_rounded : Icons.history_rounded,
                          color: release.active ? Theme.of(context).colorScheme.primary : null,
                        ),
                        title: Text(release.active ? 'Active release' : 'Release ${releases.length - index}'),
                        subtitle: Text('${release.fileCount} files · ${_formatBytes(release.expandedBytes)}\n$date'),
                        isThreeLine: true,
                        trailing: release.active
                            ? const Text('ACTIVE')
                            : TextButton(
                                onPressed: () async {
                                  try {
                                    await widget.api.rollbackHostedApplication(
                                      appId: app.id,
                                      releaseId: release.id,
                                    );
                                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                                    await _refresh();
                                    if (mounted) _toast('Release restored.');
                                  } on DioException catch (e) {
                                    if (mounted) _toast(_message(e));
                                  } catch (e) {
                                    if (mounted) _toast(e.toString());
                                  }
                                },
                                child: const Text('Restore'),
                              ),
                      );
                    },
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
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    } catch (e) {
      if (mounted) _toast(e.toString());
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '${bytes} B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _terminal(HostedApplication app) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _WorkspaceConsoleDialog(api: widget.api, app: app),
    );
  }

  Future<void> _secrets(HostedApplication app) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _HostingSecretsDialog(api: widget.api, app: app),
    );
  }

  Future<void> _delete(HostedApplication app) async {
    final yes = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Delete application?'),
      content: Text('Remove "${app.name}" and its hosted releases?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ));
    if (yes != true || !mounted) return;
    try {
      await widget.api.deleteHostedApplication(app.id);
      await _refresh();
      if (mounted) _toast('Application removed.');
    } on DioException catch (e) {
      if (mounted) _toast(_message(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Application Hosting'),
        actions: [IconButton(tooltip: 'Refresh', onPressed: _loading ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded))]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _creating ? null : _create,
        icon: _creating ? const SizedBox(width: 18, height: 18,
          child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.add_rounded),
        label: const Text('New application')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 100), children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: colors.outlineVariant)),
            child: Text(
              _accessCapabilities == null
                  ? 'Static website hosting is available through ZIP uploads and public GitHub repositories. Git deployments currently support static sites only. Dynamic runtime execution, SSH/SFTP and custom-domain routing are not available on this Android host.'
                  : 'Static website hosting is available through ZIP uploads and public GitHub repositories (static sites only). Workspace console: ${_accessCapabilities!.workspaceConsole ? 'restricted file operations only' : 'unavailable'}. Encrypted environment secrets: ${_accessCapabilities!.environmentSecrets ? 'available' : 'unavailable'}. Interactive shell: ${_accessCapabilities!.interactiveShell ? 'available' : 'unavailable'}. SSH/SFTP: ${_accessCapabilities!.ssh && _accessCapabilities!.sftp ? 'available' : 'unavailable'}.${_accessCapabilities!.sshReason == null ? '' : ' ${_accessCapabilities!.sshReason}'} Dynamic runtime execution and custom-domain routing are not available on this Android host.',
            ),
          ),
          const SizedBox(height: 16),
          const LinuxHostingAgentPanel(),
          const SizedBox(height: 16),
          if (_loading && _apps.isEmpty)
            const Padding(padding: EdgeInsets.all(36), child: Center(child: CircularProgressIndicator()))
          else if (_error != null && _apps.isEmpty)
            _HostingEmpty(icon: Icons.cloud_off_rounded, title: 'Could not load applications',
              message: _error!, onRetry: _refresh)
          else if (_apps.isEmpty)
            const _HostingEmpty(icon: Icons.rocket_launch_outlined, title: 'No applications yet',
              message: 'Create a draft to register an application and choose its intended runtime and source type.')
          else ...[
            Text('APPLICATIONS · ${_apps.length}',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant, fontWeight: FontWeight.w800, letterSpacing: 1)),
            const SizedBox(height: 8),
            for (final app in _apps)
              Card(margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: CircleAvatar(backgroundColor: colors.primaryContainer,
                    child: Icon(_icon(app.runtime), color: colors.onPrimaryContainer)),
                  title: Text(app.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${app.slug} · ${app.workloadType == 'telegram_bot' ? 'TELEGRAM BOT' : 'WEB'} · ${app.runtime.toUpperCase()} · ${app.sourceType.toUpperCase()}\n${app.state.toUpperCase()}'),
                  isThreeLine: true,
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (app.runtime == 'static' && {'zip', 'git'}.contains(app.sourceType))
                      IconButton(
                        tooltip: 'Deployment history',
                        onPressed: () => _history(app),
                        icon: const Icon(Icons.history_rounded),
                      ),
                    if (app.runtime == 'static' && app.sourceType == 'zip')
                      IconButton(
                        tooltip: 'Deploy ZIP',
                        onPressed: _deployingAppId == app.id ? null : () => _deploy(app),
                        icon: _deployingAppId == app.id
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.upload_file_rounded),
                      ),
                    if (app.runtime == 'static' && app.sourceType == 'git')
                      IconButton(
                        tooltip: 'Deploy from GitHub',
                        onPressed: _deployingAppId == app.id ? null : () => _deployGitHub(app),
                        icon: _deployingAppId == app.id
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.cloud_download_rounded),
                      ),
                    if (app.runtime == 'static' && app.state == 'deployed')
                      PopupMenuButton<String>(
                        tooltip: 'Backup and restore',
                        enabled: _deployingAppId != app.id,
                        onSelected: (action) {
                          if (action == 'backup') _backup(app);
                          if (action == 'restore') _restoreBackup(app);
                        },
                        itemBuilder: (context) => const [
                          PopupMenuItem(value: 'backup', child: ListTile(
                            leading: Icon(Icons.backup_rounded),
                            title: Text('Download backup'),
                            contentPadding: EdgeInsets.zero,
                          )),
                          PopupMenuItem(value: 'restore', child: ListTile(
                            leading: Icon(Icons.restore_rounded),
                            title: Text('Restore backup'),
                            contentPadding: EdgeInsets.zero,
                          )),
                        ],
                        icon: const Icon(Icons.archive_outlined),
                      ),
                    IconButton(
                      tooltip: 'Environment secrets',
                      onPressed: _accessCapabilities?.environmentSecrets == true
                          ? () => _secrets(app) : null,
                      icon: const Icon(Icons.key_rounded),
                    ),
                    IconButton(
                      tooltip: 'Workspace console',
                      onPressed: () => _terminal(app),
                      icon: const Icon(Icons.terminal_rounded),
                    ),
                    IconButton(
                      tooltip: 'Delete application',
                      onPressed: {'draft', 'deployed', 'stopped', 'failed'}.contains(app.state)
                          ? () => _delete(app) : null,
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ]),
                )),
          ],
        ]),
      ),
    );
  }

  IconData _icon(String runtime) => switch (runtime) {
    'node' => Icons.code_rounded, 'python' => Icons.code_rounded,
    'go' => Icons.memory_rounded, 'php' => Icons.code_rounded,
    _ => Icons.web_rounded,
  };
}

class _HostingSecretsDialog extends StatefulWidget {
  const _HostingSecretsDialog({required this.api, required this.app});
  final ServerApi api;
  final HostedApplication app;

  @override
  State<_HostingSecretsDialog> createState() => _HostingSecretsDialogState();
}

class _HostingSecretsDialogState extends State<_HostingSecretsDialog> {
  final _key = TextEditingController();
  final _value = TextEditingController();
  List<String> _names = const [];
  String? _error;
  bool _loading = true, _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _key.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final names = await widget.api.listHostedSecretNames(widget.app.id);
      if (mounted) setState(() { _names = names; _error = null; _loading = false; });
    } catch (error) {
      if (mounted) setState(() { _error = error.toString(); _loading = false; });
    }
  }

  Future<void> _save() async {
    final key = _key.text.trim();
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$').hasMatch(key)) {
      setState(() => _error = 'Use a valid environment variable name.');
      return;
    }
    if (_value.text.isEmpty || _saving) return;
    setState(() { _saving = true; _error = null; });
    try {
      final names = await widget.api.putHostedSecret(
        appId: widget.app.id, key: key, value: _value.text,
      );
      if (mounted) setState(() {
        _names = names;
        _key.clear();
        _value.clear();
      });
    } on DioException catch (error) {
      final data = error.response?.data;
      if (mounted) setState(() => _error =
        data is Map && data['detail'] is String ? data['detail'] as String : error.message ?? 'Could not save secret.');
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _remove(String key) async {
    try {
      await widget.api.deleteHostedSecret(appId: widget.app.id, key: key);
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${widget.app.name} · Secrets'),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Secret values are encrypted with Android Keystore. Existing values are never returned or displayed. Saving an existing name replaces its value.'),
          const SizedBox(height: 12),
          TextField(
            controller: _key,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            maxLength: 128,
            decoration: const InputDecoration(labelText: 'Environment variable name'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _value,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            maxLength: 16384,
            decoration: const InputDecoration(labelText: 'Secret value'),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save secret'),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const Divider(height: 20),
          Align(alignment: Alignment.centerLeft, child: Text('STORED KEYS · ${_names.length}')),
          const SizedBox(height: 4),
          if (_loading)
            const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator())
          else if (_names.isEmpty)
            const Padding(padding: EdgeInsets.all(8), child: Text('No secrets stored.'))
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final name in _names)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.key_outlined),
                      title: Text(name),
                      trailing: IconButton(
                        tooltip: 'Delete secret',
                        onPressed: () => _remove(name),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      if (!_loading) TextButton(onPressed: _load, child: const Text('Refresh')),
    ],
  );
}

class _WorkspaceConsoleDialog extends StatefulWidget {
  const _WorkspaceConsoleDialog({required this.api, required this.app});
  final ServerApi api;
  final HostedApplication app;

  @override
  State<_WorkspaceConsoleDialog> createState() => _WorkspaceConsoleDialogState();
}

class _WorkspaceConsoleDialogState extends State<_WorkspaceConsoleDialog> {
  final _command = TextEditingController(text: 'help');
  final _path = TextEditingController(text: '.');
  final _content = TextEditingController();
  String _output = 'Restricted workspace console. No shell commands or application code are executed.';
  bool _running = false;

  @override
  void dispose() {
    _command.dispose();
    _path.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    final command = _command.text.trim();
    if (command.isEmpty || _running) return;
    setState(() => _running = true);
    try {
      final output = await widget.api.runHostedWorkspaceCommand(
        appId: widget.app.id,
        command: command,
        path: _path.text.trim().isEmpty ? '.' : _path.text.trim(),
        content: command == 'write' ? _content.text : null,
      );
      if (mounted) setState(() => _output = output);
    } on DioException catch (error) {
      final data = error.response?.data;
      if (mounted) setState(() => _output =
        data is Map && data['detail'] is String ? data['detail'] as String : error.message ?? 'Console request failed.');
    } catch (error) {
      if (mounted) setState(() => _output = error.toString());
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${widget.app.name} · Workspace'),
    content: SizedBox(
      width: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _command,
            decoration: const InputDecoration(labelText: 'Command (help, pwd, ls, find, cat, head, tail, stat, mkdir, touch, write)'),
            onSubmitted: (_) => _run(),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _path,
            decoration: const InputDecoration(labelText: 'Relative path or filename fragment for find'),
            onSubmitted: (_) => _run(),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _content,
            minLines: 2,
            maxLines: 5,
            maxLength: 32 * 1024,
            decoration: const InputDecoration(
              labelText: 'Text content (used by write)',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 220, minHeight: 100),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: SingleChildScrollView(
              child: SelectableText(_output, style: const TextStyle(fontFamily: 'monospace')),
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      FilledButton(
        onPressed: _running ? null : _run,
        child: _running
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Text('Run'),
      ),
    ],
  );
}

class _HostingDraft {
  const _HostingDraft(this.name, this.slug, this.runtime, this.sourceType, this.label, this.workloadType);
  final String name, slug, runtime, sourceType, workloadType;
  final String? label;
}

class _CreateHostingDraftDialog extends StatefulWidget {
  const _CreateHostingDraftDialog({required this.runtimeAvailability});

  final Map<String, HostingRuntimeAvailability> runtimeAvailability;
  @override
  State<_CreateHostingDraftDialog> createState() => _CreateHostingDraftDialogState();
}

class _CreateHostingDraftDialogState extends State<_CreateHostingDraftDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController(), _slug = TextEditingController(), _label = TextEditingController();
  bool _slugEdited = false;
  String _runtime = 'static', _source = 'local', _workloadType = 'web';
  @override
  void dispose() { _name.dispose(); _slug.dispose(); _label.dispose(); super.dispose(); }

  String _slugify(String value) => value.trim().toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('New application draft'),
    content: SizedBox(width: 420, child: Form(key: _form, child: SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextFormField(controller: _name, decoration: const InputDecoration(labelText: 'Application name'),
          onChanged: (v) { if (!_slugEdited) _slug.text = _slugify(v); },
          validator: (v) => (v?.trim().isNotEmpty == true && v!.trim().length <= 64)
            ? null : 'Enter a name (1–64 characters).'),
        const SizedBox(height: 12),
        TextFormField(controller: _slug, decoration: const InputDecoration(labelText: 'Application slug'),
          onChanged: (_) => _slugEdited = true,
          validator: (v) {
            final slug = v?.trim() ?? '';
            if (!RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$').hasMatch(slug))
              return 'Use lowercase letters, numbers and internal hyphens.';
            if (const {'api','auth','health','login','mcp','share','static','hosting'}.contains(slug))
              return 'This slug is reserved.';
            return null;
          }),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(value: _workloadType,
          decoration: const InputDecoration(labelText: 'Application type'),
          items: const [
            DropdownMenuItem(value: 'web', child: Text('Website / Web application')),
            DropdownMenuItem(value: 'telegram_bot', child: Text('Telegram bot (runtime planned)')),
          ], onChanged: (v) => setState(() => _workloadType = v ?? 'web')),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(value: _runtime,
          decoration: const InputDecoration(labelText: 'Runtime available on this host'),
          items: [
            for (final entry in const [
              ('static', 'Static site'),
              ('node', 'Node.js'),
              ('python', 'Python'),
              ('go', 'Go'),
              ('php', 'PHP'),
            ])
              DropdownMenuItem(
                value: entry.$1,
                enabled: widget.runtimeAvailability[entry.$1]?.available == true,
                child: Text(widget.runtimeAvailability[entry.$1]?.available == true
                    ? entry.$2
                    : entry.$2 + ' · unavailable'),
              ),
          ], onChanged: (v) => setState(() => _runtime = v ?? 'static')),
        if (_runtime != 'static') ...[
          const SizedBox(height: 8),
          Text(widget.runtimeAvailability[_runtime]?.reason ??
              'This runtime is not reported as available by the connected host.',
              style: Theme.of(context).textTheme.bodySmall),
        ],
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(value: _source,
          decoration: const InputDecoration(labelText: 'Source type'),
          items: const [
            DropdownMenuItem(value: 'local', child: Text('Local project (planned)')),
            DropdownMenuItem(value: 'git', child: Text('Public GitHub repository (static site)')),
            DropdownMenuItem(value: 'zip', child: Text('ZIP archive')),
          ], onChanged: (v) => setState(() => _source = v ?? 'local')),
        const SizedBox(height: 12),
        TextFormField(controller: _label,
          decoration: const InputDecoration(labelText: 'Source label (optional)'),
          maxLength: 120),
      ]),
    ))),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () {
        if (!_form.currentState!.validate()) return;
        Navigator.pop(context, _HostingDraft(_name.text.trim(), _slug.text.trim(),
          _runtime, _source, _label.text.trim().isEmpty ? null : _label.text.trim(),
          _workloadType));
      }, child: const Text('Create draft')),
    ],
  );
}

class _HostingEmpty extends StatelessWidget {
  const _HostingEmpty({required this.icon, required this.title, required this.message, this.onRetry});
  final IconData icon;
  final String title, message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 12),
      child: Column(children: [
        Icon(icon, size: 38, color: colors.onSurfaceVariant),
        const SizedBox(height: 12),
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(message, textAlign: TextAlign.center,
          style: TextStyle(color: colors.onSurfaceVariant)),
        if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Retry')),
      ]));
  }
}
