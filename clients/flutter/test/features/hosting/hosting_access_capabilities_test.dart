import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/hosting_api_models.dart';
import 'package:pocketlink_client/features/home/explore_search_screens.dart';

void main() {
  group('HostingAccessCapabilities', () {
    test('parses an Android workspace-only capability response', () {
      final capabilities = HostingAccessCapabilities.fromJson({
        'platform': 'android',
        'workspace_console': true,
        'environment_secrets': true,
        'interactive_shell': false,
        'process_execution': false,
        'ssh': false,
        'sftp': false,
        'ssh_reason': 'Not available on this host.',
      });

      expect(capabilities.platform, 'android');
      expect(capabilities.workspaceConsole, isTrue);
      expect(capabilities.environmentSecrets, isTrue);
      expect(capabilities.interactiveShell, isFalse);
      expect(capabilities.processExecution, isFalse);
      expect(capabilities.ssh, isFalse);
      expect(capabilities.sftp, isFalse);
      expect(capabilities.sshReason, 'Not available on this host.');
    });

    test('defaults absent capabilities to unavailable', () {
      final capabilities = HostingAccessCapabilities.fromJson(const {});
      expect(capabilities.platform, 'unknown');
      expect(capabilities.workspaceConsole, isFalse);
      expect(capabilities.environmentSecrets, isFalse);
      expect(capabilities.interactiveShell, isFalse);
      expect(capabilities.processExecution, isFalse);
      expect(capabilities.ssh, isFalse);
      expect(capabilities.sftp, isFalse);
    });
  });

  group('HostingRuntimeAvailability', () {
    test('parses available and unavailable runtimes without assuming support', () {
      final available = HostingRuntimeAvailability.fromJson({
        'id': 'static',
        'available': true,
      });
      final unavailable = HostingRuntimeAvailability.fromJson({
        'id': 'node',
        'available': false,
        'reason': 'Android runtime execution is not implemented.',
      });

      expect(available.id, 'static');
      expect(available.available, isTrue);
      expect(available.reason, isNull);
      expect(unavailable.id, 'node');
      expect(unavailable.available, isFalse);
      expect(unavailable.reason, contains('not implemented'));
    });

    test('unknown or malformed availability defaults to unavailable', () {
      final runtime = HostingRuntimeAvailability.fromJson(const {});
      expect(runtime.id, isEmpty);
      expect(runtime.available, isFalse);
      expect(runtime.reason, isNull);
    });
  });

  testWidgets('hosting feature details expose platform availability', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: HostingFeatureInfoScreen(
          title: 'Runtime Manager',
          description: 'Manage supported application runtimes.',
          availability: 'Linux Hosting Agent required',
        ),
      ),
    );

    expect(find.text('Runtime Manager'), findsNWidgets(2));
    expect(find.text('Manage supported application runtimes.'), findsOneWidget);
    expect(find.text('Linux Hosting Agent required'), findsOneWidget);
  });

}
