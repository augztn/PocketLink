import 'package:material_ui/material_ui.dart';

import '../../core/settings/app_settings.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import 'widgets/settings_components.dart';

class VideoPlayerSettingsScreen extends StatefulWidget {
  const VideoPlayerSettingsScreen({this.initialSearchQuery, super.key});

  final String? initialSearchQuery;

  @override
  State<VideoPlayerSettingsScreen> createState() => _VideoPlayerSettingsScreenState();
}

class _VideoPlayerSettingsScreenState extends State<VideoPlayerSettingsScreen> {
  late final TextEditingController _searchController;
  final FocusNode _searchFocusNode = FocusNode();
  String _query = '';

  bool get _isSearchActive => _query.trim().isNotEmpty || _searchFocusNode.hasFocus;

  void _onSearchFocusChanged() {
    if (mounted) setState(() {});
  }

  void _clearSearch() {
    _searchController.clear();
    _searchFocusNode.unfocus();
    setState(() => _query = '');
  }

  @override
  void initState() {
    super.initState();
    _query = widget.initialSearchQuery ?? '';
    _searchController = TextEditingController(text: _query);
    _searchFocusNode.addListener(_onSearchFocusChanged);
  }

  @override
  void dispose() {
    _searchFocusNode.removeListener(_onSearchFocusChanged);
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(Widget child) {
    final tokens = _query.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((token) => token.isNotEmpty);
    if (tokens.isEmpty) return true;
    final text = <String>[];
    if (child is SettingsTile) text.add(child.title);
    if (child is SwitchListTile) {
      if (child.title is Text) text.add((child.title as Text).data ?? '');
      if (child.subtitle is Text) text.add((child.subtitle as Text).data ?? '');
    }
    if (child is ListTile && child.title is Text) text.add((child.title as Text).data ?? '');
    final corpus = 'video player ${text.join(' ')}'.toLowerCase().replaceAll('subtitle', 'subtitles');
    if (tokens.every((token) => const {'video', 'player'}.contains(token))) return true;
    return tokens.every(corpus.contains);
  }

  bool _hasAnySearchMatches() {
    final tokens = _query
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((token) => token.isNotEmpty);
    if (tokens.isEmpty) return true;
    const searchable = [
      'video player playback controls fullscreen subtitles scaling',
      'controls auto-hide timer timeout seconds',
      'double-tap seek video fast forward rewind',
      'default playback speed rate',
      'player gestures horizontal swipe brightness volume seek',
      'pinch to zoom video enlarge pan',
      'tap to play or pause video toggle',
      'open videos in fullscreen automatic start',
      'fullscreen orientation portrait landscape auto rotate',
      'video scaling fit contain cover crop stretch fill',
      'subtitle subtitles text size captions font',
      'subtitle background captions translucent',
    ];
    return searchable.any((entry) => tokens.every(entry.contains));
  }

  static const List<double> _timeouts = [
    2.0, 3.0, 3.5, 4.0, 5.0, 6.0, 8.0, 10.0, 12.0, 0.0,
  ];
  static const _seeks = [5, 10, 15, 30];
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0, 4.0];

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    return AnimatedBuilder(
      animation: settings,
      builder: (context, _) => PopScope<void>(
        canPop: !_isSearchActive,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop && _isSearchActive) _clearSearch();
        },
        child: Scaffold(
        appBar: PocketLinkAppBar(
          title: const Text('Video Player', style: TextStyle(fontSize: 20)),
        ),
        body: ListView(
          padding: settingsListPadding(context),
          children: [
            TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search in Video Player',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: _clearSearch,
                        icon: const Icon(Icons.close_rounded),
                      ),
                filled: true,
                fillColor: Theme.of(context).colorScheme.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(18),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (!_isSearchActive)
              Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Text(
                'Set default video controls, gestures, display scaling, fullscreen behavior and subtitle appearance.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            _group('Playback & controls', [
              _choice<double>(
                icon: Icons.timer_outlined,
                title: 'Controls auto-hide',
                value: settings.videoControlsTimeoutSeconds,
                options: _timeouts,
                label: (v) => v == 0
                    ? 'Never'
                    : '${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString()} seconds',
                onChanged: (v) => settings.setVideoPlayerOptions(
                  controlsTimeoutSeconds: v,
                ),
              ),
              _choice<int>(
                icon: Icons.fast_forward_rounded,
                title: 'Double-tap seek',
                value: settings.videoSeekSeconds,
                options: _seeks,
                label: (v) => '$v seconds',
                onChanged: (v) => settings.setVideoPlayerOptions(
                  seekSeconds: v,
                ),
              ),
              _choice<double>(
                icon: Icons.speed_rounded,
                title: 'Default playback speed',
                value: settings.videoDefaultSpeed,
                options: _speeds,
                label: (v) => '${v}×',
                onChanged: (v) => settings.setVideoPlayerOptions(
                  defaultSpeed: v,
                ),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.gesture_rounded),
                title: const Text('Player gestures'),
                subtitle: const Text(
                  'Double-tap and horizontal swipe seeking; swipe left for brightness and right for volume',
                ),
                value: settings.videoGesturesEnabled,
                onChanged: (v) => settings.setVideoPlayerOptions(
                  gesturesEnabled: v,
                ),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.zoom_in_rounded),
                title: const Text('Pinch to zoom'),
                subtitle: const Text(
                  'Pinch to enlarge the video and pan around the frame',
                ),
                value: settings.videoPinchZoomEnabled,
                onChanged: (v) => settings.setVideoPlayerOptions(
                  pinchZoomEnabled: v,
                ),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.touch_app_rounded),
                title: const Text('Tap to play or pause'),
                subtitle: const Text('Single tap on the video toggles playback'),
                value: settings.videoTapToTogglePlayback,
                onChanged: (v) => settings.setVideoPlayerOptions(
                  tapToTogglePlayback: v,
                ),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.fullscreen_rounded),
                title: const Text('Open videos in fullscreen'),
                subtitle: const Text(
                  'Automatically enter fullscreen when a video starts',
                ),
                value: settings.videoAutoFullscreen,
                onChanged: (v) => settings.setVideoPlayerOptions(
                  autoFullscreen: v,
                ),
              ),
              _choice<String>(
                icon: Icons.screen_rotation_rounded,
                title: 'Fullscreen orientation',
                value: settings.videoFullscreenOrientation,
                options: const ['landscape', 'portrait', 'auto'],
                label: (v) => switch (v) {
                  'portrait' => 'Portrait',
                  'auto' => 'Follow device',
                  _ => 'Landscape',
                },
                onChanged: (v) => settings.setVideoPlayerOptions(
                  fullscreenOrientation: v,
                ),
              ),
            ]),
            const SizedBox(height: 20),
            _group('Video appearance', [
              _choice<String>(
                icon: Icons.fit_screen_rounded,
                title: 'Video scaling',
                value: settings.videoFitMode,
                options: const ['contain', 'cover', 'fill'],
                label: (v) => switch (v) {
                  'cover' => 'Crop to fill',
                  'fill' => 'Stretch to fill',
                  _ => 'Fit (show full frame)',
                },
                onChanged: (v) => settings.setVideoPlayerOptions(fitMode: v),
              ),
            ]),
            const SizedBox(height: 20),
            _group('Subtitles', [
              ListTile(
                leading: const SettingsIcon(Icons.text_fields_rounded),
                title: const Text('Subtitle text size'),
                subtitle: Slider(
                  min: 14,
                  max: 32,
                  divisions: 9,
                  value: settings.videoSubtitleFontSize,
                  label: '${settings.videoSubtitleFontSize.round()} px',
                  onChanged: (v) => settings.setVideoPlayerOptions(
                    subtitleFontSize: v,
                  ),
                ),
                trailing: Text('${settings.videoSubtitleFontSize.round()}'),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.subtitles_rounded),
                title: const Text('Subtitle background'),
                subtitle: const Text(
                  'Translucent background behind subtitles',
                ),
                value: settings.videoSubtitleBackground,
                onChanged: (v) => settings.setVideoPlayerOptions(
                  subtitleBackground: v,
                ),
              ),
            ]),
            if (_query.isNotEmpty && !_hasAnySearchMatches())
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text('No matching settings found.'),
              ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: settings.resetVideoPlayerOptions,
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Reset to defaults'),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _group(String title, List<Widget> children) {
    final visible = children.where(_matches).toList(growable: false);
    if (visible.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSectionHeader(title),
        SettingsGroupCard(children: visible, searchQuery: _query),
      ],
    );
  }

  Widget _choice<T>({
    required IconData icon,
    required String title,
    required T value,
    required List<T> options,
    required String Function(T) label,
    required ValueChanged<T> onChanged,
  }) =>
      SettingsTile(
        leading: Icon(icon),
        title: title,
        trailing: DropdownButton<T>(
          value: value,
          underline: const SizedBox.shrink(),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          items: options
              .map((option) => DropdownMenuItem<T>(
                    value: option,
                    child: Text(label(option)),
                  ))
              .toList(growable: false),
          onChanged: (next) {
            if (next != null) onChanged(next);
          },
        ),
      );
}
