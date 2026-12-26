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
        await Directory.systemTemp.createTemp('pocketlink-cache-backup-');
    cacheDirectory =
        Directory('${supportDirectory.path}/pocketlink/offline-cache');
    await cacheDirectory.create(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return supportDirectory.path;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  test('restores the indexed file after an interrupted replacement', () async {
    const key = 'interrupted-replacement';
    final target = File('${cacheDirectory.path}/$key.bin');
    final backup = File('${target.path}.previous.123456789');
    await backup.writeAsBytes([1, 2, 3, 4]);
    await File('${cacheDirectory.path}/index.json').writeAsString(
      jsonEncode([
        {
          'key': key,
          'server': 'server',
          'path': 'media.bin',
          'volume': null,
          'name': 'media.bin',
          'size': 4,
          'modified': 'now',
          'localPath': target.path,
          'accessedAt': DateTime.now().toIso8601String(),
        },
      ]),
    );

    final entries = await OfflineFileCache().list();

    expect(entries, hasLength(1));
    expect(entries.single.key, key);
    expect(await target.readAsBytes(), [1, 2, 3, 4]);
    expect(await backup.exists(), isFalse);
  });
}
