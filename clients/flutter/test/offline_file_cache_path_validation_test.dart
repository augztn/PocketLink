import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/offline_file_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  late Directory supportDirectory;
  late Directory cacheDirectory;
  late File externalFile;

  setUp(() async {
    supportDirectory =
        await Directory.systemTemp.createTemp('pocketlink-cache-path-');
    cacheDirectory =
        Directory('${supportDirectory.path}/pocketlink/offline-cache');
    await cacheDirectory.create(recursive: true);
    externalFile = File('${supportDirectory.parent.path}/pocketlink-outside-${supportDirectory.uri.pathSegments.last}.bin');
    await externalFile.writeAsString('must-not-be-deleted');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return supportDirectory.path;
      }
      return null;
    });

    final index = File('${cacheDirectory.path}/index.json');
    await index.writeAsString(jsonEncode([
      {
        'key': 'untrusted-entry',
        'server': 'server',
        'path': 'outside.bin',
        'volume': null,
        'name': 'outside.bin',
        'size': 20,
        'modified': 'now',
        'localPath': externalFile.path,
        'accessedAt': DateTime.now().toIso8601String(),
      },
    ]));
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
    if (await externalFile.exists()) await externalFile.delete();
  });

  test('ignores index entries pointing outside the cache directory', () async {
    final cache = OfflineFileCache();

    expect(await cache.list(), isEmpty);
    await cache.clear();

    expect(await externalFile.exists(), isTrue);
    expect(await externalFile.readAsString(), 'must-not-be-deleted');
  });
}
