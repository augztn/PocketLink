import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/navigation/pocketlink_navigation.dart';
import '../media/now_playing_overlay_controller.dart';

import '../../core/network/server_api.dart';
import '../../core/settings/app_settings.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import '../../core/widgets/pocketlink_scaffold.dart';
import '../files/file_manager_screen.dart';
import '../files/documents_browser_screen.dart';
import '../library/photo_gallery_screen.dart';
import '../media/media_browser_screen.dart';
import '../media/discover/discover_screen.dart';
import '../media/media_library_catalog.dart';
import '../search/search_screen.dart';
import '../ai/local_ai_chat_screen.dart';
import '../downloads/download_manager_service.dart';
import '../downloads/downloads_screen.dart';
import '../storage/storage_browser_screen.dart';
import '../storage/remote_host_management_screen.dart';
import '../transfers/transfer_manager_screen.dart';
import '../settings/settings_screen.dart';

enum ExploreCategory { files, photos, music, videos }

class ExploreScreen extends StatefulWidget {
  const ExploreScreen({
    required this.api,
    required this.category,
    required this.onCategoryChanged,
    this.fileCategory = 'All',
    this.onBackAtRoot,
    this.onOpenFiles,
    this.onOpenLibrary,
    this.onCanPopChanged,
    this.isActive = true,
    super.key,
  });

  final ServerApi api;
  final ExploreCategory category;
  final ValueChanged<ExploreCategory> onCategoryChanged;
  final String fileCategory;
  final VoidCallback? onBackAtRoot;
  final VoidCallback? onOpenFiles;
  final ValueChanged<String>? onOpenLibrary;
  final ValueChanged<bool>? onCanPopChanged;
  final bool isActive;

  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  late final _ExploreNavigatorObserver _observer;

  @override
  void initState() {
    super.initState();
    _observer = _ExploreNavigatorObserver(() {
      if (!mounted) return;
      setState(() {});
      widget.onCanPopChanged?.call(_navigatorKey.currentState?.canPop() ?? false);
    });
  }

  @override
  void dispose() {
    widget.onCanPopChanged?.call(false);
    super.dispose();
  }

