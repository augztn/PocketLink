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
  test('cancelBuild rejects invalid identifiers before network access', () async {
    const config = LinuxHostingAgentConfig(
      endpoint: 'https://hosting.example.com',
      token: '0123456789abcdef0123456789abcdef',
    );
    final api = LinuxHostingAgentApi();

    await expectLater(
      api.cancelBuild(config, appId: 'invalid', buildId: 'invalid'),
      throwsA(isA<FormatException>()),
    );
  });
}
