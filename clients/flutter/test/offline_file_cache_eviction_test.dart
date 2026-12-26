import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/offline_file_cache.dart';
import 'package:pocketlink_client/core/network/server_api.dart';

class _FixedCacheHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(Uint8List.fromList([1, 2, 3, 4]), 200);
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

  setUp(() async {
    supportDirectory =
        await Directory.systemTemp.createTemp('pocketlink-cache-eviction-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return supportDirectory.path;
      }
      return null;
    });

    api = ServerApi(
      baseUrl: 'http://127.0.0.1:8000',
      username: 'cache-eviction-test',
      password: 'cache-eviction-test',
      httpClientAdapter: _FixedCacheHttpAdapter(),
    );
    cache = OfflineFileCache(maxBytes: 8);
  });

  tearDown(() async {
    api.close(force: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  test('evicts the least recently used entry and preserves recent files',
      () async {
    final server = cache.serverId(api);
    final first = await cache.cache(
      api: api,
      path: 'first.bin',
      name: 'first.bin',
      size: 4,
      modified: 'now',
    );
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final second = await cache.cache(
      api: api,
      path: 'second.bin',
      name: 'second.bin',
      size: 4,
      modified: 'now',
    );

    await Future<void>.delayed(const Duration(milliseconds: 2));
    final touchedFirst = await cache.find(server, null, 'first.bin');
    expect(touchedFirst, isNotNull);

    final third = await cache.cache(
      api: api,
      path: 'third.bin',
      name: 'third.bin',
      size: 4,
      modified: 'now',
    );

    final entries = await cache.list(server: server);
    expect(entries.map((entry) => entry.path).toSet(),
        {'first.bin', 'third.bin'});
    expect(await File(first.localPath).exists(), isTrue);
    expect(await File(second.localPath).exists(), isFalse);
    expect(await File(third.localPath).exists(), isTrue);
  });

  test('restores evicted entries when index persistence fails', () async {
    final server = cache.serverId(api);
    final first = await cache.cache(
      api: api,
      path: 'first.bin',
      name: 'first.bin',
      size: 4,
      modified: 'now',
    );
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final second = await cache.cache(
      api: api,
      path: 'second.bin',
      name: 'second.bin',
      size: 4,
      modified: 'now',
    );
    await Future<void>.delayed(const Duration(milliseconds: 2));
    await cache.find(server, null, 'first.bin');

    final tempPath =
        '${supportDirectory.path}/pocketlink/offline-cache/index.json.tmp';
    await Directory(tempPath).create();

    await expectLater(
      cache.cache(
        api: api,
        path: 'third.bin',
        name: 'third.bin',
        size: 4,
        modified: 'now',
      ),
      throwsA(isA<FileSystemException>()),
    );

    await Directory(tempPath).delete(recursive: true);
    final entries = await cache.list(server: server);
    expect(entries.map((entry) => entry.path).toSet(),
        {'first.bin', 'second.bin'});
    expect(await File(first.localPath).exists(), isTrue);
    expect(await File(second.localPath).exists(), isTrue);
    expect(
      await File(
        '${supportDirectory.path}/pocketlink/offline-cache/'
        '${cache.serverId(api)}.unused',
      ).exists(),
      isFalse,
    );
  });
}
