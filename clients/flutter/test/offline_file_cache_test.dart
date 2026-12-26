import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/offline_file_cache.dart';
import 'package:pocketlink_client/core/network/server_api.dart';

// Keep the regression test independent of TestWidgetsFlutterBinding's HTTP override.
class _ControlledHttpAdapter implements HttpClientAdapter {
  final requestStarted = Completer<void>();
  final releaseSlowRequest = Completer<void>();
  int requestCount = 0;
  Uint8List responseBytes = Uint8List.fromList([1, 2, 3, 4]);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    if (options.queryParameters['path'] == 'slow.bin') {
      if (!requestStarted.isCompleted) requestStarted.complete();
      await releaseSlowRequest.future;
    }
    return ResponseBody.fromBytes(
      responseBytes,
      HttpStatus.ok,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  late Directory supportDirectory;
  late ServerApi api;
  late OfflineFileCache cache;
  late _ControlledHttpAdapter adapter;

  setUp(() async {
    supportDirectory =
        await Directory.systemTemp.createTemp('pocketlink-offline-cache-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return supportDirectory.path;
      }
      return null;
    });
    adapter = _ControlledHttpAdapter();
    api = ServerApi(
      baseUrl: 'http://127.0.0.1:8000',
      username: 'cache-test',
      password: 'cache-test',
      httpClientAdapter: adapter,
    );
    cache = OfflineFileCache(maxBytes: 1024 * 1024);
  });

  tearDown(() async {
    api.close(force: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  test('cancels a response that exceeds the cache limit', () async {
    adapter.responseBytes = Uint8List(1024 * 1024 + 128 * 1024);
    await expectLater(
      cache.cache(
        api: api,
        path: 'oversized.bin',
        name: 'oversized.bin',
        size: 4,
        modified: 'now',
      ),
      throwsA(isA<StateError>()),
    );
    expect(await cache.list(), isEmpty);
    final cacheDirectory = Directory(
      '${supportDirectory.path}/pocketlink/offline-cache',
    );
    final remaining = await cacheDirectory
        .list()
        .where((entity) => entity.path.endsWith('.part'))
        .toList();
    expect(remaining, isEmpty);
  });

  test('deduplicates downloads, protects removals, and refreshes LRU', () async {
    // Start both callers in the same turn to cover the in-flight
    // registration race, not only requests arriving after a download starts.
    final first = cache.cache(
      api: api, path: 'slow.bin', name: 'slow.bin', size: 4, modified: 'now',
    );
    final second = cache.cache(
      api: api, path: 'slow.bin', name: 'slow.bin', size: 4, modified: 'now',
    );
    await adapter.requestStarted.future;
    final removal = cache.remove(cache.serverId(api), null, 'slow.bin');
    adapter.releaseSlowRequest.complete();

    await expectLater(first, throwsA(isA<StateError>()));
    await expectLater(second, throwsA(isA<StateError>()));
    await removal;
    expect(adapter.requestCount, 1);
    expect(await cache.find(cache.serverId(api), null, 'slow.bin'), isNull);
    expect(await cache.list(), isEmpty);

    final cached = await cache.cache(
      api: api, path: 'recent.bin', name: 'recent.bin', size: 3, modified: 'now',
    );
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final found = await cache.find(cache.serverId(api), null, 'recent.bin');
    expect(found, isNotNull);
    expect(found!.accessedAt.isAfter(cached.accessedAt), isTrue);
    final index = File(
      '${supportDirectory.path}/pocketlink/offline-cache/index.json',
    );
    expect(await index.exists(), isTrue);
    expect(
      await index.readAsString(),
      contains(found.accessedAt.toIso8601String()),
    );

    // Server-scoped clear must preserve another server's cached files.
    final secondApi = ServerApi(
      baseUrl: 'http://127.0.0.1:8000',
      username: 'another-cache-test',
      password: 'cache-test',
      httpClientAdapter: adapter,
    );
    try {
      final secondServer = cache.serverId(secondApi);
      final other = await cache.cache(
        api: secondApi,
        path: 'other.bin',
        name: 'other.bin',
        size: 4,
        modified: 'now',
      );
      await cache.clear(server: cache.serverId(api));
      expect(await cache.list(server: cache.serverId(api)), isEmpty);
      expect(await cache.list(server: secondServer), hasLength(1));
      expect(await File(found.localPath).exists(), isFalse);
      expect(await File(other.localPath).exists(), isTrue);

      // Global clear removes the remaining entry as well.
      await cache.clear();
      expect(await cache.list(), isEmpty);
      expect(await File(other.localPath).exists(), isFalse);
      expect((await index.readAsString()).trim(), '[]');
    } finally {
      secondApi.close(force: true);
    }
  });
}
