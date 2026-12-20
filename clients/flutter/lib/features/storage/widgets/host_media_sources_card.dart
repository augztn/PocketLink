import 'package:material_ui/material_ui.dart';

class HostMediaSourcesCard extends StatefulWidget {
  const HostMediaSourcesCard({
    required this.sources,
    required this.busy,
    required this.available,
    required this.error,
    required this.onSourceEnabledChanged,
    required this.onExcludedPathChanged,
    super.key,
  });

  final List<Map<String, dynamic>> sources;
  final bool busy;
  final bool available;
  final String? error;
  final Future<bool> Function(String volume, bool enabled) onSourceEnabledChanged;
  final Future<bool> Function(String volume, String path, bool excluded)
      onExcludedPathChanged;

  @override
  State<HostMediaSourcesCard> createState() => _HostMediaSourcesCardState();
}

class _HostMediaSourcesCardState extends State<HostMediaSourcesCard> {
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, ScrollController> _scrollControllers = {};

  TextEditingController _controllerFor(String volume) =>
      _controllers.putIfAbsent(volume, TextEditingController.new);

  ScrollController _scrollControllerFor(String volume) =>
      _scrollControllers.putIfAbsent(
        volume,
        () => ScrollController(keepScrollOffset: false),
      );

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String _sourceName(String volume) => switch (volume) {
        'internal' => 'Internal shared storage',
        'usb1' => 'External storage · USB 1',
        'usb2' => 'External storage · USB 2',
        _ => volume,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.folder_open_outlined, color: colors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Library sources',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                if (widget.busy)
                  const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              'Choose which Host storage locations are indexed and exclude folders from the catalog.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
            if (!widget.available) ...[
              const SizedBox(height: 10),
              Text(
                'Start the Host server to manage media sources.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
            if (widget.error != null) ...[
              const SizedBox(height: 10),
              Text(
                widget.error!,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ],
            if (widget.sources.isEmpty && widget.available) ...[
              const SizedBox(height: 12),
              Text(
                'No registered storage sources were reported by the Host.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
            ...widget.sources.map((source) {
              final volume = source['volume']?.toString() ?? '';
              if (volume.isEmpty) return const SizedBox.shrink();
              final enabled = source['enabled'] != false;
              final available = source['available'] == true;
              final excluded = (source['excluded_paths'] as List<dynamic>? ??
                      const [])
                  .map((path) => path.toString())
                  .where((path) => path.isNotEmpty)
                  .toList(growable: false);
              final state = source['state']?.toString() ?? 'unknown';
              final sourceError = source['error']?.toString().trim() ?? '';
              final lastScanned = source['last_scanned_at'];
              final lastScannedLabel = lastScanned is num && lastScanned > 0
                  ? DateTime.fromMillisecondsSinceEpoch(lastScanned.toInt())
                      .toLocal()
                      .toString()
                      .substring(0, 16)
                  : null;
              final healthLabel = switch (state) {
                'scanning' => 'Scanning',
                'complete' || 'ready' => 'Indexed successfully',
                'partial' => 'Partially indexed',
                'stale' => 'Catalog is stale',
                'failed' => 'Indexing failed',
                'unavailable' => 'Storage disconnected',
                'disabled' => 'Indexing disabled',
                _ => state.replaceAll('_', ' '),
              };
              final controller = _controllerFor(volume);
              return Column(
                children: [
                  const Divider(height: 18),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _sourceName(volume),
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      !available
                          ? 'Unavailable · indexed results are retained'
                          : state == 'scanning'
                              ? 'Scanning'
                              : enabled
                                  ? 'Available · indexing enabled'
                                  : 'Indexing disabled · catalog retained',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: colors.onSurfaceVariant),
                    ),
                    value: enabled,
                    onChanged: widget.busy || !widget.available || !available
                        ? null
                        : (value) async {
                            await widget.onSourceEnabledChanged(volume, value);
                          },
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              state == 'failed' || state == 'unavailable' || state == 'stale'
                                  ? Icons.warning_amber_rounded
                                  : state == 'complete' || state == 'ready'
                                      ? Icons.check_circle_outline_rounded
                                      : Icons.info_outline_rounded,
                              size: 15,
                              color: state == 'failed' || state == 'unavailable' || state == 'stale'
                                  ? colors.error
                                  : colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                healthLabel,
                                style: theme.textTheme.labelSmall
                                    ?.copyWith(color: colors.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ),
                        if (lastScannedLabel != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Last indexed: $lastScannedLabel',
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                        if (sourceError.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Text(
                            sourceError,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: colors.error),
                          ),
                        ],
                        if (!available || state == 'stale' || state == 'failed') ...[
                          const SizedBox(height: 5),
                          Text(
                            !available
                                ? 'Reconnect this storage location. Existing catalog entries are kept and can be refreshed after reconnection.'
                                : 'Restore access to this source, then run a Media Library scan to refresh its catalog.',
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                  ),
                  ExpansionTile(
                    key: PageStorageKey<String>('host-media-excluded-folders-$volume'),
                    backgroundColor: colors.surfaceContainerLow,
                    collapsedBackgroundColor: colors.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: colors.outlineVariant.withValues(alpha: 0.25),
                      ),
                    ),
                    collapsedShape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: colors.outlineVariant.withValues(alpha: 0.25),
                      ),
                    ),
                    tilePadding: const EdgeInsets.symmetric(horizontal: 8),
                    childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                    title: const Text('Excluded folders'),
                    subtitle: Text(
                      excluded.isEmpty
                          ? 'No folders excluded'
                          : '${excluded.length} excluded',
                    ),
                    children: [
                      if (excluded.isNotEmpty)
                        ...excluded.map(
                          (path) => ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.folder_off_outlined,
                              color: colors.onSurfaceVariant,
                              size: 19,
                            ),
                            title: Text(path, maxLines: 2, overflow: TextOverflow.ellipsis),
                            trailing: IconButton(
                              tooltip: 'Include folder again',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: widget.busy || !widget.available
                                  ? null
                                  : () async {
                                      await widget.onExcludedPathChanged(
                                        volume,
                                        path,
                                        false,
                                      );
                                    },
                            ),
                          ),
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: controller,
                              scrollController: _scrollControllerFor(volume),
                              enabled: widget.available && !widget.busy && available,
                              decoration: const InputDecoration(
                                labelText: 'Folder path',
                                hintText: 'Music/Private',
                                isDense: true,
                              ),
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) async {
                                final path = controller.text.trim();
                                if (path.isEmpty) return;
                                final saved = await widget.onExcludedPathChanged(
                                  volume,
                                  path,
                                  true,
                                );
                                if (saved) controller.clear();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            tooltip: 'Exclude folder',
                            onPressed: widget.busy || !widget.available || !available
                                ? null
                                : () async {
                                    final path = controller.text.trim();
                                    if (path.isEmpty) return;
                                    final saved = await widget.onExcludedPathChanged(
                                      volume,
                                      path,
                                      true,
                                    );
                                    if (saved) controller.clear();
                                  },
                            icon: const Icon(Icons.add_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Use a folder path relative to this storage source. Exclusions affect the index only, never the original files.',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }
}
