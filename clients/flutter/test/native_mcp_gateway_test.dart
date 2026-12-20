import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/native_mcp_gateway.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pocketlink/saf');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('forwards JSON-RPC request to native Host gateway', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'mcpRequest');
      final request = jsonDecode(call.arguments['request'] as String);
      expect(request['method'], 'tools/list');
      return jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 7,
        'result': <String, Object?>{'tools': <Object?>[]},
      });
    });

    final response = await NativeMcpGateway.request(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 7,
      'method': 'tools/list',
    });
    expect(response, isNotNull);
    expect(response?['id'], 7);
    expect(response?['result']['tools'], isEmpty);
  });

  test('rejects oversized requests before platform dispatch', () async {
    await expectLater(
      NativeMcpGateway.request(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'padding': List<String>.filled(256 * 1024, 'x').join(),
      }),
      throwsArgumentError,
    );
  });

  test('rejects malformed native responses', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => 'not-json');
    await expectLater(
      NativeMcpGateway.request(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }),
      throwsFormatException,
    );
  });
}
