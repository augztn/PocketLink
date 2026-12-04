// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Queries the Host's shared SQLite media catalog; no client-side catalog is created.
class HostMediaMetadataCard extends StatefulWidget {
  const HostMediaMetadataCard({super.key});
  @override
  State<HostMediaMetadataCard> createState() => _HostMediaMetadataCardState();
}

class _HostMediaMetadataCardState extends State<HostMediaMetadataCard> {
  static const _channel = MethodChannel('pocketlink/saf');
  final _search = TextEditingController();
  String _category = 'music';
  List<Map<String, dynamic>> _items = const [];
  int _total = 0, _offset = 0;
  bool _loading = false;
  String? _error;
  int _requestGeneration = 0;

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() { _search.dispose(); super.dispose(); }

  Future<void> _load({bool append = false}) async {
    final generation = ++_requestGeneration;
    final category = _category;
    final query = _search.text.trim();
    final offset = append ? _offset : 0;
    setState(() { _loading = true; _error = null; });
    try {
      final raw = await _channel.invokeMethod<String>('mediaIndexMedia', {
        'category': category, 'query': query,
        'limit': 50, 'offset': offset,
      });
      final payload = jsonDecode(raw ?? '{}') as Map;
      final page = (payload['items'] as List<dynamic>? ?? const [])
          .whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _items = append ? [..._items, ...page] : page;
        _offset = (payload['offset'] as num? ?? 0).toInt() + page.length;
        _total = (payload['total_count'] as num? ?? 0).toInt();
      });
    } on PlatformException catch (error) {
      if (mounted && generation == _requestGeneration) {
        setState(() => _error = error.message ?? 'Could not load indexed metadata.');
      }
    } on FormatException {
      if (mounted && generation == _requestGeneration) {
        setState(() => _error = 'The Host returned invalid metadata.');
      }
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  String _metadataLine(Map<String, dynamic> item) {
    final parts = <String>[];
    if (_category == 'music') {
      for (final key in ['artist', 'album']) {
        final value = item[key]?.toString();
        if (value != null && value.isNotEmpty) parts.add(value);
      }
    } else {
      final w = item['width'], h = item['height'];
      if (w is num && h is num) parts.add('$w × $h');
      final rotation = item['rotation_degrees'];
      if (rotation is num && rotation != 0) parts.add('Rotation $rotation°');
    }
    final duration = item['duration_ms'];
    if (duration is num) parts.add('${(duration / 1000).round()} sec');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.photo_library_outlined), const SizedBox(width: 9),
          Expanded(child: Text('Metadata Catalog', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800))),
          Text('$_total', style: theme.textTheme.labelLarge?.copyWith(color: colors.primary)),
          IconButton(
            tooltip: 'Refresh catalog',
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ]),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          value: _category, decoration: const InputDecoration(labelText: 'Media category'),
          items: const [
            DropdownMenuItem(value: 'music', child: Text('Music')),
            DropdownMenuItem(value: 'video', child: Text('Video')),
            DropdownMenuItem(value: 'photo', child: Text('Photos')),
          ],
          onChanged: _loading ? null : (value) {
            if (value == null) return;
            setState(() { _category = value; _offset = 0; _items = const []; _total = 0; });
            _load();
          },
        ),
        const SizedBox(height: 9),
        TextField(
          controller: _search, textInputAction: TextInputAction.search,
          onSubmitted: (_) {
            setState(() { _offset = 0; _items = const []; _total = 0; });
            _load();
          },
          decoration: InputDecoration(
            hintText: 'Search names and embedded tags',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: IconButton(onPressed: () {
              setState(() { _offset = 0; _items = const []; _total = 0; });
              _load();
            },
              icon: const Icon(Icons.arrow_forward_rounded)),
          ),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: colors.error))),
        if (_loading && _items.isEmpty) const Padding(
          padding: EdgeInsets.all(18), child: Center(child: CircularProgressIndicator())),
        if (!_loading && _items.isEmpty && _error == null) Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Text('No indexed items in this category.',
            style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant))),
        for (final item in _items) ListTile(
          contentPadding: EdgeInsets.zero, dense: true,
          leading: Icon(_category == 'music' ? Icons.music_note_rounded :
            _category == 'video' ? Icons.movie_outlined : Icons.image_outlined),
          title: Text(
            item['title']?.toString().trim().isNotEmpty == true
              ? item['title'].toString() : item['name']?.toString() ?? 'Unnamed file',
            maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [_metadataLine(item), item['path']?.toString() ?? '']
              .where((value) => value.isNotEmpty).join('\n'),
            maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
        if (_items.length < _total) Align(alignment: Alignment.center,
          child: TextButton.icon(
            onPressed: _loading ? null : () => _load(append: true),
            icon: const Icon(Icons.expand_more_rounded),
            label: Text(_loading ? 'Loading…' : 'Load more'))),
      ],
    )));
  }
}
