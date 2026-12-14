// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/navigation/pocketlink_navigation.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import 'widgets/host_section_destination.dart';
import 'widgets/host_media_scan_card.dart';
import 'widgets/host_media_sources_card.dart';
import 'widgets/host_media_library_issues_card.dart';
import 'widgets/host_media_metadata_card.dart';
import 'widgets/host_media_library_overview_card.dart';
import 'widgets/host_server_password_card.dart';
import 'widgets/host_mcp_clients_card.dart';
import 'widgets/host_cloudflare_tunnel_card.dart';
import 'widgets/host_backend_bridge_token_card.dart';
import 'widgets/host_storage_service_card.dart';
import 'widgets/host_ai_model_manager_card.dart';
import 'widgets/host_setup_section_title.dart';
import 'widgets/host_device_permissions_card.dart';
import 'widgets/host_status_card.dart';
import 'widgets/host_quick_actions_card.dart';
import 'widgets/host_device_intro_card.dart';
import 'widgets/host_action_feedback_section.dart';
import 'widgets/host_external_storage_section.dart';
import 'widgets/host_storage_overview_card.dart';
import '../../core/widgets/pocketlink_scaffold.dart';
import '../../core/widgets/liquid_glass_pill.dart';
import '../../core/widgets/feathered_glass_header.dart';

import '../diagnostics/diagnostics_screen.dart';
import '../about/about_screen.dart';

class LocalStorageSetupScreen extends StatefulWidget {
  const LocalStorageSetupScreen({this.onHome, super.key});

  final VoidCallback? onHome;

  @override
  State<LocalStorageSetupScreen> createState() => _LocalStorageSetupScreenState();
}

class _LocalStorageSetupScreenState extends State<LocalStorageSetupScreen> with WidgetsBindingObserver {
  static const _channel = MethodChannel('pocketlink/saf');
  int _selectedSectionIndex = 0;
  int _selectedServiceIndex = -1;
  final List<({int section, int service})> _hostNavigationHistory = [];
  final PageController _sectionPageController = PageController();
  Map<String, dynamic> _status = const {};
  String? _token;
  final _serverPasswordController = TextEditingController();\n  final _serverUsernameController = TextEditingController(text: 'admin');
  final _cloudflareUrlController = TextEditingController();
  final _cloudflareSecretController = TextEditingController();
  bool _serverPasswordConfigured = false;\n  bool _serverUsernameLoaded = false;
  bool _autoStartOnBoot = false;
  bool _obscureServerPassword = true;
  bool _obscureBridgeToken = true;
  bool _obscureCloudflareSecret = true;
  bool _cloudflareAutoStart = false;
  String _cloudflareMode = 'permanent';
  bool _cloudflareHasSecret = false;
  Map<String, dynamic> _cloudflareStatus = const {};
  bool _watchingCloudflareStatus = false;
  Timer? _cloudflareStatusTimer;
  Timer? _aiDownloadTimer;
  List<Map<String, dynamic>> _aiDownloadJobs = const [];
  bool _refreshingStatus = false;
  DateTime? _lastStatusRefreshAt;
  bool _statusLoaded = false;
  String? _error;
  bool _busy = false;
  bool _waitingForVolumeSelection = false;
  bool _refreshingStorage = false;
  bool _scanningMedia = false;
  bool _watchingMediaScan = false;
  Map<String, dynamic> _mediaScanStatus = const {};
  List<Map<String, dynamic>> _mediaSources = const [];
  bool _mediaSourcesBusy = false;
  bool _mediaRetryBusy = false;
  String? _mediaSourcesError;
  Map<String, dynamic> _mediaIndexSettings = const {
    'enabled': true,
    'interval_minutes': 60,
    'scan_on_startup': true,
    'scan_on_storage_change': true,
  };
  bool _mediaIndexSettingsBusy = false;
  int _aiContextSize = 1024;
  int _aiThreads = 1;
  int _aiMaxThreads = 1;
  List<Map<String, dynamic>> _discoveredVolumes = const [];
  List<Map<String, dynamic>> _aiModels = const [];
  bool _aiModelInventoryLoaded = false;
  String _aiModelDirectory = 'PocketLink/AI Models';
  bool _aiModelsBusy = false;
  String? _aiModelsError;
  Map<String, dynamic> _aiRuntime = const {};
  List<Map<String, dynamic>> _mcpClients = const [];
  bool _mcpClientsBusy = false;
  String? _mcpClientsError;
  bool _mcpServerEnabled = false;
  Map<String, dynamic> _mcpServerStatus = const {};
  bool _mcpServerBusy = false;
  String? _mcpServerError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PocketLinkNavigation.onHostBackRequested = _handleHostBackStep;
    _channel.setMethodCallHandler(_onNativeEvent);
    _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  Future<void> _onNativeEvent(MethodCall call) async {
    if (!mounted) return;
    if (call.method == 'storageChanged') {
      await _refresh();
    } else if (call.method == 'storageSelectionCompleted') {
      if (_waitingForVolumeSelection && mounted) {
        setState(() {
          _waitingForVolumeSelection = false;
          _busy = false;
        });
      }
    } else if (call.method == 'storageError') {
      setState(() {
        _waitingForVolumeSelection = false;
        _busy = false;
        _error = call.arguments?.toString() ?? 'Could not save storage permission.';
      });
    } else if (call.method == 'selectionCancelled') {
      setState(() {
        _waitingForVolumeSelection = false;
        _busy = false;
      });
    }
  }

