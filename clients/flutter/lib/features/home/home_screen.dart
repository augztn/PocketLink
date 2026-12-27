import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/settings/app_settings.dart';
import '../../core/logging/app_logger.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import '../../core/navigation/pocketlink_navigation.dart';
import 'home_navigation_drawer.dart';
import 'network_route_classifier.dart';
import 'explore_search_screens.dart';
import 'home_dashboard.dart';
import '../media/media_player_screen.dart';
import '../media/now_playing_overlay_controller.dart';
import '../media/media_browser_screen.dart';
import '../media/media_library_catalog.dart';
import '../library/photo_gallery_screen.dart';
import '../media/persistent_audio_player.dart';

import '../../core/network/server_api.dart';
import '../files/file_manager_screen.dart';
import '../files/documents_browser_screen.dart';
import '../storage/remote_host_management_screen.dart';
import '../search/search_screen.dart';
import '../settings/settings_screen.dart';
import '../transfers/transfer_manager_screen.dart';
import '../downloads/download_manager_service.dart';
import '../downloads/downloads_screen.dart';
import '../hosting/application_hosting_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({required this.api, this.serverName, this.onReturnToConnection, super.key});

  final ServerApi api;
  final String? serverName;
  final VoidCallback? onReturnToConnection;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final GlobalKey<ScaffoldState> _rootScaffoldKey = GlobalKey<ScaffoldState>();
  int _selectedIndex = 0;
  bool _hostSetupOpen = false;
  bool _hostSetupInitialized = false;
  final Set<int> _initializedTabs = {0};
  ExploreCategory _exploreCategory = ExploreCategory.files;
  String _fileCategory = 'All';
  int _externalDriveRequest = 0;
  int _fileLocationRequest = 0;
  int _uploadRequest = 0;
  bool _musicShortcutsExpanded = false;
  bool _filesCanNavigateBack = false;
  bool _openingNowPlaying = false;
  bool _libraryOpen = false;
  VoidCallback? _libraryBackHandler;
  VoidCallback? _tabBackHandler;
  bool _exploreCanPop = false;
  Widget? _libraryPage;
  String? _requestedVolume;
  String _requestedPath = '';

  @override
  void initState() {
    super.initState();
    AppLogger.event('screen.opened', category: 'screen', component: 'home',
      fields: {'initial_tab': 'home'});
    unawaited(DownloadManagerService.instance.initialize());
    DownloadManagerService.instance.bindServerApi(widget.api);
    PocketLinkNavigation.drawerOpen.value = false;
    PocketLinkNavigation.quickShortcutsOpen.value = false;
    AppSettings.instance.addListener(_navigationSettingsChanged);
    PocketLinkNavigation.dashboardSelectedTab.value = _selectedIndex;
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    PocketLinkNavigation.dashboardMusicShortcutsExpanded.value = false;
    PocketLinkNavigation.onDashboardBackRequested = () =>
        _handleSystemBack(NowPlayingOverlayController.expandProgress?.value ?? 0);
    PocketLinkNavigation.onDashboardTabSelected = _openTab;
    PocketLinkNavigation.onDashboardMusicPressed = _openDashboardMusic;
    PocketLinkNavigation.onDashboardMusicLongPress = _expandMusicShortcuts;
    PocketLinkNavigation.onDashboardMusicShortcutDismissed = _dismissMusicShortcuts;
    PocketLinkNavigation.onDashboardShortcutSelected = _openMusicShortcut;
    PocketLinkNavigation.onDashboardMusicSwipe = (left) =>
        _handleMusicButtonSwipe(left: left);
  }

  void _setSelectedTab(int index) {
    _selectedIndex = index;
    PocketLinkNavigation.dashboardSelectedTab.value = index;
  }

  void _setMusicShortcutsExpanded(bool expanded) {
    _musicShortcutsExpanded = expanded;
    PocketLinkNavigation.dashboardMusicShortcutsExpanded.value = expanded;
  }

  void _dismissMusicShortcuts() {
    if (!_musicShortcutsExpanded) return;
    setState(() => _setMusicShortcutsExpanded(false));
    PocketLinkNavigation.quickShortcutsOpen.value = false;
  }

  void _openDashboardMusic() {
    _closeHostSetup();
    _openNowPlaying(PersistentAudioPlayer.instance);
  }

  void _returnToDashboardRoute() {
    final observer = PocketLinkNavigation.observer;
    if (!observer.hasDashboardInStack || observer.isDashboardVisible) return;
    PocketLinkNavigation.navigatorKey.currentState?.popUntil(
      (route) => route.settings.name == PocketLinkRouteNames.dashboard,
    );
  }

  void _openHostSetup() {
    PocketLinkNavigation.dashboardDockSuppressed.value = true;
    setState(() {
      _libraryOpen = false;
      _libraryBackHandler = null;
      _tabBackHandler = null;
      _hostSetupInitialized = true;
      _hostSetupOpen = true;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
    });
  }

  void _closeHostSetup() {
    if (!_hostSetupOpen) return;
    AppLogger.event('navigation.host_setup_closed', category: 'navigation',
      component: 'home_shell', fields: {'destination': 'dashboard'});
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    setState(() {
      _hostSetupOpen = false;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
    });
  }

  void _navigationSettingsChanged() {
    final settings = AppSettings.instance;
    if (!settings.musicButtonLongPressEnabled && _musicShortcutsExpanded) {
      setState(() => _setMusicShortcutsExpanded(false));
      PocketLinkNavigation.quickShortcutsOpen.value = false;
    }
    final selectedId = switch (_selectedIndex) {
      0 => 'home',
      1 => 'explore',
      2 => 'files',
      _ => 'home',
    };
    if (settings.visibleNavigationItems.contains(selectedId)) return;
    final nextId = settings.navigationOrder.firstWhere(
      (id) => id != 'browse' && settings.visibleNavigationItems.contains(id),
      orElse: () => 'home',
    );
    final nextIndex = switch (nextId) {
      'explore' => 1,
      'files' => 2,
      _ => 0,
    };
    if (mounted) setState(() {
      _setSelectedTab(nextIndex);
      _initializedTabs.add(nextIndex);
    });
  }

  @override
  void dispose() {
    AppLogger.event('screen.closed', category: 'screen', component: 'home',
      fields: {'selected_tab_index': _selectedIndex, 'library_open': _libraryOpen,
        'host_setup_open': _hostSetupOpen});
    DownloadManagerService.instance.releaseServerApi(widget.api);
    AppSettings.instance.removeListener(_navigationSettingsChanged);
    PocketLinkNavigation.onDashboardBackRequested = null;
    PocketLinkNavigation.onDashboardTabSelected = null;
    PocketLinkNavigation.onDashboardMusicPressed = null;
    PocketLinkNavigation.onDashboardMusicLongPress = null;
    PocketLinkNavigation.onDashboardMusicShortcutDismissed = null;
    PocketLinkNavigation.onDashboardShortcutSelected = null;
    PocketLinkNavigation.onDashboardMusicSwipe = null;
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    PocketLinkNavigation.dashboardMusicShortcutsExpanded.value = false;
    PocketLinkNavigation.drawerOpen.value = false;
    PocketLinkNavigation.quickShortcutsOpen.value = false;
    super.dispose();
  }

  void _openTab(int index) {
    _returnToDashboardRoute();
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    AppLogger.event('navigation.tab_selected', category: 'navigation',
      component: 'home_shell',
      fields: {'tab': switch (index) { 0 => 'home', 1 => 'explore', 2 => 'files', _ => 'unknown' },
        'previous_index': _selectedIndex, 'next_index': index});
    setState(() {
      if (index != _selectedIndex || _libraryOpen || _hostSetupOpen) {
        _libraryBackHandler = null;
        _tabBackHandler = null;
      }
      _libraryOpen = false;
      _hostSetupOpen = false;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
      _initializedTabs.add(index);
      _setSelectedTab(index);
    });
  }

  void _onLibraryBackHandlerChanged(VoidCallback? handler) {
    if (!mounted || identical(_libraryBackHandler, handler)) return;
    setState(() => _libraryBackHandler = handler);
  }

  void _onTabBackHandlerChanged(VoidCallback? handler) {
    if (!mounted || identical(_tabBackHandler, handler)) return;
    setState(() => _tabBackHandler = handler);
  }

  void _onExploreCanPopChanged(bool canPop) {
    if (!mounted || _exploreCanPop == canPop) return;
    setState(() => _exploreCanPop = canPop);
  }

  void _openFileLocation(String? volume, String path) {
    _returnToDashboardRoute();
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    setState(() {
      _libraryOpen = false;
      _libraryBackHandler = null;
      _tabBackHandler = null;
      _hostSetupOpen = false;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
      _initializedTabs.add(2);
      _setSelectedTab(2);
      _requestedVolume = volume;
      _requestedPath = path;
      _fileLocationRequest++;
    });
  }

  void _openExternalStorage() {
    _returnToDashboardRoute();
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    setState(() {
      _libraryOpen = false;
      _libraryBackHandler = null;
      _tabBackHandler = null;
      _hostSetupOpen = false;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
      _initializedTabs.add(2);
      _setSelectedTab(2);
      _externalDriveRequest++;
    });
  }

  void _openExplore(ExploreCategory category, {String? fileCategory}) {
    _returnToDashboardRoute();
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    AppLogger.event('navigation.explore_category_selected', category: 'navigation',
      component: 'home_shell',
      fields: {'category': category.name, 'file_category': fileCategory ?? 'all'});
    if (fileCategory == 'Documents') {
      _openLibrary('documents');
      return;
    }
    setState(() {
      _libraryOpen = false;
      _libraryBackHandler = null;
      _tabBackHandler = null;
      _hostSetupOpen = false;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
      _initializedTabs.add(1);
      _exploreCategory = category;
      _fileCategory = fileCategory ?? 'All';
      _setSelectedTab(1);
    });
  }


  void _openLibrary(String id) {
    _returnToDashboardRoute();
    PocketLinkNavigation.dashboardDockSuppressed.value = false;
    AppLogger.event('navigation.library_opened', category: 'navigation',
      component: 'home_shell', fields: {'library': id, 'from_tab': _selectedIndex});
    _libraryBackHandler = null;
    _tabBackHandler = null;
    final page = switch (id) {
      'music' => MediaBrowserScreen(api: widget.api, type: MediaLibraryType.music, onHome: _closeLibrary, onBackHandlerChanged: _onLibraryBackHandlerChanged),
      'videos' => MediaBrowserScreen(api: widget.api, type: MediaLibraryType.video, onHome: _closeLibrary, onBackHandlerChanged: _onLibraryBackHandlerChanged),
      'photos' => PhotoGalleryScreen(api: widget.api, onBackHandlerChanged: _onLibraryBackHandlerChanged),
      'favorites' => PhotoGalleryScreen(api: widget.api, initialTab: 2, onBackHandlerChanged: _onLibraryBackHandlerChanged),
      'documents' => DocumentsBrowserScreen(
          api: widget.api,
          onBackHandlerChanged: _onLibraryBackHandlerChanged,
        ),
      'downloads' => DownloadsScreen(api: widget.api),
      _ => null,
    };
    if (page == null) return;
    setState(() {
      _hostSetupOpen = false;
      _setMusicShortcutsExpanded(false);
      PocketLinkNavigation.quickShortcutsOpen.value = false;
      _libraryPage = page;
      _libraryOpen = true;
    });
  }

  void _closeLibrary() {
    if (!_libraryOpen) return;
    setState(() {
      _libraryBackHandler = null;
      _libraryOpen = false;
    });
  }

  void _openMusicShortcut(String id) {
    _returnToDashboardRoute();
    if (_musicShortcutsExpanded) {
      setState(() {
          _setMusicShortcutsExpanded(false);
          PocketLinkNavigation.quickShortcutsOpen.value = false;
        });
    }
    switch (id) {
      case 'explore':
        _openTab(1);
        break;
      case 'files':
        _openTab(2);
        break;
      case 'music':
      case 'videos':
      case 'photos':
      case 'documents':
      case 'favorites':
        _openLibrary(id);
        break;
      case 'upload':
        setState(() {
          _libraryOpen = false;
          _libraryBackHandler = null;
          _tabBackHandler = null;
          _initializedTabs.add(2);
          _setSelectedTab(2);
          _uploadRequest++;
        });
        break;
      case 'drives':
        _openExternalStorage();
        break;
      case 'search':
        Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => SearchScreen(
            api: widget.api,
            onHome: () => Navigator.of(context).maybePop(),
          ),
        ));
        break;
    }
  }

  void _expandMusicShortcuts() {
    if (!AppSettings.instance.musicButtonLongPressEnabled) return;
    HapticFeedback.lightImpact();
    setState(() => _setMusicShortcutsExpanded(true));
    PocketLinkNavigation.quickShortcutsOpen.value = true;
  }

  void _handleMusicButtonSwipe({required bool left}) {
    final settings = AppSettings.instance;
    if (!settings.musicButtonSwipeEnabled) return;
    final action = left
        ? settings.musicButtonSwipeLeftAction
        : settings.musicButtonSwipeRightAction;
    switch (action) {
      case 'next':
        PersistentAudioPlayer.instance.skipToNext();
        break;
      case 'previous':
        PersistentAudioPlayer.instance.skipToPrevious();
        break;
    }
  }

  Future<void> _openNowPlaying(PersistentAudioPlayer player) async {
    if (player.isMusic &&
        player.isActive &&
        player.currentItem != null &&
        player.api != null) {
      NowPlayingOverlayController.open();
      return;
    }
    if (_openingNowPlaying) return;
    final item = player.currentItem;
    final api = player.api;
    if (player.isActive && item != null && api != null) {
      final originRect = PocketLinkNavigation.resolveMediaOriginRect(
        preferMiniPlayer: AppSettings.instance.showMiniPlayer &&
            player.shouldShowMiniPlayer,
      );
      _openingNowPlaying = true;
      try {
        await Navigator.of(context, rootNavigator: true).push<void>(
          PageRouteBuilder<void>(
            opaque: true,
            barrierColor: Colors.transparent,
            settings: const RouteSettings(
              name: PocketLinkRouteNames.nowPlaying,
            ),
            transitionDuration: const Duration(milliseconds: 420),
            reverseTransitionDuration: const Duration(milliseconds: 320),
            pageBuilder: (_, __, ___) => MediaPlayerScreen(
              api: api,
              title: item.title,
              path: item.path,
              volume: item.volume,
              isVideo: true,
              queue: player.queue,
              initialIndex: player.currentIndex,
              resumeExisting: true,
            ),
            transitionsBuilder: (context, animation, __, child) =>
                PocketLinkNavigation.mediaContainerTransformTransition(
              context: context,
              animation: animation,
              child: child,
              originRect: originRect,
            ),
          ),
        );
      } finally {
        _openingNowPlaying = false;
      }
    } else {
      _openExplore(ExploreCategory.music);
    }
  }

  /// Resolves Back only after the root Navigator and active nested Navigator
  /// have had the opportunity to pop their current routes.
  void _handleSystemBack(double nowPlayingProgress) {
    if (PocketLinkNavigation.observer.isModalRouteOnTop) return;

    if (PocketLinkNavigation.dispatchNowPlayingBack()) return;

    if (PocketLinkNavigation.drawerOpen.value) {
      _rootScaffoldKey.currentState?.closeDrawer();
      return;
    }
    if (_musicShortcutsExpanded) {
      setState(() {
        _setMusicShortcutsExpanded(false);
        PocketLinkNavigation.quickShortcutsOpen.value = false;
      });
      return;
    }

    if (PocketLinkNavigation.shouldCollapseNowPlayingOnBack(
      progress: nowPlayingProgress,
    )) {
      unawaited(NowPlayingOverlayController.collapse());
      return;
    }

    if (_libraryOpen) {
      final handler = _libraryBackHandler;
      if (handler != null) {
        handler();
      } else {
        _closeLibrary();
      }
      return;
    }
    if (_hostSetupOpen) {
      // LocalStorageSetupScreen has its own PopScope and consumes this gesture.
      // Do not dispatch again here: doing so would pop two Host levels at once.
      return;
    }
    // NavigatorPopHandler owns pushed routes in the active Explore Navigator.
    if (_selectedIndex == 1 && _exploreCanPop) return;

    if (_selectedIndex == 2 &&
        (_filesCanNavigateBack || _tabBackHandler != null)) {
      _tabBackHandler?.call();
      return;
    }

    if (_selectedIndex != 0) {
      _openTab(0);
      return;
    }
    // Exit only after every overlay, route and internal tab state is at root.
    SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    final parsedServerHost = Uri.tryParse(widget.api.baseUrl)?.host;
    final serverHost = parsedServerHost == null || parsedServerHost.isEmpty
        ? widget.api.baseUrl
        : parsedServerHost;
    final drawerServerName = widget.serverName?.trim().isNotEmpty == true
        ? widget.serverName!.trim()
        : serverHost;
    final pages = [
      HomeDashboard(
        api: widget.api,
        serverName: widget.serverName,
        isActive: _selectedIndex == 0 &&
            !_libraryOpen &&
            !_hostSetupOpen &&
            !PocketLinkNavigation.drawerOpen.value,
        onOpenExplore: _openExplore,
        onOpenLibrary: _openLibrary,
        onOpenFiles: () => _openTab(2),
        onOpenExternalStorage: _openExternalStorage,
        onOpenHostSetup: _openHostSetup,
        onOpenFileLocation: _openFileLocation,
        onReturnToConnection: widget.onReturnToConnection,
        onOpenDrawer: () => _rootScaffoldKey.currentState?.openDrawer(),
      ),
      if (_initializedTabs.contains(1))
        ExploreScreen(
          key: const PageStorageKey<String>('pocketlink-explore'),
          api: widget.api,
          category: _exploreCategory,
          fileCategory: _fileCategory,
          onBackAtRoot: () => _openTab(0),
          onOpenFiles: () => _openTab(2),
          onOpenLibrary: _openLibrary,
          onCanPopChanged: _onExploreCanPopChanged,
          isActive: _selectedIndex == 1 &&
              !_libraryOpen &&
              !_hostSetupOpen &&
              !_musicShortcutsExpanded &&
              !PocketLinkNavigation.drawerOpen.value,
          onCategoryChanged: (category) => setState(() {
            _exploreCategory = category;
            if (category == ExploreCategory.files) _fileCategory = 'All';
          }),
        )
      else
        const SizedBox.shrink(),
      if (_initializedTabs.contains(2))
        FileManagerScreen(
          key: PageStorageKey<String>('pocketlink-files-${widget.api.baseUrl}'),
          api: widget.api,
          isActive: _selectedIndex == 2 && !_libraryOpen && !_hostSetupOpen,
          onBackAtRoot: () => _openTab(0),
          onCanNavigateBackChanged: (canNavigateBack) {
            if (_filesCanNavigateBack != canNavigateBack) {
              setState(() => _filesCanNavigateBack = canNavigateBack);
            }
          },
          onBackHandlerChanged: _onTabBackHandlerChanged,
          externalDriveRequest: _externalDriveRequest,
          locationRequest: _fileLocationRequest,
          uploadRequest: _uploadRequest,
          requestedVolume: _requestedVolume,
          requestedPath: _requestedPath,
        )
      else
        const SizedBox.shrink(),
      if (_hostSetupInitialized)
        RemoteHostManagementScreen(api: widget.api, onHome: _closeHostSetup)
      else
        const SizedBox.shrink(),
    ];

    final nowPlayingProgress = NowPlayingOverlayController.expandProgress ??
        const AlwaysStoppedAnimation<double>(0);
    return AnimatedBuilder(
      animation: nowPlayingProgress,
      child: AnimatedBuilder(
        animation: AppSettings.instance,
        builder: (context, __) => Scaffold(
          key: _rootScaffoldKey,
          drawerScrimColor: Colors.black.withValues(alpha: 0.58),
          drawerEnableOpenDragGesture:
              _selectedIndex == 0 && !_libraryOpen && !_hostSetupOpen,
          drawer: PocketLinkHomeDrawer(
            serverName: drawerServerName,
            routeLabel: networkRouteLabel(serverHost),
            onOpenLibrary: _openMusicShortcut,
            onOpenFiles: () => _openTab(2),
            onOpenHosting: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                settings: const RouteSettings(name: PocketLinkRouteNames.applicationHosting),
                builder: (_) => ApplicationHostingScreen(api: widget.api),
              ),
            ),
            onConnectDrive: _openHostSetup,
            onOpenTransfers: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const TransferManagerScreen(),
              ),
            ),
            onOpenDownloads: () => _openLibrary('downloads'),
            onOpenSettings: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                settings: const RouteSettings(
                  name: PocketLinkRouteNames.settings,
                ),
                builder: (_) => SettingsScreen(
                  api: widget.api,
                  onOpenSavedServers: widget.onReturnToConnection,
                ),
              ),
            ),
            onSwitchServer: widget.onReturnToConnection,
          ),
          onDrawerChanged: (opened) {
            PocketLinkNavigation.drawerOpen.value = opened;
            if (mounted) setState(() {});
            if (opened && _musicShortcutsExpanded) {
              setState(() => _setMusicShortcutsExpanded(false));
              PocketLinkNavigation.quickShortcutsOpen.value = false;
            }
          },
          extendBody: !_hostSetupOpen,
          body: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.deferToChild,
                onHorizontalDragEnd: (details) {
                  if (_hostSetupOpen) return;
                  final velocity = details.primaryVelocity ?? 0;
                  if (velocity.abs() < 300) return;
                  final settings = AppSettings.instance;
                  final visibleTabs = settings.navigationOrder
                      .where((id) => id != 'browse' && settings.visibleNavigationItems.contains(id))
                      .map((id) => switch (id) {
                        'explore' => 1,
                        'files' => 2,
                        _ => 0,
                      })
                      .toList(growable: false);
                  final currentPosition = visibleTabs.indexOf(_selectedIndex);
                  if (currentPosition < 0) return;
                  final nextPosition = velocity < 0
                      ? (currentPosition + 1).clamp(0, visibleTabs.length - 1)
                      : (currentPosition - 1).clamp(0, visibleTabs.length - 1);
                  final nextIndex = visibleTabs[nextPosition];
                  if (nextIndex != _selectedIndex) _openTab(nextIndex);
                },
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    end: _musicShortcutsExpanded ? 16 : 0,
                  ),
                  duration: reduceMotion
                      ? Duration.zero
                      : Duration(milliseconds: _musicShortcutsExpanded ? 360 : 220),
                  curve: Curves.easeOutCubic,
                  builder: (context, blurSigma, child) => ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(
                      sigmaX: blurSigma,
                      sigmaY: blurSigma,
                    ),
                    enabled: blurSigma > 0.1,
                    child: child!,
                  ),
                  child: IndexedStack(
                    index: _hostSetupOpen ? 3 : (_libraryOpen ? pages.length : _selectedIndex),
                    children: [
                      ...pages,
                      PocketLinkNavigationScope(
                        onHome: _closeLibrary,
                        child: _libraryPage ?? const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      builder: (context, child) {
        return PopScope(
          // The shell owns the final back decision. Never let the root route
          // pop to Connection while Home is visible.
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            _handleSystemBack(nowPlayingProgress.value);
          },
          child: child!,
        );
      },
    );
  }
}



