import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'server_api_models.dart';
import 'hosting_api_models.dart';

import '../logging/app_logger.dart';

export 'server_api_models.dart';
export 'hosting_api_models.dart';
part 'server_api_transport.dart';
part 'server_api_hosting.dart';

class _CacheEntry<T> {
  const _CacheEntry(this.value, this.expiresAt);
  final T value;
  final DateTime expiresAt;
}

class ServerApi {
  ServerApi({
    required String baseUrl,
    required String username,
    required String password,
    String? bearerToken,
    HttpClientAdapter? httpClientAdapter,
  }) : _transport = _ServerApiTransport(
          baseUrl: baseUrl,
          username: username,
          password: password,
          bearerToken: bearerToken,
          httpClientAdapter: httpClientAdapter,
        );

  final _ServerApiTransport _transport;
  Dio get _dio => _transport.client;

  bool _closed = false;
  bool _musicLibraryUnavailable = false;
  bool _videoMetadataEndpointUnavailable = false;
  bool _videoThumbnailEndpointUnavailable = false;
  // The native Android host uses query-based storage routes. Legacy FastAPI
  // deployments are detected only when the native route returns a route-level 404.
  bool _storageUsesVolumeScopedRoutes = false;
  bool _storageRouteModeResolved = false;
  Future<void>? _storageRouteModeDiscovery;
  final Set<CancelToken> _mediaRequestTokens = {};
  final Map<String, CancelToken> _thumbnailRequestTokens = {};
  final Map<String, CancelToken> _metadataRequestTokens = {};
  final Set<String> _failedThumbnailKeys = {};
  final Set<String> _failedMetadataKeys = {};
  static const _directoryCacheTtl = Duration(seconds: 20);
  static const _maxCachedDirectories = 512;
  static const _indexedMediaCacheTtl = Duration(minutes: 2);
  final Map<String, _CacheEntry<IndexedMediaPage>> _indexedMediaCache = {};
  int _indexedMediaGeneration = 0;
  final Map<String, _CacheEntry<DirectoryListing>> _directoryCache = {};
  final Map<String, Future<DirectoryListing>> _directoryRequests = {};
  _CacheEntry<List<StorageVolume>>? _volumesCache;
  Future<List<StorageVolume>>? _volumesRequest;
  final Map<String, String> _knownVolumeNames = {};
  int _cacheGeneration = 0;

  Future<T> _cachedGet<T>(
    String key,
    Map<String, _CacheEntry<T>> cache,
    Map<String, Future<T>> requests,
    Future<T> Function() load,
  ) {
    final cached = cache[key];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return Future<T>.value(cached.value);
    }
    final existing = requests[key];
    if (existing != null) return existing;