  Future<void> _refreshAiModels() async {
    try {
      final raw = await _channel.invokeMethod<String>('aiModelsList');
      if (!mounted || raw == null) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final uniqueItems = <String, Map<String, dynamic>>{};
      for (final rawItem in decoded['items'] as List<dynamic>? ?? const []) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        final name = item['name']?.toString().trim() ?? '';
        if (name.isEmpty || !name.toLowerCase().endsWith('.gguf')) continue;
        uniqueItems.putIfAbsent(name.toLowerCase(), () => item);
      }
      final items = uniqueItems.values.toList(growable: false);
      setState(() {
        _aiModels = items;
        _aiModelInventoryLoaded = true;
        _aiModelDirectory = decoded['directory']?.toString() ?? 'PocketLink/AI Models';
        _aiModelsError = null;
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not read the Host AI model directory.');
    } on FormatException {
      if (mounted) setState(() => _aiModelsError = 'The Host returned an invalid AI model inventory.');
    }
  }

  Future<void> _refreshAiRuntime() async {
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'aiRuntimeStatus',
      );
      final settings = await _channel.invokeMapMethod<String, dynamic>(
        'aiRuntimeSettings',
      );
      if (!mounted) return;
      final reportedContextSize =
          (settings?['contextSize'] as num?)?.toInt();
      const supportedContextSizes = [512, 1024, 2048, 4096];
      final supportedContextSize = reportedContextSize == null
          ? _aiContextSize
          : supportedContextSizes.lastWhere(
              (size) => size <= reportedContextSize,
              orElse: () => 512,
            );
      setState(() {
        _aiRuntime = status ?? const {};
        if (settings != null) {
          _aiContextSize = supportedContextSize;
          _aiThreads =
              (settings['threads'] as num?)?.toInt() ?? _aiThreads;
          _aiMaxThreads =
              (settings['maxThreads'] as num?)?.toInt() ?? _aiMaxThreads;
        }
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not read the Host AI runtime status.');
    }
  }

  Future<void> _saveAiRuntimeSettings({
    int? contextSize,
    int? threads,
  }) async {
    final nextContextSize = contextSize ?? _aiContextSize;
    final nextThreads = threads ?? _aiThreads;
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final saved = await _channel.invokeMapMethod<String, dynamic>(
        'aiRuntimeSaveSettings',
        {
          'contextSize': nextContextSize,
          'threads': nextThreads,
        },
      );
      if (!mounted || saved == null) return;
      setState(() {
        _aiContextSize =
            (saved['contextSize'] as num?)?.toInt() ?? nextContextSize;
        _aiThreads = (saved['threads'] as num?)?.toInt() ?? nextThreads;
        _aiMaxThreads =
            (saved['maxThreads'] as num?)?.toInt() ?? _aiMaxThreads;
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not save Local AI runtime settings.');
    } finally {
      if (mounted) setState(() => _aiModelsBusy = false);
    }
  }

  Future<void> _loadAiModel(String filename) async {
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'aiRuntimeLoad',
        {
          'filename': filename,
          'contextSize': _aiContextSize,
          'threads': _aiThreads,
        },
      );
      if (mounted) {
        setState(() => _aiRuntime = status ?? const {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Loaded $filename'), behavior: SnackBarBehavior.floating),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not load this GGUF model.');
      await _refreshAiRuntime();
    } finally {
      if (mounted) setState(() => _aiModelsBusy = false);
    }
  }

  Future<void> _unloadAiModel() async {
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>('aiRuntimeUnload');
      if (mounted) setState(() => _aiRuntime = status ?? const {});
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not unload the local model.');
    } finally {
      if (mounted) setState(() => _aiModelsBusy = false);
    }
  }

  Future<void> _downloadCatalogAiModel(HostAiModelCatalogEntry model) =>
      _queueAiModelDownload(model.url, model.filename);

  Future<void> _downloadAiModel() async {
    final urlController = TextEditingController();
    final filenameController = TextEditingController(text: 'model.gguf');
    final values = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Download GGUF model'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: urlController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'HTTPS model URL',
                hintText: 'https://…/model.gguf',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: filenameController,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Save filename',
                hintText: 'model.gguf',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop({
              'url': urlController.text.trim(),
              'filename': filenameController.text.trim(),
            }),
            child: const Text('Queue download'),
          ),
        ],
      ),
    );
    urlController.dispose();
    filenameController.dispose();
    if (values == null) return;
    await _queueAiModelDownload(values['url'] ?? '', values['filename'] ?? '');
  }

  Future<void> _refreshAiDownloadJobs() async {
    try {
      final raw = await _channel.invokeMethod<String>('aiModelDownloadJobs');
      if (!mounted || raw == null) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final jobs = (decoded['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .where((job) => (job['file_name']?.toString().toLowerCase() ?? '').endsWith('.gguf'))
          .toList(growable: false);
      if (mounted) setState(() => _aiDownloadJobs = jobs);
      final active = jobs.any((job) =>
          ['queued', 'downloading', 'paused'].contains(job['status']?.toString().toLowerCase()));
      if (active && _aiDownloadTimer == null) {
        _aiDownloadTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          unawaited(_refreshAiDownloadJobs());
        });
      } else if (!active) {
        _aiDownloadTimer?.cancel();
        _aiDownloadTimer = null;
        if (jobs.any((job) => job['status']?.toString().toLowerCase() == 'completed')) {
          unawaited(_refreshAiModels());
        }
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not read model download progress.');
    } on FormatException {
      if (mounted) setState(() => _aiModelsError = 'The Host returned invalid download progress data.');
    }
  }

  Future<void> _queueAiModelDownload(String url, String filename) async {
    if (!url.startsWith('https://') || !filename.toLowerCase().endsWith('.gguf')) {
      if (mounted) {
        setState(() => _aiModelsError = 'Enter an HTTPS model URL and a filename ending in .gguf.');
      }
      return;
    }
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final job = await _channel.invokeMapMethod<String, dynamic>(
        'aiModelDownload',
        {'url': url, 'filename': filename},
      );
      if (job == null) {
        throw PlatformException(
          code: 'AI_MODEL_DOWNLOAD_FAILED',
          message: 'The Host did not accept the download request.',
        );
      }
      await _refreshAiDownloadJobs();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Downloading ${job['file_name'] ?? filename}. Progress is shown below the model.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not queue the Host model download.');
    } finally {
      if (mounted) setState(() => _aiModelsBusy = false);
    }
  }

  Future<void> _importAiModel() async {
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final imported = await _channel.invokeMapMethod<String, dynamic>('aiModelImport');
      if (imported != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported ${imported['name']}'), behavior: SnackBarBehavior.floating),
        );
      }
      await _refreshAiModels();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not import the selected GGUF model.');
    } finally {
      if (mounted) setState(() => _aiModelsBusy = false);
    }
  }

  Future<void> _exportAiModel(String filename) async {
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final exported = await _channel.invokeMapMethod<String, dynamic>(
        'aiModelExport',
        {'filename': filename},
      );
      if (exported != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved ${exported['name']}'), behavior: SnackBarBehavior.floating),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not export the selected GGUF model.');
    } finally {
      if (mounted) setState(() => _aiModelsBusy = false);
    }
  }

  Future<void> _refresh() async {
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>('status');
      final token = await _channel.invokeMethod<String>('token');
      final autoStartOnBoot =
          await _channel.invokeMethod<bool>('getAutoStartOnBoot') ?? false;
      final serverUsername = await _channel.invokeMethod<String>('serverUsername') ?? 'admin';
      // Service-specific state is loaded when its detail page opens.
      if (!mounted) return;
      setState(() {
        _status = status ?? const {};
        _statusLoaded = true;
        _lastStatusRefreshAt = DateTime.now();
        _discoveredVolumes = (status?['discoveredVolumes'] as List<dynamic>? ?? const [])
            .whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
        _token = token;
        _autoStartOnBoot = autoStartOnBoot;
        _serverPasswordConfigured = status?['serverPasswordConfigured'] == true;
        if (!_serverUsernameLoaded) {
          _serverUsernameController.text = serverUsername;
          _serverUsernameLoaded = true;
        }\n        if (!_serverUsernameController.selection.isValid || !_serverUsernameController.selection.isCollapsed) {\n          _serverUsernameController.text = serverUsername;\n        } else if (!_serverUsernameController.selection.isValid) {\n          _serverUsernameController.text = serverUsername;\n        }
        _error = status?['error']?.toString();
      });
    } on MissingPluginException {
      if (mounted) {
        setState(() {
          _statusLoaded = true;
          _error = 'Native Android storage support is unavailable in this build.';
        });
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _statusLoaded = true;
          _error = error.message ?? 'Could not read storage status.';
        });
      }
    }
  }

  Future<void> _refreshMediaLibrary() async {
    try {
      final raw = await _channel.invokeMethod<String>('mediaIndexStatus');
      final status = raw == null
          ? const <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      try {
        final sourcesRaw = await _channel.invokeMethod<String>('mediaIndexSources');
        if (sourcesRaw != null) {
          final decoded = jsonDecode(sourcesRaw) as Map;
          final sources = (decoded['sources'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map((source) => Map<String, dynamic>.from(source))
              .toList(growable: false);
          if (mounted) setState(() {
            _mediaSources = sources;
            _mediaSourcesError = null;
          });
        }
      } on PlatformException catch (error) {
        if (mounted) setState(() => _mediaSourcesError =
            error.message ?? 'Could not load Media Library sources.');
      } on FormatException {
        if (mounted) setState(() => _mediaSourcesError =
            'The Host returned invalid Media Library source data.');
      }
      Map<String, dynamic>? settings;
      try {
        final settingsRaw = await _channel.invokeMethod<String>('mediaIndexSettings');
        if (settingsRaw != null) {
          settings = Map<String, dynamic>.from(jsonDecode(settingsRaw) as Map);
        }
      } on PlatformException {
        // Retain the last known settings while the Host API is unavailable.
      }
      if (!mounted) return;
      final loadedSettings = settings;
      setState(() {
        _mediaScanStatus = status;
        _scanningMedia = status['state'] == 'scanning';
        if (loadedSettings != null) _mediaIndexSettings = loadedSettings;
      });
      if (_scanningMedia) unawaited(_watchMediaScan());
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? 'Could not refresh Media Library status.');
      }
    } on FormatException {
      if (mounted) setState(() => _error = 'The Host returned invalid Media Library status.');
    }
  }

  Future<bool> _configureMediaIndexSource({
    required String volume,
    bool? enabled,
    String? excludedPath,
    bool? excluded,
  }) async {
    if (_mediaSourcesBusy) return false;
    setState(() {
      _mediaSourcesBusy = true;
      _mediaSourcesError = null;
    });
    try {
      final raw = await _channel.invokeMethod<String>(
        'configureMediaIndexSource',
        {
          'volume': volume,
          if (enabled != null) 'enabled': enabled,
          if (excludedPath != null) 'excludedPath': excludedPath,
          if (excluded != null) 'excluded': excluded,
        },
      );
      if (raw == null) {
        throw PlatformException(
          code: 'SERVER_NOT_RUNNING',
          message: 'Start the Host server before changing media sources.',
        );
      }
      final decoded = jsonDecode(raw) as Map;
      final sources = (decoded['sources'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((source) => Map<String, dynamic>.from(source))
          .toList(growable: false);
      if (!mounted) return false;
      setState(() => _mediaSources = sources);
      unawaited(_refreshMediaLibrary());
      return true;
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mediaSourcesError =
          error.message ?? 'Could not update the Media Library source.');
      return false;
    } on FormatException {
      if (mounted) setState(() => _mediaSourcesError =
          'The Host returned invalid Media Library source data.');
      return false;
    } finally {
      if (mounted) setState(() => _mediaSourcesBusy = false);
    }
  }

  Future<void> _refreshRemoteAccess() async {
    try {
      final config = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetConfig');
      final status = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetStatus');
      if (!mounted) return;
      setState(() {
        _cloudflareUrlController.text = config?['workerUrl']?.toString() ?? '';
        _cloudflareHasSecret = config?['hasSecret'] == true;
        _cloudflareAutoStart = config?['autoStart'] == true;
        _cloudflareMode = config?['mode']?.toString() == 'quick' ? 'quick' : 'permanent';
        _cloudflareStatus = status ?? const {};
      });
      if (_cloudflareStatus['state'] == 'CONNECTING' ||
          _cloudflareStatus['state'] == 'CONNECTED') {
        _watchCloudflareStatus();
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? 'Could not refresh remote access status.');
      }
    }
  }

  void _watchCloudflareStatus() {
    if (_watchingCloudflareStatus) return;
    _watchingCloudflareStatus = true;
    _scheduleCloudflareStatusPoll();
  }

  void _scheduleCloudflareStatusPoll() {
    final state = _cloudflareStatus['state'];
    if (!mounted || (state != 'CONNECTING' && state != 'CONNECTED')) {
      _cloudflareStatusTimer?.cancel();
      _cloudflareStatusTimer = null;
      _watchingCloudflareStatus = false;
      return;
    }
    _cloudflareStatusTimer = Timer(const Duration(seconds: 5), () async {
      if (!mounted) return;
      try {
        final status = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetStatus');
        if (!mounted) return;
        setState(() => _cloudflareStatus = status ?? const {});
        _scheduleCloudflareStatusPoll();
      } on PlatformException catch (error) {
        _cloudflareStatusTimer = null;
        _watchingCloudflareStatus = false;
        if (mounted) {
          setState(() => _error = error.message ?? 'Could not refresh Cloudflare tunnel status.');
        }
      }
    });
  }

  Future<void> _refreshDeviceStatus() async {
    if (_refreshingStatus || _busy) return;
    setState(() {
      _refreshingStatus = true;
      _error = null;
    });
    try {
      await _refresh();
    } finally {
      if (mounted) setState(() => _refreshingStatus = false);
    }
  }

  Future<void> _refreshStorage() async {
    if (_refreshingStorage || _busy) return;
    setState(() {
      _refreshingStorage = true;
      _error = null;
    });
    try {
      await _refresh();
    } finally {
      if (mounted) setState(() => _refreshingStorage = false);
    }
  }

  Future<void> _watchMediaScan() async {
    if (_watchingMediaScan) return;
    _watchingMediaScan = true;
    try {
      while (mounted && _scanningMedia) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        final raw = await _channel.invokeMethod<String>('mediaIndexStatus');
        if (raw == null) continue;
        final status = Map<String, dynamic>.from(jsonDecode(raw) as Map);
        if (!mounted) return;
        setState(() {
          _mediaScanStatus = status;
          _scanningMedia = status['state'] == 'scanning';
        });
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _scanningMedia = false;
          _error = error.message ?? 'Could not read media scan progress.';
        });
      }
    } on FormatException {
      if (mounted) {
        setState(() {
          _scanningMedia = false;
          _error = 'The media scan returned an invalid status.';
        });
      }
    } finally {
      _watchingMediaScan = false;
    }
  }
  String? _formatScanTimestamp(dynamic value) {
    final milliseconds = value is num ? value.toInt() : int.tryParse(value?.toString() ?? '');
    if (milliseconds == null || milliseconds <= 0) return null;
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour < 12 ? 'AM' : 'PM';
    return '${date.day}/${date.month}/${date.year} · $hour:$minute $period';
  }
  Future<void> _saveMediaIndexSettings(
    Map<String, dynamic> nextSettings,
  ) async {
    if (_mediaIndexSettingsBusy) return;
    final previous = _mediaIndexSettings;
    setState(() {
      _mediaIndexSettingsBusy = true;
      _mediaIndexSettings = Map<String, dynamic>.from(nextSettings);
      _error = null;
    });
    try {
      final raw = await _channel.invokeMethod<String>(
        'updateMediaIndexSettings',
        {
          'enabled': nextSettings['enabled'] == true,
          'intervalMinutes':
              (nextSettings['interval_minutes'] as num?)?.toInt() ?? 60,
          'scanOnStartup': nextSettings['scan_on_startup'] != false,
          'scanOnStorageChange':
              nextSettings['scan_on_storage_change'] != false,
        },
      );
      if (raw == null) {
        throw PlatformException(
          code: 'SERVER_NOT_RUNNING',
          message:
              'Start the Host server before changing automatic indexing settings.',
        );
      }
      if (mounted) {
        setState(() {
          _mediaIndexSettings =
              Map<String, dynamic>.from(jsonDecode(raw) as Map);
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _mediaIndexSettings = previous;
        _error = error.message ?? 'Could not save media indexing settings.';
      });
    } on FormatException {
      if (mounted) setState(() {
        _mediaIndexSettings = previous;
        _error = 'The Host returned invalid media indexing settings.';
      });
    } finally {
      if (mounted) setState(() => _mediaIndexSettingsBusy = false);
    }
  }

  Future<void> _retryMediaIndex() async {
    if (_mediaRetryBusy || _scanningMedia || _busy) return;
    setState(() {
      _mediaRetryBusy = true;
      _error = null;
    });
    try {
      final raw = await _channel.invokeMethod<String>('retryMediaIndex');
      if (raw == null) {
        throw PlatformException(
          code: 'SERVER_NOT_RUNNING',
          message: 'Start the Host server before retrying media indexing.',
        );
      }
      final status = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (!mounted) return;
      setState(() {
        _mediaScanStatus = status;
        _scanningMedia = status['state'] == 'scanning';
      });
      if (_scanningMedia) unawaited(_watchMediaScan());
      unawaited(_refreshMediaLibrary());
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error =
          error.message ?? 'Could not retry failed media indexing work.');
    } on FormatException {
      if (mounted) setState(() =>
          _error = 'The Host returned invalid media retry status.');
    } finally {
      if (mounted) setState(() => _mediaRetryBusy = false);
    }
  }

  Future<void> _scanMediaAndFiles() async {
    if (_scanningMedia || _busy) return;
    setState(() {
      _scanningMedia = true;
      _error = null;
    });
    try {
      final initial = await _channel.invokeMethod<String>('refreshMediaIndex');
      if (initial != null && mounted) {
        final status = Map<String, dynamic>.from(jsonDecode(initial) as Map);
        setState(() {
          _mediaScanStatus = status;
          _scanningMedia = status['state'] == 'scanning';
        });
        // Poll only while this user-requested scan is active; no permanent timer.
        if (_scanningMedia) await _watchMediaScan();
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error =
          error.message ?? 'Could not start the media and file scan.');
    } on FormatException {
      if (mounted) setState(() => _error = 'The media scan returned an invalid status.');
    } finally {
      if (mounted) {
        setState(() => _scanningMedia = _mediaScanStatus['state'] == 'scanning');
      }
    }
  }

  Future<void> _saveServerUsername() async {\n    final username = _serverUsernameController.text.trim();\n    if (!RegExp(r'^[A-Za-z0-9._-]{3,32}
    final password = _serverPasswordController.text;
    if (password.length < 12) {
      setState(() => _error = 'Use at least 12 characters for the server password.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>(
        'setServerPassword',
        {'password': password},
      );
      _serverPasswordController.clear();
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Native server password saved securely.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not save server password.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }


  Future<void> _refreshMcpClients() async {
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      final raw = await _channel.invokeListMethod<dynamic>('mcpClientsList');
      if (!mounted) return;
      setState(() {
        _mcpClients = (raw ?? const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false);
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not load paired MCP clients.');
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _refreshMcpServerStatus() async {
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>('mcpServerStatus');
      if (!mounted || status == null) return;
      setState(() {
        _mcpServerStatus = status;
        _mcpServerEnabled = status['enabled'] == true;
        _mcpServerError = null;
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpServerError = error.message ?? 'Could not load MCP server status.');
    } on MissingPluginException {
      if (mounted) setState(() => _mcpServerError = 'MCP server controls are unavailable in this Host build.');
    }
  }

  Future<void> _setMcpServerEnabled(bool enabled) async {
    setState(() { _mcpServerBusy = true; _mcpServerError = null; });
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'mcpServerSetEnabled',
        {'enabled': enabled},
      );
      if (!mounted || status == null) return;
      setState(() {
        _mcpServerStatus = status;
        _mcpServerEnabled = status['enabled'] == true;
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpServerError = error.message ?? 'Could not update the MCP server.');
    } on MissingPluginException {
      if (mounted) setState(() => _mcpServerError = 'MCP server controls are unavailable in this Host build.');
    } finally {
      if (mounted) setState(() => _mcpServerBusy = false);
    }
  }

  Future<void> _showMcpToken(String token, {required String title}) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Copy this bearer token now. PocketLink will not show it again. Anyone holding it can act within the scopes granted to this client.'),
            const SizedBox(height: 12),
            SelectableText(token, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: token));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('MCP bearer token copied.'), behavior: SnackBarBehavior.floating),
                );
              }
            },
            child: const Text('Copy token'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _pairMcpClient() async {
    final labelController = TextEditingController();
    final scopes = <String>{'read'};
    final values = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: const Text('Pair MCP client'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: labelController,
                autofocus: true,
                maxLength: 48,
                decoration: const InputDecoration(labelText: 'Client name', hintText: 'Claude Desktop, Cursor, VS Code'),
              ),
              const SizedBox(height: 8),
              const Text('Grant only the access this client needs. Read is the recommended default.'),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: scopes.contains('read'),
                title: const Text('Read'),
                subtitle: const Text('Read-only device, media and runtime status.'),
                onChanged: (value) => updateDialog(() => value == true ? scopes.add('read') : scopes.remove('read')),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: scopes.contains('sensitive'),
                title: const Text('Sensitive'),
                subtitle: const Text('Eligible for sensitive actions after separate on-device approval.'),
                onChanged: (value) => updateDialog(() {
                  if (value == true) {
                    scopes.add('sensitive');
                  } else {
                    scopes.remove('sensitive');
                    scopes.remove('destructive');
                  }
                }),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: scopes.contains('destructive'),
                title: const Text('Destructive'),
                subtitle: const Text('Eligible for destructive actions, which still require fresh device confirmation.'),
                onChanged: (value) => updateDialog(() {
                  if (value == true) {
                    scopes.addAll({'sensitive', 'destructive'});
                  } else {
                    scopes.remove('destructive');
                  }
                }),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop({
                'label': labelController.text.trim(),
                'scopes': scopes.toList(),
              }),
              child: const Text('Review & pair'),
            ),
          ],
        ),
      ),
    );
    labelController.dispose();
    if (!mounted || values == null) return;
    final label = values['label'] as String? ?? '';
    final selectedScopes = (values['scopes'] as List<dynamic>? ?? const []).cast<String>();
    if (label.isEmpty || selectedScopes.isEmpty) {
      setState(() => _mcpClientsError = 'Enter a client name and select at least one scope.');
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Approve this client?'),
        content: Text('Pair "$label" with these permissions: ${selectedScopes.join(', ')}. The client receives a bearer token that grants this access.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Approve on this device')),
        ],
      ),
    );
    if (approved != true) return;
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      final paired = await _channel.invokeMapMethod<String, dynamic>('mcpClientPair', {
        'label': label,
        'scopes': selectedScopes,
        'approvedOnDevice': true,
      });
      final token = paired?['bearerToken']?.toString();
      if (token == null || token.isEmpty) throw StateError('The Host did not return a pairing token.');
      await _refreshMcpClients();
      await _refreshMcpServerStatus();
      await _showMcpToken(token, title: 'Client paired');
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not pair this MCP client.');
    } catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.toString());
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _rotateMcpClient(String clientId) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rotate client token?'),
        content: const Text('The current token will stop working immediately. You must update the client with the new token.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Rotate token')),
        ],
      ),
    );
    if (approved != true) return;
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('mcpClientRotate', {
        'clientId': clientId,
        'approvedOnDevice': true,
      });
      final token = result?['bearerToken']?.toString();
      if (token == null || token.isEmpty) throw StateError('The Host did not return a rotated token.');
      await _refreshMcpClients();
      await _showMcpToken(token, title: 'Client token rotated');
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not rotate the client token.');
    } catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.toString());
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _revokeMcpClient(String clientId) async {
    final matches = _mcpClients.where((item) => item['id'] == clientId).toList(growable: false);
    final client = matches.isEmpty ? null : matches.first;
    final label = client?['label']?.toString() ?? 'this client';
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke client access?'),
        content: Text('Revoke "$label"? Its bearer token will stop authenticating immediately.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Revoke')),
        ],
      ),
    );
    if (approved != true) return;
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      await _channel.invokeMethod<bool>('mcpClientRevoke', {'clientId': clientId});
      await _refreshMcpClients();
      await _refreshMcpServerStatus();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not revoke the client.');
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _copyAiModelsPath() async {
    await Clipboard.setData(ClipboardData(text: 'Internal storage/$_aiModelDirectory'));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('AI Models folder path copied.'), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _copyBridgeToken() async {
    final token = _token;
    if (token == null || token.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: token));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Backend bridge token copied.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _setAutoStartOnBoot(bool enabled) async {
    final previous = _autoStartOnBoot;
    setState(() {
      _autoStartOnBoot = enabled;
      _error = null;
    });
    try {
      await _channel.invokeMethod<bool>(
        'setAutoStartOnBoot',
        {'enabled': enabled},
      );
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _autoStartOnBoot = previous;
          _error = error.message ??
              'Could not save the automatic startup preference.';
        });
      }
    } finally {
      if (mounted) setState(() {});
    }
  }


  Future<void> _generateCloudflareSecret() async {
    final tunnelWasRunning = _cloudflareStatus['running'] == true ||
        _cloudflareStatus['connected'] == true;
    setState(() { _busy = true; _error = null; });
    try {
      final secret = await _channel.invokeMethod<String>('cloudflareGenerateSecret');
      if (secret == null || secret.isEmpty) throw StateError('The native host did not return a tunnel secret.');
      if (!mounted) return;
      setState(() {
        _cloudflareSecretController.text = secret;
        _cloudflareHasSecret = true;
        _obscureCloudflareSecret = false;
      });
      await _refreshCloudflareStatus();
      if (tunnelWasRunning && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Tunnel stopped because its secret changed. Update TUNNEL_SECRET in '
              'Cloudflare, then start the tunnel again.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not generate a Cloudflare tunnel secret.');
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCloudflareConfig() async {
    setState(() { _busy = true; _error = null; });
    try {
      final saved = await _channel.invokeMapMethod<String, dynamic>('cloudflareSaveConfig', {
        'workerUrl': _cloudflareUrlController.text.trim(),
        'secret': _cloudflareSecretController.text,
        'autoStart': _cloudflareAutoStart,
        'mode': _cloudflareMode,
      });
      _cloudflareSecretController.clear();
      _cloudflareHasSecret = saved?['hasSecret'] == true;
      await _refreshCloudflareStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cloudflare settings saved securely.'), behavior: SnackBarBehavior.floating),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not save Cloudflare settings.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshCloudflareStatus() async {
    final status = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetStatus');
    if (!mounted) return;
    setState(() => _cloudflareStatus = status ?? const {});
    if (_cloudflareStatus['state'] == 'CONNECTING' ||
        _cloudflareStatus['state'] == 'CONNECTED') {
      _watchCloudflareStatus();
    }
  }

  Future<void> _startCloudflareTunnel() async {
    final startedAt = DateTime.now();
    final correlationId = 'quick-connect-${startedAt.microsecondsSinceEpoch}';
    setState(() { _busy = true; _error = null; });
    unawaited(AppLogger.event(
      'cloudflare.quick_connect_start_requested',
      category: 'network',
      component: 'host_cloudflare',
      correlationId: correlationId,
      fields: {'mode': _cloudflareMode},
    ));
    try {
      final saved = await _channel.invokeMapMethod<String, dynamic>('cloudflareSaveConfig', {
        'workerUrl': _cloudflareUrlController.text.trim(),
        'secret': _cloudflareSecretController.text,
        'autoStart': _cloudflareAutoStart,
        'mode': _cloudflareMode,
      });
      _cloudflareSecretController.clear();
      _cloudflareHasSecret = saved?['hasSecret'] == true;
      await _channel.invokeMethod<bool>('cloudflareStart');      await _refreshCloudflareStatus();
      unawaited(AppLogger.event(
        'cloudflare.start_command_accepted',
        category: 'network',
        component: 'host_cloudflare',
        correlationId: correlationId,
        fields: {
          'mode': _cloudflareMode,
          'start_command_duration_ms': DateTime.now().difference(startedAt).inMilliseconds,
          'state': _cloudflareStatus['state']?.toString() ?? 'unknown',
        },
      ));
    } on PlatformException catch (error) {
      unawaited(AppLogger.warning(
        'Cloudflare start command failed',
        category: 'network',
        component: 'host_cloudflare',
        correlationId: correlationId,
        fields: {'mode': _cloudflareMode, 'error_code': error.code},
      ));
      if (mounted) setState(() => _error = error.message ?? 'Could not start the Cloudflare tunnel.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopCloudflareTunnel() async {
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod<bool>('cloudflareStop');
      await _refreshCloudflareStatus();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not stop the Cloudflare tunnel.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyCloudflareSecret() async {
    final secret = _cloudflareSecretController.text;
    if (secret.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: secret));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Tunnel secret copied. Set this as TUNNEL_SECRET in Cloudflare.'), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _copyCloudflareUrl() async {
    if (_cloudflareStatus['mode'] != _cloudflareMode) return;
    final current = _cloudflareStatus['publicUrl']?.toString() ?? '';
    final url = current.trim();
    if (url.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Public PocketLink login URL copied.'), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _requestBackgroundAccess() async {
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>('requestBackgroundAccess');
      await _refresh();
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _busy = false;
        _error = error.message ?? 'Could not open background activity settings.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestInternalStorageAccess() async {
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>('requestInternalStorageAccess');
      // Android opens its special-access settings page. Refresh after the user
      // returns; never assume the permission was granted just because settings opened.
      if (mounted) {
        setState(() {
          _error = 'Enable “Allow access to manage all files” for PocketLink, return here, then refresh status.';
          _busy = false;
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _busy = false;
        _error = error.message ?? 'Could not open Android storage permission settings.';
      });
    }
  }

  Future<void> _select(String volumeId) async {
    setState(() {
      _busy = true;
      _waitingForVolumeSelection = true;
      _error = null;
    });
    try {
      await _channel.invokeMethod<void>('selectVolume', {'volumeId': volumeId});
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _waitingForVolumeSelection = false;
        _busy = false;
        _error = error.message ?? 'Could not open Android storage picker.';
      });
    }
  }

  Future<void> _chooseStorageFolder() => _select(
        'usb-manual-${DateTime.now().microsecondsSinceEpoch.toRadixString(16).padLeft(16, '0').substring(0, 16)}',
      );

  Future<void> _start() async {
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>('start');
      for (var attempt = 0; attempt < 20; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final status = await _channel.invokeMapMethod<String, dynamic>('status');
        if (!mounted) return;
        if (status?['running'] == true || status?['error'] != null) {
          setState(() {
            _status = status ?? const {};
            _error = status?['error']?.toString();
          });
          return;
        }
      }
      if (mounted) {
        final status = await _channel.invokeMapMethod<String, dynamic>('status');
        setState(() {
          _status = status ?? const {};
          _error = 'Android storage service did not become ready. Check the app notification and try again.';
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not start local storage access.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod<bool>('stop');
      await _refresh();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not stop local storage access.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    if (PocketLinkNavigation.onHostBackRequested == _handleHostBackStep) {
      PocketLinkNavigation.onHostBackRequested = null;
    }
    WidgetsBinding.instance.removeObserver(this);\n    _serverUsernameController.dispose();\n    _serverPasswordController.dispose();
    _cloudflareUrlController.dispose();
    _cloudflareStatusTimer?.cancel();
    _cloudflareStatusTimer = null;
    _aiDownloadTimer?.cancel();
    _aiDownloadTimer = null;
    _watchingCloudflareStatus = false;
    _cloudflareSecretController.dispose();
    _sectionPageController.dispose();
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Widget _hostSettingsLinkCard(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: colors.onPrimaryContainer, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded),
            ],
          ),
        ),
      ),
    );
  }

  void _rememberHostLocation() {
    final current = (section: _selectedSectionIndex, service: _selectedServiceIndex);
    if (_hostNavigationHistory.isEmpty || _hostNavigationHistory.last != current) {
      _hostNavigationHistory.add(current);
    }
  }

  bool _handleHostBackStep() {
    if (_hostNavigationHistory.isEmpty) return false;
    final previous = _hostNavigationHistory.removeLast();
    setState(() {
      _selectedSectionIndex = previous.section;
      _selectedServiceIndex = previous.service;
    });
    if (_sectionPageController.hasClients &&
        (_sectionPageController.page?.round() ?? _selectedSectionIndex) != previous.section) {
      _sectionPageController.animateToPage(
        previous.section,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    return true;
  }

  void _refreshServiceData(int index) {
    if (index == 2) {
      unawaited(_refreshMediaLibrary());
    } else if (index == 3) {
      unawaited(_refreshAiModels());
      unawaited(_refreshAiRuntime());
      unawaited(_refreshAiDownloadJobs());
    } else if (index == 5) {
      unawaited(_refreshRemoteAccess());
    } else if (index == 6) {
      unawaited(_refreshMcpClients());
      unawaited(_refreshMcpServerStatus());
    }
  }

  void _selectService(int index) {
    if (_selectedSectionIndex != 1 || _selectedServiceIndex == index) return;
    _rememberHostLocation();
    setState(() => _selectedServiceIndex = index);
    _refreshServiceData(index);
  }

  /// Opens a module directly while recording only the screen the user came
  /// from. Avoids inserting an intermediate Modules entry into Back history.
  void _navigateToService(int index) {
    if (_selectedSectionIndex == 1) {
      _selectService(index);
      return;
    }
    _rememberHostLocation();
    setState(() {
      _selectedSectionIndex = 1;
      _selectedServiceIndex = index;
    });
    if (_sectionPageController.hasClients) {
      _sectionPageController.animateToPage(
        1,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
    _refreshServiceData(index);
  }

  Widget _serviceDestinationCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required String status,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 142),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(icon, color: colors.primary, size: 23),
                const Spacer(),
                Icon(Icons.arrow_outward_rounded, size: 17, color: colors.onSurfaceVariant),
              ]),
              const SizedBox(height: 12),
              Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.3)),
              const Spacer(),
              const SizedBox(height: 8),
              Text(status, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.primary, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  void _handleHostBack() {
    // Host owns its internal navigation before yielding to its parent route.
    if (_handleHostBackStep()) return;
    final onHome = widget.onHome;
    if (onHome != null) {
      onHome();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      // PopScope deliberately blocks the automatic route pop. This explicit
      // pop is only reached after the Host's internal history is exhausted.
      navigator.pop();
    } else {
      PocketLinkAppBar.goToDashboard(context);
    }
  }

  String _serviceTitle(int index) => switch (index) {
        0 => 'Server Setup',
        2 => 'Media Library',
        3 => 'Local AI',
        4 => 'Storage Manager',
        5 => 'Remote Access',
        6 => 'MCP Integration',
        7 => 'Files & Storage',
        _ => 'Server Setup',
      };

  void _selectHostSection(int index) {
    if (_selectedSectionIndex == index) {
      if (index == 1 && _selectedServiceIndex >= 0) {
        final modulesDirectory = (section: 1, service: -1);
        final directoryIndex = _hostNavigationHistory.lastIndexOf(modulesDirectory);
        if (directoryIndex >= 0) {
          _hostNavigationHistory.removeRange(
            directoryIndex,
            _hostNavigationHistory.length,
          );
        }
        setState(() => _selectedServiceIndex = -1);
      }
      return;
    }
    _rememberHostLocation();
    setState(() {
      _selectedSectionIndex = index;
      if (index != 1) _selectedServiceIndex = -1;
    });
    _sectionPageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final legacySelected = (_status['usb1'] != null && _status['usb1'] != 'Not selected') ||
        (_status['usb2'] != null && _status['usb2'] != 'Not selected');
    final running = _status['running'] == true;
    final internalGranted = _status['internalStorageGranted'] == true;
    final backgroundGranted = _status['backgroundAccessGranted'] == true;
    final selectedVolumeCount = _discoveredVolumes.where((v) => v['selected'] == true).length;
    final storageAccessReady = internalGranted || legacySelected || selectedVolumeCount > 0;
    final requiredAccessReady = _statusLoaded && storageAccessReady;
    final canStart = (_token?.isNotEmpty ?? false) || _serverPasswordConfigured;
    final skippedScanItems = (_mediaScanStatus['skipped'] as num?)?.toInt() ?? 0;
    final completedScanAt = _formatScanTimestamp(_mediaScanStatus['last_completed_at']);

    final apiRunning = _status['apiRunning'] == true;
    final bridgeRunning = _status['bridgeRunning'] == true;
    final hostSetupReady = _statusLoaded &&
        running &&
        apiRunning &&
        bridgeRunning &&
        _serverPasswordConfigured &&
        storageAccessReady;
    final detectedVolumeCount = _discoveredVolumes.length;
    final usbStatus = selectedVolumeCount > 0
        ? '$selectedVolumeCount ready'
        : legacySelected
            ? 'Legacy volume selected'
            : detectedVolumeCount > 0
                ? '$detectedVolumeCount detected · access needed'
                : 'Not connected';

    String statusCheckedLabel() {
      final checkedAt = _lastStatusRefreshAt;
      if (checkedAt == null) return 'Status has not been checked yet';
      final date = checkedAt.toLocal();
      final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
      final minute = date.minute.toString().padLeft(2, '0');
      final period = date.hour < 12 ? 'AM' : 'PM';
      return 'Updated ${date.day}/${date.month} · $hour:$minute $period';
    }

    final hostSections = <Widget>[
      const HostDeviceIntroCard(),
      const SizedBox(height: 14),
      HostStatusCard(
        statusLoaded: _statusLoaded,
        running: running,
        apiRunning: apiRunning,
        serverPasswordConfigured: _serverPasswordConfigured,
        bridgeRunning: bridgeRunning,
        internalGranted: internalGranted,
        storageReady: storageAccessReady,
        removableStorageReady: legacySelected || selectedVolumeCount > 0,
        usbStatus: usbStatus,
        selectedVolumeCount: selectedVolumeCount,
        detectedVolumeCount: detectedVolumeCount,
        refreshing: _refreshingStatus,
        busy: _busy,
        statusCheckedLabel: statusCheckedLabel(),
        onRefresh: _refreshDeviceStatus,
      ),
      const SizedBox(height: 14),
      HostQuickActionsCard(
        onManageStorage: () { _navigateToService(4); },
        onSecuritySettings: () { _navigateToService(0); },
      ),
      const SizedBox(height: 14),
      DiagnosticsGuidanceCard(
        onOpen: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DiagnosticsScreen(),
          ),
        ),
      ),
    ];
    final networkSettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Network & Remote Access',
        subtitle: 'Cloudflare tunnel controls are grouped under Modules → Remote Access.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.public_rounded,
        title: 'Remote access and connection',
        subtitle: 'Open tunnel configuration, connection mode and tunnel status.',
        onTap: () {
          _navigateToService(5);
        },
      ),
    ];
    final securitySettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Security & Access',
        subtitle: 'Manage Host authentication without duplicating its module controls.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.shield_outlined,
        title: 'Server authentication',
        subtitle: 'Set or update the Host password in Modules → Server Setup.',
        onTap: () { _navigateToService(0); },
      ),
    ];
    final supportSettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Diagnostics & Logs',
        subtitle: 'Inspect Host errors and export diagnostic information.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.article_outlined,
        title: 'Logs & diagnostics',
        subtitle: 'View native logs, Host diagnostics and troubleshooting details.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen()),
        ),
      ),
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'About PocketLink Host',
        subtitle: 'Application version, licenses and developer information.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.info_outline_rounded,
        title: 'About PocketLink',
        subtitle: 'Version, open-source licenses and credits.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const AboutScreen()),
        ),
      ),
    ];
    final permissionSections = <Widget>[
      const SizedBox(height: 24),
      HostDevicePermissionsCard(
        statusLoaded: _statusLoaded,
        requiredAccessReady: requiredAccessReady,
        internalGranted: internalGranted,
        backgroundGranted: backgroundGranted,
        busy: _busy,
        refreshingStatus: _refreshingStatus,
        onRequestInternalStorageAccess: _requestInternalStorageAccess,
        onRequestBackgroundAccess: _requestBackgroundAccess,
        onRefresh: _refreshDeviceStatus,
      ),
    ];
    final feedbackSections = <Widget>[
      HostActionFeedbackSection(busy: _busy, error: _error),
    ];
    final cloudflareSections = <Widget>[
      const SizedBox(height: 18),
      HostCloudflareTunnelCard(
        workerUrlController: _cloudflareUrlController,
        secretController: _cloudflareSecretController,
        mode: _cloudflareMode,
        configured: _cloudflareHasSecret,
        autoStart: _cloudflareAutoStart,
        obscureSecret: _obscureCloudflareSecret,
        busy: _busy,
        status: _cloudflareStatus,
        onModeChanged: (value) => setState(() => _cloudflareMode = value),
        onAutoStartChanged: (value) => setState(() => _cloudflareAutoStart = value),
        onToggleSecretVisibility: () => setState(
          () => _obscureCloudflareSecret = !_obscureCloudflareSecret,
        ),
        onGenerateSecret: _generateCloudflareSecret,
        onSave: _saveCloudflareConfig,
        onStart: _startCloudflareTunnel,
        onStop: _stopCloudflareTunnel,
        onCopySecret: _copyCloudflareSecret,
        onCopyUrl: _copyCloudflareUrl,
      ),
    ];

    final serviceDashboard = <Widget>[
      const SizedBox(height: 18),
      const HostSetupSectionTitle(
        title: 'Modules',
        subtitle: 'Manage PocketLink Host capabilities independently.',
      ),
      const SizedBox(height: 12),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            mainAxisExtent: 164,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _serviceDestinationCard(
                icon: Icons.tune_rounded,
                title: 'Server Setup',
                subtitle: 'Readiness, authentication and server control',
                status: !_statusLoaded
                    ? 'Checking'
                    : hostSetupReady
                        ? 'Ready'
                        : 'Needs attention',
                onTap: () => _selectService(0),
              ),
              _serviceDestinationCard(
                icon: Icons.folder_rounded,
                title: 'Files & Storage',
                subtitle: 'Media Library and storage access',
                status: '2 services',
                onTap: () => _selectService(7),
              ),
              _serviceDestinationCard(
                icon: Icons.psychology_alt_outlined,
                title: 'Local AI',
                subtitle: 'GGUF models and inference runtime',
                status: _aiModels.isEmpty ? 'Model manager' : '${_aiModels.length} models',
                onTap: () => _selectService(3),
              ),
              _serviceDestinationCard(
                icon: Icons.public_rounded,
                title: 'Remote Access',
                subtitle: 'Cloudflare and private network access',
                status: _cloudflareStatus['state']?.toString() ?? 'Check status',
                onTap: () => _selectService(5),
              ),
              _serviceDestinationCard(
                icon: Icons.hub_outlined,
                title: 'MCP Integration',
                subtitle: 'Pair compatible clients and manage scopes',
                status: _mcpServerEnabled ? 'Enabled' : 'Optional integration',
                onTap: () => _selectService(6),
              ),
            ],
          ),
        ),
      ),
    ];

    final setupSections = <Widget>[
      const SizedBox(height: 18),
      const HostSetupSectionTitle(
        title: 'Setup',
        subtitle: 'Configure required Host access and optional integrations.',
      ),
      const SizedBox(height: 12),
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(
            hostSetupReady ? Icons.check_circle_rounded : Icons.tune_rounded,
            color: hostSetupReady
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Server setup', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 3),
            Text(
              !_statusLoaded ? 'Checking current configuration…'
                  : !storageAccessReady ? 'Storage access needs attention'
                  : !_serverPasswordConfigured ? 'Set a password to protect client access'
                  : !running || !apiRunning ? 'Native server API is not running'
                  : !bridgeRunning ? 'File Bridge is unavailable'
                  : 'Core server and storage checks are ready',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ])),
          IconButton(
            tooltip: 'Refresh setup status',
            onPressed: _refreshingStatus || _busy ? null : _refreshDeviceStatus,
            icon: _refreshingStatus
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ]),
      ),
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Icon(
              bridgeRunning ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
              color: bridgeRunning
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            const Expanded(child: Text('File Bridge')),
            Text(
              !_statusLoaded ? 'Checking' : bridgeRunning ? 'Available' : 'Unavailable',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: bridgeRunning
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ],
        ),
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-storage-permissions'),
        leading: const Icon(Icons.storage_rounded),
        title: const Text('Storage & Permissions'),
        subtitle: Text(!_statusLoaded ? 'Checking Android access'
            : storageAccessReady ? 'Storage location and required access are ready'
            : 'Choose storage and grant required access'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Storage permissions, connected drives and folder locations are managed together in Files & Storage.',
              ),
            ),
            _hostSettingsLinkCard(
              context, icon: Icons.storage_rounded, title: 'Open Storage Manager',
              subtitle: 'Grant internal access and manage USB, SD and folder locations.',
              onTap: () { _navigateToService(4); },
            ),
          ]),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-security'),
        leading: const Icon(Icons.shield_outlined),
        title: const Text('Security & Authentication'),
        subtitle: Text(_serverPasswordConfigured ? 'Native server password configured' : 'Server password setup required'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: PageStorage(
            bucket: PageStorageBucket(),
            child: HostServerPasswordCard(
              controller: _serverPasswordController,
              usernameController: _serverUsernameController,
              onSaveUsername: _saveServerUsername,
              configured: _serverPasswordConfigured,
              busy: _busy, obscurePassword: _obscureServerPassword,
              onToggleVisibility: () => setState(() => _obscureServerPassword = !_obscureServerPassword),
              onSave: _saveServerPassword,
            ),
          ),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-server-control'),
        leading: const Icon(Icons.power_settings_new_rounded),
        title: const Text('Server Control'),
        subtitle: Text(!_statusLoaded ? 'Checking Host status…' : running && apiRunning ? 'Server is running' : 'Server is stopped or not ready'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: HostStorageServiceCard(
            running: running,
            statusLoaded: _statusLoaded,
            canStart: canStart,
            busy: _busy,
            onStart: _start,
            onStop: _stop,
          ),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-startup'),
        leading: const Icon(Icons.restart_alt_rounded),
        title: const Text('Startup'),
        subtitle: Text(
          !_statusLoaded
              ? 'Checking startup preference'
              : _autoStartOnBoot
                  ? 'Automatic startup is enabled'
                  : 'Automatic startup is disabled',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: Theme.of(context)
                      .colorScheme
                      .outlineVariant
                      .withValues(alpha: 0.35),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SwitchListTile(
                secondary: const Icon(Icons.restart_alt_rounded),
                title: const Text('Start server on device boot'),
                subtitle: const Text(
                  'Automatically start PocketLink after this phone restarts. '
                  'Android or device battery settings may restrict background startup.',
                ),
                value: _autoStartOnBoot,
                onChanged:
                    _statusLoaded && !_busy ? _setAutoStartOnBoot : null,
              ),
            ),
          ),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-network'),
        leading: const Icon(Icons.public_rounded),
        title: const Text('Network & Remote Access'),
        subtitle: Text(_cloudflareHasSecret ? 'Remote access configuration saved' : 'Optional · local server works without a tunnel'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: _hostSettingsLinkCard(
            context, icon: Icons.cloud_outlined, title: 'Configure remote access',
            subtitle: 'Manage Cloudflare Tunnel and private-network access in Modules.',
            onTap: () { _navigateToService(5); },
          ),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-integrations'),
        leading: const Icon(Icons.hub_outlined),
        title: const Text('MCP & Integrations'),
        subtitle: Text(_mcpServerEnabled ? 'MCP server enabled' : 'Optional · connect compatible clients'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: _hostSettingsLinkCard(
            context, icon: Icons.hub_outlined, title: 'Manage MCP integration',
            subtitle: 'Configure the MCP server, pair external clients and manage access scopes.',
            onTap: () { _navigateToService(6); },
          ),
        )],
      ),
      const SizedBox(height: 12),
    ];

    List<Widget> serviceDetailSections() {
      switch (_selectedServiceIndex) {
        case 0: return [...setupSections];
        case 2: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'Media Library', subtitle: 'Index photos, videos, music and searchable files.'),
          const SizedBox(height: 10),
          HostMediaScanCard(status: _mediaScanStatus, scanning: _scanningMedia, skippedItems: skippedScanItems,
            completedAt: completedScanAt, busy: _busy, onScan: _scanMediaAndFiles,
            settings: _mediaIndexSettings,
            settingsBusy: _mediaIndexSettingsBusy,
            settingsAvailable: apiRunning,
            onSettingsChanged: _saveMediaIndexSettings,
          ),
          const SizedBox(height: 12),
          HostMediaSourcesCard(
            sources: _mediaSources,
            busy: _mediaSourcesBusy,            available: apiRunning,
            error: _mediaSourcesError,
            onSourceEnabledChanged: (volume, enabled) =>
                _configureMediaIndexSource(volume: volume, enabled: enabled),
            onExcludedPathChanged: (volume, path, excluded) =>
                _configureMediaIndexSource(
                  volume: volume,
                  excludedPath: path,
                  excluded: excluded,
                ),
          ),
          const SizedBox(height: 12),
          HostMediaLibraryOverviewCard(status: _mediaScanStatus),
          const SizedBox(height: 12),
          const HostMediaMetadataCard(),
          const SizedBox(height: 12),
          HostMediaLibraryIssuesCard(
            status: _mediaScanStatus,
            retryBusy: _mediaRetryBusy,
            scanning: _scanningMedia,
            onRetry: _retryMediaIndex,
          ),
        ];
        case 3: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'Local AI', subtitle: 'Manage GGUF models and the on-device inference runtime.'),
          const SizedBox(height: 10),
          HostAiModelManagerCard(models: _aiModels, downloadJobs: _aiDownloadJobs, runtime: _aiRuntime, busy: _aiModelsBusy, error: _aiModelsError,
            onRefresh: _refreshAiModels, onImport: _importAiModel, onDownload: _downloadAiModel,
            onDownloadCatalog: _downloadCatalogAiModel, onExport: _exportAiModel, onLoad: _loadAiModel, onUnload: _unloadAiModel,
            contextSize: _aiContextSize,
            threads: _aiThreads,
            maxThreads: _aiMaxThreads,
            onContextSizeChanged: (value) =>
                unawaited(_saveAiRuntimeSettings(contextSize: value)),
            onThreadsChanged: (value) =>
                unawaited(_saveAiRuntimeSettings(threads: value)),
          ),
          const SizedBox(height: 18),
          HostStorageOverviewCard(internalAccessGranted: internalGranted, statusLoaded: _statusLoaded, modelDirectory: _aiModelDirectory,
            models: _aiModels, modelInventoryLoaded: _aiModelInventoryLoaded, onCopyPath: _copyAiModelsPath),
        ];
        case 4: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(
            title: 'Storage Manager',
            subtitle: 'Manage internal access, connected drives and approved storage folders.',
          ),
          ...permissionSections,
          HostExternalStorageSection(volumes: _discoveredVolumes, statusLoaded: _statusLoaded, selectedVolumeCount: selectedVolumeCount,
            detectedVolumeCount: detectedVolumeCount, busy: _busy, refreshing: _refreshingStorage,
            onRefresh: _refreshStorage, onChooseFolder: _chooseStorageFolder, onSelectVolume: _select),
        ];
        case 7: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(
            title: 'Files & Storage',
            subtitle: 'Manage file serving, media indexing and connected storage.',
          ),
          const SizedBox(height: 12),
          GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            mainAxisExtent: 164,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _serviceDestinationCard(
                icon: Icons.perm_media_outlined,
                title: 'Media Library',
                subtitle: 'Index and manage searchable media',
                status: _scanningMedia ? 'Indexing' : 'Manage index',
                onTap: () => _selectService(2),
              ),
              _serviceDestinationCard(
                icon: Icons.storage_rounded,
                title: 'Storage Manager',
                subtitle: 'Manage internal, USB, SD and folder access',
                status: !_statusLoaded
                    ? 'Checking'
                    : selectedVolumeCount > 0
                        ? '$selectedVolumeCount volume(s) ready'
                        : (internalGranted ? 'Internal storage ready' : 'Access setup'),
                onTap: () => _selectService(4),
              ),
            ],
          ),
        ];
        case 5: return [...cloudflareSections];
        case 6: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'MCP Integration',
            subtitle: 'Connect any MCP-compatible client. This is not limited to a particular AI provider.'),
          const SizedBox(height: 10),
          HostMcpClientsCard(clients: _mcpClients, busy: _mcpClientsBusy, error: _mcpClientsError,
            serverEnabled: _mcpServerEnabled,
            serverAddresses: (_mcpServerStatus['tailscaleAddresses'] as List<dynamic>? ?? const [])
              .map((address) => address.toString()).where((address) => address.isNotEmpty).toList(growable: false),
            serverBusy: _mcpServerBusy, serverError: _mcpServerError, onServerEnabledChanged: _setMcpServerEnabled,
            onRefresh: _refreshMcpClients, onPair: _pairMcpClient, onRotate: _rotateMcpClient, onRevoke: _revokeMcpClient),
          const SizedBox(height: 20),
          const HostSetupSectionTitle(title: 'Backend bridge', subtitle: 'Authentication for the Termux backend to access Android storage.'),
          const SizedBox(height: 10),
          HostBackendBridgeTokenCard(token: _token, statusLoaded: _statusLoaded, obscureToken: _obscureBridgeToken,
            onToggleVisibility: () => setState(() => _obscureBridgeToken = !_obscureBridgeToken), onCopy: _copyBridgeToken),
        ];
        default: return [...serviceDashboard];
      }
    }

    Widget sectionList(BuildContext layoutContext, String storageKey, List<Widget> sections) => ListView(
      key: PageStorageKey<String>(storageKey),
      padding: EdgeInsets.fromLTRB(
        18,
        12,
        18,
        LayoutInsetsScope.of(layoutContext).bottomClearance,
      ),
      children: sections,
    );

    final activeMiniPlayer =
        LayoutInsetsScope.maybeOf(context)?.hasActiveMiniPlayer ?? false;
    final bottomSystemInset = MediaQuery.paddingOf(context).bottom;
    return PopScope<void>(
      // Android system Back must unwind Host's own A→B→C history before the
      // containing Connection or Home route is allowed to close.
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        // A root-navigator PopupRoute (for example the app-bar glass menu)
        // can be dismissed while this Host page remains underneath it.
        // PopScope must not interpret that overlay dismissal as a Host Back.
        if (!didPop && ModalRoute.of(context)?.isCurrent == true) {
          _handleHostBack();
        }
      },
      child: PocketLinkScaffold(
      hasFloatingNavBar: true,
      hasActiveMiniPlayer: activeMiniPlayer,
      child: Scaffold(
      resizeToAvoidBottomInset: true,
      extendBody: true,
      appBar: PocketLinkAppBar(
        title: const Text('Host PocketLink'),
        onHome: widget.onHome,
        showHome: false,
        leadingWidth: 54,
        leading: Padding(
          padding: const EdgeInsets.only(left: 16),
          child: SizedBox.square(
            dimension: 38,
            child: GlassCircleButton(
              tooltip: 'Back',
              onPressed: _handleHostBack,
              child: const Icon(Icons.arrow_back_rounded, size: 18),
            ),
          ),
        ),
        actions: [
          PocketLinkAppBarAction(
            label: widget.onHome == null ? 'Return to Login' : 'Return to Client / Home',
            icon: Icons.home_rounded,
            onPressed: widget.onHome ?? () => Navigator.of(context, rootNavigator: true).pop(),
          ),
        ],
      ),

      body: Builder(
        builder: (layoutContext) => PageView(
        controller: _sectionPageController,
        onPageChanged: (index) {
          if (_selectedSectionIndex != index) {
            _rememberHostLocation();
            setState(() {
              _selectedSectionIndex = index;
              if (index != 1) _selectedServiceIndex = -1;
            });
          }
        },
        children: [
          sectionList(layoutContext, 'host-overview', [
            ...hostSections,
          ]),
          sectionList(
            layoutContext,
            _selectedServiceIndex < 0
                ? 'host-modules'
                : 'host-module-detail-$_selectedServiceIndex',
            [
              if (_selectedServiceIndex < 0)
                ...serviceDashboard
              else ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Row(children: [
                    IconButton(
                      tooltip: 'Back to Modules',
                      onPressed: _handleHostBack,
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _serviceTitle(_selectedServiceIndex),
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ]),
                ),
                ...feedbackSections,
                ...serviceDetailSections(),
              ],
            ],
          ),
          sectionList(layoutContext, 'host-settings', [
            ...networkSettingsSections,
            ...securitySettingsSections,
            ...supportSettingsSections,
          ]),

        ],
      ),
      ),
      bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
          ? null
          : SizedBox(
        height: 64 + bottomSystemInset + 12,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, bottomSystemInset + 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: SizedBox(
                key: const ValueKey<String>('host-section-dock'),
                height: 64,
                width: double.infinity,
                child: SmokedGlassSurface(
                  radius: BorderRadius.circular(34),
                  child: Row(
                    children: [
                      HostSectionDestination(
                        icon: Icons.dashboard_outlined,
                        selectedIcon: Icons.dashboard_rounded,
                        label: 'Overview',
                        selected: _selectedSectionIndex == 0,
                        onTap: () => _selectHostSection(0),
                      ),
                      HostSectionDestination(
                        icon: Icons.grid_view_outlined,
                        selectedIcon: Icons.grid_view_rounded,
                        label: 'Modules',
                        selected: _selectedSectionIndex == 1,
                        onTap: () => _selectHostSection(1),
                      ),
                      HostSectionDestination(
                        icon: Icons.settings_outlined,
                        selectedIcon: Icons.settings_rounded,
                        label: 'Settings',
                        selected: _selectedSectionIndex == 2,
                        onTap: () => _selectHostSection(2),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      ),
      ),
    );
  }
}).hasMatch(username)) {\n      setState(() => _error = 'Username must be 3–32 characters and use only letters, numbers, dots, underscores or hyphens.');\n      return;\n    }\n    setState(() { _busy = true; _error = null; });\n    try {\n      await _channel.invokeMethod<bool>('setServerUsername', {'username': username});\n      _serverUsernameController.text = username;\n      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Server username saved. Existing sessions may need to sign in again.'), behavior: SnackBarBehavior.floating));\n    } on PlatformException catch (error) {\n      if (mounted) setState(() => _error = error.message ?? 'Could not save server username.');\n    } finally {\n      if (mounted) setState(() => _busy = false);\n    }\n  }\n\n  Future<void> _saveServerPassword() async {
    final password = _serverPasswordController.text;
    if (password.length < 12) {
      setState(() => _error = 'Use at least 12 characters for the server password.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>(
        'setServerPassword',
        {'password': password},
      );
      _serverPasswordController.clear();
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Native server password saved securely.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not save server password.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }


  Future<void> _refreshMcpClients() async {
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      final raw = await _channel.invokeListMethod<dynamic>('mcpClientsList');
      if (!mounted) return;
      setState(() {
        _mcpClients = (raw ?? const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false);
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not load paired MCP clients.');
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _refreshMcpServerStatus() async {
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>('mcpServerStatus');
      if (!mounted || status == null) return;
      setState(() {
        _mcpServerStatus = status;
        _mcpServerEnabled = status['enabled'] == true;
        _mcpServerError = null;
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpServerError = error.message ?? 'Could not load MCP server status.');
    } on MissingPluginException {
      if (mounted) setState(() => _mcpServerError = 'MCP server controls are unavailable in this Host build.');
    }
  }

  Future<void> _setMcpServerEnabled(bool enabled) async {
    setState(() { _mcpServerBusy = true; _mcpServerError = null; });
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'mcpServerSetEnabled',
        {'enabled': enabled},
      );
      if (!mounted || status == null) return;
      setState(() {
        _mcpServerStatus = status;
        _mcpServerEnabled = status['enabled'] == true;
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpServerError = error.message ?? 'Could not update the MCP server.');
    } on MissingPluginException {
      if (mounted) setState(() => _mcpServerError = 'MCP server controls are unavailable in this Host build.');
    } finally {
      if (mounted) setState(() => _mcpServerBusy = false);
    }
  }

  Future<void> _showMcpToken(String token, {required String title}) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Copy this bearer token now. PocketLink will not show it again. Anyone holding it can act within the scopes granted to this client.'),
            const SizedBox(height: 12),
            SelectableText(token, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontFamily: 'monospace')),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: token));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('MCP bearer token copied.'), behavior: SnackBarBehavior.floating),
                );
              }
            },
            child: const Text('Copy token'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _pairMcpClient() async {
    final labelController = TextEditingController();
    final scopes = <String>{'read'};
    final values = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: const Text('Pair MCP client'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: labelController,
                autofocus: true,
                maxLength: 48,
                decoration: const InputDecoration(labelText: 'Client name', hintText: 'Claude Desktop, Cursor, VS Code'),
              ),
              const SizedBox(height: 8),
              const Text('Grant only the access this client needs. Read is the recommended default.'),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: scopes.contains('read'),
                title: const Text('Read'),
                subtitle: const Text('Read-only device, media and runtime status.'),
                onChanged: (value) => updateDialog(() => value == true ? scopes.add('read') : scopes.remove('read')),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: scopes.contains('sensitive'),
                title: const Text('Sensitive'),
                subtitle: const Text('Eligible for sensitive actions after separate on-device approval.'),
                onChanged: (value) => updateDialog(() {
                  if (value == true) {
                    scopes.add('sensitive');
                  } else {
                    scopes.remove('sensitive');
                    scopes.remove('destructive');
                  }
                }),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: scopes.contains('destructive'),
                title: const Text('Destructive'),
                subtitle: const Text('Eligible for destructive actions, which still require fresh device confirmation.'),
                onChanged: (value) => updateDialog(() {
                  if (value == true) {
                    scopes.addAll({'sensitive', 'destructive'});
                  } else {
                    scopes.remove('destructive');
                  }
                }),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop({
                'label': labelController.text.trim(),
                'scopes': scopes.toList(),
              }),
              child: const Text('Review & pair'),
            ),
          ],
        ),
      ),
    );
    labelController.dispose();
    if (!mounted || values == null) return;
    final label = values['label'] as String? ?? '';
    final selectedScopes = (values['scopes'] as List<dynamic>? ?? const []).cast<String>();
    if (label.isEmpty || selectedScopes.isEmpty) {
      setState(() => _mcpClientsError = 'Enter a client name and select at least one scope.');
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Approve this client?'),
        content: Text('Pair "$label" with these permissions: ${selectedScopes.join(', ')}. The client receives a bearer token that grants this access.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Approve on this device')),
        ],
      ),
    );
    if (approved != true) return;
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      final paired = await _channel.invokeMapMethod<String, dynamic>('mcpClientPair', {
        'label': label,
        'scopes': selectedScopes,
        'approvedOnDevice': true,
      });
      final token = paired?['bearerToken']?.toString();
      if (token == null || token.isEmpty) throw StateError('The Host did not return a pairing token.');
      await _refreshMcpClients();
      await _refreshMcpServerStatus();
      await _showMcpToken(token, title: 'Client paired');
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not pair this MCP client.');
    } catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.toString());
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _rotateMcpClient(String clientId) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rotate client token?'),
        content: const Text('The current token will stop working immediately. You must update the client with the new token.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Rotate token')),
        ],
      ),
    );
    if (approved != true) return;
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('mcpClientRotate', {
        'clientId': clientId,
        'approvedOnDevice': true,
      });
      final token = result?['bearerToken']?.toString();
      if (token == null || token.isEmpty) throw StateError('The Host did not return a rotated token.');
      await _refreshMcpClients();
      await _showMcpToken(token, title: 'Client token rotated');
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not rotate the client token.');
    } catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.toString());
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _revokeMcpClient(String clientId) async {
    final matches = _mcpClients.where((item) => item['id'] == clientId).toList(growable: false);
    final client = matches.isEmpty ? null : matches.first;
    final label = client?['label']?.toString() ?? 'this client';
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke client access?'),
        content: Text('Revoke "$label"? Its bearer token will stop authenticating immediately.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Revoke')),
        ],
      ),
    );
    if (approved != true) return;
    setState(() { _mcpClientsBusy = true; _mcpClientsError = null; });
    try {
      await _channel.invokeMethod<bool>('mcpClientRevoke', {'clientId': clientId});
      await _refreshMcpClients();
      await _refreshMcpServerStatus();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _mcpClientsError = error.message ?? 'Could not revoke the client.');
    } finally {
      if (mounted) setState(() => _mcpClientsBusy = false);
    }
  }

  Future<void> _copyAiModelsPath() async {
    await Clipboard.setData(ClipboardData(text: 'Internal storage/$_aiModelDirectory'));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('AI Models folder path copied.'), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _copyBridgeToken() async {
    final token = _token;
    if (token == null || token.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: token));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Backend bridge token copied.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _setAutoStartOnBoot(bool enabled) async {
    final previous = _autoStartOnBoot;
    setState(() {
      _autoStartOnBoot = enabled;
      _error = null;
    });
    try {
      await _channel.invokeMethod<bool>(
        'setAutoStartOnBoot',
        {'enabled': enabled},
      );
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _autoStartOnBoot = previous;
          _error = error.message ??
              'Could not save the automatic startup preference.';
        });
      }
    } finally {
      if (mounted) setState(() {});
    }
  }


  Future<void> _generateCloudflareSecret() async {
    final tunnelWasRunning = _cloudflareStatus['running'] == true ||
        _cloudflareStatus['connected'] == true;
    setState(() { _busy = true; _error = null; });
    try {
      final secret = await _channel.invokeMethod<String>('cloudflareGenerateSecret');
      if (secret == null || secret.isEmpty) throw StateError('The native host did not return a tunnel secret.');
      if (!mounted) return;
      setState(() {
        _cloudflareSecretController.text = secret;
        _cloudflareHasSecret = true;
        _obscureCloudflareSecret = false;
      });
      await _refreshCloudflareStatus();
      if (tunnelWasRunning && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Tunnel stopped because its secret changed. Update TUNNEL_SECRET in '
              'Cloudflare, then start the tunnel again.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not generate a Cloudflare tunnel secret.');
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCloudflareConfig() async {
    setState(() { _busy = true; _error = null; });
    try {
      final saved = await _channel.invokeMapMethod<String, dynamic>('cloudflareSaveConfig', {
        'workerUrl': _cloudflareUrlController.text.trim(),
        'secret': _cloudflareSecretController.text,
        'autoStart': _cloudflareAutoStart,
        'mode': _cloudflareMode,
      });
      _cloudflareSecretController.clear();
      _cloudflareHasSecret = saved?['hasSecret'] == true;
      await _refreshCloudflareStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Cloudflare settings saved securely.'), behavior: SnackBarBehavior.floating),
        );
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not save Cloudflare settings.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshCloudflareStatus() async {
    final status = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetStatus');
    if (!mounted) return;
    setState(() => _cloudflareStatus = status ?? const {});
    if (_cloudflareStatus['state'] == 'CONNECTING' ||
        _cloudflareStatus['state'] == 'CONNECTED') {
      _watchCloudflareStatus();
    }
  }

  Future<void> _startCloudflareTunnel() async {
    final startedAt = DateTime.now();
    final correlationId = 'quick-connect-${startedAt.microsecondsSinceEpoch}';
    setState(() { _busy = true; _error = null; });
    unawaited(AppLogger.event(
      'cloudflare.quick_connect_start_requested',
      category: 'network',
      component: 'host_cloudflare',
      correlationId: correlationId,
      fields: {'mode': _cloudflareMode},
    ));
    try {
      final saved = await _channel.invokeMapMethod<String, dynamic>('cloudflareSaveConfig', {
        'workerUrl': _cloudflareUrlController.text.trim(),
        'secret': _cloudflareSecretController.text,
        'autoStart': _cloudflareAutoStart,
        'mode': _cloudflareMode,
      });
      _cloudflareSecretController.clear();
      _cloudflareHasSecret = saved?['hasSecret'] == true;
      await _channel.invokeMethod<bool>('cloudflareStart');      await _refreshCloudflareStatus();
      unawaited(AppLogger.event(
        'cloudflare.start_command_accepted',
        category: 'network',
        component: 'host_cloudflare',
        correlationId: correlationId,
        fields: {
          'mode': _cloudflareMode,
          'start_command_duration_ms': DateTime.now().difference(startedAt).inMilliseconds,
          'state': _cloudflareStatus['state']?.toString() ?? 'unknown',
        },
      ));
    } on PlatformException catch (error) {
      unawaited(AppLogger.warning(
        'Cloudflare start command failed',
        category: 'network',
        component: 'host_cloudflare',
        correlationId: correlationId,
        fields: {'mode': _cloudflareMode, 'error_code': error.code},
      ));
      if (mounted) setState(() => _error = error.message ?? 'Could not start the Cloudflare tunnel.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopCloudflareTunnel() async {
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod<bool>('cloudflareStop');
      await _refreshCloudflareStatus();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not stop the Cloudflare tunnel.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyCloudflareSecret() async {
    final secret = _cloudflareSecretController.text;
    if (secret.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: secret));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Tunnel secret copied. Set this as TUNNEL_SECRET in Cloudflare.'), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _copyCloudflareUrl() async {
    if (_cloudflareStatus['mode'] != _cloudflareMode) return;
    final current = _cloudflareStatus['publicUrl']?.toString() ?? '';
    final url = current.trim();
    if (url.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Public PocketLink login URL copied.'), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _requestBackgroundAccess() async {
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>('requestBackgroundAccess');
      await _refresh();
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _busy = false;
        _error = error.message ?? 'Could not open background activity settings.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestInternalStorageAccess() async {
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>('requestInternalStorageAccess');
      // Android opens its special-access settings page. Refresh after the user
      // returns; never assume the permission was granted just because settings opened.
      if (mounted) {
        setState(() {
          _error = 'Enable “Allow access to manage all files” for PocketLink, return here, then refresh status.';
          _busy = false;
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _busy = false;
        _error = error.message ?? 'Could not open Android storage permission settings.';
      });
    }
  }

  Future<void> _select(String volumeId) async {
    setState(() {
      _busy = true;
      _waitingForVolumeSelection = true;
      _error = null;
    });
    try {
      await _channel.invokeMethod<void>('selectVolume', {'volumeId': volumeId});
    } on PlatformException catch (error) {
      if (mounted) setState(() {
        _waitingForVolumeSelection = false;
        _busy = false;
        _error = error.message ?? 'Could not open Android storage picker.';
      });
    }
  }

  Future<void> _chooseStorageFolder() => _select(
        'usb-manual-${DateTime.now().microsecondsSinceEpoch.toRadixString(16).padLeft(16, '0').substring(0, 16)}',
      );

  Future<void> _start() async {
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<bool>('start');
      for (var attempt = 0; attempt < 20; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final status = await _channel.invokeMapMethod<String, dynamic>('status');
        if (!mounted) return;
        if (status?['running'] == true || status?['error'] != null) {
          setState(() {
            _status = status ?? const {};
            _error = status?['error']?.toString();
          });
          return;
        }
      }
      if (mounted) {
        final status = await _channel.invokeMapMethod<String, dynamic>('status');
        setState(() {
          _status = status ?? const {};
          _error = 'Android storage service did not become ready. Check the app notification and try again.';
        });
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not start local storage access.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod<bool>('stop');
      await _refresh();
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.message ?? 'Could not stop local storage access.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    if (PocketLinkNavigation.onHostBackRequested == _handleHostBackStep) {
      PocketLinkNavigation.onHostBackRequested = null;
    }
    WidgetsBinding.instance.removeObserver(this);    _serverPasswordController.dispose();
    _cloudflareUrlController.dispose();
    _cloudflareStatusTimer?.cancel();
    _cloudflareStatusTimer = null;
    _aiDownloadTimer?.cancel();
    _aiDownloadTimer = null;
    _watchingCloudflareStatus = false;
    _cloudflareSecretController.dispose();
    _sectionPageController.dispose();
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Widget _hostSettingsLinkCard(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: colors.onPrimaryContainer, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded),
            ],
          ),
        ),
      ),
    );
  }

  void _rememberHostLocation() {
    final current = (section: _selectedSectionIndex, service: _selectedServiceIndex);
    if (_hostNavigationHistory.isEmpty || _hostNavigationHistory.last != current) {
      _hostNavigationHistory.add(current);
    }
  }

  bool _handleHostBackStep() {
    if (_hostNavigationHistory.isEmpty) return false;
    final previous = _hostNavigationHistory.removeLast();
    setState(() {
      _selectedSectionIndex = previous.section;
      _selectedServiceIndex = previous.service;
    });
    if (_sectionPageController.hasClients &&
        (_sectionPageController.page?.round() ?? _selectedSectionIndex) != previous.section) {
      _sectionPageController.animateToPage(
        previous.section,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    return true;
  }

  void _refreshServiceData(int index) {
    if (index == 2) {
      unawaited(_refreshMediaLibrary());
    } else if (index == 3) {
      unawaited(_refreshAiModels());
      unawaited(_refreshAiRuntime());
      unawaited(_refreshAiDownloadJobs());
    } else if (index == 5) {
      unawaited(_refreshRemoteAccess());
    } else if (index == 6) {
      unawaited(_refreshMcpClients());
      unawaited(_refreshMcpServerStatus());
    }
  }

  void _selectService(int index) {
    if (_selectedSectionIndex != 1 || _selectedServiceIndex == index) return;
    _rememberHostLocation();
    setState(() => _selectedServiceIndex = index);
    _refreshServiceData(index);
  }

  /// Opens a module directly while recording only the screen the user came
  /// from. Avoids inserting an intermediate Modules entry into Back history.
  void _navigateToService(int index) {
    if (_selectedSectionIndex == 1) {
      _selectService(index);
      return;
    }
    _rememberHostLocation();
    setState(() {
      _selectedSectionIndex = 1;
      _selectedServiceIndex = index;
    });
    if (_sectionPageController.hasClients) {
      _sectionPageController.animateToPage(
        1,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
    _refreshServiceData(index);
  }

  Widget _serviceDestinationCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required String status,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 142),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.35)),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(icon, color: colors.primary, size: 23),
                const Spacer(),
                Icon(Icons.arrow_outward_rounded, size: 17, color: colors.onSurfaceVariant),
              ]),
              const SizedBox(height: 12),
              Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant, height: 1.3)),
              const Spacer(),
              const SizedBox(height: 8),
              Text(status, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(color: colors.primary, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  void _handleHostBack() {
    // Host owns its internal navigation before yielding to its parent route.
    if (_handleHostBackStep()) return;
    final onHome = widget.onHome;
    if (onHome != null) {
      onHome();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      // PopScope deliberately blocks the automatic route pop. This explicit
      // pop is only reached after the Host's internal history is exhausted.
      navigator.pop();
    } else {
      PocketLinkAppBar.goToDashboard(context);
    }
  }

  String _serviceTitle(int index) => switch (index) {
        0 => 'Server Setup',
        2 => 'Media Library',
        3 => 'Local AI',
        4 => 'Storage Manager',
        5 => 'Remote Access',
        6 => 'MCP Integration',
        7 => 'Files & Storage',
        _ => 'Server Setup',
      };

  void _selectHostSection(int index) {
    if (_selectedSectionIndex == index) {
      if (index == 1 && _selectedServiceIndex >= 0) {
        final modulesDirectory = (section: 1, service: -1);
        final directoryIndex = _hostNavigationHistory.lastIndexOf(modulesDirectory);
        if (directoryIndex >= 0) {
          _hostNavigationHistory.removeRange(
            directoryIndex,
            _hostNavigationHistory.length,
          );
        }
        setState(() => _selectedServiceIndex = -1);
      }
      return;
    }
    _rememberHostLocation();
    setState(() {
      _selectedSectionIndex = index;
      if (index != 1) _selectedServiceIndex = -1;
    });
    _sectionPageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final legacySelected = (_status['usb1'] != null && _status['usb1'] != 'Not selected') ||
        (_status['usb2'] != null && _status['usb2'] != 'Not selected');
    final running = _status['running'] == true;
    final internalGranted = _status['internalStorageGranted'] == true;
    final backgroundGranted = _status['backgroundAccessGranted'] == true;
    final selectedVolumeCount = _discoveredVolumes.where((v) => v['selected'] == true).length;
    final storageAccessReady = internalGranted || legacySelected || selectedVolumeCount > 0;
    final requiredAccessReady = _statusLoaded && storageAccessReady;
    final canStart = (_token?.isNotEmpty ?? false) || _serverPasswordConfigured;
    final skippedScanItems = (_mediaScanStatus['skipped'] as num?)?.toInt() ?? 0;
    final completedScanAt = _formatScanTimestamp(_mediaScanStatus['last_completed_at']);

    final apiRunning = _status['apiRunning'] == true;
    final bridgeRunning = _status['bridgeRunning'] == true;
    final hostSetupReady = _statusLoaded &&
        running &&
        apiRunning &&
        bridgeRunning &&
        _serverPasswordConfigured &&
        storageAccessReady;
    final detectedVolumeCount = _discoveredVolumes.length;
    final usbStatus = selectedVolumeCount > 0
        ? '$selectedVolumeCount ready'
        : legacySelected
            ? 'Legacy volume selected'
            : detectedVolumeCount > 0
                ? '$detectedVolumeCount detected · access needed'
                : 'Not connected';

    String statusCheckedLabel() {
      final checkedAt = _lastStatusRefreshAt;
      if (checkedAt == null) return 'Status has not been checked yet';
      final date = checkedAt.toLocal();
      final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
      final minute = date.minute.toString().padLeft(2, '0');
      final period = date.hour < 12 ? 'AM' : 'PM';
      return 'Updated ${date.day}/${date.month} · $hour:$minute $period';
    }

    final hostSections = <Widget>[
      const HostDeviceIntroCard(),
      const SizedBox(height: 14),
      HostStatusCard(
        statusLoaded: _statusLoaded,
        running: running,
        apiRunning: apiRunning,
        serverPasswordConfigured: _serverPasswordConfigured,
        bridgeRunning: bridgeRunning,
        internalGranted: internalGranted,
        storageReady: storageAccessReady,
        removableStorageReady: legacySelected || selectedVolumeCount > 0,
        usbStatus: usbStatus,
        selectedVolumeCount: selectedVolumeCount,
        detectedVolumeCount: detectedVolumeCount,
        refreshing: _refreshingStatus,
        busy: _busy,
        statusCheckedLabel: statusCheckedLabel(),
        onRefresh: _refreshDeviceStatus,
      ),
      const SizedBox(height: 14),
      HostQuickActionsCard(
        onManageStorage: () { _navigateToService(4); },
        onSecuritySettings: () { _navigateToService(0); },
      ),
      const SizedBox(height: 14),
      DiagnosticsGuidanceCard(
        onOpen: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DiagnosticsScreen(),
          ),
        ),
      ),
    ];
    final networkSettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Network & Remote Access',
        subtitle: 'Cloudflare tunnel controls are grouped under Modules → Remote Access.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.public_rounded,
        title: 'Remote access and connection',
        subtitle: 'Open tunnel configuration, connection mode and tunnel status.',
        onTap: () {
          _navigateToService(5);
        },
      ),
    ];
    final securitySettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Security & Access',
        subtitle: 'Manage Host authentication without duplicating its module controls.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.shield_outlined,
        title: 'Server authentication',
        subtitle: 'Set or update the Host password in Modules → Server Setup.',
        onTap: () { _navigateToService(0); },
      ),
    ];
    final supportSettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Diagnostics & Logs',
        subtitle: 'Inspect Host errors and export diagnostic information.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.article_outlined,
        title: 'Logs & diagnostics',
        subtitle: 'View native logs, Host diagnostics and troubleshooting details.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const DiagnosticsScreen()),
        ),
      ),
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'About PocketLink Host',
        subtitle: 'Application version, licenses and developer information.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.info_outline_rounded,
        title: 'About PocketLink',
        subtitle: 'Version, open-source licenses and credits.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const AboutScreen()),
        ),
      ),
    ];
    final permissionSections = <Widget>[
      const SizedBox(height: 24),
      HostDevicePermissionsCard(
        statusLoaded: _statusLoaded,
        requiredAccessReady: requiredAccessReady,
        internalGranted: internalGranted,
        backgroundGranted: backgroundGranted,
        busy: _busy,
        refreshingStatus: _refreshingStatus,
        onRequestInternalStorageAccess: _requestInternalStorageAccess,
        onRequestBackgroundAccess: _requestBackgroundAccess,
        onRefresh: _refreshDeviceStatus,
      ),
    ];
    final feedbackSections = <Widget>[
      HostActionFeedbackSection(busy: _busy, error: _error),
    ];
    final cloudflareSections = <Widget>[
      const SizedBox(height: 18),
      HostCloudflareTunnelCard(
        workerUrlController: _cloudflareUrlController,
        secretController: _cloudflareSecretController,
        mode: _cloudflareMode,
        configured: _cloudflareHasSecret,
        autoStart: _cloudflareAutoStart,
        obscureSecret: _obscureCloudflareSecret,
        busy: _busy,
        status: _cloudflareStatus,
        onModeChanged: (value) => setState(() => _cloudflareMode = value),
        onAutoStartChanged: (value) => setState(() => _cloudflareAutoStart = value),
        onToggleSecretVisibility: () => setState(
          () => _obscureCloudflareSecret = !_obscureCloudflareSecret,
        ),
        onGenerateSecret: _generateCloudflareSecret,
        onSave: _saveCloudflareConfig,
        onStart: _startCloudflareTunnel,
        onStop: _stopCloudflareTunnel,
        onCopySecret: _copyCloudflareSecret,
        onCopyUrl: _copyCloudflareUrl,
      ),
    ];

    final serviceDashboard = <Widget>[
      const SizedBox(height: 18),
      const HostSetupSectionTitle(
        title: 'Modules',
        subtitle: 'Manage PocketLink Host capabilities independently.',
      ),
      const SizedBox(height: 12),
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            mainAxisExtent: 164,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _serviceDestinationCard(
                icon: Icons.tune_rounded,
                title: 'Server Setup',
                subtitle: 'Readiness, authentication and server control',
                status: !_statusLoaded
                    ? 'Checking'
                    : hostSetupReady
                        ? 'Ready'
                        : 'Needs attention',
                onTap: () => _selectService(0),
              ),
              _serviceDestinationCard(
                icon: Icons.folder_rounded,
                title: 'Files & Storage',
                subtitle: 'Media Library and storage access',
                status: '2 services',
                onTap: () => _selectService(7),
              ),
              _serviceDestinationCard(
                icon: Icons.psychology_alt_outlined,
                title: 'Local AI',
                subtitle: 'GGUF models and inference runtime',
                status: _aiModels.isEmpty ? 'Model manager' : '${_aiModels.length} models',
                onTap: () => _selectService(3),
              ),
              _serviceDestinationCard(
                icon: Icons.public_rounded,
                title: 'Remote Access',
                subtitle: 'Cloudflare and private network access',
                status: _cloudflareStatus['state']?.toString() ?? 'Check status',
                onTap: () => _selectService(5),
              ),
              _serviceDestinationCard(
                icon: Icons.hub_outlined,
                title: 'MCP Integration',
                subtitle: 'Pair compatible clients and manage scopes',
                status: _mcpServerEnabled ? 'Enabled' : 'Optional integration',
                onTap: () => _selectService(6),
              ),
            ],
          ),
        ),
      ),
    ];

    final setupSections = <Widget>[
      const SizedBox(height: 18),
      const HostSetupSectionTitle(
        title: 'Setup',
        subtitle: 'Configure required Host access and optional integrations.',
      ),
      const SizedBox(height: 12),
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(
            hostSetupReady ? Icons.check_circle_rounded : Icons.tune_rounded,
            color: hostSetupReady
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Server setup', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 3),
            Text(
              !_statusLoaded ? 'Checking current configuration…'
                  : !storageAccessReady ? 'Storage access needs attention'
                  : !_serverPasswordConfigured ? 'Set a password to protect client access'
                  : !running || !apiRunning ? 'Native server API is not running'
                  : !bridgeRunning ? 'File Bridge is unavailable'
                  : 'Core server and storage checks are ready',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ])),
          IconButton(
            tooltip: 'Refresh setup status',
            onPressed: _refreshingStatus || _busy ? null : _refreshDeviceStatus,
            icon: _refreshingStatus
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ]),
      ),
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Icon(
              bridgeRunning ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
              color: bridgeRunning
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            const Expanded(child: Text('File Bridge')),
            Text(
              !_statusLoaded ? 'Checking' : bridgeRunning ? 'Available' : 'Unavailable',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: bridgeRunning
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ],
        ),
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-storage-permissions'),
        leading: const Icon(Icons.storage_rounded),
        title: const Text('Storage & Permissions'),
        subtitle: Text(!_statusLoaded ? 'Checking Android access'
            : storageAccessReady ? 'Storage location and required access are ready'
            : 'Choose storage and grant required access'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Storage permissions, connected drives and folder locations are managed together in Files & Storage.',
              ),
            ),
            _hostSettingsLinkCard(
              context, icon: Icons.storage_rounded, title: 'Open Storage Manager',
              subtitle: 'Grant internal access and manage USB, SD and folder locations.',
              onTap: () { _navigateToService(4); },
            ),
          ]),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-security'),
        leading: const Icon(Icons.shield_outlined),
        title: const Text('Security & Authentication'),
        subtitle: Text(_serverPasswordConfigured ? 'Native server password configured' : 'Server password setup required'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: PageStorage(
            bucket: PageStorageBucket(),
            child: HostServerPasswordCard(
              controller: _serverPasswordController, configured: _serverPasswordConfigured,
              busy: _busy, obscurePassword: _obscureServerPassword,
              onToggleVisibility: () => setState(() => _obscureServerPassword = !_obscureServerPassword),
              onSave: _saveServerPassword,
            ),
          ),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-server-control'),
        leading: const Icon(Icons.power_settings_new_rounded),
        title: const Text('Server Control'),
        subtitle: Text(!_statusLoaded ? 'Checking Host status…' : running && apiRunning ? 'Server is running' : 'Server is stopped or not ready'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: HostStorageServiceCard(
            running: running,
            statusLoaded: _statusLoaded,
            canStart: canStart,
            busy: _busy,
            onStart: _start,
            onStop: _stop,
          ),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-startup'),
        leading: const Icon(Icons.restart_alt_rounded),
        title: const Text('Startup'),
        subtitle: Text(
          !_statusLoaded
              ? 'Checking startup preference'
              : _autoStartOnBoot
                  ? 'Automatic startup is enabled'
                  : 'Automatic startup is disabled',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: Theme.of(context)
                      .colorScheme
                      .outlineVariant
                      .withValues(alpha: 0.35),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SwitchListTile(
                secondary: const Icon(Icons.restart_alt_rounded),
                title: const Text('Start server on device boot'),
                subtitle: const Text(
                  'Automatically start PocketLink after this phone restarts. '
                  'Android or device battery settings may restrict background startup.',
                ),
                value: _autoStartOnBoot,
                onChanged:
                    _statusLoaded && !_busy ? _setAutoStartOnBoot : null,
              ),
            ),
          ),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-network'),
        leading: const Icon(Icons.public_rounded),
        title: const Text('Network & Remote Access'),
        subtitle: Text(_cloudflareHasSecret ? 'Remote access configuration saved' : 'Optional · local server works without a tunnel'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: _hostSettingsLinkCard(
            context, icon: Icons.cloud_outlined, title: 'Configure remote access',
            subtitle: 'Manage Cloudflare Tunnel and private-network access in Modules.',
            onTap: () { _navigateToService(5); },
          ),
        )],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-integrations'),
        leading: const Icon(Icons.hub_outlined),
        title: const Text('MCP & Integrations'),
        subtitle: Text(_mcpServerEnabled ? 'MCP server enabled' : 'Optional · connect compatible clients'),
        children: [Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: _hostSettingsLinkCard(
            context, icon: Icons.hub_outlined, title: 'Manage MCP integration',
            subtitle: 'Configure the MCP server, pair external clients and manage access scopes.',
            onTap: () { _navigateToService(6); },
          ),
        )],
      ),
      const SizedBox(height: 12),
    ];

    List<Widget> serviceDetailSections() {
      switch (_selectedServiceIndex) {
        case 0: return [...setupSections];
        case 2: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'Media Library', subtitle: 'Index photos, videos, music and searchable files.'),
          const SizedBox(height: 10),
          HostMediaScanCard(status: _mediaScanStatus, scanning: _scanningMedia, skippedItems: skippedScanItems,
            completedAt: completedScanAt, busy: _busy, onScan: _scanMediaAndFiles,
            settings: _mediaIndexSettings,
            settingsBusy: _mediaIndexSettingsBusy,
            settingsAvailable: apiRunning,
            onSettingsChanged: _saveMediaIndexSettings,
          ),
          const SizedBox(height: 12),
          HostMediaSourcesCard(
            sources: _mediaSources,
            busy: _mediaSourcesBusy,            available: apiRunning,
            error: _mediaSourcesError,
            onSourceEnabledChanged: (volume, enabled) =>
                _configureMediaIndexSource(volume: volume, enabled: enabled),
            onExcludedPathChanged: (volume, path, excluded) =>
                _configureMediaIndexSource(
                  volume: volume,
                  excludedPath: path,
                  excluded: excluded,
                ),
          ),
          const SizedBox(height: 12),
          HostMediaLibraryOverviewCard(status: _mediaScanStatus),
          const SizedBox(height: 12),
          const HostMediaMetadataCard(),
          const SizedBox(height: 12),
          HostMediaLibraryIssuesCard(
            status: _mediaScanStatus,
            retryBusy: _mediaRetryBusy,
            scanning: _scanningMedia,
            onRetry: _retryMediaIndex,
          ),
        ];
        case 3: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'Local AI', subtitle: 'Manage GGUF models and the on-device inference runtime.'),
          const SizedBox(height: 10),
          HostAiModelManagerCard(models: _aiModels, downloadJobs: _aiDownloadJobs, runtime: _aiRuntime, busy: _aiModelsBusy, error: _aiModelsError,
            onRefresh: _refreshAiModels, onImport: _importAiModel, onDownload: _downloadAiModel,
            onDownloadCatalog: _downloadCatalogAiModel, onExport: _exportAiModel, onLoad: _loadAiModel, onUnload: _unloadAiModel,
            contextSize: _aiContextSize,
            threads: _aiThreads,
            maxThreads: _aiMaxThreads,
            onContextSizeChanged: (value) =>
                unawaited(_saveAiRuntimeSettings(contextSize: value)),
            onThreadsChanged: (value) =>
                unawaited(_saveAiRuntimeSettings(threads: value)),
          ),
          const SizedBox(height: 18),
          HostStorageOverviewCard(internalAccessGranted: internalGranted, statusLoaded: _statusLoaded, modelDirectory: _aiModelDirectory,
            models: _aiModels, modelInventoryLoaded: _aiModelInventoryLoaded, onCopyPath: _copyAiModelsPath),
        ];
        case 4: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(
            title: 'Storage Manager',
            subtitle: 'Manage internal access, connected drives and approved storage folders.',
          ),
          ...permissionSections,
          HostExternalStorageSection(volumes: _discoveredVolumes, statusLoaded: _statusLoaded, selectedVolumeCount: selectedVolumeCount,
            detectedVolumeCount: detectedVolumeCount, busy: _busy, refreshing: _refreshingStorage,
            onRefresh: _refreshStorage, onChooseFolder: _chooseStorageFolder, onSelectVolume: _select),
        ];
        case 7: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(
            title: 'Files & Storage',
            subtitle: 'Manage file serving, media indexing and connected storage.',
          ),
          const SizedBox(height: 12),
          GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            mainAxisExtent: 164,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _serviceDestinationCard(
                icon: Icons.perm_media_outlined,
                title: 'Media Library',
                subtitle: 'Index and manage searchable media',
                status: _scanningMedia ? 'Indexing' : 'Manage index',
                onTap: () => _selectService(2),
              ),
              _serviceDestinationCard(
                icon: Icons.storage_rounded,
                title: 'Storage Manager',
                subtitle: 'Manage internal, USB, SD and folder access',
                status: !_statusLoaded
                    ? 'Checking'
                    : selectedVolumeCount > 0
                        ? '$selectedVolumeCount volume(s) ready'
                        : (internalGranted ? 'Internal storage ready' : 'Access setup'),
                onTap: () => _selectService(4),
              ),
            ],
          ),
        ];
        case 5: return [...cloudflareSections];
        case 6: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'MCP Integration',
            subtitle: 'Connect any MCP-compatible client. This is not limited to a particular AI provider.'),
          const SizedBox(height: 10),
          HostMcpClientsCard(clients: _mcpClients, busy: _mcpClientsBusy, error: _mcpClientsError,
            serverEnabled: _mcpServerEnabled,
            serverAddresses: (_mcpServerStatus['tailscaleAddresses'] as List<dynamic>? ?? const [])
              .map((address) => address.toString()).where((address) => address.isNotEmpty).toList(growable: false),
            serverBusy: _mcpServerBusy, serverError: _mcpServerError, onServerEnabledChanged: _setMcpServerEnabled,
            onRefresh: _refreshMcpClients, onPair: _pairMcpClient, onRotate: _rotateMcpClient, onRevoke: _revokeMcpClient),
          const SizedBox(height: 20),
          const HostSetupSectionTitle(title: 'Backend bridge', subtitle: 'Authentication for the Termux backend to access Android storage.'),
          const SizedBox(height: 10),
          HostBackendBridgeTokenCard(token: _token, statusLoaded: _statusLoaded, obscureToken: _obscureBridgeToken,
            onToggleVisibility: () => setState(() => _obscureBridgeToken = !_obscureBridgeToken), onCopy: _copyBridgeToken),
        ];
        default: return [...serviceDashboard];
      }
    }

    Widget sectionList(BuildContext layoutContext, String storageKey, List<Widget> sections) => ListView(
      key: PageStorageKey<String>(storageKey),
      padding: EdgeInsets.fromLTRB(
        18,
        12,
        18,
        LayoutInsetsScope.of(layoutContext).bottomClearance,
      ),
      children: sections,
    );

    final activeMiniPlayer =
        LayoutInsetsScope.maybeOf(context)?.hasActiveMiniPlayer ?? false;
    final bottomSystemInset = MediaQuery.paddingOf(context).bottom;
    return PopScope<void>(
      // Android system Back must unwind Host's own A→B→C history before the
      // containing Connection or Home route is allowed to close.
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        // A root-navigator PopupRoute (for example the app-bar glass menu)
        // can be dismissed while this Host page remains underneath it.
        // PopScope must not interpret that overlay dismissal as a Host Back.
        if (!didPop && ModalRoute.of(context)?.isCurrent == true) {
          _handleHostBack();
        }
      },
      child: PocketLinkScaffold(
      hasFloatingNavBar: true,
      hasActiveMiniPlayer: activeMiniPlayer,
      child: Scaffold(
      resizeToAvoidBottomInset: true,
      extendBody: true,
      appBar: PocketLinkAppBar(
        title: const Text('Host PocketLink'),
        onHome: widget.onHome,
        showHome: false,
        leadingWidth: 54,
        leading: Padding(
          padding: const EdgeInsets.only(left: 16),
          child: SizedBox.square(
            dimension: 38,
            child: GlassCircleButton(
              tooltip: 'Back',
              onPressed: _handleHostBack,
              child: const Icon(Icons.arrow_back_rounded, size: 18),
            ),
          ),
        ),
        actions: [
          PocketLinkAppBarAction(
            label: widget.onHome == null ? 'Return to Login' : 'Return to Client / Home',
            icon: Icons.home_rounded,
            onPressed: widget.onHome ?? () => Navigator.of(context, rootNavigator: true).pop(),
          ),
        ],
      ),

      body: Builder(
        builder: (layoutContext) => PageView(
        controller: _sectionPageController,
        onPageChanged: (index) {
          if (_selectedSectionIndex != index) {
            _rememberHostLocation();
            setState(() {
              _selectedSectionIndex = index;
              if (index != 1) _selectedServiceIndex = -1;
            });
          }
        },
        children: [
          sectionList(layoutContext, 'host-overview', [
            ...hostSections,
          ]),
          sectionList(
            layoutContext,
            _selectedServiceIndex < 0
                ? 'host-modules'
                : 'host-module-detail-$_selectedServiceIndex',
            [
              if (_selectedServiceIndex < 0)
                ...serviceDashboard
              else ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Row(children: [
                    IconButton(
                      tooltip: 'Back to Modules',
                      onPressed: _handleHostBack,
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _serviceTitle(_selectedServiceIndex),
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ]),
                ),
                ...feedbackSections,
                ...serviceDetailSections(),
              ],
            ],
          ),
          sectionList(layoutContext, 'host-settings', [
            ...networkSettingsSections,
            ...securitySettingsSections,
            ...supportSettingsSections,
          ]),

        ],
      ),
      ),
      bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
          ? null
          : SizedBox(
        height: 64 + bottomSystemInset + 12,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, bottomSystemInset + 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: SizedBox(
                key: const ValueKey<String>('host-section-dock'),
                height: 64,
                width: double.infinity,
                child: SmokedGlassSurface(
                  radius: BorderRadius.circular(34),
                  child: Row(
                    children: [
                      HostSectionDestination(
                        icon: Icons.dashboard_outlined,
                        selectedIcon: Icons.dashboard_rounded,
                        label: 'Overview',
                        selected: _selectedSectionIndex == 0,
                        onTap: () => _selectHostSection(0),
                      ),
                      HostSectionDestination(
                        icon: Icons.grid_view_outlined,
                        selectedIcon: Icons.grid_view_rounded,
                        label: 'Modules',
                        selected: _selectedSectionIndex == 1,
                        onTap: () => _selectHostSection(1),
                      ),
                      HostSectionDestination(
                        icon: Icons.settings_outlined,
                        selectedIcon: Icons.settings_rounded,
                        label: 'Settings',
                        selected: _selectedSectionIndex == 2,
                        onTap: () => _selectHostSection(2),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      ),
      ),
    );
  }
}