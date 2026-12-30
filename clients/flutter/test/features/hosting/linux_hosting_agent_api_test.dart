import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/hosting/linux_hosting_agent_api.dart';

void main() {
  group('LinuxHostingAgentApi', () {
    group('isValidEndpoint', () {
      test('accepts HTTPS host endpoints', () {
        expect(
          LinuxHostingAgentApi.isValidEndpoint('https://hosting.example.com'),
          isTrue,
        );
      });

      test('accepts loopback HTTP for local development', () {
        expect(
          LinuxHostingAgentApi.isValidEndpoint('http://127.0.0.1:8090'),
          isTrue,
        );
        expect(
          LinuxHostingAgentApi.isValidEndpoint('http://localhost:8090'),
          isTrue,
        );
      });

      test('rejects remote cleartext and credential-bearing endpoints', () {
        expect(
          LinuxHostingAgentApi.isValidEndpoint('http://hosting.example.com'),
          isFalse,
        );
        expect(
          LinuxHostingAgentApi.isValidEndpoint('https://user:pass@hosting.example.com'),
          isFalse,
        );
        expect(
          LinuxHostingAgentApi.isValidEndpoint('https://hosting.example.com/path'),
          isFalse,
        );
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

    test('remote deployment and host-management methods validate identifiers before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(api.deploymentHistory(config, 'invalid'), throwsA(isA<FormatException>()));
      await expectLater(
        api.rollback(config, appId: 'a' * 32, releaseId: '../escape'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(api.alerts(config, 'invalid'), throwsA(isA<FormatException>()));
      await expectLater(
        api.configureDomain(config, appId: 'a' * 32, domain: 'bad domain'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(api.removeDomain(config, 'invalid'), throwsA(isA<FormatException>()));
      await expectLater(api.deleteApplication(config, 'invalid'), throwsA(isA<FormatException>()));
      await expectLater(api.downloadBackup(config, 'invalid'), throwsA(isA<FormatException>()));
    });

    test('createSftpUser rejects invalid usernames and weak passwords before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.createSftpUser(
          config,
          username: '../escape',
          password: 'a-strong-sftp-password-2026',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.createSftpUser(
          config,
          username: 'alice',
          password: 'short',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('connectTerminal rejects invalid application identifiers before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.connectTerminal(config, appId: '../escape'),
        throwsA(isA<FormatException>()),
      );
    });

    test('healthCheck methods reject invalid paths and bounds before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.healthCheck(config, 'invalid'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateHealthCheck(
          config,
          appId: 'a' * 32,
          path: 'https://example.com/health',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateHealthCheck(
          config,
          appId: 'a' * 32,
          path: '/health/../admin',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateHealthCheck(
          config,
          appId: 'a' * 32,
          path: '/health',
          expectedStatus: 500,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateHealthCheck(
          config,
          appId: 'a' * 32,
          path: '/health',
          requestTimeoutSeconds: 0.01,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateHealthCheck(
          config,
          appId: 'a' * 32,
          path: '/health',
          startupTimeoutSeconds: 121,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.resetHealthCheck(config, 'invalid'),
        throwsA(isA<FormatException>()),
      );
    });

    test('metrics rejects invalid application identifiers before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.metrics(config, 'invalid'),
        throwsA(isA<FormatException>()),
      );
    });

    test('metricsHistory validates identifiers and query bounds before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.metricsHistory(config, 'invalid'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.metricsHistory(config, 'a' * 32, limit: 1001),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.metricsHistory(config, 'a' * 32, since: -1),
        throwsA(isA<FormatException>()),
      );
    });

    test('updateSftpUser requires a valid username and at least one change', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.updateSftpUser(config, username: '../escape', enabled: false),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateSftpUser(config, username: 'alice'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.updateSftpUser(
          config,
          username: 'alice',
          password: 'short',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('SFTP public-key methods reject invalid account IDs, key IDs and payloads before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.sftpUserKeys(config, username: '../escape'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.addSftpUserKey(
          config,
          username: 'alice',
          publicKey: 'short',
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.addSftpUserKey(
          config,
          username: 'alice',
          publicKey: 'A' * 50 + String.fromCharCode(10) + 'B' * 50,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.deleteSftpUserKey(
          config,
          username: 'alice',
          keyId: '../escape',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('database schema and query methods reject invalid inputs before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.inspectDatabaseSchema(config, appId: 'invalid', name: 'records'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.inspectDatabaseSchema(config, appId: 'a' * 32, name: '../escape'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.queryDatabase(config, appId: 'a' * 32, name: 'records', query: 'DELETE FROM records'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.queryDatabase(config, appId: 'a' * 32, name: 'records', query: 'SELECT 1', maxRows: 101),
        throwsA(isA<FormatException>()),
      );
    });

    test('deployGitHub rejects unsafe repository URLs and malformed tokens before network access', () async {
      const config = LinuxHostingAgentConfig(
        endpoint: 'https://hosting.example.com',
        token: '0123456789abcdef0123456789abcdef',
      );
      final api = LinuxHostingAgentApi();

      await expectLater(
        api.deployGitHub(
          config,
          appId: 'a' * 32,
          repositoryUrl: 'http://github.com/owner/repo',
          branch: 'main',
          isStatic: true,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.deployGitHub(
          config,
          appId: 'a' * 32,
          repositoryUrl: 'https://github.com/owner/repo',
          branch: 'main',
          accessToken: 'token with spaces',
          isStatic: false,
        ),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        api.deployGitHub(
          config,
          appId: 'invalid',
          repositoryUrl: 'https://github.com/owner/repo',
          branch: 'main',
          isStatic: true,
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