  void _open(Widget screen) {
    _navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: screen.runtimeType.toString()),
        builder: (_) => screen,
      ),
    );
  }

  void _handleHome() {
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    widget.onBackAtRoot?.call();
  }

  @override
  Widget build(BuildContext context) {
    final nowPlayingProgress =
        NowPlayingOverlayController.expandProgress ??
            const AlwaysStoppedAnimation<double>(0);
    return AnimatedBuilder(
      animation: nowPlayingProgress,
      builder: (context, _) => NavigatorPopHandler<void>(
        enabled: PocketLinkNavigation.shouldHandleNestedBack(
          isActive: widget.isActive && nowPlayingProgress.value <= 0.001,
          canPop: _navigatorKey.currentState?.canPop() ?? false,
        ),
        onPopWithResult: (_) {
          if (!PocketLinkNavigation.shouldDispatchNestedBack(
            isActive: widget.isActive,
            nowPlayingProgress: nowPlayingProgress.value,
          )) {
            return;
          }
          _navigatorKey.currentState?.maybePop();
        },
        child: PocketLinkNavigationScope(
          onHome: _handleHome,
          child: Navigator(
            key: _navigatorKey,
            observers: [_observer],
            onGenerateInitialRoutes: (navigator, initialRoute) => [
              MaterialPageRoute<void>(
                settings: const RouteSettings(name: '/'),
                builder: (_) => _ExploreGrid(
                  api: widget.api,
                  onHome: widget.onBackAtRoot,
                  onOpen: _open,
                  onOpenFiles: widget.onOpenFiles,
                  onOpenLibrary: widget.onOpenLibrary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExploreNavigatorObserver extends NavigatorObserver {
  _ExploreNavigatorObserver(this.onChanged);

  final VoidCallback onChanged;

  String _label(Route<dynamic>? route) {
    if (route == null) return 'none';
    final name = route.settings.name;
    return name == null || name.isEmpty ? route.runtimeType.toString() : name;
  }

  void _record(String action, Route<dynamic>? route, Route<dynamic>? related) {
    AppLogger.event('explore_navigation.$action', category: 'navigation',
      component: 'explore_navigator',
      fields: {'route_type': _label(route), 'related_route_type': _label(related)});
    WidgetsBinding.instance.addPostFrameCallback((_) => onChanged());
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record('push', route, previousRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record('pop', route, previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _record('remove', route, previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _record('replace', newRoute, oldRoute);
}

class _ExploreGrid extends StatefulWidget {
  const _ExploreGrid({
    required this.api,
    required this.onHome,
    required this.onOpen,
    required this.onOpenFiles,
    required this.onOpenLibrary,
  });

  final ServerApi api;
  final VoidCallback? onHome;
  final ValueChanged<Widget> onOpen;
  final VoidCallback? onOpenFiles;
  final ValueChanged<String>? onOpenLibrary;

  @override
  State<_ExploreGrid> createState() => _ExploreGridState();
}

class _ExploreGridState extends State<_ExploreGrid>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entryController;
  bool _motionPreferenceApplied = false;

  ServerApi get api => widget.api;
  VoidCallback? get onHome => widget.onHome;
  ValueChanged<Widget> get onOpen => widget.onOpen;
  VoidCallback? get onOpenFiles => widget.onOpenFiles;

  void _openLibrary(String id, Widget fallback) {
    final callback = widget.onOpenLibrary;
    if (callback != null) {
      callback(id);
    } else {
      onOpen(fallback);
    }
  }

  @override
  void initState() {
    super.initState();
    _entryController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 720),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_motionPreferenceApplied) return;
    _motionPreferenceApplied = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _entryController.value = 1;
    } else {
      _entryController.forward();
    }
  }

  @override
  void dispose() {
    _entryController.dispose();
    super.dispose();
  }

  Future<void> _scanAllLibraries() async {
    try {
      await api.startMediaIndexScan();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Library scan started.')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not start the library scan.')),
      );
    }
  }

  Widget _staggeredCard(int index, Widget child) {
    final start = (index * 0.07).clamp(0.0, 0.5).toDouble();
    final animation = CurvedAnimation(
      parent: _entryController,
      curve: Interval(start, 1.0, curve: Curves.easeOutCubic),
    );
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final progress = animation.value;
        return Opacity(
          opacity: progress,
          child: Transform.translate(
            offset: Offset(0, 16 * (1 - progress)),
            child: Transform.scale(
              scale: 0.97 + (0.03 * progress),
              child: child,
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    Widget card({
      required int index,
      required String title,
      required String subtitle,
      required IconData icon,
      required Color tint,
      String? badge,
      required VoidCallback onTap,
    }) {
      return _staggeredCard(index, Material(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: colors.onSurface.withValues(alpha: 0.06)),
              borderRadius: BorderRadius.circular(22),
            ),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: tint.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(15),
                      ),
                      child: Icon(icon, color: tint, size: 25),
                    ),
                    const Spacer(),
                    if (badge != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: tint.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            color: tint,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                  ],
                ),
                const Spacer(),
                Text(title, style: theme.textTheme.titleMedium?.copyWith(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                )),
                const SizedBox(height: 3),
                Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
              ],
            ),
          ),
        ),
      ));
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PocketLinkAppBar(
        feathered: true,
        showHome: false,
        automaticallyImplyLeading: false,
        title: const Text('Explore'),
        actions: [
          PocketLinkAppBarAction(
            label: 'Download manager',
            icon: Icons.download_rounded,
            onPressed: () => onOpen(DownloadsScreen(api: api)),
          ),
          PocketLinkAppBarAction(
            label: 'Transfers',
            icon: Icons.swap_vert_rounded,
            onPressed: () => onOpen(const TransferManagerScreen()),
          ),
          PocketLinkAppBarAction(
            label: 'Drives & storage',
            icon: Icons.storage_rounded,
            onPressed: () => onOpen(StorageBrowserScreen(api: api)),
          ),
          PocketLinkAppBarAction(
            label: 'Scan all libraries',
            icon: Icons.refresh_rounded,
            onPressed: _scanAllLibraries,
            dividerBefore: true,
          ),
          PocketLinkAppBarAction(
            label: 'Settings',
            icon: Icons.settings_rounded,
            onPressed: () => onOpen(const SettingsScreen()),
            dividerBefore: true,
          ),
        ],
      ),
      body: GridView.count(
        padding: EdgeInsets.fromLTRB(16, LayoutInsetsScope.of(context).topClearance, 16, LayoutInsetsScope.of(context).bottomClearance),
        crossAxisCount: 2,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
        childAspectRatio: 1.15,
        children: [
          card(
            index: 0,
            title: 'Photos', subtitle: 'Your picture collection',
            icon: Icons.photo_library_rounded, tint: const Color(0xFFE5A044),
            onTap: () => _openLibrary('photos', PhotoGalleryScreen(api: api)),
          ),
          card(
            index: 1,
            title: 'Music', subtitle: 'Albums and playlists',
            icon: Icons.headphones_rounded, tint: const Color(0xFF8D72E8),
            onTap: () => _openLibrary('music', MediaBrowserScreen(
              api: api,
              type: MediaLibraryType.music,
              onHome: () => Navigator.of(context).maybePop(),
            )),
          ),
          if (AppSettings.instance.discoverEnabled)
            card(
              index: 7,
              title: 'Discover', subtitle: 'YouTube Music and local lossless',
              icon: Icons.explore_rounded, tint: const Color(0xFFDB79A8),
              onTap: () => onOpen(DiscoverScreen(api: api)),
            ),
          card(
            index: 2,
            title: 'Videos', subtitle: 'Movies and clips',
            icon: Icons.play_circle_fill_rounded, tint: const Color(0xFF279D91),
            onTap: () => _openLibrary('videos', MediaBrowserScreen(
              api: api,
              type: MediaLibraryType.video,
              onHome: () => Navigator.of(context).maybePop(),
            )),
          ),
          card(
            index: 3,
            title: 'Documents', subtitle: 'PDF, Office and text',
            icon: Icons.description_rounded, tint: const Color(0xFF4C8ED9),
            onTap: () => _openLibrary('documents', DocumentsBrowserScreen(api: api)),
          ),
          card(
            index: 4,
            title: 'Files', subtitle: 'Browse server folders',
            icon: Icons.folder_rounded, tint: const Color(0xFF7186C8),
            onTap: onOpenFiles ?? () => onOpen(FileManagerScreen(api: api)),
          ),
          card(
            index: 5,
            title: 'Search', subtitle: 'Find files across storage',
            icon: Icons.search_rounded, tint: const Color(0xFF6C9DCE),
            onTap: () => onOpen(SearchScreen(api: api, onHome: () => Navigator.of(context).maybePop())),
          ),
          card(
            index: 8,
            title: 'Local AI', subtitle: 'Chat with your local model',
            icon: Icons.auto_awesome_rounded, tint: const Color(0xFF9B8CFF),
            badge: 'LOCAL',
            onTap: () => onOpen(LocalAiChatScreen(hostApi: api)),
          ),
          card(
            index: 9,
            title: 'Remote Host',
            subtitle: 'Manage your connected Host',
            icon: Icons.devices_rounded,
            tint: const Color(0xFF536DFE),
            badge: 'HOST',
            onTap: () => onOpen(RemoteHostManagementScreen(api: api)),
          ),
          card(
            index: 10,
            title: 'WebDAV Hosting',
            subtitle: 'Shared folders and access permissions',
            icon: Icons.folder_shared_rounded,
            tint: const Color(0xFF4C9DCE),
            badge: 'HOST',
            onTap: () => onOpen(WebDavHostingManagementScreen(api: api)),
          ),
          card(
            index: 11,
            title: 'Application Deployment',
            subtitle: 'Publish websites and applications',
            icon: Icons.rocket_launch_rounded,
            tint: const Color(0xFF7C83E8),
            badge: 'HOST',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Application Deployment',
              description: 'Deploy static websites on Android Host. The Linux Hosting Agent additionally supports dynamic application workloads and Git-based deployments.',
              availability: 'Android: static sites · Linux: dynamic apps',
            )),
          ),
          card(
            index: 12,
            title: 'Runtime Manager',
            subtitle: 'Node.js, Python, Go, PHP, Bun and Deno',
            icon: Icons.memory_rounded,
            tint: const Color(0xFF4EAD91),
            badge: 'LINUX',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Runtime Manager',
              description: 'Manage supported application runtimes and their lifecycle. Dynamic runtimes are provided by the Linux Hosting Agent, not the Android Host.',
              availability: 'Linux Hosting Agent required',
            )),
          ),
          card(
            index: 13,
            title: 'Build Pipelines',
            subtitle: 'Builds, dependencies, logs and history',
            icon: Icons.account_tree_rounded,
            tint: const Color(0xFFCB9653),
            badge: 'LINUX',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Build Pipelines',
              description: 'Run deployment builds, install dependencies, inspect build logs and review deployment history through the Linux Hosting Agent.',
              availability: 'Linux Hosting Agent required',
            )),
          ),
          card(
            index: 14,
            title: 'Domain & HTTPS',
            subtitle: 'Custom domains and TLS certificates',
            icon: Icons.language_rounded,
            tint: const Color(0xFF5D9CD8),
            badge: 'LINUX',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Domain & HTTPS Manager',
              description: 'Configure custom domains, reverse proxy routing and TLS certificate lifecycle for hosted applications.',
              availability: 'Linux Hosting Agent required',
            )),
          ),
          card(
            index: 15,
            title: 'SSH / SFTP',
            subtitle: 'Isolated access and file transfers',
            icon: Icons.terminal_rounded,
            tint: const Color(0xFF8C8FA5),
            badge: 'LINUX',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'SSH / SFTP Hosting',
              description: 'Manage isolated application access, SSH keys and SFTP transfers. This does not grant unrestricted host shell access.',
              availability: 'Linux Hosting Agent required',
            )),
          ),
          card(
            index: 16,
            title: 'Database Manager',
            subtitle: 'SQLite and application data',
            icon: Icons.storage_rounded,
            tint: const Color(0xFF4CA9A2),
            badge: 'HOST',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Database Manager',
              description: 'SQLite is available for local application data. Managed PostgreSQL and MySQL hosting are not currently provided.',
              availability: 'SQLite · PostgreSQL/MySQL not yet available',
            )),
          ),
          card(
            index: 17,
            title: 'Automation Manager',
            subtitle: 'Scheduled jobs, webhooks and workers',
            icon: Icons.schedule_rounded,
            tint: const Color(0xFFB47BCB),
            badge: 'LINUX',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Automation Manager',
              description: 'Manage scheduled jobs, deployment webhooks and background automation for hosted applications.',
              availability: 'Linux Hosting Agent required',
            )),
          ),
          card(
            index: 18,
            title: 'Monitoring & Recovery',
            subtitle: 'Health, limits, metrics and alerts',
            icon: Icons.monitor_heart_rounded,
            tint: const Color(0xFFCE7C75),
            badge: 'LINUX',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Monitoring & Recovery',
              description: 'Inspect workload health, resource limits, metrics and alerts, and recover failed application workloads.',
              availability: 'Linux Hosting Agent required',
            )),
          ),
          card(
            index: 19,
            title: 'Backup & Restore',
            subtitle: 'Backups and deployment recovery',
            icon: Icons.backup_rounded,
            tint: const Color(0xFF6D9D79),
            badge: 'HOST',
            onTap: () => onOpen(HostingFeatureInfoScreen(
              title: 'Backup & Restore',
              description: 'Android Host supports backup and restore for deployed static sites. The Linux Hosting Agent provides application backup and restoration workflows.',
              availability: 'Android: static-site backups · Linux: application backups',
            )),
          ),
          AnimatedBuilder(
            animation: DownloadManagerService.instance,
            builder: (context, _) {
              final manager = DownloadManagerService.instance;
              return card(
                index: 6,
                title: 'Downloads',
                subtitle: manager.activeCount > 0
                    ? '${manager.activeCount} downloading'
                    : manager.queuedCount > 0
                        ? '${manager.queuedCount} queued'
                        : 'Manage downloads',
                icon: Icons.download_rounded,
                badge: manager.activeCount > 0
                    ? '${manager.activeCount} active'
                    : null,
                tint: const Color(0xFF3FAD8A),
                onTap: () => _openLibrary(
                  'downloads',
                  DownloadsScreen(api: api),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}


class HostingFeatureInfoScreen extends StatelessWidget {
  const HostingFeatureInfoScreen({
    required this.title,
    required this.description,
    required this.availability,
    super.key,
  });

  final String title;
  final String description;
  final String availability;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Icon(Icons.cloud_rounded, size: 42, color: colors.primary),
          const SizedBox(height: 18),
          Text(title, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 10),
          Text(description, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 20),
          Card(
            child: ListTile(
              leading: Icon(Icons.info_outline_rounded, color: colors.primary),
              title: const Text('Availability'),
              subtitle: Text(availability),
            ),
          ),
        ],
      ),
    );
  }
}


