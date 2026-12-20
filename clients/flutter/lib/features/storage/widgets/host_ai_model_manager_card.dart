import 'package:material_ui/material_ui.dart';

class HostAiModelCatalogEntry {
  const HostAiModelCatalogEntry({
    required this.name,
    required this.filename,
    required this.url,
    required this.size,
    required this.description,
    required this.recommendation,
    required this.category,
    required this.ramGuidance,
  });

  final String name;
  final String filename;
  final String url;
  final String size;
  final String description;
  final String recommendation;
  final String category;
  final String ramGuidance;

  static const available = <HostAiModelCatalogEntry>[
    HostAiModelCatalogEntry(
      name: 'SmolLM2 360M Instruct',
      filename: 'SmolLM2-360M-Instruct-Q4_K_M.gguf',
      url: 'https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/ddde4293f6050e8b81cca2ea2438c2fe444a0d5b/SmolLM2-360M-Instruct-Q4_K_M.gguf',
      size: '271 MB',
      description: 'Compact standard instruction model for basic offline tasks.',
      recommendation: 'ULTRA LIGHTWEIGHT',
      category: 'STANDARD',
      ramGuidance: '2 GB+ device RAM · runtime check required',
    ),
    HostAiModelCatalogEntry(
      name: 'Qwen2.5 0.5B Instruct',
      filename: 'Qwen2.5-0.5B-Instruct-Q4_K_M.gguf',
      url: 'https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf',
      size: '398 MB',
      description: 'Small general-purpose model with multilingual support.',
      recommendation: 'LIGHTWEIGHT',
      category: 'STANDARD',
      ramGuidance: '2 GB+ device RAM · runtime check required',
    ),
    HostAiModelCatalogEntry(
      name: 'SmolLM2 1.7B Uncensored',
      filename: 'SmolLM2-1.7B-Instruct-Uncensored.Q4_K_M.gguf',
      url: 'https://huggingface.co/mradermacher/SmolLM2-1.7B-Instruct-Uncensored-GGUF/resolve/main/SmolLM2-1.7B-Instruct-Uncensored.Q4_K_M.gguf',
      size: '1.11 GB',
      description: 'Compact uncensored fine-tune for general offline chat.',
      recommendation: 'LIGHTWEIGHT',
      category: 'UNCENSORED',
      ramGuidance: '4 GB+ recommended · runtime check required',
    ),
    HostAiModelCatalogEntry(
      name: 'Qwen2.5 1.5B Instruct',
      filename: 'Qwen2.5-1.5B-Instruct-Q4_K_M.gguf',
      url: 'https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-1.5B-Instruct-Q4_K_M.gguf',
      size: '986 MB',
      description: 'Balanced standard model with stronger multilingual chat.',
      recommendation: 'LIGHTWEIGHT · MULTILINGUAL',
      category: 'STANDARD',
      ramGuidance: '4 GB+ recommended · runtime check required',
    ),
    HostAiModelCatalogEntry(
      name: 'Gemma 2 2B Abliterated',
      filename: 'gemma-2-2b-it-abliterated-Q4_K_M.gguf',
      url: 'https://huggingface.co/bartowski/gemma-2-2b-it-abliterated-GGUF/resolve/main/gemma-2-2b-it-abliterated-Q4_K_M.gguf',
      size: '1.71 GB',
      description: 'Abliterated 2B model from the Uncensored AI Android list.',
      recommendation: 'UNCENSORED',
      category: 'UNCENSORED',
      ramGuidance: '4 GB+ recommended · runtime check required',
    ),
    HostAiModelCatalogEntry(
      name: 'Phi-3.5 Mini 3.8B',
      filename: 'Phi-3.5-mini-instruct-Q4_K_M.gguf',
      url: 'https://huggingface.co/bartowski/Phi-3.5-mini-instruct-GGUF/resolve/main/Phi-3.5-mini-instruct-Q4_K_M.gguf',
      size: '2.2 GB',
      description: 'Standard model focused on reasoning, analysis and coding.',
      recommendation: 'LIGHTWEIGHT · REASONING',
      category: 'STANDARD',
      ramGuidance: 'Minimum 4 GB device RAM · runtime check required',
    ),
  ];
}

bool isVerifiedHostAiModelInstalled(
  Iterable<Map<String, dynamic>> models,
  String filename,
) => models.any((model) =>
    model['valid_gguf'] == true &&
    model['name']?.toString().trim().toLowerCase() == filename.trim().toLowerCase(),
  );

String formatHostAiModelSize(dynamic value) {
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

Map<String, List<Map<String, dynamic>>> groupHostAiModelFiles(
  Iterable<Map<String, dynamic>> models,
) {
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final model in models) {
    final filename = model['name']?.toString().trim() ?? '';
    if (filename.isEmpty) continue;
    final stem = filename.replaceFirst(RegExp(r'\.gguf$', caseSensitive: false), '');
    final family = stem.replaceFirst(RegExp(r' \(\d+\)$'), '');
    groups.putIfAbsent(family, () => <Map<String, dynamic>>[]).add(model);
  }
  return groups;
}

