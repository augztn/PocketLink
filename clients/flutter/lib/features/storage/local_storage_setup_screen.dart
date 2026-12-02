// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import 'widgets/host_section_destination.dart';
import 'widgets/host_media_scan_card.dart';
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
  final PageController _sectionPageController = PageController();
  Map<String, dynamic> _status = const {};
  String? _token;
  final _serverPasswordController = TextEditingController();
  final _cloudflareUrlController = TextEditingController();
  final _cloudflareSecretController = TextEditingController();
  bool _serverPasswordConfigured = false;
  bool _autoStartOnBoot = false;
  bool _obscureServerPassword = true;
  bool _obscureBridgeToken = true;
  bool _obscureCloudflareSecret = true;
  bool _cloudflareAutoStart = false;
  String _cloudflareMode = 'permanent';
  bool _cloudflareHasSecret = false;
  Map<String, dynamic> _cloudflareStatus = const {};
  bool _watchingCloudflareStatus = false;
  bool _refreshingStatus = false;
  DateTime? _lastStatusRefreshAt;
  bool _statusLoaded = false;
  String? _error;
  bool _busy = false;
  bool _refreshingStorage = false;
  bool _scanningMedia = false;
  bool _watchingMediaScan = false;
  Map<String, dynamic> _mediaScanStatus = const {};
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
    } else if (call.method == 'storageError') {
      setState(() {
        _busy = false;
        _error = call.arguments?.toString() ?? 'Could not save storage permission.';
      });
    } else if (call.method == 'selectionCancelled') {
      setState(() => _busy = false);
    }
  }

  Future<void> _refreshAiModels() async {
    try {
      final raw = await _channel.invokeMethod<String>('aiModelsList');
      if (!mounted || raw == null) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final items = (decoded['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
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
      final status = await _channel.invokeMapMethod<String, dynamic>('aiRuntimeStatus');
      if (mounted) setState(() => _aiRuntime = status ?? const {});
    } on PlatformException catch (error) {
      if (mounted) setState(() => _aiModelsError = error.message ?? 'Could not read the Host AI runtime status.');
    }
  }

  Future<void> _loadAiModel(String filename) async {
    if (_aiModelsBusy) return;
    setState(() { _aiModelsBusy = true; _aiModelsError = null; });
    try {
      final status = await _channel.invokeMapMethod<String, dynamic>(
        'aiRuntimeLoad',
        {'filename': filename, 'contextSize': 1024, 'threads': 2},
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
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Queued Host download: ${job['file_name'] ?? filename}. open Downloads → Server to monitor it, then refresh Models when complete.'),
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
      final cloudflareConfig = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetConfig');
      final cloudflareStatus = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetStatus');
      final scanStatusRaw = await _channel.invokeMethod<String>('mediaIndexStatus');
      final scanStatus = scanStatusRaw == null
          ? const <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(scanStatusRaw) as Map);
      if (!mounted) return;
      setState(() {
        _status = status ?? const {};
        _statusLoaded = true;
        _lastStatusRefreshAt = DateTime.now();
        _discoveredVolumes = (status?['discoveredVolumes'] as List<dynamic>? ?? const [])
            .whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
        _token = token;
        _autoStartOnBoot = autoStartOnBoot;
        _mediaScanStatus = scanStatus;
        _cloudflareUrlController.text = cloudflareConfig?['workerUrl']?.toString() ?? '';
        _cloudflareHasSecret = cloudflareConfig?['hasSecret'] == true;
        _cloudflareAutoStart = cloudflareConfig?['autoStart'] == true;
        _cloudflareMode = cloudflareConfig?['mode']?.toString() == 'quick' ? 'quick' : 'permanent';
        _cloudflareStatus = cloudflareStatus ?? const {};
        _scanningMedia = scanStatus['state'] == 'scanning';
        _serverPasswordConfigured = status?['serverPasswordConfigured'] == true;
        _error = status?['error']?.toString();
        _busy = false;
      });
      if (_scanningMedia) unawaited(_watchMediaScan());
      if (_cloudflareStatus['state'] == 'CONNECTING' || _cloudflareStatus['state'] == 'CONNECTED') {
        unawaited(_watchCloudflareStatus());
      }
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

  Future<void> _watchCloudflareStatus() async {
    if (_watchingCloudflareStatus) return;
    _watchingCloudflareStatus = true;
    try {
      while (mounted &&
          (_cloudflareStatus['state'] == 'CONNECTING' ||
              _cloudflareStatus['state'] == 'CONNECTED')) {
        await Future<void>.delayed(const Duration(seconds: 5));
        if (!mounted) return;
        final status = await _channel.invokeMapMethod<String, dynamic>('cloudflareGetStatus');
        if (!mounted) return;
        setState(() => _cloudflareStatus = status ?? const {});
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ?? 'Could not refresh Cloudflare tunnel status.');
      }
    } finally {
      _watchingCloudflareStatus = false;
    }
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

  Future<void> _saveServerPassword() async {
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
    if (values == null) return;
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
      unawaited(_watchCloudflareStatus());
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
    setState(() { _busy = true; _error = null; });
    try {
      await _channel.invokeMethod<void>('selectVolume', {'volumeId': volumeId});
    } on PlatformException catch (error) {
      if (mounted) setState(() { _busy = false; _error = error.message ?? 'Could not open Android storage picker.'; });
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
    WidgetsBinding.instance.removeObserver(this);
    _serverPasswordController.dispose();
    _cloudflareUrlController.dispose();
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

  void _selectService(int index) {
    setState(() => _selectedServiceIndex = index);
    if (index == 2) {
      unawaited(_refreshAiModels());
      unawaited(_refreshAiRuntime());
    } else if (index == 5) {
      unawaited(_refreshMcpClients());
      unawaited(_refreshMcpServerStatus());
    } else if (index == 4) {
      unawaited(_refreshCloudflareStatus());
    }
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

  void _selectHostSection(int index) {
    if (_selectedSectionIndex == index) return;
    setState(() => _selectedSectionIndex = index);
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
    final requiredAccessReady = _statusLoaded && (internalGranted || _discoveredVolumes.any((volume) => volume['selected'] == true));
    final selectedVolumeCount = _discoveredVolumes.where((v) => v['selected'] == true).length;
    final canStart = internalGranted || legacySelected || selectedVolumeCount > 0;
    final skippedScanItems = (_mediaScanStatus['skipped'] as num?)?.toInt() ?? 0;
    final completedScanAt = _formatScanTimestamp(_mediaScanStatus['last_completed_at']);

    final apiRunning = _status['apiRunning'] == true;
    final bridgeRunning = _status['bridgeRunning'] == true;
    final detectedVolumeCount = _discoveredVolumes.length;
    final usbStatus = selectedVolumeCount > 0
        ? '$selectedVolumeCount ready'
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
        onManageStorage: () => _selectHostSection(3),
        onSecuritySettings: () => _selectHostSection(4),
        onDiagnostics: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const DiagnosticsScreen(),
          ),
        ),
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
    final settingsSections = <Widget>[
      const SizedBox(height: 18),
      const HostSetupSectionTitle(
        title: 'General',
        subtitle: 'Configure how PocketLink Host starts and runs on this device.',
      ),
      const SizedBox(height: 10),
      Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.35),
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
          onChanged: _statusLoaded && !_busy ? _setAutoStartOnBoot : null,
        ),
      ),
    ];
    final securitySections = <Widget>[
      const SizedBox(height: 22),
      const HostSetupSectionTitle(
        title: 'Security & Access',
        subtitle: 'Protect Host connections and manage trusted backend access.',
      ),
      const SizedBox(height: 10),
      const HostSetupSectionTitle(
        title: 'MCP server & client access',
        subtitle: 'Enable the standard MCP endpoint and manage access for any compatible client.',
      ),
      const SizedBox(height: 10),
      HostMcpClientsCard(
        clients: _mcpClients,
        busy: _mcpClientsBusy,
        error: _mcpClientsError,
        serverEnabled: _mcpServerEnabled,
        serverAddresses: (_mcpServerStatus['tailscaleAddresses'] as List<dynamic>? ?? const [])
            .map((address) => address.toString())
            .where((address) => address.isNotEmpty)
            .toList(growable: false),
        serverBusy: _mcpServerBusy,
        serverError: _mcpServerError,
        onServerEnabledChanged: _setMcpServerEnabled,
        onRefresh: _refreshMcpClients,
        onPair: _pairMcpClient,
        onRotate: _rotateMcpClient,
        onRevoke: _revokeMcpClient,
      ),

    ];
    final networkSettingsSections = <Widget>[
      const SizedBox(height: 24),
      const HostSetupSectionTitle(
        title: 'Network & Remote Access',
        subtitle: 'Cloudflare tunnel controls are grouped under Services → Remote Access.',
      ),
      const SizedBox(height: 10),
      _hostSettingsLinkCard(
        context,
        icon: Icons.public_rounded,
        title: 'Remote access and connection',
        subtitle: 'Open tunnel configuration, connection mode and tunnel status.',
        onTap: () { _selectHostSection(2); _selectService(4); },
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
        subtitle: 'View native logs, service diagnostics and troubleshooting details.',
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
    final serviceSections = <Widget>[
      const SizedBox(height: 18),
      const HostSetupSectionTitle(
        title: 'File Services',
        subtitle: 'Run the Host file server and manage its availability to connected clients.',
      ),
      const SizedBox(height: 10),
      HostStorageServiceCard(
        running: running,
        canStart: canStart,
        busy: _busy,
        onStart: _start,
        onStop: _stop,
      ),
    ];
    final mediaSections = <Widget>[
          const SizedBox(height: 24),
          const HostSetupSectionTitle(
            title: 'Media Services',
            subtitle: 'Index photos, videos, music and searchable files in the background.',
          ),
          const SizedBox(height: 10),
          HostMediaScanCard(
            status: _mediaScanStatus,
            scanning: _scanningMedia,
            skippedItems: skippedScanItems,
            completedAt: completedScanAt,
            busy: _busy,
            onScan: _scanMediaAndFiles,
          ),
          const SizedBox(height: 24),
          const HostSetupSectionTitle(
            title: 'Local AI',
            subtitle: 'Manage GGUF models and the on-device inference runtime.',
          ),
          const SizedBox(height: 10),
          HostAiModelManagerCard(
            models: _aiModels,
            runtime: _aiRuntime,
            busy: _aiModelsBusy,
            error: _aiModelsError,
            onRefresh: _refreshAiModels,
            onImport: _importAiModel,            onDownload: _downloadAiModel,
            onDownloadCatalog: _downloadCatalogAiModel,
            onExport: _exportAiModel,
            onLoad: _loadAiModel,
            onUnload: _unloadAiModel,
          ),
    ];
    final feedbackSections = <Widget>[
      HostActionFeedbackSection(busy: _busy, error: _error),
    ];
    final tokenSections = <Widget>[
          const SizedBox(height: 24),
          const HostSetupSectionTitle(
            title: 'Backend bridge',
            subtitle: 'Authentication for the Termux backend to access Android storage.',
          ),
          const SizedBox(height: 10),
          HostBackendBridgeTokenCard(
            token: _token,
            statusLoaded: _statusLoaded,
            obscureToken: _obscureBridgeToken,
            onToggleVisibility: () => setState(
              () => _obscureBridgeToken = !_obscureBridgeToken,
            ),
            onCopy: _copyBridgeToken,
          ),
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
      const HostSetupSectionTitle(title: 'Host services', subtitle: 'Choose a service to configure and manage it independently.'),
      const SizedBox(height: 12),
      GridView.count(crossAxisCount: 2, crossAxisSpacing: 12, mainAxisSpacing: 12, childAspectRatio: 1.04,
        shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        children: [
          _serviceDestinationCard(icon: Icons.folder_shared_outlined, title: 'File Server', subtitle: 'File sharing and client access',
            status: running ? 'Running' : 'Stopped', onTap: () => _selectService(0)),
          _serviceDestinationCard(icon: Icons.perm_media_outlined, title: 'Media Library', subtitle: 'Indexing and media availability',
            status: _scanningMedia ? 'Indexing' : 'Manage index', onTap: () => _selectService(1)),
          _serviceDestinationCard(icon: Icons.psychology_alt_outlined, title: 'Local AI', subtitle: 'GGUF models and inference runtime',
            status: _aiModels.isEmpty ? 'Model manager' : '${_aiModels.length} models', onTap: () => _selectService(2)),
          _serviceDestinationCard(icon: Icons.storage_rounded, title: 'Storage', subtitle: 'Internal, USB, SD and folder access',
            status: selectedVolumeCount > 0 ? '$selectedVolumeCount volume(s) ready' : (internalGranted ? 'Internal storage ready' : 'Access setup'),
            onTap: () => _selectService(3)),
          _serviceDestinationCard(icon: Icons.public_rounded, title: 'Remote Access', subtitle: 'Cloudflare and private network access',
            status: _cloudflareStatus['state']?.toString() ?? 'Not connected', onTap: () => _selectService(4)),
          _serviceDestinationCard(icon: Icons.hub_outlined, title: 'MCP Integration', subtitle: 'Pair compatible clients and manage scopes',
            status: _mcpServerEnabled ? 'Enabled' : 'Optional integration', onTap: () => _selectService(5)),
        ],
      ),
    ];

    List<Widget> serviceDetailSections() {
      switch (_selectedServiceIndex) {
        case 0: return [...serviceSections];
        case 1: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'Media Library', subtitle: 'Index photos, videos, music and searchable files.'),
          const SizedBox(height: 10),
          HostMediaScanCard(status: _mediaScanStatus, scanning: _scanningMedia, skippedItems: skippedScanItems,
            completedAt: completedScanAt, busy: _busy, onScan: _scanMediaAndFiles),
        ];
        case 2: return [
          const SizedBox(height: 18),
          const HostSetupSectionTitle(title: 'Local AI', subtitle: 'Manage GGUF models and the on-device inference runtime.'),
          const SizedBox(height: 10),
          HostAiModelManagerCard(models: _aiModels, runtime: _aiRuntime, busy: _aiModelsBusy, error: _aiModelsError,
            onRefresh: _refreshAiModels, onImport: _importAiModel, onDownload: _downloadAiModel,
            onDownloadCatalog: _downloadCatalogAiModel, onExport: _exportAiModel, onLoad: _loadAiModel, onUnload: _unloadAiModel),
        ];
        case 3: return [
          const SizedBox(height: 18),
          HostStorageOverviewCard(internalAccessGranted: internalGranted, modelDirectory: _aiModelDirectory,
            models: _aiModels, modelInventoryLoaded: _aiModelInventoryLoaded, onCopyPath: _copyAiModelsPath,
            onOpenAiServices: () => _selectService(2)),
          const SizedBox(height: 20),
          HostExternalStorageSection(volumes: _discoveredVolumes, selectedVolumeCount: selectedVolumeCount,
            detectedVolumeCount: detectedVolumeCount, busy: _busy, refreshing: _refreshingStorage,
            onRefresh: _refreshStorage, onChooseFolder: _chooseStorageFolder, onSelectVolume: _select),
        ];
        case 4: return [...cloudflareSections];
        case 5: return [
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

    final setupSections = <Widget>[
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            Icon(
              running && apiRunning && _serverPasswordConfigured && internalGranted
                  ? Icons.check_circle_rounded
                  : Icons.tune_rounded,
              color: running && apiRunning && _serverPasswordConfigured && internalGranted
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Server setup',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    !_statusLoaded
                        ? 'Checking current configuration…'
                        : !internalGranted
                            ? 'Storage permission needs attention'
                            : !_serverPasswordConfigured
                                ? 'Set a password to protect client access'
                                : !running || !apiRunning
                                    ? 'Configuration is saved; start the server'
                                    : 'Core server checks are ready',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Refresh setup status',
              onPressed: _refreshingStatus || _busy ? null : _refreshDeviceStatus,
              icon: _refreshingStatus
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-server'),
        leading: const Icon(Icons.dns_outlined),
        title: const Text('Server'),
        subtitle: Text(running && apiRunning ? 'Running' : 'Stopped or not ready'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: HostStorageServiceCard(
              running: running,
              canStart: canStart,
              busy: _busy,
              onStart: _start,
              onStop: _stop,
            ),
          ),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-permissions'),
        leading: const Icon(Icons.shield_outlined),
        title: const Text('Permissions'),
        subtitle: Text(
          !_statusLoaded
              ? 'Checking Android access'
              : internalGranted
                  ? 'Required storage access granted'
                  : 'Storage access required',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(children: permissionSections),
          ),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-security'),
        leading: const Icon(Icons.lock_outline_rounded),
        title: const Text('User & Security'),
        subtitle: Text(
          _serverPasswordConfigured ? 'Native server password configured' : 'Password setup required',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: PageStorage(
              // Keep the password TextField's scroll state separate from the
              // ExpansionTile's Boolean expanded state.
              bucket: PageStorageBucket(),
              child: HostServerPasswordCard(
                controller: _serverPasswordController,
                configured: _serverPasswordConfigured,
                busy: _busy,
                obscurePassword: _obscureServerPassword,
                onToggleVisibility: () => setState(
                  () => _obscureServerPassword = !_obscureServerPassword,
                ),
                onSave: _saveServerPassword,
              ),
            ),
          ),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-storage'),
        leading: const Icon(Icons.folder_open_outlined),
        title: const Text('Storage Access'),
        subtitle: Text(
          '$selectedVolumeCount removable volume${selectedVolumeCount == 1 ? '' : 's'} approved · internal storage ${internalGranted ? 'available' : 'needs access'}',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              children: [
                HostStorageOverviewCard(
                  internalAccessGranted: internalGranted,
                  modelDirectory: _aiModelDirectory,
                  models: _aiModels,
                  modelInventoryLoaded: _aiModelInventoryLoaded,
                  onCopyPath: _copyAiModelsPath,
                  onOpenAiServices: () { _selectHostSection(2); _selectService(2); },
                ),
                const SizedBox(height: 12),
                HostExternalStorageSection(
                  volumes: _discoveredVolumes,
                  selectedVolumeCount: selectedVolumeCount,
                  detectedVolumeCount: detectedVolumeCount,
                  busy: _busy,
                  refreshing: _refreshingStorage,
                  onRefresh: _refreshStorage,
                  onChooseFolder: _chooseStorageFolder,
                  onSelectVolume: _select,
                ),
              ],
            ),
          ),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey<String>('host-setup-remote-access'),
        leading: const Icon(Icons.public_rounded),
        title: const Text('Remote Access (Optional)'),
        subtitle: Text(
          _cloudflareHasSecret
              ? 'Cloudflare configuration saved · manage in Services'
              : 'Cloudflare or existing private-network access',
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: _hostSettingsLinkCard(
              context,
              icon: Icons.cloud_outlined,
              title: 'Configure remote access',
              subtitle: 'Open Services to configure Cloudflare. Local server access does not require a tunnel.',
              onTap: () => _selectHostSection(2),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      HostActionFeedbackSection(busy: _busy, error: _error),
    ];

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
    return PocketLinkScaffold(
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
              onPressed: widget.onHome,
              child: const Icon(Icons.arrow_back_rounded, size: 18),
            ),
          ),
        ),
        actions: [
          PocketLinkAppBarAction(
            label: 'Return to Client / Home',
            icon: Icons.home_rounded,
            onPressed: widget.onHome ?? () => PocketLinkAppBar.goToDashboard(context),
          ),
        ],
      ),

      body: Builder(
        builder: (layoutContext) => PageView(
        controller: _sectionPageController,
        onPageChanged: (index) {
          if (_selectedSectionIndex != index) {
            setState(() { _selectedSectionIndex = index; if (index != 2) _selectedServiceIndex = -1; });
          }
        },
        children: [
          sectionList(layoutContext, 'host-overview', [
            ...hostSections,
            ...feedbackSections,
          ]),
          sectionList(layoutContext, 'host-setup', setupSections),
          sectionList(layoutContext, 'host-services', [
            if (_selectedServiceIndex < 0)
              ...serviceDashboard
            else ...[
              Padding(padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Row(children: [
                  IconButton(tooltip: 'Back to services', onPressed: () => setState(() => _selectedServiceIndex = -1),
                    icon: const Icon(Icons.arrow_back_rounded)),
                  const SizedBox(width: 4),
                  Text('Services', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                ])),
              ...serviceDetailSections(),
            ],
            ...feedbackSections,
          ]),
          sectionList(layoutContext, 'host-settings', [
            ...settingsSections,
            ...networkSettingsSections,
            ...securitySections,
            ...tokenSections,
            ...supportSettingsSections,
            ...feedbackSections,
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
                        icon: Icons.apps_outlined,
                        selectedIcon: Icons.apps_rounded,
                        label: 'Setup',
                        selected: _selectedSectionIndex == 1,
                        onTap: () => _selectHostSection(1),
                      ),
                      HostSectionDestination(
                        icon: Icons.grid_view_outlined,
                        selectedIcon: Icons.grid_view_rounded,
                        label: 'Services',
                        selected: _selectedSectionIndex == 2,
                        onTap: () => _selectHostSection(2),
                      ),
                      HostSectionDestination(
                        icon: Icons.settings_outlined,
                        selectedIcon: Icons.settings_rounded,
                        label: 'Settings',
                        selected: _selectedSectionIndex == 3,
                        onTap: () => _selectHostSection(3),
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
    );
  }
}