/// Remote WebDAV controls backed by the authenticated Host API.
class WebDavHostingManagementScreen extends StatefulWidget {
  const WebDavHostingManagementScreen({required this.api, super.key});

  final ServerApi api;

  @override
  State<WebDavHostingManagementScreen> createState() =>
      _WebDavHostingManagementScreenState();
}

class _WebDavHostingManagementScreenState
    extends State<WebDavHostingManagementScreen> {
  bool _enabled = false;
  bool _readEnabled = true;
  bool _writeEnabled = false;
  bool _running = false;
  int _port = 8081;
  String _path = '/dav/';
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (_saving) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final status = await widget.api.hostWebDavSettings();
      if (!mounted) return;
      setState(() {
        _enabled = status['enabled'] == true;
        _running = status['running'] == true;
        _readEnabled = status['read_enabled'] != false;
        _writeEnabled = status['write_enabled'] == true;
        _port = status['port'] is int ? status['port'] as int : 8081;
        _path = status['path'] is String ? status['path'] as String : '/dav/';
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _update({
    bool? enabled,
    bool? readEnabled,
    bool? writeEnabled,
  }) async {
    if (_saving) return;
    final nextEnabled = enabled ?? _enabled;
    final nextRead = readEnabled ?? _readEnabled;
    final nextWrite = writeEnabled ?? _writeEnabled;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final status = await widget.api.updateHostWebDavSettings(
        enabled: nextEnabled,
        readEnabled: nextRead,
        writeEnabled: nextWrite,
      );
      if (!mounted) return;
      setState(() {
        _enabled = status['enabled'] == true;
        _running = status['running'] == true;
        _readEnabled = status['read_enabled'] != false;
        _writeEnabled = status['write_enabled'] == true;
        _port = status['port'] is int ? status['port'] as int : _port;
        _path = status['path'] is String ? status['path'] as String : _path;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('WebDAV Hosting'),
        actions: [
          IconButton(
            tooltip: 'Refresh WebDAV status',
            onPressed: _loading || _saving ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: SwitchListTile.adaptive(
              secondary: const Icon(Icons.folder_shared_rounded),
              title: const Text('WebDAV server'),
              subtitle: Text(_running ? 'Running on port $_port' : 'Server stopped'),
              value: _enabled,
              onChanged: _loading || _saving ? null : (value) => _update(enabled: value),
            ),
          ),
          Card(
            child: Column(
              children: [
                SwitchListTile.adaptive(
                  title: const Text('Read access'),
                  subtitle: const Text('Allow compatible clients to list and download files.'),
                  value: _readEnabled,
                  onChanged: !_enabled || _loading || _saving
                      ? null
                      : (value) => _update(readEnabled: value),
                ),
                const Divider(height: 1),
                SwitchListTile.adaptive(
                  title: const Text('Write access'),
                  subtitle: const Text('Allow uploads and supported file changes in internal shared storage.'),
                  value: _writeEnabled,
                  onChanged: !_enabled || _loading || _saving
                      ? null
                      : (value) => _update(writeEnabled: value),
                ),
              ],
            ),
          ),
          Card(
            child: ListTile(
              leading: Icon(Icons.link_rounded, color: colors.primary),
              title: const Text('WebDAV endpoint'),
              subtitle: Text('Port $_port · $_path'),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 12, 4, 4),
            child: Text(
              'Access is protected by the Host credentials and private-network peer policy. Write access currently applies to internal shared storage; removable SAF volumes remain read-only. Multiple independently permissioned shares are not yet supported.',
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_saving) const LinearProgressIndicator(),
          if (_error != null)
            Card(
              color: colors.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_error!, style: TextStyle(color: colors.onErrorContainer)),
              ),
            ),
        ],
      ),
    );
  }
}
