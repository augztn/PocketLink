import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/storage/widgets/host_cloudflare_tunnel_card.dart';

void main() {
  testWidgets('Copy secret enables immediately when a secret is entered', (tester) async {
    final workerUrlController = TextEditingController();
    final secretController = TextEditingController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HostCloudflareTunnelCard(
              workerUrlController: workerUrlController,
              secretController: secretController,
              mode: 'permanent',
              configured: false,
              autoStart: false,
              obscureSecret: true,
              busy: false,
              status: const <String, dynamic>{},
              onModeChanged: (_) {},
              onAutoStartChanged: (_) {},
              onToggleSecretVisibility: () {},
              onGenerateSecret: () {},
              onSave: () {},
              onStart: () {},
              onStop: () {},
              onCopySecret: () {},
              onCopyUrl: () {},
            ),
          ),
        ),
      ),
    );

    final copyButton = find.ancestor(
      of: find.text('Copy secret'),
      matching: find.byType(OutlinedButton),
    );
    expect(tester.widget<OutlinedButton>(copyButton).onPressed, isNull);

    await tester.enterText(find.byType(TextField).at(1), 'new-secret');
    await tester.pump();

    expect(tester.widget<OutlinedButton>(copyButton).onPressed, isNotNull);

    workerUrlController.dispose();
    secretController.dispose();
  });
  testWidgets('hides unverified Quick Tunnel URLs while DNS recovery continues', (tester) async {
    final workerUrlController = TextEditingController();
    final secretController = TextEditingController();
    const candidateUrl = 'https://quiet-marble-otter.trycloudflare.com';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HostCloudflareTunnelCard(
              workerUrlController: workerUrlController,
              secretController: secretController,
              mode: 'quick',
              configured: false,
              autoStart: false,
              obscureSecret: true,
              busy: false,
              status: const <String, dynamic>{
                'mode': 'quick',
                'state': 'ERROR',
                'running': true,
                'candidateUrl': candidateUrl,
                'lastError': 'DNS resolution failed.',
              },
              onModeChanged: (_) {},
              onAutoStartChanged: (_) {},
              onToggleSecretVisibility: () {},
              onGenerateSecret: () {},
              onSave: () {},
              onStart: () {},
              onStop: () {},
              onCopySecret: () {},
              onCopyUrl: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('Unverified temporary link'), findsNothing);
    expect(find.text(candidateUrl), findsNothing);
    expect(find.byTooltip('Copy verified public login URL'), findsNothing);
    expect(find.text('Stop tunnel'), findsOneWidget);
    expect(find.text('Start tunnel'), findsNothing);

    workerUrlController.dispose();
    secretController.dispose();
  });


  testWidgets('shows and allows copying only a verified public URL', (tester) async {
    final workerUrlController = TextEditingController();
    final secretController = TextEditingController();
    const publicUrl = 'https://quiet-marble-otter.trycloudflare.com';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HostCloudflareTunnelCard(
              workerUrlController: workerUrlController,
              secretController: secretController,
              mode: 'quick',
              configured: false,
              autoStart: false,
              obscureSecret: true,
              busy: false,
              status: const <String, dynamic>{
                'mode': 'quick',
                'state': 'CONNECTED',
                'connected': true,
                'running': true,
                'publicUrl': publicUrl,
              },
              onModeChanged: (_) {},
              onAutoStartChanged: (_) {},
              onToggleSecretVisibility: () {},
              onGenerateSecret: () {},
              onSave: () {},
              onStart: () {},
              onStop: () {},
              onCopySecret: () {},
              onCopyUrl: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('Verified public link'), findsOneWidget);
    expect(find.text(publicUrl), findsOneWidget);
    expect(find.byTooltip('Copy verified public login URL'), findsOneWidget);

    workerUrlController.dispose();
    secretController.dispose();
  });

}
