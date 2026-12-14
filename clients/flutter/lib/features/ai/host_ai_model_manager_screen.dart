import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/network/server_api.dart';
import '../../core/widgets/feathered_glass_header.dart';
import '../storage/widgets/host_ai_model_manager_card.dart';

class HostAiModelManagerScreen extends StatefulWidget {
  const HostAiModelManagerScreen({required this.api, super.key});

  final ServerApi api;

  @override
  State<HostAiModelManagerScreen> createState() => _HostAiModelManagerScreenState();
}

class _HostAiModelManagerScreenState extends State<HostAiModelManagerScreen> {
  List<Map<String, dynamic>> _models = const [];
  List<ServerDownloadJob> _downloads = const [];
  Map<String, dynamic> _runtime = const {};
  int _contextSize = 1024;
  int _threads = 2;
  int _maxThreads = 2;
  bool _busy = false;
  bool _loading = true;
  String? _error;
  Timer? _poller;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _poller?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final results = await Future.wait([
        widget.api.listHostAiModels(),
        widget.api.getHostAiRuntime(),
        widget.api.listServerDownloads(),
      ]);
      final inventory = results[0] as Map<String, dynamic>;
      final runtime = results[1] as Map<String, dynamic>;
      final jobs = results[2] as List<ServerDownloadJob>;
      final settings = runtime['settings'] is Map
          ? Map<String, dynamic>.from(runtime['settings'] as Map)
          : <String, dynamic>{};
      if (!mounted) return;
      setState(() {
        _models = (inventory['items'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .where((item) => (item['name']?.toString() ?? '').toLowerCase().endsWith('.gguf'))
            .toList(growable: false);
        _runtime = runtime;
        _contextSize = (settings['context_size'] as num?)?.toInt() ?? _contextSize;
        _threads = (settings['threads'] as num?)?.toInt() ?? _threads;
        _maxThreads = (settings['max_threads'] as num?)?.toInt() ?? _maxThreads;
        _downloads = jobs.where((job) => job.fileName.toLowerCase().endsWith('.gguf')).toList();
        _error = null;
        _loading = false;
      });
      final hasActive = _downloads.any((job) =>
          ['queued', 'downloading', 'paused'].contains(job.status.toLowerCase()));
      if (hasActive && _poller == null) {
        _poller = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
      } else if (!hasActive) {
        _poller?.cancel();
        _poller = null;
      }
    } catch (error) {
      if (mounted) setState(() {
        _loading = false;
        _error = 'Could not reach the Host model manager: $error';
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      await action();
      await _refresh();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importModel() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['gguf'],
    );
    if (result.isEmpty) return;
    final file = result.single;
    final sourcePath = file.path;
    if (sourcePath == null || sourcePath.isEmpty) {
      setState(() => _error = 'The selected file is not accessible as a local file on this device.');
      return;
    }
    await _run(() async {
      await widget.api.importHostAiModel(file.name, sourcePath);
    });
  }

  Future<void> _downloadModel() async {
    final url = TextEditingController();
    final filename = TextEditingController(text: 'model.gguf');
    final values = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Download model to Host'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: url, keyboardType: TextInputType.url,
            decoration: const InputDecoration(labelText: 'HTTPS GGUF URL')),
          const SizedBox(height: 10),
          TextField(controller: filename,
            decoration: const InputDecoration(labelText: 'Host filename')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, [url.text.trim(), filename.text.trim()]),
            child: const Text('Queue on Host')),
        ],
      ),
    );
    url.dispose();
    filename.dispose();
    if (values == null) return;
    if (!values[0].startsWith('https://') || !values[1].toLowerCase().endsWith('.gguf')) {
      setState(() => _error = 'Use an HTTPS URL and a filename ending in .gguf.');
      return;
    }
    await _run(() async {
      await widget.api.enqueueHostAiModelDownload(values[0], values[1]);
    });
  }

  Future<void> _exportModel(String filename) async {
    final directory = await FilePicker.getDirectoryPath(
      dialogTitle: 'Choose where to save the Host model',
    );
    if (directory == null) return;
    final separator = directory.endsWith('/') ? '' : '/';
    await _run(() async {
      await widget.api.exportHostAiModel(filename, '$directory$separator$filename');
    });
  }

  Future<void> _loadModel(String filename) async {
    await _run(() async {
      await widget.api.saveHostAiRuntimeSettings(contextSize: _contextSize, threads: _threads);
      final status = await widget.api.loadHostAiModel(
        filename: filename, contextSize: _contextSize, threads: _threads,
      );
      if (mounted) setState(() => _runtime = status);
    });
  }

  String _formatBytes(dynamic value) {
    final bytes = value is num
        ? value.toDouble()
        : double.tryParse(value?.toString() ?? '') ?? 0;
    if (bytes < 1000) return '${bytes.round()} B';
    if (bytes < 1000000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
    if (bytes < 1000000000) {
      final mb = bytes / 1000000;
      return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
    }
    return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
  }

  Future<void> _deleteModel(String filename) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete model file?'),
        content: Text(
          'Permanently delete "$filename" from PocketLink/AI Models on the Host? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            child: const Text('Delete file'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() => widget.api.deleteHostAiModel(filename));
  }

  Map<String, List<Map<String, dynamic>>> _groupModels() {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final model in _models) {
      final filename = model['name']?.toString().trim() ?? '';
      if (filename.isEmpty) continue;
      final stem = filename.replaceFirst(
        RegExp(r'\.gguf  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Host Model Manager'),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: const FeatheredGlassHeaderBackground(),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  MediaQuery.paddingOf(context).top + kToolbarHeight + 16,
                  16,
                  MediaQuery.paddingOf(context).bottom + 24,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text(
                        'Download to Host',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text(
                        'Import from Client',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(entry.name, style: theme.textTheme.titleSmall),
                                  const SizedBox(height: 7),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      _metadataPill(context, entry.size),
                                      _metadataPill(context, entry.category),
                                      _metadataPill(context, entry.recommendation.replaceAll(' · ', ' / ')),
                                      if (installed) _metadataPill(context, 'ON HOST'),
                                    ],
                                  ),
                                  const SizedBox(height: 7),
                                  Text(
                                    entry.description,
                                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : activeJob ? 'Download in progress' : 'Download directly to Host',
                              onPressed: _busy || installed || unverifiedPresent || activeJob
                                  ? null
                                  : () => _run(() async {
                                      await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                    }),
                              icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                                  ? Icons.downloading : Icons.download),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._groupModels().entries.map((group) {
                      final copies = group.value
                        ..sort((a, b) => (a['name']?.toString() ?? '')
                            .toLowerCase().compareTo((b['name']?.toString() ?? '').toLowerCase()));
                      final totalBytes = copies.fold<double>(
                        0,
                        (total, model) => total + ((model['size_bytes'] as num?)?.toDouble() ?? 0),
                      );
                      return Card(
                        child: ExpansionTile(
                          key: PageStorageKey<String>('host-ai-model-group-${group.key}'),
                          leading: const Icon(Icons.memory),
                          title: Text(
                            group.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${copies.length} file${copies.length == 1 ? '' : 's'} · ${_formatBytes(totalBytes)} total',
                          ),
                          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          children: copies.map((model) {
                            final name = model['name']?.toString() ?? 'Unknown model';
                            final valid = model['valid_gguf'] == true;
                            final isLoaded = loaded && loadedName == name;
                            final size = _formatBytes(model['size_bytes']);
                            return Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: colors.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      if (isLoaded)
                                        _metadataPill(context, 'LOADED')
                                      else if (!valid)
                                        _metadataPill(context, 'INVALID GGUF'),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '$size · ${valid ? 'GGUF verified' : 'Invalid GGUF'}',
                                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 0,
                                    children: [
                                      TextButton.icon(
                                        onPressed: _busy || !valid || _runtime['available'] != true || isLoaded
                                            ? null : () => _loadModel(name),
                                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                                        label: const Text('Load'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _busy || !valid ? null : () => _exportModel(name),
                                        icon: const Icon(Icons.ios_share_rounded, size: 18),
                                        label: const Text('Export'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _busy ? null : () => _deleteModel(name),
                                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                        label: const Text('Delete'),
                                        style: TextButton.styleFrom(foregroundColor: colors.error),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }).toList(growable: false),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
, caseSensitive: false),
        '',
      );
      final family = stem.replaceFirst(RegExp(r' \\(\\d+\\)
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Host Model Manager')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                // The dashboard's floating navigation dock remains above pushed
                // routes, so keep the final model cards scrollable clear of it.
                padding: EdgeInsets.fromLTRB(
                  16, 16, 16, 112 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text('Download to Host'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Import from Client'),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: ListTile(
                        title: Text(entry.name),
                        subtitle: Text('${entry.size} · ${entry.recommendation}\n${entry.description}'),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : 'Download directly to Host',
                          onPressed: _busy || installed || unverifiedPresent || activeJob
                              ? null
                              : () => _run(() async {
                                  await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                }),
                          icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                              ? Icons.downloading : Icons.download),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._models.map((model) {
                      final name = model['name']?.toString() ?? 'Unknown model';
                      final valid = model['valid_gguf'] == true;
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.memory, color: valid ? colors.primary : colors.error),
                          title: Text(name),
                          subtitle: Text('${model['size_bytes'] ?? 0} bytes · ${valid ? 'GGUF verified' : 'Invalid GGUF'}'),
                          trailing: Wrap(spacing: 0, children: [
                            IconButton(
                              tooltip: 'Load on Host',
                              onPressed: _busy || !valid || _runtime['available'] != true
                                  ? null : () => _loadModel(name),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            IconButton(
                              tooltip: 'Export to Client',
                              onPressed: _busy || !valid ? null : () => _exportModel(name),
                              icon: const Icon(Icons.ios_share),
                            ),
                          ]),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
), '');
      groups.putIfAbsent(family, () => <Map<String, dynamic>>[]).add(model);
    }
    return groups;
  }

  Widget _metadataPill(BuildContext context, String label) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colors.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Host Model Manager')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                // The dashboard's floating navigation dock remains above pushed
                // routes, so keep the final model cards scrollable clear of it.
                padding: EdgeInsets.fromLTRB(
                  16, 16, 16, 112 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text('Download to Host'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Import from Client'),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: ListTile(
                        title: Text(entry.name),
                        subtitle: Text('${entry.size} · ${entry.recommendation}\n${entry.description}'),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : 'Download directly to Host',
                          onPressed: _busy || installed || unverifiedPresent || activeJob
                              ? null
                              : () => _run(() async {
                                  await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                }),
                          icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                              ? Icons.downloading : Icons.download),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._models.map((model) {
                      final name = model['name']?.toString() ?? 'Unknown model';
                      final valid = model['valid_gguf'] == true;
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.memory, color: valid ? colors.primary : colors.error),
                          title: Text(name),
                          subtitle: Text('${model['size_bytes'] ?? 0} bytes · ${valid ? 'GGUF verified' : 'Invalid GGUF'}'),
                          trailing: Wrap(spacing: 0, children: [
                            IconButton(
                              tooltip: 'Load on Host',
                              onPressed: _busy || !valid || _runtime['available'] != true
                                  ? null : () => _loadModel(name),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            IconButton(
                              tooltip: 'Export to Client',
                              onPressed: _busy || !valid ? null : () => _exportModel(name),
                              icon: const Icon(Icons.ios_share),
                            ),
                          ]),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
, caseSensitive: false),
        '',
      );
      final family = stem.replaceFirst(RegExp(r' \(\d+\)  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Host Model Manager'),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: const FeatheredGlassHeaderBackground(),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  MediaQuery.paddingOf(context).top + kToolbarHeight + 16,
                  16,
                  MediaQuery.paddingOf(context).bottom + 24,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text(
                        'Download to Host',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text(
                        'Import from Client',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(entry.name, style: theme.textTheme.titleSmall),
                                  const SizedBox(height: 7),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      _metadataPill(context, entry.size),
                                      _metadataPill(context, entry.category),
                                      _metadataPill(context, entry.recommendation.replaceAll(' · ', ' / ')),
                                      if (installed) _metadataPill(context, 'ON HOST'),
                                    ],
                                  ),
                                  const SizedBox(height: 7),
                                  Text(
                                    entry.description,
                                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : activeJob ? 'Download in progress' : 'Download directly to Host',
                              onPressed: _busy || installed || unverifiedPresent || activeJob
                                  ? null
                                  : () => _run(() async {
                                      await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                    }),
                              icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                                  ? Icons.downloading : Icons.download),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._groupModels().entries.map((group) {
                      final copies = group.value
                        ..sort((a, b) => (a['name']?.toString() ?? '')
                            .toLowerCase().compareTo((b['name']?.toString() ?? '').toLowerCase()));
                      final totalBytes = copies.fold<double>(
                        0,
                        (total, model) => total + ((model['size_bytes'] as num?)?.toDouble() ?? 0),
                      );
                      return Card(
                        child: ExpansionTile(
                          key: PageStorageKey<String>('host-ai-model-group-${group.key}'),
                          leading: const Icon(Icons.memory),
                          title: Text(
                            group.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${copies.length} file${copies.length == 1 ? '' : 's'} · ${_formatBytes(totalBytes)} total',
                          ),
                          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          children: copies.map((model) {
                            final name = model['name']?.toString() ?? 'Unknown model';
                            final valid = model['valid_gguf'] == true;
                            final isLoaded = loaded && loadedName == name;
                            final size = _formatBytes(model['size_bytes']);
                            return Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: colors.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      if (isLoaded)
                                        _metadataPill(context, 'LOADED')
                                      else if (!valid)
                                        _metadataPill(context, 'INVALID GGUF'),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '$size · ${valid ? 'GGUF verified' : 'Invalid GGUF'}',
                                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 0,
                                    children: [
                                      TextButton.icon(
                                        onPressed: _busy || !valid || _runtime['available'] != true || isLoaded
                                            ? null : () => _loadModel(name),
                                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                                        label: const Text('Load'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _busy || !valid ? null : () => _exportModel(name),
                                        icon: const Icon(Icons.ios_share_rounded, size: 18),
                                        label: const Text('Export'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _busy ? null : () => _deleteModel(name),
                                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                        label: const Text('Delete'),
                                        style: TextButton.styleFrom(foregroundColor: colors.error),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }).toList(growable: false),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
, caseSensitive: false),
        '',
      );
      final family = stem.replaceFirst(RegExp(r' \\(\\d+\\)
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Host Model Manager')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                // The dashboard's floating navigation dock remains above pushed
                // routes, so keep the final model cards scrollable clear of it.
                padding: EdgeInsets.fromLTRB(
                  16, 16, 16, 112 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text('Download to Host'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Import from Client'),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: ListTile(
                        title: Text(entry.name),
                        subtitle: Text('${entry.size} · ${entry.recommendation}\n${entry.description}'),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : 'Download directly to Host',
                          onPressed: _busy || installed || unverifiedPresent || activeJob
                              ? null
                              : () => _run(() async {
                                  await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                }),
                          icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                              ? Icons.downloading : Icons.download),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._models.map((model) {
                      final name = model['name']?.toString() ?? 'Unknown model';
                      final valid = model['valid_gguf'] == true;
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.memory, color: valid ? colors.primary : colors.error),
                          title: Text(name),
                          subtitle: Text('${model['size_bytes'] ?? 0} bytes · ${valid ? 'GGUF verified' : 'Invalid GGUF'}'),
                          trailing: Wrap(spacing: 0, children: [
                            IconButton(
                              tooltip: 'Load on Host',
                              onPressed: _busy || !valid || _runtime['available'] != true
                                  ? null : () => _loadModel(name),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            IconButton(
                              tooltip: 'Export to Client',
                              onPressed: _busy || !valid ? null : () => _exportModel(name),
                              icon: const Icon(Icons.ios_share),
                            ),
                          ]),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
), '');
      groups.putIfAbsent(family, () => <Map<String, dynamic>>[]).add(model);
    }
    return groups;
  }

  Widget _metadataPill(BuildContext context, String label) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colors.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Host Model Manager')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                // The dashboard's floating navigation dock remains above pushed
                // routes, so keep the final model cards scrollable clear of it.
                padding: EdgeInsets.fromLTRB(
                  16, 16, 16, 112 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text('Download to Host'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Import from Client'),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: ListTile(
                        title: Text(entry.name),
                        subtitle: Text('${entry.size} · ${entry.recommendation}\n${entry.description}'),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : 'Download directly to Host',
                          onPressed: _busy || installed || unverifiedPresent || activeJob
                              ? null
                              : () => _run(() async {
                                  await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                }),
                          icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                              ? Icons.downloading : Icons.download),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._models.map((model) {
                      final name = model['name']?.toString() ?? 'Unknown model';
                      final valid = model['valid_gguf'] == true;
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.memory, color: valid ? colors.primary : colors.error),
                          title: Text(name),
                          subtitle: Text('${model['size_bytes'] ?? 0} bytes · ${valid ? 'GGUF verified' : 'Invalid GGUF'}'),
                          trailing: Wrap(spacing: 0, children: [
                            IconButton(
                              tooltip: 'Load on Host',
                              onPressed: _busy || !valid || _runtime['available'] != true
                                  ? null : () => _loadModel(name),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            IconButton(
                              tooltip: 'Export to Client',
                              onPressed: _busy || !valid ? null : () => _exportModel(name),
                              icon: const Icon(Icons.ios_share),
                            ),
                          ]),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
), '');
      groups.putIfAbsent(family, () => <Map<String, dynamic>>[]).add(model);
    }
    return groups;
  }

  Widget _metadataPill(BuildContext context, String label) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colors.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Host Model Manager'),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: const FeatheredGlassHeaderBackground(),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  MediaQuery.paddingOf(context).top + kToolbarHeight + 16,
                  16,
                  MediaQuery.paddingOf(context).bottom + 24,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text(
                        'Download to Host',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text(
                        'Import from Client',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(entry.name, style: theme.textTheme.titleSmall),
                                  const SizedBox(height: 7),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      _metadataPill(context, entry.size),
                                      _metadataPill(context, entry.category),
                                      _metadataPill(context, entry.recommendation.replaceAll(' · ', ' / ')),
                                      if (installed) _metadataPill(context, 'ON HOST'),
                                    ],
                                  ),
                                  const SizedBox(height: 7),
                                  Text(
                                    entry.description,
                                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : activeJob ? 'Download in progress' : 'Download directly to Host',
                              onPressed: _busy || installed || unverifiedPresent || activeJob
                                  ? null
                                  : () => _run(() async {
                                      await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                    }),
                              icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                                  ? Icons.downloading : Icons.download),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._groupModels().entries.map((group) {
                      final copies = group.value
                        ..sort((a, b) => (a['name']?.toString() ?? '')
                            .toLowerCase().compareTo((b['name']?.toString() ?? '').toLowerCase()));
                      final totalBytes = copies.fold<double>(
                        0,
                        (total, model) => total + ((model['size_bytes'] as num?)?.toDouble() ?? 0),
                      );
                      return Card(
                        child: ExpansionTile(
                          key: PageStorageKey<String>('host-ai-model-group-${group.key}'),
                          leading: const Icon(Icons.memory),
                          title: Text(
                            group.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${copies.length} file${copies.length == 1 ? '' : 's'} · ${_formatBytes(totalBytes)} total',
                          ),
                          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          children: copies.map((model) {
                            final name = model['name']?.toString() ?? 'Unknown model';
                            final valid = model['valid_gguf'] == true;
                            final isLoaded = loaded && loadedName == name;
                            final size = _formatBytes(model['size_bytes']);
                            return Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: colors.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      if (isLoaded)
                                        _metadataPill(context, 'LOADED')
                                      else if (!valid)
                                        _metadataPill(context, 'INVALID GGUF'),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '$size · ${valid ? 'GGUF verified' : 'Invalid GGUF'}',
                                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 0,
                                    children: [
                                      TextButton.icon(
                                        onPressed: _busy || !valid || _runtime['available'] != true || isLoaded
                                            ? null : () => _loadModel(name),
                                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                                        label: const Text('Load'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _busy || !valid ? null : () => _exportModel(name),
                                        icon: const Icon(Icons.ios_share_rounded, size: 18),
                                        label: const Text('Export'),
                                      ),
                                      TextButton.icon(
                                        onPressed: _busy ? null : () => _deleteModel(name),
                                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                        label: const Text('Delete'),
                                        style: TextButton.styleFrom(foregroundColor: colors.error),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            );
                          }).toList(growable: false),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
, caseSensitive: false),
        '',
      );
      final family = stem.replaceFirst(RegExp(r' \\(\\d+\\)
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Host Model Manager')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                // The dashboard's floating navigation dock remains above pushed
                // routes, so keep the final model cards scrollable clear of it.
                padding: EdgeInsets.fromLTRB(
                  16, 16, 16, 112 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text('Download to Host'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Import from Client'),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: ListTile(
                        title: Text(entry.name),
                        subtitle: Text('${entry.size} · ${entry.recommendation}\n${entry.description}'),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : 'Download directly to Host',
                          onPressed: _busy || installed || unverifiedPresent || activeJob
                              ? null
                              : () => _run(() async {
                                  await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                }),
                          icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                              ? Icons.downloading : Icons.download),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._models.map((model) {
                      final name = model['name']?.toString() ?? 'Unknown model';
                      final valid = model['valid_gguf'] == true;
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.memory, color: valid ? colors.primary : colors.error),
                          title: Text(name),
                          subtitle: Text('${model['size_bytes'] ?? 0} bytes · ${valid ? 'GGUF verified' : 'Invalid GGUF'}'),
                          trailing: Wrap(spacing: 0, children: [
                            IconButton(
                              tooltip: 'Load on Host',
                              onPressed: _busy || !valid || _runtime['available'] != true
                                  ? null : () => _loadModel(name),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            IconButton(
                              tooltip: 'Export to Client',
                              onPressed: _busy || !valid ? null : () => _exportModel(name),
                              icon: const Icon(Icons.ios_share),
                            ),
                          ]),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
), '');
      groups.putIfAbsent(family, () => <Map<String, dynamic>>[]).add(model);
    }
    return groups;
  }

  Widget _metadataPill(BuildContext context, String label) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colors.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final loaded = _runtime['loaded'] == true;
    final loadedName = _runtime['model']?.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Host Model Manager')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                // The dashboard's floating navigation dock remains above pushed
                // routes, so keep the final model cards scrollable clear of it.
                padding: EdgeInsets.fromLTRB(
                  16, 16, 16, 112 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Card(child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(loaded ? Icons.check_circle : Icons.memory,
                          color: loaded ? colors.primary : colors.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          loaded ? 'Loaded on Host · $loadedName' :
                            (_runtime['available'] == true ? 'Host runtime ready · no model loaded' : 'Host runtime unavailable'),
                          style: theme.textTheme.titleSmall,
                        )),
                        if (loaded) TextButton(
                          onPressed: _busy ? null : () => _run(() async {
                            final result = await widget.api.unloadHostAiModel();
                            if (mounted) setState(() => _runtime = result);
                          }),
                          child: const Text('Unload'),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        value: _contextSize,
                        decoration: const InputDecoration(labelText: 'Context length'),
                        items: const [512, 1024, 2048, 4096]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v tokens'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _contextSize = v ?? _contextSize),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<int>(
                        value: _threads.clamp(1, _maxThreads),
                        decoration: const InputDecoration(labelText: 'CPU threads'),
                        items: List.generate(_maxThreads, (i) => i + 1)
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v'))).toList(),
                        onChanged: _busy ? null : (v) => setState(() => _threads = v ?? _threads),
                      ),
                      const SizedBox(height: 6),
                      Text('Settings apply the next time a model is loaded.',
                        style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    ]),
                  )),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: _busy ? null : _downloadModel,
                      icon: const Icon(Icons.download),
                      label: const Text('Download to Host'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: FilledButton.icon(
                      onPressed: _busy ? null : _importModel,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Import from Client'),
                    )),
                  ]),
                  if (_downloads.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('Host downloads', style: theme.textTheme.titleMedium),
                    ..._downloads.map((job) => ListTile(
                      leading: const Icon(Icons.downloading),
                      title: Text(job.fileName),
                      subtitle: Text(job.status),
                      trailing: Text(job.progress == null ? job.status : '${(job.progress! * 100).round()}%'),
                    )),
                  ],
                  const SizedBox(height: 16),
                  Text('Recommended GGUF models',
                    style: theme.textTheme.titleMedium),
                  const SizedBox(height: 6),
                  ...HostAiModelCatalogEntry.available.map((entry) {
                    final installed = isVerifiedHostAiModelInstalled(_models, entry.filename);
                    final modelFilePresent = _models.any((model) =>
                        model['name']?.toString().trim().toLowerCase() == entry.filename.toLowerCase());
                    final unverifiedPresent = modelFilePresent && !installed;
                    final activeJob = _downloads.any((job) =>
                        job.fileName.toLowerCase() == entry.filename.toLowerCase() &&
                        !['completed', 'cancelled', 'failed'].contains(job.status.toLowerCase()));
                    return Card(
                      child: ListTile(
                        title: Text(entry.name),
                        subtitle: Text('${entry.size} · ${entry.recommendation}\n${entry.description}'),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: installed ? 'Verified file already exists on Host' : unverifiedPresent ? 'File exists on Host but is not a valid GGUF' : 'Download directly to Host',
                          onPressed: _busy || installed || unverifiedPresent || activeJob
                              ? null
                              : () => _run(() async {
                                  await widget.api.enqueueHostAiModelDownload(entry.url, entry.filename);
                                }),
                          icon: Icon(installed ? Icons.check_circle : unverifiedPresent ? Icons.error_outline : activeJob
                              ? Icons.downloading : Icons.download),
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 16),
                  Text('Models on Host · PocketLink/AI Models',
                    style: theme.textTheme.titleMedium),
                  if (_models.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('No GGUF models found on the Host.'))
                  else
                    ..._models.map((model) {
                      final name = model['name']?.toString() ?? 'Unknown model';
                      final valid = model['valid_gguf'] == true;
                      return Card(
                        child: ListTile(
                          leading: Icon(Icons.memory, color: valid ? colors.primary : colors.error),
                          title: Text(name),
                          subtitle: Text('${model['size_bytes'] ?? 0} bytes · ${valid ? 'GGUF verified' : 'Invalid GGUF'}'),
                          trailing: Wrap(spacing: 0, children: [
                            IconButton(
                              tooltip: 'Load on Host',
                              onPressed: _busy || !valid || _runtime['available'] != true
                                  ? null : () => _loadModel(name),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            IconButton(
                              tooltip: 'Export to Client',
                              onPressed: _busy || !valid ? null : () => _exportModel(name),
                              icon: const Icon(Icons.ios_share),
                            ),
                          ]),
                        ),
                      );
                    }),
                  if (_busy) const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                  if (_error != null) Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                  const SizedBox(height: 20),
                  Text('Model storage and inference run on the Host. The Client only transfers files and sends authenticated management commands.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
    );
  }
}
