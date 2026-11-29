import 'package:material_ui/material_ui.dart';

import '../../core/settings/app_settings.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import 'music_shortcut_customization_screen.dart';
import 'widgets/settings_components.dart';
import 'mochy_customisation_previews.dart';

class NowPlayingSettingsScreen extends StatefulWidget {
  const NowPlayingSettingsScreen({this.initialSearchQuery, this.onOpenTabletCategory, super.key});

  final String? initialSearchQuery;
  final ValueChanged<String>? onOpenTabletCategory;

  @override
  State<NowPlayingSettingsScreen> createState() => _NowPlayingSettingsScreenState();
}

class _NowPlayingSettingsScreenState extends State<NowPlayingSettingsScreen> {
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
    if (_query.trim().isEmpty) return true;
    final tokens = _query.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((token) => token.isNotEmpty);
    if (tokens.isEmpty) return true;
    final searchable = <String>[];
    if (child is SettingsNestedGroup) searchable.add(settingsSearchableText(child));
    if (child is SettingsTile) {
      searchable.add(child.title);
      if (child.subtitle != null) searchable.add(child.subtitle!);
    }
    if (child is ListTile) {
      if (child.title is Text) searchable.add((child.title as Text).data ?? '');
      if (child.subtitle is Text) searchable.add((child.subtitle as Text).data ?? '');
    } else if (child is SwitchListTile) {
      if (child.title is Text) searchable.add((child.title as Text).data ?? '');
      if (child.subtitle is Text) searchable.add((child.subtitle as Text).data ?? '');
    } else if (child is _SwipeActionTile) {
      searchable.add(child.title);
    }
    final corpus = searchable.join(' ').toLowerCase();
    return tokens.every(corpus.contains);
  }

  List<Widget> _filtered(List<Widget> children) =>
      children.where(_matches).toList(growable: false);

  Widget _group(String title, List<Widget> children) {
    final visible = _filtered(children);
    if (visible.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionHeader(title),
        SettingsGroupCard(searchQuery: _query, children: visible),
      ],
    );
  }

  bool _hasAnySearchMatches() {
    final tokens = _query
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((token) => token.isNotEmpty);
    if (tokens.isEmpty) return true;
    const searchable = [
      'tap open current now playing screen',
      'swipe to change tracks swipe left swipe right next previous no action',
      'hold for shortcuts long press music button quick destinations',
      'customize shortcut destinations reorder choose what appears',
      'player style now playing poster pocketlink lyrics artwork',
      'mini-player show compact player above navigation dock while music is playing',
      'now playing screen gestures swipe down close swipe left right change tracks',
      'show stats for nerds audio codec bitrate sample rate player menu',
    ];
    return searchable.any((entry) => tokens.every(entry.contains));
  }

  static const _swipeActions = <String, String>{
    'next': 'Next track',
    'previous': 'Previous track',
    'none': 'No action',
  };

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
        appBar: PocketLinkAppBar(title: const Text('Music & Player', style: TextStyle(fontSize: 20))),
        body: ListView(
          padding: settingsListPadding(context),
          children: [
            TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search in Music & Player',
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
                'Configure the Music button and mini-player behavior.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            _group('Music dock button', [
              const ListTile(
                leading: SettingsIcon(Icons.touch_app_rounded),
                title: Text('Tap'),
                subtitle: Text('Open the current Now Playing screen'),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.swipe_rounded),
                title: const Text('Swipe to change tracks'),
                subtitle: const Text('Swipe left or right on the Music button'),
                value: settings.musicButtonSwipeEnabled,
                onChanged: (value) => settings.setMusicButtonOptions(
                  swipeEnabled: value,
                ),
              ),
              if (settings.musicButtonSwipeEnabled || _query.isNotEmpty) ...[
                _SwipeActionTile(
                  title: 'Swipe left',
                  value: settings.musicButtonSwipeLeftAction,
                  onChanged: (value) => settings.setMusicButtonOptions(
                    swipeLeftAction: value,
                  ),
                ),
                _SwipeActionTile(
                  title: 'Swipe right',
                  value: settings.musicButtonSwipeRightAction,
                  onChanged: (value) => settings.setMusicButtonOptions(
                    swipeRightAction: value,
                  ),
                ),
                MochyGesturePreview(
                  leftAction: settings.musicButtonSwipeLeftAction,
                  rightAction: settings.musicButtonSwipeRightAction,
                  enabled: settings.musicButtonSwipeEnabled,
                ),
              ],
              SwitchListTile(
                secondary: const SettingsIcon(Icons.touch_app_outlined),
                title: const Text('Hold for shortcuts'),
                subtitle: const Text('Long-press the Music button to show quick destinations'),
                value: settings.musicButtonLongPressEnabled,
                onChanged: (value) => settings.setMusicButtonOptions(
                  longPressEnabled: value,
                ),
              ),
              SettingsTile(
                leading: const SettingsIcon(Icons.grid_view_rounded),
                title: 'Customize shortcut destinations',
                subtitle: '${settings.musicButtonShortcuts.length} destinations · reorder and choose what appears',
                trailing: const Icon(Icons.chevron_right_rounded),
                enabled: settings.musicButtonLongPressEnabled,
                onTap: widget.onOpenTabletCategory == null
                    ? () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const MusicShortcutCustomizationScreen(),
                          ),
                        )
                    : () => widget.onOpenTabletCategory!('music-shortcuts'),
              ),
            ]),
            const SizedBox(height: 20),
            _group('Now Playing style', [
              SettingsTile(
                leading: const SettingsIcon(Icons.art_track_rounded),
                title: 'Player style',
                subtitle: switch (settings.nowPlayingPlayerStyle) {
                  'poster' => 'Poster · circular artwork and expressive track layout',
                  'lyrics' => 'Lyrics · open the existing synced-lyrics view by default',
                  _ => 'PocketLink · original player design',
                },
                trailing: _RoundedChoiceButton(
                  title: 'Player style',
                  value: settings.nowPlayingPlayerStyle,
                  options: const {
                    'pocketlink': 'PocketLink',
                    'poster': 'Poster',
                    'lyrics': 'Lyrics',
                  },
                  onChanged: settings.setNowPlayingPlayerStyle,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: MochyPlayerStyleCarousel(
                  selected: settings.nowPlayingPlayerStyle,
                  onSelected: settings.setNowPlayingPlayerStyle,
                ),
              ),
            ]),
            const SizedBox(height: 20),
            _group('Mini-player and playback', [
              SwitchListTile(
                secondary: const SettingsIcon(Icons.picture_in_picture_alt_rounded),
                title: const Text('Mini-player'),
                subtitle: const Text('Show the compact player above the navigation dock while music is playing'),
                value: settings.showMiniPlayer,
                onChanged: (value) => settings.setNowPlayingOptions(
                  miniPlayer: value,
                ),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.swipe_rounded),
                title: const Text('Now Playing screen gestures'),
                subtitle: const Text('Swipe down to close; swipe left or right to change tracks'),
                value: settings.enableNowPlayingGestures,
                onChanged: (value) => settings.setNowPlayingOptions(
                  gestures: value,
                ),
              ),
              SwitchListTile(
                secondary: const SettingsIcon(Icons.query_stats_rounded),
                title: const Text('Show stats for nerds'),
                subtitle: const Text('Show audio codec, bitrate and sample rate in the player menu'),
                value: settings.showStatsForNerds,
                onChanged: (value) => settings.setNowPlayingOptions(
                  statsForNerds: value,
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
                onPressed: () async {
                  await settings.resetMusicButtonOptions();
                  await settings.resetNowPlayingOptions();
                  await settings.resetMusicButtonShortcuts();
                },
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Reset music button settings'),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _SwipeActionTile extends SettingsTile {
  _SwipeActionTile({
    required String title,
    required this.value,
    required ValueChanged<String> onChanged,
  }) : super(
          title: title,
          leading: SettingsIcon(
            title == 'Swipe left' ? Icons.swipe_left_rounded : Icons.swipe_right_rounded,
          ),
          trailing: _RoundedChoiceButton(
            title: title,
            value: _NowPlayingSettingsScreenState._swipeActions.containsKey(value)
                ? value
                : 'none',
            options: _NowPlayingSettingsScreenState._swipeActions,
            onChanged: onChanged,
          ),
        );

  final String value;
}

class _RoundedChoiceButton extends StatelessWidget {
  const _RoundedChoiceButton({
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String title;
  final String value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final selected = options[value] ?? options.values.first;
    return Material(
      color: const Color(0xFF29292F),
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => showModalBottomSheet<void>(
          context: context,
          backgroundColor: Colors.transparent,
          builder: (sheetContext) => SafeArea(
            top: false,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
              decoration: const BoxDecoration(
                color: Color(0xFF1E1E22),
                borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
                border: Border(top: BorderSide(color: Color(0xFF39393F))),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white30,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(title, style: Theme.of(sheetContext).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 9,
                    runSpacing: 9,
                    children: [
                      for (final entry in options.entries)
                        ChoiceChip(
                          label: Text(entry.value),
                          selected: entry.key == value,
                          showCheckmark: false,
                          onSelected: (_) {
                            onChanged(entry.key);
                            Navigator.of(sheetContext).pop();
                          },
                          backgroundColor: const Color(0xFF29292F),
                          selectedColor: const Color(0xFF45404F),
                          side: BorderSide(
                            color: entry.key == value ? const Color(0xFFB68CFF) : Colors.white12,
                          ),
                          labelStyle: TextStyle(
                            color: entry.key == value ? Colors.white : Colors.white70,
                            fontWeight: FontWeight.w600,
                          ),
                          shape: const StadiumBorder(),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(selected, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(width: 5),
              const Icon(Icons.expand_more_rounded, size: 17, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }
}
