import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/offline_file_cache.dart';
import 'package:pocketlink_client/core/network/server_api.dart';

class _CacheHttpAdapter implements HttpClientAdapter {
  final slowRequestStarted = Completer<void>();
  final releaseSlowRequest = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.queryParameters['path'] == 'slow.bin') {
      if (!slowRequestStarted.isCompleted) {
        slowRequestStarted.complete();
      }
      await releaseSlowRequest.future;
    }
    return ResponseBody.fromBytes(
      Uint8List.fromList([1, 2, 3, 4]),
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
  late _CacheHttpAdapter adapter;

  setUp(() async {
    supportDirectory =
        await Directory.systemTemp.createTemp('pocketlink-cache-recovery-');
    final cacheDirectory =
        Directory('${supportDirectory.path}/pocketlink/offline-cache');
    await cacheDirectory.create(recursive: true);
    await File('${cacheDirectory.path}/index.json')
        .writeAsString('{ definitely not valid json');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return supportDirectory.path;
      }
      return null;
    });

    adapter = _CacheHttpAdapter();
    api = ServerApi(
      baseUrl: 'http://127.0.0.1:8000',
      username: 'cache-recovery-test',
      password: 'cache-recovery-test',
      httpClientAdapter: adapter,
    );
    cache = OfflineFileCache(maxBytes: 16);
  });

  tearDown(() async {
    api.close(force: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  test('recovers a corrupt index and clear invalidates an active download',
      () async {
    expect(await cache.list(), isEmpty);

    final recovered = await cache.cache(
      api: api,
      path: 'recovered.bin',
      name: 'recovered.bin',
      size: 4,
      modified: 'now',
    );
    final index = File(
      '${supportDirectory.path}/pocketlink/offline-cache/index.json',
    );
    final decodedIndex = jsonDecode(await index.readAsString()) as List;
    expect(decodedIndex, hasLength(1));
    expect(decodedIndex.single['key'], recovered.key);

    final pending = cache.cache(
      api: api,
      path: 'slow.bin',
      name: 'slow.bin',
      size: 4,
      modified: 'now',
    );
    await adapter.slowRequestStarted.future;

    // Complete clear before releasing the response so the generation change
    // must prevent the in-flight request from repopulating the cache.
    await cache.clear();
    adapter.releaseSlowRequest.complete();

    await expectLater(pending, throwsA(isA<StateError>()));
    expect(await cache.list(), isEmpty);
    expect(jsonDecode(await index.readAsString()), isEmpty);
    expect(await File(recovered.localPath).exists(), isFalse);
  });
}
