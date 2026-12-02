import 'dart:convert';

import 'package:flutter/services.dart';

/// Internal bridge to the native PocketLink Host MCP registry.
///
/// This does not create a network endpoint. Requests are dispatched inside
/// the Android app process through the existing SAF platform channel.
class NativeMcpGateway {
  NativeMcpGateway._();

  static const MethodChannel _channel = MethodChannel('pocketlink/saf');

  static Future<Map<String, dynamic>> request(
    Map<String, dynamic> jsonRpcRequest,
  ) async {
    final encoded = jsonEncode(jsonRpcRequest);
    if (encoded.length > 256 * 1024) {
      throw ArgumentError.value(
        encoded.length,
        'jsonRpcRequest',
        'MCP requests must be smaller than 256 KiB.',
      );
    }
    final response = await _channel.invokeMethod<String>(
      'mcpRequest',
      <String, Object?>{'request': encoded},
    );
    if (response == null || response.isEmpty) {
      throw StateError('The PocketLink Host MCP gateway returned no response.');
    }
    final decoded = jsonDecode(response);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('The MCP gateway returned an invalid JSON-RPC response.');
    }
    return decoded;
  }
}