    final generation = _cacheGeneration;
    late final Future<T> request;
    request = load().then<T>((value) {
      if (generation != _cacheGeneration) {
        if (identical(requests[key], request)) requests.remove(key);
        if (_closed) return value;
        return _cachedGet<T>(key, cache, requests, load);
      }
      if (cache.length >= _maxCachedDirectories && !cache.containsKey(key)) {
        cache.remove(cache.keys.first);
      }
      cache[key] = _CacheEntry(value, DateTime.now().add(_directoryCacheTtl));
      return value;
    }).whenComplete(() {
      if (identical(requests[key], request)) requests.remove(key);
    });
    requests[key] = request;
    return request;
  }

  /// Invalidates short-lived directory and volume snapshots after refreshes or writes.
  void invalidateDirectoryCache() {
    _cacheGeneration++;
    _directoryCache.clear();
    _directoryRequests.clear();
    _indexedMediaGeneration++;
    _indexedMediaCache.clear();
    _volumesCache = null;
    _volumesRequest = null;
  }

  String get baseUrl => _dio.options.baseUrl;

  /// Reuses the authenticated Host session for Host-owned APIs outside /api.
  String get authorizationHeader =>
      _dio.options.headers['Authorization']?.toString() ?? '';

  /// Releases the underlying HTTP adapter and cached client state.
  void close({bool force = false}) {
    if (_closed) return;
    _closed = true;
    invalidateDirectoryCache();
    clearMediaCache();
    _transport.close(force: force);
  }

  /// Builds an authenticated streaming URL without downloading media into memory.
  String mediaStreamUrl(String path, {String? volume}) {
    final scopedStorageRoute = _storageUsesVolumeScopedRoutes;
    final endpoint = volume == null
        ? '/api/files/stream'
        : scopedStorageRoute
            ? '/api/storage/$volume/download'
            : '/api/storage/download';
    final query = <String, String>{
      'path': path,
      if (volume != null && !scopedStorageRoute) 'volume': volume,
    };
    return Uri.parse(_dio.options.baseUrl)
        .resolve(endpoint)
        .replace(queryParameters: query)
        .toString();
  }

  /// Opens an authenticated file stream and requests a byte range when resuming.
  Future<Response<ResponseBody>> openDownloadStream({
    required String path,
    String? volume,
    int offset = 0,
    CancelToken? cancelToken,
  }) {
    return _dio.get<ResponseBody>(
      volume == null
          ? '/api/files/stream'
          : _storageUsesVolumeScopedRoutes
              ? '/api/storage/$volume/download'
              : '/api/storage/download',
      queryParameters: {
        'path': path,
        if (volume != null && !_storageUsesVolumeScopedRoutes)
          'volume': volume,
      },
      options: Options(
        responseType: ResponseType.stream,
        headers: offset > 0 ? {'Range': 'bytes=$offset-'} : null,
      ),
      cancelToken: cancelToken,
    );
  }

  /// Headers required by the native media player for authenticated requests.
  Map<String, String> get mediaHeaders => {
        'Authorization': _dio.options.headers['Authorization'] as String,
      };

  final Map<String, Future<Uint8List?>> _thumbnailCache = {};
  final Map<String, Future<VideoMetadata?>> _metadataCache = {};
  final Map<String, Future<AudioTrackMetadata?>> _audioMetadataCache = {};
  final Map<String, Future<Uint8List?>> _musicArtworkCache = {};

  void clearMediaCache() {
    for (final token in _mediaRequestTokens.toList()) {
      if (!token.isCancelled) token.cancel('Media cache invalidated');
    }
    _mediaRequestTokens.clear();
    _thumbnailRequestTokens.clear();
    _metadataRequestTokens.clear();
    _thumbnailCache.clear();
    _metadataCache.clear();
    _audioMetadataCache.clear();
    _musicArtworkCache.clear();
  }

  void cancelMediaRequestsFor(String path, {String? volume}) {
    final key = _mediaCacheKey(path, volume);
    final thumbnail = _thumbnailRequestTokens.remove(key);
    if (thumbnail != null && !thumbnail.isCancelled) {
      thumbnail.cancel('Video thumbnail left the viewport');
    }
    final metadata = _metadataRequestTokens.remove(key);
    if (metadata != null && !metadata.isCancelled) {
      metadata.cancel('Video metadata left the viewport');
    }
    _thumbnailCache.remove(key);
    _metadataCache.remove(key);
    _audioMetadataCache.remove(key);
  }

  void _rememberFailedMediaKey(Set<String> failures, String key) {
    // A failed path remains suppressed until this ServerApi session ends.
    failures.add(key);
  }

  bool _isKnownFailedMediaKey(Set<String> failures, String key) =>
      failures.contains(key);

  bool _isRouteLevelNotFound(DioException error) {
    if (error.response?.statusCode != 404) return false;
    var body = error.response?.data;
    if (body is List<int>) {
      try {
        body = jsonDecode(utf8.decode(body));
      } on FormatException {
        return false;
      }
    } else if (body is String) {
      final text = body.trim();
      if (const {'not found', 'endpoint not found'}.contains(text.toLowerCase())) {
        return true;
      }
      try {
        body = jsonDecode(text);
      } on FormatException {
        return false;
      }
    }
    if (body is! Map) return false;
    final detail = body['detail']?.toString().trim().toLowerCase();
    return const {'not found', 'endpoint not found'}.contains(detail);
  }

  String _mediaCacheKey(String path, String? volume) => '${volume ?? 'internal'}:$path';

  Future<VideoMetadata?> videoMetadata(
    String path, {
    String? volume,
    CancelToken? cancelToken,
  }) {
    final key = _mediaCacheKey(path, volume);
    if (_videoMetadataEndpointUnavailable ||
        _isKnownFailedMediaKey(_failedMetadataKeys, key)) {
      return Future<VideoMetadata?>.value(null);
    }
    final cached = _metadataCache[key];
    if (cached != null) return cached;

    // Every metadata request is cancellable, including callers that do not
    // provide a token (for example, music duration labels).
    final requestToken = cancelToken ?? CancelToken();
    _mediaRequestTokens.add(requestToken);
    _metadataRequestTokens[key] = requestToken;
    late final Future<VideoMetadata?> future;
    future = (() async {
      try {
        final response = await _dio.get<Map<String, dynamic>>(
          '/api/media/metadata',
          queryParameters: {'path': path, if (volume != null) 'volume': volume},
          options: Options(extra: {'pocketlink.priority': 'background'}),
          cancelToken: requestToken,
        );
        return VideoMetadata.fromJson(response.data ?? const {});
      } on DioException catch (error) {
        if (_isRouteLevelNotFound(error)) {
          _videoMetadataEndpointUnavailable = true;
          // A route-level 404 applies to the endpoint, not this file. Cancel
          // other queued metadata reads so they cannot starve useful requests.
          for (final pending in _metadataRequestTokens.values.toSet()) {
            if (!identical(pending, requestToken) && !pending.isCancelled) {
              pending.cancel('Media metadata endpoint is unavailable');
            }
          }
        } else if (error.response?.statusCode == 400 ||
            error.response?.statusCode == 404) {
          _rememberFailedMediaKey(_failedMetadataKeys, key);
        }
        if ((requestToken.isCancelled ||
                error.type == DioExceptionType.cancel) &&
            identical(_metadataCache[key], future)) {
          _metadataCache.remove(key);
        }
        return null;
      } finally {
        _mediaRequestTokens.remove(requestToken);
        if (identical(_metadataRequestTokens[key], requestToken)) {
          _metadataRequestTokens.remove(key);
        }
      }
    })();
    _metadataCache[key] = future;
    if (_metadataCache.length > 128) _metadataCache.remove(_metadataCache.keys.first);
    return future;
  }

  /// Reads technical source properties for one server-backed audio file.
  /// Requests are deduplicated per path for this ServerApi session.
  Future<AudioTrackMetadata?> audioTrackMetadata(
    String path, {String? volume}
  ) {
    final key = _mediaCacheKey(path, volume);
    final cached = _audioMetadataCache[key];
    if (cached != null) return cached;
    late final Future<AudioTrackMetadata?> request;
    var succeeded = false;
    request = (() async {
      try {
        final response = await _dio.get<Map<String, dynamic>>(
          '/api/media/audio-metadata',
          queryParameters: {'path': path, if (volume != null) 'volume': volume},
          options: Options(extra: {'pocketlink.priority': 'background'}),
        );
        succeeded = true;
        return AudioTrackMetadata.fromJson(response.data ?? const {});
      } on DioException {
        return null;
      } finally {
        if (!succeeded && identical(_audioMetadataCache[key], request)) {
          _audioMetadataCache.remove(key);
        }
      }
    })();
    _audioMetadataCache[key] = request;
    if (_audioMetadataCache.length > 128) {
      _audioMetadataCache.remove(_audioMetadataCache.keys.first);
    }
    return request;
  }

  /// Cancels all outstanding metadata reads when their owning screen closes.
  void cancelPendingMetadataRequests({
    String reason = 'Media metadata requests are no longer needed',
  }) {
    for (final token in _metadataRequestTokens.values.toSet()) {
      if (!token.isCancelled) token.cancel(reason);
      _mediaRequestTokens.remove(token);
    }
    _metadataRequestTokens.clear();
    _metadataCache.clear();
  }

  Future<Uint8List?> videoThumbnail(
    String path, {
    String? volume,
    CancelToken? cancelToken,
  }) {
    final key = _mediaCacheKey(path, volume);
    if (_videoThumbnailEndpointUnavailable ||
        _isKnownFailedMediaKey(_failedThumbnailKeys, key)) {
      return Future<Uint8List?>.value(null);
    }
    final cached = _thumbnailCache[key];
    if (cached != null) return cached;
    if (cancelToken != null) {
      _mediaRequestTokens.add(cancelToken);
      _thumbnailRequestTokens[key] = cancelToken;
    }
    late final Future<Uint8List?> future;
    future = (() async {
      try {
        final response = await _dio.get<List<int>>(
          '/api/media/thumbnail',
          queryParameters: {'path': path, if (volume != null) 'volume': volume},
          options: Options(
            responseType: ResponseType.bytes,
            extra: {'pocketlink.priority': 'background'},
          ),
          cancelToken: cancelToken,
        );
        final bytes = response.data;
        return bytes == null || bytes.isEmpty ? null : Uint8List.fromList(bytes);
      } on DioException catch (error) {
        if (_isRouteLevelNotFound(error)) {
          _videoThumbnailEndpointUnavailable = true;
        } else if (error.response?.statusCode == 400 ||
            error.response?.statusCode == 404) {
          _rememberFailedMediaKey(_failedThumbnailKeys, key);
        }
        if (((cancelToken?.isCancelled ?? false) ||
                error.type == DioExceptionType.cancel) &&
            identical(_thumbnailCache[key], future)) {
          _thumbnailCache.remove(key);
        }
        return null;
      } finally {
        if (cancelToken != null) _mediaRequestTokens.remove(cancelToken);
        if (identical(_thumbnailRequestTokens[key], cancelToken)) {
          _thumbnailRequestTokens.remove(key);
        }
      }
    })();
    _thumbnailCache[key] = future;
    if (_thumbnailCache.length > 96) _thumbnailCache.remove(_thumbnailCache.keys.first);
    return future;
  }
  /// Lists revocable credentials issued to individual client devices.
  Future<List<ApiDeviceCredential>> listDeviceCredentials() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/auth/devices');
    final raw = response.data?['devices'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((item) => ApiDeviceCredential.fromJson(
      Map<String, dynamic>.from(item),
    )).toList(growable: false);
  }

  /// Issues a per-device Bearer credential. The secret is returned only once.
  Future<String> createDeviceCredential({required String label}) async {
    final normalized = label.trim();
    if (normalized.isEmpty || normalized.length > 64) {
      throw ArgumentError.value(label, 'label', 'Must contain 1–64 characters.');
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/auth/devices',
      queryParameters: {'label': normalized},
    );
    final token = response.data?['token']?.toString() ?? '';
    if (!token.startsWith('plk_') || token.length > 128) {
      throw const FormatException('The host returned an invalid device credential.');
    }
    return token;
  }

  /// Revokes a device credential by its public identifier.
  Future<bool> revokeDeviceCredential(String id) async {
    final normalized = id.trim();
    if (normalized.isEmpty || normalized.length > 64) {
      throw ArgumentError.value(id, 'id', 'A valid device credential ID is required.');
    }
    final response = await _dio.delete<Map<String, dynamic>>(
      '/api/auth/devices',
      queryParameters: {'id': normalized},
    );
    return response.data?['revoked'] == true;
  }

  Future<DirectoryListing> authenticate({CancelToken? cancelToken}) =>
      listDirectory(
        '',
        cancelToken: cancelToken,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
        maxRetries: 1,
        retryConnectionTimeout: false,
      );

  Future<DirectoryListing> listDirectory(
    String path, {
    CancelToken? cancelToken,
    Duration? connectTimeout,
    Duration? receiveTimeout,
    int? maxRetries,
    bool retryConnectionTimeout = true,
    bool background = false,
  }) => _cachedGet(
        'files:$path',
        _directoryCache,
        _directoryRequests,
        () {
          Future<DirectoryListing> load() async {
            final response = await _dio.get<Map<String, dynamic>>(
              '/api/files/',
              queryParameters: {'path': path},
              options: Options(
                connectTimeout: connectTimeout,
                receiveTimeout: receiveTimeout,
                extra: {
                  if (maxRetries != null) 'pocketlink.maxRetries': maxRetries,
                  'pocketlink.retryConnectionTimeout': retryConnectionTimeout,
                  if (background) 'pocketlink.priority': 'background',
                },
              ),
              cancelToken: cancelToken,
            );
            return DirectoryListing.fromJson(response.data ?? const {});
          }

          // A cancellable caller owns its request; only non-cancellable reads are shared.
          return cancelToken == null
              ? _transport._sharedRead('files:$path', load)
              : load();
        },
      );

  /// Returns recent files from common media/document folders and connected volume roots.
  /// Scans a bounded set of directories only; it never recursively walks storage.
  Future<List<RecentFile>> listRecentFiles({
    int limit = 8,
    List<StorageVolume> volumes = const [],
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return const [];
    const internalCandidates = [
      'DCIM', 'Pictures', 'Download', 'Documents', 'Music', 'Movies',
    ];
    var availableInternal = internalCandidates.toSet();
    try {
      // Authentication already warmed the internal root snapshot. Reuse it
      // to avoid probing folders that do not exist on this host.
      final root = await listDirectory(
        '',
        background: true,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled ?? false) return const [];
      availableInternal = root.items
          .where((item) => item.isDirectory)
          .map((item) => item.name.toLowerCase())
          .toSet();
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) return const [];
      // If root metadata is temporarily unavailable, retain the bounded
      // common-folder fallback rather than suppressing all recent results.
    }
    final candidates = <({String path, String? volume, String volumeName})>[
      for (final path in internalCandidates)
        if (availableInternal.contains(path.toLowerCase()))
          (path: path, volume: null, volumeName: 'Internal storage'),
      for (final volume in volumes.where((item) => item.available))
        (path: '', volume: volume.id, volumeName: volume.name),
    ];

    final found = <RecentFile>[];
    final childDirectories = <({String path, String? volume, String volumeName})>[];
    Future<void> scan(
      ({String path, String? volume, String volumeName}) candidate, {
      bool collectChildren = false,
    }) async {
      if (cancelToken?.isCancelled ?? false) return;
      try {
        final listing = candidate.volume == null
            ? await listDirectory(
                candidate.path,
                background: true,
                cancelToken: cancelToken,
              )
            : await listStorageDirectory(
                candidate.volume!,
                candidate.path,
                background: true,
                cancelToken: cancelToken,
              );
        if (cancelToken?.isCancelled ?? false) return;
        for (final item in listing.items) {
          if (item.name.startsWith('.')) continue;
          final path = candidate.path.isEmpty
              ? item.name
              : '${candidate.path}/${item.name}';
          if (item.isDirectory) {
            if (collectChildren && childDirectories.length < 3) {
              childDirectories.add((
                path: path,
                volume: candidate.volume,
                volumeName: candidate.volumeName,
              ));
            }
          } else {
            found.add(RecentFile(
              file: item,
              path: path,
              volume: candidate.volume,
              volumeName: candidate.volumeName,
            ));
          }
        }
      } catch (_) {
        // A missing, revoked, or unreadable folder must not hide other results.
      }
    }

    // Keep the dashboard's optional recent-file scan off the core lane and
    // cap concurrent directory reads while allowing cancellation on navigation.
    Future<void> scanBatch(
      List<({String path, String? volume, String volumeName})> batch, {
      bool collectChildren = false,
    }) async {
      var next = 0;
      Future<void> worker() async {
        while (next < batch.length && !(cancelToken?.isCancelled ?? false)) {
          final candidate = batch[next++];
          await scan(candidate, collectChildren: collectChildren);
        }
      }

      final workerCount = batch.length.clamp(0, 2).toInt();
      await Future.wait(List.generate(workerCount, (_) => worker()));
    }

    await scanBatch(candidates, collectChildren: true);
    if (!(cancelToken?.isCancelled ?? false)) {
      await scanBatch(childDirectories);
    }

    found.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return found.take(limit.clamp(1, 50).toInt()).toList(growable: false);
  }

  Future<void> uploadFile(
    String path,
    String filename,
    Uint8List bytes, {
    ProgressCallback? onSendProgress,
    CancelToken? cancelToken,
  }) async {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename),
    });
    await _dio.post<void>(
      '/api/files/upload',
      queryParameters: {'path': path},
      data: form,
      onSendProgress: onSendProgress,
      cancelToken: cancelToken,
    );
    invalidateDirectoryCache();
  }

  Future<Map<String, dynamic>> listHostAiModels() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/ai/models');
    return response.data ?? const <String, dynamic>{};
  }

  Future<void> deleteHostAiModel(String filename) async {
    await _dio.delete<void>(
      '/api/ai/models',
      queryParameters: {'filename': filename},
    );
  }

  Future<Map<String, dynamic>> getHostAiRuntime() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/ai/runtime');
    return response.data ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> saveHostAiRuntimeSettings({
    required int contextSize,
    required int threads,
  }) async {
    final response = await _dio.put<Map<String, dynamic>>(
      '/api/ai/runtime/settings',
      data: {'context_size': contextSize, 'threads': threads},
    );
    return response.data ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> loadHostAiModel({
    required String filename,
    required int contextSize,
    required int threads,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/ai/runtime/load',
      data: {
        'filename': filename,
        'context_size': contextSize,
        'threads': threads,
      },
      options: Options(receiveTimeout: const Duration(seconds: 190)),
    );
    return response.data ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> unloadHostAiModel() async {
    final response = await _dio.post<Map<String, dynamic>>('/api/ai/runtime/unload');
    return response.data ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> enqueueHostAiModelDownload(
    String url, String filename,
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/ai/models/download',
      data: {'url': url, 'filename': filename},
    );
    return response.data ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> importHostAiModel(
    String filename,
    String sourcePath, {
    ProgressCallback? onSendProgress,
    CancelToken? cancelToken,
  }) async {
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(sourcePath, filename: filename),
    });
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/ai/models/import',
      data: form,
      onSendProgress: onSendProgress,
      cancelToken: cancelToken,
    );
    return response.data ?? const <String, dynamic>{};
  }

  Future<void> exportHostAiModel(
    String filename,
    String destination, {
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
  }) async {
    await _dio.download(
      '/api/ai/models/download',
      destination,
      queryParameters: {'filename': filename},
      onReceiveProgress: onReceiveProgress,
      cancelToken: cancelToken,
      deleteOnError: true,
    );
  }

  Future<ServerDownloadJob> enqueueServerDownload(
    String url, {String? directory, String? fileName}
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/downloads',
      data: {
        'url': url,
        if (directory != null && directory.trim().isNotEmpty) 'directory': directory.trim(),
        if (fileName != null && fileName.trim().isNotEmpty) 'filename': fileName.trim(),
      },
    );
    return ServerDownloadJob.fromJson(response.data ?? const {});
  }

  Future<List<ServerDownloadJob>> listServerDownloads({
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/downloads',
      cancelToken: cancelToken,
    );
    return (response.data?['items'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ServerDownloadJob.fromJson)
        .toList(growable: false);
  }

  Future<ServerDownloadJob> _serverDownloadAction(
    String id, String action,
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/downloads/$id/$action',
    );
    return ServerDownloadJob.fromJson(response.data ?? const {});
  }

  Future<ServerDownloadJob> pauseServerDownload(String id) =>
      _serverDownloadAction(id, 'pause');

  Future<ServerDownloadJob> resumeServerDownload(String id) =>
      _serverDownloadAction(id, 'resume');

  Future<ServerDownloadJob> cancelServerDownload(String id) =>
      _serverDownloadAction(id, 'cancel');

  Future<void> removeServerDownload(
    String id, {bool deleteFile = false}
  ) async {
    await _dio.delete<void>(
      '/api/downloads/$id',
      queryParameters: {'delete_file': deleteFile},
    );
  }

  /// Downloads an original file directly to disk without buffering it in memory.
  Future<void> downloadToFile(
    String path,
    String destination, {
    String? volume,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
  }) async {
    await _dio.download(
      volume == null ? '/api/files/download' : '/api/storage/download',
      destination,
      queryParameters: {'path': path, if (volume != null) 'volume': volume},
      onReceiveProgress: onReceiveProgress,
      cancelToken: cancelToken,
      deleteOnError: true,
    );
  }

  Future<Uint8List> downloadFile(
    String path, {
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get<List<int>>(
      '/api/files/download',
      queryParameters: {'path': path},
      options: Options(responseType: ResponseType.bytes),
      onReceiveProgress: onReceiveProgress,
      cancelToken: cancelToken,
    );
    return Uint8List.fromList(response.data ?? const <int>[]);
  }

  Future<void> createFolder(String path, String name) async {
    await _dio.post<void>(
      '/api/files/mkdir',
      data: {'path': path, 'name': name},
    );
    invalidateDirectoryCache();
  }

  Future<void> renameItem(String path, String newName) async {
    await _dio.patch<void>(
      '/api/files/rename',
      data: {'path': path, 'new_name': newName},
    );
    invalidateDirectoryCache();
  }

  Future<void> deleteItem(String path) async {
    await _dio.delete<void>(
      '/api/files/item',
      queryParameters: {'path': path},
    );
    invalidateDirectoryCache();
  }

  /// Permanently deletes a music file from internal or SAF-backed storage.
  Future<void> deleteMediaFile(String path, {String? volume}) async {
    if (volume == null || volume == 'internal') {
      await deleteItem(path);
    } else {
      await deleteStorageItem(volume, path);
    }
    clearMediaCache();
  }

  void _rememberStorageVolumes(List<StorageVolume> volumes) {
    for (final volume in volumes) {
      _knownVolumeNames[volume.id] = volume.name;
    }
  }

  Future<List<StorageVolume>> refreshStorageVolumes() async {
    invalidateDirectoryCache();
    final response =
        await _dio.get<Map<String, dynamic>>('/api/storage/volumes');
    final volumes = (response.data?['items'] as List<dynamic>? ?? const [])
        .map((item) => StorageVolume.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    _rememberStorageVolumes(volumes);
    _volumesCache = _CacheEntry(
      volumes,
      DateTime.now().add(_directoryCacheTtl),
    );
    return volumes;
  }

  Future<String?> resolveStorageVolumeId(String previousId) async {
    final previousName = _knownVolumeNames[previousId];
    final volumes = await refreshStorageVolumes();
    if (volumes.any((volume) => volume.id == previousId && volume.available)) {
      return previousId;
    }
    if (previousName != null && previousName.trim().isNotEmpty) {
      final matches = volumes.where((volume) =>
          volume.available && volume.id != 'internal' &&
          volume.name.trim().toLowerCase() == previousName.trim().toLowerCase());
      return matches.length == 1 ? matches.first.id : null;
    }
    final available = volumes.where((volume) =>
        volume.available && volume.id != 'internal').toList(growable: false);
    return available.length == 1 ? available.single.id : null;
  }

  Future<List<StorageVolume>> listStorageVolumes({
    bool forceRefresh = false,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/storage/volumes'),
        type: DioExceptionType.cancel,
        message: 'Storage-volume request cancelled before dispatch.',
      );
    }
    if (forceRefresh && cancelToken == null) return refreshStorageVolumes();
    if (forceRefresh) invalidateDirectoryCache();
    if (!forceRefresh) {
      final cached = _volumesCache;
      if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
        return cached.value;
      }
    }

    // A screen-owned token must own the actual request; sharing a future would
    // let navigation cancel neither its queued slot nor its in-flight socket.
    if (cancelToken != null) {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/storage/volumes',
        cancelToken: cancelToken,
      );
      final volumes = (response.data?['items'] as List<dynamic>? ?? const [])
          .map((item) => StorageVolume.fromJson(item as Map<String, dynamic>))
          .toList(growable: false);
      if (!cancelToken.isCancelled) {
        _rememberStorageVolumes(volumes);
        _volumesCache = _CacheEntry(
          volumes,
          DateTime.now().add(_directoryCacheTtl),
        );
      }
      return volumes;
    }

    final existing = _volumesRequest;
    if (existing != null) return existing;
    final generation = _cacheGeneration;
    late final Future<List<StorageVolume>> request;
    request = _transport._sharedRead<List<StorageVolume>>('storage:volumes', () async {
      final response = await _dio.get<Map<String, dynamic>>('/api/storage/volumes');
      return (response.data?['items'] as List<dynamic>? ?? const [])
          .map((item) => StorageVolume.fromJson(item as Map<String, dynamic>))
          .toList(growable: false);
    }).then<List<StorageVolume>>((volumes) async {
      if (generation != _cacheGeneration) {
        if (identical(_volumesRequest, request)) _volumesRequest = null;
        if (_closed) return volumes;
        return await listStorageVolumes();
      }
      _rememberStorageVolumes(volumes);
      _volumesCache = _CacheEntry(volumes, DateTime.now().add(_directoryCacheTtl));
      return volumes;
    }).whenComplete(() {
      if (identical(_volumesRequest, request)) _volumesRequest = null;
    });
    _volumesRequest = request;
    return request;
  }

  Future<List<Map<String, dynamic>>> remoteHostDiagnostics() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/diagnostics');
    return (response.data?['items'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Future<void> clearRemoteHostDiagnostics() async {
    await _dio.delete<Map<String, dynamic>>('/api/diagnostics');
  }

  Future<Map<String, dynamic>> remoteCloudflareSettings() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/remote/cloudflare');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> saveRemoteCloudflareSettings({
    required String mode,
    required String workerUrl,
    required String secret,
    required bool autoStart,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/remote/cloudflare/config',
      data: {
        'mode': mode,
        'worker_url': workerUrl,
        if (secret.isNotEmpty) 'secret': secret,
        'auto_start': autoStart,
      },
    );
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> startRemoteCloudflare() async {
    final response = await _dio.post<Map<String, dynamic>>('/api/remote/cloudflare/start');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> stopRemoteCloudflare() async {
    final response = await _dio.post<Map<String, dynamic>>('/api/remote/cloudflare/stop');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> remoteMcpManagement() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/remote/mcp');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> setRemoteMcpEnabled(bool enabled) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/remote/mcp',
      data: {'enabled': enabled},
    );
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<bool> revokeRemoteMcpClient(String id) async {
    final response = await _dio.delete<Map<String, dynamic>>(
      '/api/remote/mcp/clients',
      queryParameters: {'id': id},
    );
    return response.data?['revoked'] == true;
  }

  Future<bool> rejectRemoteMcpApproval(String id) async {
    final response = await _dio.delete<Map<String, dynamic>>(
      '/api/remote/mcp/approvals',
      queryParameters: {'id': id},
    );
    return response.data?['rejected'] == true;
  }

  Future<Map<String, dynamic>> hostWebDavSettings() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/network-sharing/webdav');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> updateHostWebDavSettings({
    required bool enabled,
    required bool readEnabled,
    required bool writeEnabled,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/network-sharing/webdav',
      data: {
        'enabled': enabled,
        'read_enabled': readEnabled,
        'write_enabled': writeEnabled,
      },
    );
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> hostDlnaSettings() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/network-sharing/dlna');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> updateHostDlnaSettings({required bool enabled}) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/network-sharing/dlna',
      data: {'enabled': enabled},
    );
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> hostTranscodingSettings() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/network-sharing/transcoding');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> updateHostTranscodingSettings({required bool enabled}) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/network-sharing/transcoding',
      data: {'enabled': enabled},
    );
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> hostAutomaticIndexSettings() async {
    final response = await _dio.get<Map<String, dynamic>>('/api/index/settings');
    return Map<String, dynamic>.from(response.data ?? const {});
  }

  Future<Map<String, dynamic>> updateHostAutomaticIndexSettings({
    required bool enabled,
    required int intervalMinutes,
    required bool scanOnStartup,
    required bool scanOnStorageChange,
  }) async {
    final settings = await updateAutomaticMediaScanning(
      enabled: enabled,
      intervalMinutes: intervalMinutes,
      scanOnStartup: scanOnStartup,
      scanOnStorageChange: scanOnStorageChange,
    );
    return {
      'enabled': settings.enabled,
      'interval_minutes': settings.intervalMinutes,
      'scan_on_startup': settings.scanOnStartup,
      'scan_on_storage_change': settings.scanOnStorageChange,
    };
  }

  Future<HostSystemTelemetry> systemTelemetry() async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/system/telemetry',
      options: Options(extra: {'pocketlink.priority': 'telemetry'}),
    );
    return HostSystemTelemetry.fromJson(response.data ?? const {});
  }

  Future<MediaIndexStatus> mediaIndexStatus({CancelToken? cancelToken}) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/index/status',
      cancelToken: cancelToken,
    );
    return MediaIndexStatus.fromJson(response.data ?? const {});
  }

  Future<List<MediaIndexSource>> mediaIndexSources({
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/index/sources',
      cancelToken: cancelToken,
    );
    return (response.data?['sources'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MediaIndexSource.fromJson)
        .where((source) => source.volume.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<MediaIndexSource>> updateMediaIndexSource({
    required String volume,
    bool? enabled,
    String? excludedPath,
    bool? excluded,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/index/source',
      queryParameters: {
        'volume': volume,
        if (enabled != null) 'enabled': enabled,
        if (excludedPath != null) 'excluded_path': excludedPath,
        if (excluded != null) 'excluded': excluded,
      },
    );
    invalidateIndexedMediaCache();
    return (response.data?['sources'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MediaIndexSource.fromJson)
        .where((source) => source.volume.isNotEmpty)
        .toList(growable: false);
  }

  Future<MediaIndexStatus> startMediaIndexScan({CancelToken? cancelToken}) async {
    invalidateIndexedMediaCache();
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/index/scan',
      cancelToken: cancelToken,
    );
    return MediaIndexStatus.fromJson(response.data ?? const {});
  }

  Future<MediaIndexStatus> retryFailedMediaScan() async {
    final response = await _dio.post<Map<String, dynamic>>('/api/index/retry');
    return MediaIndexStatus.fromJson(response.data ?? const {});
  }

  Future<AutomaticMediaScanSettings> updateAutomaticMediaScanning({
    required bool enabled,
    required int intervalMinutes,
    required bool scanOnStartup,
    required bool scanOnStorageChange,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/index/settings',
      queryParameters: {
        'enabled': enabled,
        'interval_minutes': intervalMinutes,
        'scan_on_startup': scanOnStartup,
        'scan_on_storage_change': scanOnStorageChange,
      },
    );
    return AutomaticMediaScanSettings.fromJson(response.data ?? const {});
  }

  /// Reads embedded music tags from hosts that expose the optional music API.
  Future<List<MusicLibraryTrack>> musicLibrary() async {
    if (_musicLibraryUnavailable) return const [];
    try {
      final response = await _dio.get<Map<String, dynamic>>('/api/music/library');
      return (response.data?['items'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MusicLibraryTrack.fromJson)
          .where((item) => item.path.isNotEmpty)
          .toList(growable: false);
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) {
        // Optional legacy endpoint: remember absence for this ServerApi session.
        _musicLibraryUnavailable = true;
        return const [];
      }
      rethrow;
    }
  }

  /// Fetches embedded album artwork without downloading the audio file.
  Future<Uint8List?> musicArtwork(String path) {
    final cached = _musicArtworkCache[path];
    if (cached != null) return cached;
    final future = () async {
      try {
        final response = await _dio.get<List<int>>(
          '/api/music/artwork',
          queryParameters: {'path': path},
          options: Options(responseType: ResponseType.bytes),
        );
        final bytes = response.data;
        return bytes == null || bytes.isEmpty ? null : Uint8List.fromList(bytes);
      } on DioException {
        return null;
      }
    }();
    _musicArtworkCache[path] = future;
    if (_musicArtworkCache.length > 256) {
      _musicArtworkCache.remove(_musicArtworkCache.keys.first);
    }
    return future;
  }

  void invalidateIndexedMediaCache() {
    _indexedMediaGeneration++;
    _indexedMediaCache.clear();
  }

  Future<IndexedMediaPage> indexedMedia(
    String category, {
    String query = '',
    int limit = 500,
    int offset = 0,
    CancelToken? cancelToken,
  }) async {
    final key = '$category::$query::$limit::$offset';
    final cached = _indexedMediaCache[key];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return cached.value;
    }
    final generation = _indexedMediaGeneration;
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/index/media',
      queryParameters: {
        'category': category,
        'q': query,
        'limit': limit,
        'offset': offset,
      },
      options: Options(extra: {'pocketlink.priority': 'background'}),
      cancelToken: cancelToken,
    );
    final data = response.data ?? const <String, dynamic>{};
    final page = IndexedMediaPage(
      items: (data['items'] as List<dynamic>? ?? const [])
          .map((item) => IndexedFile.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      status: MediaIndexStatus.fromJson(
        data['status'] as Map<String, dynamic>? ?? const {},
      ),
      totalCount: (data['total_count'] as num?)?.toInt(),
    );
    // A scan-time page is only a snapshot of the partially reconciled index.
    // An older in-flight response must also never repopulate a cache after refresh.
    if (generation == _indexedMediaGeneration &&
        !page.status.isScanning &&
        !(cancelToken?.isCancelled ?? false)) {
      if (_indexedMediaCache.length >= 64 && !_indexedMediaCache.containsKey(key)) {
        _indexedMediaCache.remove(_indexedMediaCache.keys.first);
      }
      _indexedMediaCache[key] = _CacheEntry(
        page,
        DateTime.now().add(_indexedMediaCacheTtl),
      );
    }
    return page;
  }

  Future<IndexedMediaPage> searchIndexedFiles(
    String query, {int limit = 100, int offset = 0}
  ) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/index/files',
      queryParameters: {'q': query, 'limit': limit, 'offset': offset},
    );
    final data = response.data ?? const <String, dynamic>{};
    return IndexedMediaPage(
      items: (data['items'] as List<dynamic>? ?? const [])
          .map((item) => IndexedFile.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      status: MediaIndexStatus.fromJson(data['status'] as Map<String, dynamic>? ?? const {}),
    );
  }

  Future<DirectoryListing> listStorageDirectory(
    String volume,
    String path, {
    bool background = false,
    CancelToken? cancelToken,
  }) => _cachedGet(
        'storage:$volume:$path',
        _directoryCache,
        _directoryRequests,
        () {
          Future<DirectoryListing> requestScoped() async {
            final response = await _dio.get<Map<String, dynamic>>(
              '/api/storage/$volume/',
              queryParameters: {'path': path},
              options: Options(
                extra: {
                  if (background) 'pocketlink.priority': 'background',
                },
              ),
              cancelToken: cancelToken,
            );
            return DirectoryListing.fromJson(response.data ?? const {});
          }

          Future<DirectoryListing> requestGeneric() async {
            final response = await _dio.get<Map<String, dynamic>>(
              '/api/storage/list',
              queryParameters: {'volume': volume, 'path': path},
              options: Options(
                extra: {
                  if (background) 'pocketlink.priority': 'background',
                },
              ),
              cancelToken: cancelToken,
            );
            return DirectoryListing.fromJson(response.data ?? const {});
          }

          Future<DirectoryListing> load() async {
            Future<DirectoryListing> useResolvedRoute() =>
                _storageUsesVolumeScopedRoutes
                    ? requestScoped()
                    : requestGeneric();

            if (_storageRouteModeResolved) return useResolvedRoute();

            // Concurrent folder reads must share one route-capability probe.
            // Otherwise every request can race to the legacy endpoint and
            // generate a burst of expected 404s before the first probe settles.
            final activeDiscovery = _storageRouteModeDiscovery;
            if (activeDiscovery != null) {
              await activeDiscovery;
              return useResolvedRoute();
            }

            final discovery = Completer<void>();
            _storageRouteModeDiscovery = discovery.future;
            try {
              try {
                final listing = await requestGeneric();
                _storageUsesVolumeScopedRoutes = false;
                _storageRouteModeResolved = true;
                return listing;
              } on DioException catch (error) {
                if (!_isRouteLevelNotFound(error)) rethrow;
                final listing = await requestScoped();
                _storageUsesVolumeScopedRoutes = true;
                _storageRouteModeResolved = true;
                return listing;
              }
            } finally {
              _storageRouteModeDiscovery = null;
              discovery.complete();
            }
          }

          return cancelToken == null
              ? _transport._sharedRead('storage:$volume:$path', load)
              : load();
        },
      );

  Future<void> uploadStorageFile(
    String volume,
    String path,
    String filename,
    Uint8List bytes, {
    ProgressCallback? onSendProgress,
    CancelToken? cancelToken,
  }) async {
    FormData formData() => FormData.fromMap({
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        });

    Future<void> scopedUpload() => _dio.put<void>(
          '/api/storage/$volume/upload',
          queryParameters: {'path': path},
          data: formData(),
          onSendProgress: onSendProgress,
          cancelToken: cancelToken,
        );

    Future<void> genericUpload() => _dio.post<void>(
          '/api/storage/upload',
          queryParameters: {'volume': volume, 'path': path},
          data: formData(),
          onSendProgress: onSendProgress,
          cancelToken: cancelToken,
        );

    if (_storageUsesVolumeScopedRoutes) {
      try {
        await scopedUpload();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = false;
        await genericUpload();
      }
    } else {
      try {
        await genericUpload();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = true;
        await scopedUpload();
      }
    }
    invalidateDirectoryCache();
  }

  Future<Uint8List> downloadStorageFile(
    String volume,
    String path, {
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
  }) async {
    Future<Uint8List> scopedDownload() async {
      final response = await _dio.get<List<int>>(
        '/api/storage/$volume/download',
        queryParameters: {'path': path},
        options: Options(responseType: ResponseType.bytes),
        onReceiveProgress: onReceiveProgress,
        cancelToken: cancelToken,
      );
      return Uint8List.fromList(response.data ?? const <int>[]);
    }

    Future<Uint8List> genericDownload() async {
      final response = await _dio.get<List<int>>(
        '/api/storage/download',
        queryParameters: {'volume': volume, 'path': path},
        options: Options(responseType: ResponseType.bytes),
        onReceiveProgress: onReceiveProgress,
        cancelToken: cancelToken,
      );
      return Uint8List.fromList(response.data ?? const <int>[]);
    }

    if (_storageUsesVolumeScopedRoutes) {
      try {
        return await scopedDownload();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = false;
        return genericDownload();
      }
    }
    try {
      return await genericDownload();
    } on DioException catch (error) {
      if (!_isRouteLevelNotFound(error)) rethrow;
      _storageUsesVolumeScopedRoutes = true;
      return scopedDownload();
    }
  }

  Future<void> createStorageFolder(
    String volume,
    String path,
    String name,
  ) async {
    Future<void> scopedCreate() => _dio.post<void>(
          '/api/storage/$volume/mkdir',
          queryParameters: {'path': path, 'name': name},
        );

    Future<void> genericCreate() => _dio.post<void>(
          '/api/storage/mkdir',
          data: {'volume': volume, 'path': path, 'name': name},
        );

    if (_storageUsesVolumeScopedRoutes) {
      try {
        await scopedCreate();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = false;
        await genericCreate();
      }
    } else {
      try {
        await genericCreate();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = true;
        await scopedCreate();
      }
    }
    invalidateDirectoryCache();
  }

  Future<void> renameStorageItem(
    String volume,
    String path,
    String name,
  ) async {
    Future<void> scopedRename() => _dio.post<void>(
          '/api/storage/$volume/rename',
          queryParameters: {'path': path, 'name': name},
        );

    Future<void> genericRename() => _dio.post<void>(
          '/api/storage/rename',
          data: {'volume': volume, 'path': path, 'new_name': name},
        );

    if (_storageUsesVolumeScopedRoutes) {
      try {
        await scopedRename();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = false;
        await genericRename();
      }
    } else {
      try {
        await genericRename();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = true;
        await scopedRename();
      }
    }
    invalidateDirectoryCache();
  }

  Future<void> deleteStorageItem(String volume, String path) async {
    Future<void> scopedDelete() => _dio.delete<void>(
          '/api/storage/$volume/item',
          queryParameters: {'path': path},
        );

    Future<void> genericDelete() => _dio.delete<void>(
          '/api/storage/item',
          queryParameters: {'volume': volume, 'path': path},
        );

    if (_storageUsesVolumeScopedRoutes) {
      try {
        await scopedDelete();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = false;
        await genericDelete();
      }
    } else {
      try {
        await genericDelete();
      } on DioException catch (error) {
        if (!_isRouteLevelNotFound(error)) rethrow;
        _storageUsesVolumeScopedRoutes = true;
        await scopedDelete();
      }
    }
    invalidateDirectoryCache();
  }
}
