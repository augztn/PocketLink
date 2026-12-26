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

  setUp(() async {
    supportDirectory =
        await Directory.systemTemp.createTemp('pocketlink-cache-index-');
    cacheDirectory =
        Directory('${supportDirectory.path}/pocketlink/offline-cache');
    await cacheDirectory.create(recursive: true);

    final validFile = File('${cacheDirectory.path}/valid.bin');
    final invalidFile = File('${cacheDirectory.path}/negative.bin');
    await validFile.writeAsBytes([1, 2, 3, 4]);
    await invalidFile.writeAsBytes([5, 6, 7, 8]);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return supportDirectory.path;
      }
      return null;
    });

    await File('${cacheDirectory.path}/index.json').writeAsString(
      jsonEncode([
        {
          'key': 'valid-key',
          'server': 'server',
          'path': 'valid.bin',
          'volume': null,
          'name': 'valid.bin',
          'size': 4,
          'modified': 'now',
          'localPath': validFile.path,
          'accessedAt': DateTime.now().toIso8601String(),
        },
        {
          'key': 'negative-key',
          'server': 'server',
          'path': 'negative.bin',
          'volume': null,
          'name': 'negative.bin',
          'size': -4,
          'modified': 'now',
          'localPath': invalidFile.path,
          'accessedAt': DateTime.now().toIso8601String(),
        },
      ]),
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  test('ignores negative-size records without deleting their files', () async {
    final cache = OfflineFileCache();

    final entries = await cache.list();

    expect(entries.map((entry) => entry.key), ['valid-key']);
    expect(await File('${cacheDirectory.path}/valid.bin').exists(), isTrue);
    expect(await File('${cacheDirectory.path}/negative.bin').exists(), isTrue);
  });
}
