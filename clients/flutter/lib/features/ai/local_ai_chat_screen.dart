import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/logging/app_logger.dart';
import '../../core/network/server_api.dart';
import '../../core/widgets/pocketlink_app_bar.dart';
import 'host_ai_model_manager_screen.dart';

class LocalAiChatScreen extends StatefulWidget {
  const LocalAiChatScreen({this.hostApi, super.key});

  final ServerApi? hostApi;

  @override
  State<LocalAiChatScreen> createState() => _LocalAiChatScreenState();
}

class _LocalAiChatScreenState extends State<LocalAiChatScreen> {
  static const _storage = FlutterSecureStorage();
  static const _endpointKey = 'local_ai_endpoint';
  static const _modelKey = 'local_ai_model';
  static const _hostModelKey = 'local_ai_host_model';
  static const _apiKeyKey = 'local_ai_api_key';

  final _endpointController = TextEditingController();
  final _modelController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  final List<_ChatMessage> _messages = [];
  List<String> _models = [];
  bool _loadingSettings = true;
  bool _checking = false;
  bool _sending = false;
  bool _showSettings = true;
  bool _useExternalProvider = false;
  String? _status;
  String? _error;

  bool get _usesHost => widget.hostApi != null && !_useExternalProvider;

  Dio _client() => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(minutes: 3),
        sendTimeout: const Duration(seconds: 20),
        headers: {
          if (_usesHost && widget.hostApi!.authorizationHeader.isNotEmpty)
            'Authorization': widget.hostApi!.authorizationHeader
          else if (_apiKeyController.text.trim().isNotEmpty)
            'Authorization': 'Bearer ${_apiKeyController.text.trim()}',
        },
      ));

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    try {
      if (widget.hostApi != null) {
        _endpointController.text = _hostEndpoint;
        _modelController.text = await _storage.read(key: _hostModelKey) ?? '';
        _apiKeyController.clear();
        _showSettings = false;
      } else {
        _endpointController.text = await _storage.read(key: _endpointKey) ?? '';
        _modelController.text = await _storage.read(key: _modelKey) ?? '';
        _apiKeyController.text = await _storage.read(key: _apiKeyKey) ?? '';
        _showSettings = _endpointController.text.isEmpty;
      }
    } catch (error) {
      _error = 'Could not read the saved local AI settings.';
      AppLogger.warning('Local AI settings could not be loaded',
          category: 'ai', component: 'local_ai_chat');
    }
    if (mounted) setState(() => _loadingSettings = false);
    if (mounted && widget.hostApi != null) await _discoverModels();
  }

  Future<void> _switchProvider({required bool external}) async {
    if (widget.hostApi == null || external == _useExternalProvider) return;
    if (external) {
      try {
        final endpoint = await _storage.read(key: _endpointKey) ?? '';
        final model = await _storage.read(key: _modelKey) ?? '';
        final apiKey = await _storage.read(key: _apiKeyKey) ?? '';
        if (!mounted) return;
        setState(() {
          _useExternalProvider = true;
          _endpointController.text = endpoint;
          _modelController.text = model;
          _apiKeyController.text = apiKey;
          _models = [];
          _status = null;
          _error = null;
          _showSettings = true;
        });
      } catch (_) {
        if (mounted) setState(() => _error = 'Could not read the saved provider settings.');
      }
      return;
    }
    final hostModel = await _storage.read(key: _hostModelKey) ?? '';
    if (!mounted) return;
    setState(() {
      _useExternalProvider = false;
      _endpointController.text = _hostEndpoint;
      _modelController.text = hostModel;
      _apiKeyController.clear();
      _models = [];
      _status = null;
      _error = null;
      _showSettings = false;
    });
    await _discoverModels();
  }

  String get _hostEndpoint {
    var base = widget.hostApi!.baseUrl;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return '$base/v1';
  }

  String? _normalizedEndpoint() {
    if (_usesHost) return _hostEndpoint;
    final raw = _endpointController.text.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    var value = raw.replaceFirst(RegExp(r'/+$'), '');
    if (!value.endsWith('/v1')) value = '$value/v1';
    return value;
  }

  Future<void> _saveSettings() async {
    if (_usesHost) {
      try {
        await _storage.write(key: _hostModelKey, value: _modelController.text.trim());
        if (mounted) setState(() {
          _error = null;
          _status = 'Using the connected PocketLink Host';
          _showSettings = false;
        });
      } catch (error) {
        if (mounted) setState(() => _error = 'Could not save the selected Host model.');
      }
      return;
    }
    final endpoint = _normalizedEndpoint();
    if (endpoint == null) {
      setState(() => _error = 'Enter a valid HTTP or HTTPS local API address.');
      return;
    }
    try {
      await _storage.write(key: _endpointKey, value: endpoint);
      await _storage.write(key: _modelKey, value: _modelController.text.trim());
      if (_apiKeyController.text.trim().isEmpty) {
        await _storage.delete(key: _apiKeyKey);
      } else {
        await _storage.write(key: _apiKeyKey, value: _apiKeyController.text.trim());
      }
      _endpointController.text = endpoint;
      if (!mounted) return;
      setState(() {
        _error = null;
        _status = 'Settings saved securely';
        _showSettings = false;
      });
      AppLogger.event('local_ai.settings_saved', category: 'ai',
          component: 'local_ai_chat');
    } catch (error) {
      if (mounted) setState(() => _error = 'Could not securely save these settings.');
    }
  }

  Future<void> _discoverModels() async {
    final endpoint = _normalizedEndpoint();
    if (endpoint == null) {
      setState(() => _error = 'Enter a valid API address first.');
      return;
    }
    setState(() {
      _checking = true;
      _error = null;
      _status = 'Connecting…';
    });
    final client = _client();
    try {
      final response = await client.get('$endpoint/models');
      final data = response.data;
      final entries = data is Map ? data['data'] : null;
      final models = entries is List
          ? entries.whereType<Map>().map((item) => item['id']?.toString() ?? '')
              .where((id) => id.isNotEmpty).toList()
          : <String>[];
      if (models.isEmpty && _usesHost) {
        final inventory = await widget.hostApi!.listHostAiModels();
        final stored = (inventory['items'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .where((item) => item['valid_gguf'] == true)
            .length;
        if (!mounted) return;
        setState(() {
          _models = const [];
          _status = stored == 0
              ? 'No GGUF models are stored on the Host yet. Open Manage Host models to browse and download one.'
              : '$stored model(s) stored on Host · load a model in Manage Host models to start chatting.';
          _error = null;
        });
        AppLogger.event('local_ai.host_inventory_discovered', category: 'ai',
            component: 'local_ai_chat', fields: {'stored_model_count': stored});
        return;
      }
      if (models.isEmpty) {
        throw const FormatException('No models were returned by the provider.');
      }
      if (!mounted) return;
      setState(() {
        _models = models;
        if (_modelController.text.trim().isEmpty ||
            !models.contains(_modelController.text.trim())) {
          _modelController.text = models.first;
        }
        _status = '${models.length} model(s) available';
      });
      if (!_usesHost) {
        await _saveSettings();
      } else {
        await _storage.write(key: _hostModelKey, value: _modelController.text.trim());
        if (mounted) setState(() => _status = 'Ready · ${_modelController.text.trim()}');
      }
      AppLogger.event('local_ai.models_discovered', category: 'ai',
          component: 'local_ai_chat', fields: {'model_count': models.length});
    } on DioException catch (error) {
      if (mounted) setState(() {
        _status = null;
        _error = error.response?.statusCode == 401
            ? 'Authentication failed. Check the API key.'
            : 'Could not reach the local AI API. Check the address and ensure its API server is running.';
      });
    } catch (error) {
      if (mounted) setState(() {
        _status = null;
        _error = error is FormatException
            ? error.message
            : 'The provider did not return a compatible model list.';
      });
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _sendMessage() async {
    final prompt = _messageController.text.trim();
    final endpoint = _normalizedEndpoint();
    final model = _modelController.text.trim();
    if (prompt.isEmpty || _sending) return;
    if (endpoint == null || model.isEmpty) {
      setState(() {
        _showSettings = true;
        _error = 'Configure the API address and select a model before chatting.';
      });
      return;
    }
    _messageController.clear();
    setState(() {
      _messages.add(_ChatMessage(role: 'user', content: prompt));
      _sending = true;
      _error = null;
    });
    _scrollToBottom();
    AppLogger.event('local_ai.message_send_started', category: 'ai',
        component: 'local_ai_chat', fields: {
          'model_id': model,
          'message_length': prompt.length,
          'history_count': _messages.length,
        });
    final client = _client();
    try {
      final response = await client.post(
        '$endpoint/chat/completions',
        options: Options(responseType: ResponseType.stream),
        data: {
          'model': model,
          'stream': true,
          'messages': [
            {'role': 'system', 'content': 'You are PocketLink Local AI. Be accurate and concise. You are a chat assistant only; do not claim to control the PocketLink host or execute tools.'},
            ..._messages.map((message) => {
              'role': message.role,
              'content': message.content,
            }),
          ],
        },
      );
      final body = response.data;
      if (body is! ResponseBody) {
        throw const FormatException('The provider did not return a streaming response.');
      }

      final assistantIndex = _messages.length;
      final streamedText = StringBuffer();
      if (mounted) {
        setState(() => _messages.add(
          const _ChatMessage(role: 'assistant', content: ''),
        ));
      }
      await for (final line in body.stream
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty || payload == '[DONE]') continue;
        final event = jsonDecode(payload);
        if (event is Map && event['error'] != null) {
          final serverError = event['error'];
          final detail = serverError is Map
              ? serverError['message']?.toString()
              : serverError.toString();
          throw FormatException(
            detail == null || detail.isEmpty
                ? 'The Host reported a local inference error.'
                : detail,
          );
        }
        final choices = event is Map ? event['choices'] : null;
        final first = choices is List && choices.isNotEmpty ? choices.first : null;
        final delta = first is Map ? first['delta'] : null;
        final text = delta is Map ? delta['content'] : null;
        if (text is String && text.isNotEmpty) {
          streamedText.write(text);
          if (mounted) {
            setState(() {
              _messages[assistantIndex] = _ChatMessage(
                role: 'assistant',
                content: streamedText.toString(),
              );
            });
            _scrollToBottom();
          }
        }
      }
      if (streamedText.isEmpty) {
        throw const FormatException('The model returned an empty response.');
      }
      AppLogger.event('local_ai.response_received', category: 'ai',
          component: 'local_ai_chat');
    } on DioException catch (error) {
      final statusCode = error.response?.statusCode ?? 0;
      final detail = statusCode == 401
          ? 'Authentication failed. Check the Host connection or API key.'
          : await _responseErrorMessage(error.response?.data) ??
              (statusCode == 409
                  ? 'The Host model is not ready. Load a GGUF model in Host → Local AI, then retry.'
                  : 'The model request failed. Check the Host runtime and retry.');
      if (mounted) {
        setState(() {
          _discardEmptyAssistantDraft();
          _error = detail;
        });
      }
      AppLogger.warning('Local AI request failed',
          category: 'ai', component: 'local_ai_chat',
          fields: {'status_code': statusCode, 'error_type': error.type.name});
    } catch (error) {
      if (mounted) setState(() {
        _discardEmptyAssistantDraft();
        _error = error is FormatException
            ? error.message
            : 'The provider returned an invalid chat response.';
      });
      AppLogger.warning('Local AI response could not be processed',
          category: 'ai', component: 'local_ai_chat',
          fields: {'error_type': error.runtimeType.toString()});
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _sending = false);
      _scrollToBottom();
    }
  }

  Future<String?> _responseErrorMessage(Object? data) async {
    Object? payload = data;
    if (data is ResponseBody) {
      try {
        payload = await data.stream
            .cast<List<int>>()
            .transform(utf8.decoder)
            .join();
      } catch (_) {
        return null;
      }
    }
    if (payload is String) {
      final rawPayload = payload;
      try {
        payload = jsonDecode(rawPayload);
      } catch (_) {
        return rawPayload.trim().isEmpty ? null : rawPayload.trim();
      }
    }
    if (payload is Map) {
      final detail = payload['detail'] ?? payload['message'];
      if (detail != null && detail.toString().trim().isNotEmpty) {
        return detail.toString().trim();
      }
      final error = payload['error'];
      if (error is Map && error['message'] != null) {
        return error['message'].toString();
      }
    }
    return null;
  }

  void _discardEmptyAssistantDraft() {
    if (_messages.isNotEmpty &&
        _messages.last.role == 'assistant' &&
        _messages.last.content.isEmpty) {
      _messages.removeLast();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _modelController.dispose();
    _apiKeyController.dispose();
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: PocketLinkAppBar(
        feathered: true,
        showMoreMenu: false,
        title: const Text('Local AI'),
        actionsBeforeHome: [
          if (widget.hostApi != null)
            IconButton(
              tooltip: 'Manage Host models',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => HostAiModelManagerScreen(api: widget.hostApi!),
                ),
              ),
              icon: const Icon(Icons.memory_rounded),
            ),
          IconButton(
            tooltip: 'Provider settings',
            onPressed: () => setState(() => _showSettings = !_showSettings),
            icon: const Icon(Icons.tune_rounded),
          ),
          IconButton(
            tooltip: 'New conversation',
            onPressed: _sending ? null : () => setState(() {
              _messages.clear();
              _error = null;
            }),
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: _loadingSettings
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_showSettings) _providerSettings(colors),
                if (_status != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: Row(children: [
                      const Icon(Icons.circle, size: 8, color: Color(0xFF42B883)),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_status!, style: theme.textTheme.bodySmall)),
                    ]),
                  ),
                if (_error != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.errorContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(_error!, style: TextStyle(color: colors.onErrorContainer)),
                  ),
                Expanded(
                  child: _messages.isEmpty
                      ? _emptyState(theme)
                      : ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                          itemCount: _messages.length + (_sending ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index == _messages.length) {
                              return const Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SizedBox(width: 18, height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2)),
                                ),
                              );
                            }
                            final message = _messages[index];
                            final isUser = message.role == 'user';
                            return Align(
                              alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                              child: Container(
                                constraints: BoxConstraints(
                                  maxWidth: MediaQuery.sizeOf(context).width * 0.84,
                                ),
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
                                decoration: BoxDecoration(
                                  color: isUser ? colors.primaryContainer : colors.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(19),
                                ),
                                child: SelectableText(
                                  message.content,
                                  style: TextStyle(
                                    color: isUser ? colors.onPrimaryContainer : colors.onSurface,
                                    height: 1.42,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _messageController,
                            minLines: 1,
                            maxLines: 5,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _sendMessage(),
                            decoration: InputDecoration(
                              hintText: 'Message your local model…',
                              filled: true,
                              fillColor: colors.surfaceContainerLow,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 17, vertical: 13),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(22),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          tooltip: 'Send message',
                          onPressed: _sending ? null : _sendMessage,
                          icon: const Icon(Icons.arrow_upward_rounded),
                          style: IconButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            backgroundColor: colors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _providerSettings(ColorScheme colors) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.hostApi != null) ...[
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('PocketLink Host'),
                  selected: !_useExternalProvider,
                  onSelected: (_) => _switchProvider(external: false),
                ),
                ChoiceChip(
                  label: const Text('Another provider'),
                  selected: _useExternalProvider,
                  onSelected: (_) => _switchProvider(external: true),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          Text('CONNECT A LOCAL MODEL', style: theme.textTheme.labelSmall?.copyWith(
            color: colors.primary, letterSpacing: 1.1, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('Connect to PocketLink Host or another OpenAI-compatible local inference server.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
          const SizedBox(height: 12),
          TextField(
            controller: _endpointController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            readOnly: _usesHost,
            decoration: InputDecoration(
              labelText: _usesHost ? 'Connected Host API' : 'API base URL',
              hintText: 'http://100.x.y.z:8000/v1',
              helperText: _usesHost
                  ? 'Using the active PocketLink Host connection.'
                  : 'PocketLink Host: use its Tailscale IP and port 8000.',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _modelController,
            decoration: InputDecoration(
              labelText: 'Model ID',
              hintText: 'Discover models or enter an ID',
              suffixIcon: _models.isEmpty ? null : PopupMenuButton<String>(
                icon: const Icon(Icons.arrow_drop_down_rounded),
                onSelected: (value) => setState(() => _modelController.text = value),
                itemBuilder: (_) => _models.map((model) =>
                  PopupMenuItem(value: model, child: Text(model))).toList(),
              ),
            ),
          ),
          if (!_usesHost) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _apiKeyController,
            obscureText: true,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'API key / Host password',
              hintText: 'PocketLink Host uses its existing server password.',
            ),
          ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _checking ? null : _discoverModels,
                  icon: _checking
                      ? const SizedBox(width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_tethering_rounded),
                  label: Text(_checking ? 'Checking' : 'Test & find models'),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _saveSettings,
                child: const Text('Save'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(_usesHost
              ? 'Using the connected Host session. Load a GGUF model from Host → Modules → Local AI before chatting.'
              : 'PocketLink Host runs its loaded GGUF model locally. Other compatible providers can be connected when their API server is enabled. This chat does not execute PocketLink MCP tools.',
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        ],
      ),
    );
  }

  Widget _emptyState(ThemeData theme) {
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Icon(Icons.auto_awesome_rounded, size: 32, color: colors.primary),
            ),
            const SizedBox(height: 16),
            Text('Your private AI space', style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text('Connect to a model running on this device or on your PocketLink Host. Messages go to the configured endpoint; Host-managed inference stays on the Host.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
            if (_modelController.text.trim().isNotEmpty) ...[
              const SizedBox(height: 18),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('TRY A PROMPT', style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  letterSpacing: 1.0,
                  fontWeight: FontWeight.w700,
                )),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.lightbulb_outline_rounded, size: 16),
                    label: const Text('Explain a concept'),
                    onPressed: _sending ? null : () {
                      _messageController.text = 'Explain a difficult concept in simple terms, with an example.';
                      _sendMessage();
                    },
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.summarize_outlined, size: 16),
                    label: const Text('Summarize text'),
                    onPressed: _sending ? null : () {
                      _messageController.text = 'Help me summarize the following text: ';
                      _messageController.selection = TextSelection.collapsed(
                        offset: _messageController.text.length,
                      );
                    },
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.edit_note_rounded, size: 16),
                    label: const Text('Help me write'),
                    onPressed: _sending ? null : () {
                      _messageController.text = 'Help me draft and improve this: ';
                      _messageController.selection = TextSelection.collapsed(
                        offset: _messageController.text.length,
                      );
                    },
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            TextButton.icon(
              onPressed: () => setState(() => _showSettings = true),
              icon: const Icon(Icons.tune_rounded),
              label: const Text('Provider settings'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChatMessage {
  const _ChatMessage({required this.role, required this.content});
  final String role;
  final String content;
}
