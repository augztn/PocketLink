import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/hosting/linux_hosting_agent_api.dart';

void main() {
  group('LinuxHostingAgentApi.isValidEndpoint', () {
    test('accepts HTTPS host endpoints', () {
      expect(LinuxHostingAgentApi.isValidEndpoint('https://hosting.example.com'), isTrue);
    });

    test('accepts loopback HTTP for local development', () {
      expect(LinuxHostingAgentApi.isValidEndpoint('http://127.0.0.1:8090'), isTrue);
      expect(LinuxHostingAgentApi.isValidEndpoint('http://localhost:8090'), isTrue);
    });

    test('rejects remote cleartext and credential-bearing endpoints', () {
      expect(LinuxHostingAgentApi.isValidEndpoint('http://hosting.example.com'), isFalse);
      expect(LinuxHostingAgentApi.isValidEndpoint('https://user:pass@hosting.example.com'), isFalse);
      expect(LinuxHostingAgentApi.isValidEndpoint('https://hosting.example.com/path'), isFalse);
    });
  });
}