class HostAiModelManagerCard extends StatelessWidget {
  const HostAiModelManagerCard({
    required this.models,
    required this.downloadJobs,
    required this.runtime,
    required this.busy,
    required this.error,
    required this.onRefresh,
    required this.onImport,
    required this.onDownload,
    required this.onDownloadCatalog,
    required this.onExport,
    required this.onLoad,
    required this.onUnload,
    required this.contextSize,
    required this.threads,
    required this.maxThreads,
    required this.onContextSizeChanged,
    required this.onThreadsChanged,
    super.key,
  });

  final List<Map<String, dynamic>> models;
  final List<Map<String, dynamic>> downloadJobs;
  final Map<String, dynamic> runtime;
  final bool busy;
  final String? error;
  final VoidCallback onRefresh;
  final VoidCallback onImport;
  final VoidCallback onDownload;
  final ValueChanged<HostAiModelCatalogEntry> onDownloadCatalog;
  final ValueChanged<String> onExport;
  final ValueChanged<String> onLoad;
  final VoidCallback onUnload;
  final int contextSize;
  final int threads;
  final int maxThreads;
  final ValueChanged<int> onContextSizeChanged;
  final ValueChanged<int> onThreadsChanged;

  String _formatBytes(dynamic value) {
    final bytes = value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final runtimeAvailable = runtime['available'] == true;
    final runtimeLoaded = runtime['loaded'] == true;
    final loadedModel = runtime['model']?.toString();
    const contextOptions = [512, 1024, 2048, 4096];
    final safeContextSize = contextOptions.contains(contextSize) ? contextSize : 1024;
    final safeMaxThreads = maxThreads.clamp(1, 8).toInt();
    final safeThreads = threads.clamp(1, safeMaxThreads).toInt();
    final uniqueModels = <String, Map<String, dynamic>>{};
    for (final model in models) {
      final name = model['name']?.toString().trim() ?? '';
      if (name.isNotEmpty) {
        uniqueModels.putIfAbsent(name.toLowerCase(), () => model);
      }
    }
    final visibleModels = uniqueModels.values.toList(growable: false);
    final memoryEstimate = runtime['memory_estimate'] is Map
        ? Map<String, dynamic>.from(runtime['memory_estimate'] as Map)
        : const <String, dynamic>{};
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.psychology_alt_outlined, color: colors.onPrimaryContainer),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Local AI models', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(
                      'GGUF files shared by the Host and other compatible apps.',
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.35),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh models',
                onPressed: busy ? null : onRefresh,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(
                    runtimeLoaded ? Icons.check_circle_rounded : Icons.memory_rounded,
                    size: 18,
                    color: runtimeLoaded ? colors.primary : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(
                    runtimeLoaded ? 'Runtime loaded · $loadedModel' :
                      runtimeAvailable ? 'llama.cpp ready · no model loaded' : 'llama.cpp unavailable in this build',
                    style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
                  )),
                  if (runtimeLoaded)
                    TextButton(
                      onPressed: busy ? null : onUnload,
                      child: const Text('Unload'),
                    ),
                ]),
                if (memoryEstimate.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    'Estimated working set: ${_formatBytes(memoryEstimate['estimated_working_set_bytes'])} · KV cache: ${_formatBytes(memoryEstimate['kv_cache_bytes'])}',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                  Text(
                    'Available now: ${_formatBytes(memoryEstimate['available_memory_bytes'])} · 75% memory budget',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ],
                if (runtime['low_memory'] == true)
                  Text('Android reports low available memory. Loading may fail until memory is freed.',
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
              ],
            ),
          ),
          const SizedBox(height: 10),
          ExpansionTile(
            key: const PageStorageKey<String>('host-ai-runtime-settings'),
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 8),
            leading: Icon(Icons.tune_rounded, color: colors.primary),
            title: const Text('Runtime settings'),
            subtitle: Text(
              'Context: $safeContextSize tokens · CPU threads: $safeThreads',
            ),
            children: [
              Row(children: [
                const Expanded(child: Text('Context length')),
                DropdownButton<int>(
                  value: safeContextSize,
                  items: contextOptions
                      .map(
                        (value) => DropdownMenuItem<int>(
                          value: value,
                          child: Text('$value tokens'),
                        ),
                      )
                      .toList(),
                  onChanged: busy
                      ? null
                      : (value) {
                          if (value != null) onContextSizeChanged(value);
                        },
                ),
              ]),
              Row(children: [
                const Expanded(child: Text('CPU threads')),
                DropdownButton<int>(
                  value: safeThreads,
                  items: List<int>.generate(safeMaxThreads, (index) => index + 1)
                      .map(
                        (value) => DropdownMenuItem<int>(
                          value: value,
                          child: Text('$value'),
                        ),
                      )
                      .toList(),
                  onChanged: busy
                      ? null
                      : (value) {
                          if (value != null) onThreadsChanged(value);
                        },
                ),
              ]),
              Text(
                'These values are used the next time a model is loaded. Higher context lengths and thread counts can increase memory and CPU usage.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Text(
              'Internal storage / PocketLink / AI Models',
              style: TextStyle(fontSize: 12, fontFamily: 'monospace'),
            ),
          ),
          const SizedBox(height: 12),
          if (visibleModels.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                'No GGUF models found. Import a model file to make it available in this shared folder.',
                style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
              ),
            )
          else
            ...visibleModels.map((model) {
              final name = model['name']?.toString() ?? 'Unknown model';
              final valid = model['valid_gguf'] == true;
              return Padding(
                key: ValueKey<String>('host-ai-model-${name.toLowerCase()}'),
                padding: const EdgeInsets.only(bottom: 8),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.memory_rounded, color: valid ? colors.primary : colors.error),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 3),
                            Text(
                              '${_formatBytes(model['size_bytes'])} · ${valid ? 'GGUF verified' : 'Invalid GGUF header'}',
                              style: theme.textTheme.bodySmall?.copyWith(color: valid ? colors.onSurfaceVariant : colors.error),
                            ),
                          ],
                        ),
                      ),
                      if (runtimeAvailable && !runtimeLoaded)
                        IconButton(
                          tooltip: 'Load model into Host runtime',
                          onPressed: busy || !valid ? null : () => onLoad(name),
                          icon: const Icon(Icons.play_circle_outline_rounded),
                        ),
                      IconButton(
                        tooltip: 'Export model',
                        onPressed: busy || !valid ? null : () => onExport(name),
                        icon: const Icon(Icons.ios_share_rounded),
                      ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 16),
          Text(
            'Available Models',
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            'Curated small GGUF models. Downloads are saved directly to PocketLink/AI Models on this Host.',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.35),
          ),
          const SizedBox(height: 10),
          ...HostAiModelCatalogEntry.available.map((entry) {
            final installed = isVerifiedHostAiModelInstalled(models, entry.filename);
            final matchingDownloads = downloadJobs.where((job) =>
              job['file_name']?.toString().toLowerCase() == entry.filename.toLowerCase() &&
              !['completed', 'cancelled'].contains(job['status']?.toString().toLowerCase()),
            ).toList(growable: false);
            final download = matchingDownloads.isEmpty ? null : matchingDownloads.first;
            final downloadStatus = download?['status']?.toString().toLowerCase();
            final downloaded = (download?['downloaded_bytes'] as num?)?.toDouble() ?? 0;
            final total = (download?['total_bytes'] as num?)?.toDouble();
            final progress = total != null && total > 0 ? (downloaded / total).clamp(0.0, 1.0).toDouble() : null;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surface,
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
                            entry.name,
                            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(
                          entry.size,
                          style: theme.textTheme.labelMedium?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      entry.description,
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          entry.category,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: entry.category == 'UNCENSORED'
                                ? colors.tertiary
                                : colors.primary,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          entry.recommendation,
                          style: theme.textTheme.labelSmall?.copyWith(color: colors.primary),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      entry.ramGuidance,
                      style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    if (download != null) ...[
                      const SizedBox(height: 10),
                      Row(children: [
                        Icon(downloadStatus == 'failed' ? Icons.error_outline : Icons.downloading_rounded,
                          size: 16, color: downloadStatus == 'failed' ? colors.error : colors.primary),
                        const SizedBox(width: 7),
                        Expanded(child: Text(
                          downloadStatus == 'downloading' ? 'Downloading model' : 'Download ${downloadStatus ?? 'queued'}',
                          style: theme.textTheme.labelMedium?.copyWith(color: colors.onSurfaceVariant),
                        )),
                        if (progress != null) Text('${(progress * 100).round()}%',
                          style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                      ]),
                      const SizedBox(height: 7),
                      LinearProgressIndicator(value: progress, minHeight: 5),
                      if (total != null && total > 0) ...[
                        const SizedBox(height: 4),
                        Text('${(downloaded / (1024 * 1024)).toStringAsFixed(1)} / ${(total / (1024 * 1024)).toStringAsFixed(1)} MB',
                          style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
                      ],
                    ],
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        key: ValueKey<String>('download-ai-model-${entry.filename}'),
                        onPressed: busy || installed || (download != null && downloadStatus != 'failed') ? null : () => onDownloadCatalog(entry),
                        icon: Icon(installed ? Icons.check_circle_outline : downloadStatus == 'failed' ? Icons.refresh_rounded : download != null ? Icons.downloading_rounded : Icons.download_rounded),
                        label: Text(installed ? 'Available on Host' : downloadStatus == 'failed' ? 'Retry download' : download != null ? 'Download in progress' : 'Download model'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
          if (error != null) ...[
            const SizedBox(height: 6),
            Text(error!, style: theme.textTheme.bodySmall?.copyWith(color: colors.error)),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : onDownload,
                  icon: const Icon(Icons.cloud_download_outlined),
                  label: const Text('Download URL'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : onImport,
                  icon: busy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.file_download_outlined),
                  label: Text(busy ? 'Working…' : 'Import GGUF'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            'Tap Download model to queue it on the Host. Track progress in Downloads → Server; when it completes, refresh this list and load the model. Only validated GGUF files can be loaded. Imports never overwrite existing models, and exports save separate copies.',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.35),
          ),
          ],
        ),
      ),
    ),
    );
  }
}
