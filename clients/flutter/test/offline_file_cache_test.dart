import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/offline_file_cache.dart';
import 'package:pocketlink_client/core/network/server_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  late Directory supportDirectory;
  late HttpServer server;
  late ServerApi api;
  late OfflineFileCache cache;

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

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    api = ServerApi(
      baseUrl: 'http://127.0.0.1:${server.port}',
      username: 'cache-test',
      password: 'cache-test',
    );
    cache = OfflineFileCache(maxBytes: 1024 * 1024);
  });

  tearDown(() async {
    api.close(force: true);
    await server.close(force: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  test('deduplicates downloads and prevents removal from being undone', () async {
    final requestStarted = Completer<void>();
    final releaseDownload = Completer<void>();
    var requestCount = 0;

    server.listen((request) async {
      requestCount++;
      if (request.uri.queryParameters['path'] == 'slow.bin') {
        if (!requestStarted.isCompleted) requestStarted.complete();
        await releaseDownload.future;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });

    final first = cache.cache(
      api: api,
      path: 'slow.bin',
      name: 'slow.bin',
      size: 4,
      modified: 'now',
    );
    await requestStarted.future;
    final second = cache.cache(
      api: api,
      path: 'slow.bin',
      name: 'slow.bin',
      size: 4,
      modified: 'now',
    );
    final removal = cache.remove(cache.serverId(api), null, 'slow.bin');
    releaseDownload.complete();

    await expectLater(first, throwsA(isA<StateError>()));
    await expectLater(second, throwsA(isA<StateError>()));
    await removal;
    expect(requestCount, 1);
    expect(await cache.find(cache.serverId(api), null, 'slow.bin'), isNull);
    expect(await cache.list(), isEmpty);
  });

  test('find refreshes the persisted LRU access timestamp', () async {
    server.listen((request) async {
      request.response.statusCode = HttpStatus.ok;
      request.response.add([9, 8, 7]);
      await request.response.close();
    });

    final cached = await cache.cache(
      api: api,
      path: 'recent.bin',
      name: 'recent.bin',
      size: 3,
      modified: 'now',
    );
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final found = await cache.find(cache.serverId(api), null, 'recent.bin');

    expect(found, isNotNull);
    expect(found!.accessedAt.isAfter(cached.accessedAt), isTrue);
    final index = File(
      '${supportDirectory.path}/pocketlink/offline-cache/index.json',
    );
    expect(await index.exists(), isTrue);
    expect(await index.readAsString(), contains(found.accessedAt.toIso8601String()));
  });
}
