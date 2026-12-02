import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/storage/local_storage_setup_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pocketlink/saf');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': true,
            'bridgeRunning': true,
            'internalStorageGranted': true,
            'backgroundAccessGranted': true,
            'serverPasswordConfigured': false,
            'discoveredVolumes': <Object?>[],
          };
        case 'token':
          return 'test-token';
        case 'getAutoStartOnBoot':
          return false;
        case 'mediaIndexStatus':
          return jsonEncode({'state': 'idle'});
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('auto-start preference can be enabled and saved', (tester) async {
    var savedValue = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': true,
            'bridgeRunning': true,
            'internalStorageGranted': true,
            'backgroundAccessGranted': true,
            'serverPasswordConfigured': false,
            'discoveredVolumes': <Object?>[],
          };
        case 'token':
          return 'test-token';
        case 'mediaIndexStatus':
          return jsonEncode({'state': 'idle'});
        case 'getAutoStartOnBoot':
          return savedValue;
        case 'setAutoStartOnBoot':
          savedValue = call.arguments['enabled'] as bool;
          return savedValue;
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    final overviewScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-settings')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('Start server on device boot'),
      240,
      scrollable: overviewScrollable.first,
    );
    expect(find.text('Start server on device boot'), findsOneWidget);
    final toggle = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Start server on device boot'),
    );
    expect(toggle.value, isFalse);

    await tester.tap(find.text('Start server on device boot'));
    await tester.pumpAndSettle();

    expect(savedValue, isTrue);
    expect(
      tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, 'Start server on device boot'),
      ).value,
      isTrue,
    );
  });

  testWidgets('shows detected removable storage and its access method', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': true,
            'bridgeRunning': true,
            'internalStorageGranted': true,
            'backgroundAccessGranted': true,
            'serverPasswordConfigured': true,
            'discoveredVolumes': <Object?>[
              <String, Object?>{
                'id': 'usb-test-volume',
                'name': 'SD card',
                'selected': true,
                'access': 'direct',
                'writable': false,
                'state': 'mounted_ro',
              },
              <String, Object?>{
                'id': 'usb-second-volume',
                'name': 'USB drive',
                'selected': false,
                'access': 'not_granted',
                'writable': false,
                'state': 'mounted',
              },
            ],
          };
        case 'token':
          return 'test-token';
        case 'mediaIndexStatus':
          return jsonEncode({'state': 'idle'});
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage'));
    await tester.pumpAndSettle();

    // Keep the complete Storage page in the test viewport. The production
    // ListView remains lazy; a tall viewport avoids coupling this test to
    // nested Scrollable implementation details.
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpAndSettle();

    expect(find.text('SD card'), findsOneWidget);
    expect(find.text('Direct access · read-only'), findsOneWidget);
    expect(find.text('USB drive'), findsOneWidget);
    expect(find.text('Detected · tap to approve folder access'), findsOneWidget);
    expect(find.text('Choose a folder manually'), findsOneWidget);
  });

  testWidgets('Host navigation switches sections and keeps one layout', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Services'), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Host PocketLink on this device'), findsOneWidget);
    expect(find.text('Host readiness'), findsOneWidget);
    expect(find.text('Android storage bridge'), findsOneWidget);
    final overviewScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-overview')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('Manage storage'),
      280,
      scrollable: overviewScrollable,
    );
    expect(find.text('Manage storage'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Security settings'),
      280,
      scrollable: overviewScrollable,
    );
    expect(find.text('Security settings'), findsOneWidget);
    expect(find.byTooltip('Refresh host status'), findsOneWidget);
    expect(find.text('Layout'), findsNothing);
    expect(find.text('Permissions & Access'), findsNothing);
    expect(find.text('External Drives'), findsNothing);

    await tester.tap(find.text('Services'));
    await tester.pumpAndSettle();
    expect(find.text('Media Services'), findsOneWidget);

    await tester.tap(find.text('Storage'));
    await tester.pumpAndSettle();
    final storageScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-storage')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('PocketLink / AI Models'),
      220,
      scrollable: storageScrollable,
    );
    expect(find.text('PocketLink / AI Models'), findsOneWidget);
    expect(find.text('Manage AI models in Services'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Permissions & Access'),
      220,
      scrollable: storageScrollable,
    );
    expect(find.text('Permissions & Access'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('External Drives'),
      220,
      scrollable: storageScrollable,
    );
    expect(find.text('External Drives'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Native server password'), findsOneWidget);
    expect(find.text('Security & Access'), findsOneWidget);
    expect(find.text('General'), findsOneWidget);
    expect(find.text('test-token'), findsNothing);
    final settingsScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-settings')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('Backend bridge token'),
      280,
      scrollable: settingsScrollable,
    );
    expect(find.text('Backend bridge token'), findsOneWidget);
    expect(find.text('Permissions & Access'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Network & Remote Access'),
      280,
      scrollable: settingsScrollable,
    );
    expect(find.text('Network & Remote Access'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Diagnostics & Logs'),
      280,
      scrollable: settingsScrollable,
    );
    expect(find.text('Diagnostics & Logs'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('About PocketLink Host'),
      280,
      scrollable: settingsScrollable,
    );
    expect(find.text('About PocketLink Host'), findsOneWidget);

    // Reveal the token after the scroll assertions. Toggling visibility rebuilds
    // the settings page; keeping that state change last avoids using a
    // Scrollable finder across a PageView child rebuild.
    await tester.ensureVisible(find.byTooltip('Show bridge token'));
    await tester.pump();
    await tester.tap(find.byTooltip('Show bridge token'));
    await tester.pumpAndSettle();
    expect(find.text('test-token'), findsOneWidget);

    await tester.tap(find.text('Services'));
    await tester.pumpAndSettle();
    final servicesScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-services')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('Remote access'),
      260,
      scrollable: servicesScrollable,
    );
    expect(find.text('Remote access'), findsOneWidget);
    expect(find.text('Cloudflare remote access'), findsOneWidget);
    expect(find.text('Permanent Connect'), findsOneWidget);
    expect(find.text('Quick Connect'), findsOneWidget);
  });

  testWidgets('curated AI models can be queued on the Host', (tester) async {
    Map<String, dynamic>? queued;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': true,
            'bridgeRunning': true,
            'internalStorageGranted': true,
            'backgroundAccessGranted': true,
            'serverPasswordConfigured': true,
            'discoveredVolumes': <Object?>[],
          };
        case 'token':
          return 'test-token';
        case 'getAutoStartOnBoot':
          return false;
        case 'mediaIndexStatus':
          return jsonEncode({'state': 'idle'});
        case 'aiModelsList':
          return jsonEncode({'items': <Object?>[]});
        case 'aiRuntimeStatus':
          return <String, Object?>{'available': true, 'loaded': false};
        case 'aiModelDownload':
          queued = Map<String, dynamic>.from(call.arguments as Map);
          return <String, Object?>{'file_name': queued!['filename'], 'status': 'queued'};
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Services'));
    await tester.pumpAndSettle();

    final servicesScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-services')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('Available Models'),
      280,
      scrollable: servicesScrollable,
    );
    expect(find.text('SmolLM2 360M Instruct'), findsOneWidget);
    expect(find.text('Qwen2.5 0.5B Instruct'), findsOneWidget);
    expect(find.text('SmolLM2 1.7B Uncensored'), findsOneWidget);
    expect(find.text('Qwen2.5 1.5B Instruct'), findsOneWidget);
    expect(find.text('Gemma 2 2B Abliterated'), findsOneWidget);
    expect(find.text('Phi-3.5 Mini 3.8B'), findsOneWidget);
    expect(find.text('Minimum 4 GB device RAM · runtime check required'), findsOneWidget);

    final phiDownload = find.byKey(const ValueKey<String>(
      'download-ai-model-Phi-3.5-mini-instruct-Q4_K_M.gguf',
    ));
    await tester.ensureVisible(phiDownload);
    await tester.pump();
    await tester.tap(phiDownload);
    await tester.pumpAndSettle();

    expect(queued, isNotNull);
    expect(queued!['filename'], 'Phi-3.5-mini-instruct-Q4_K_M.gguf');
    expect(
      queued!['url'],
      'https://huggingface.co/bartowski/Phi-3.5-mini-instruct-GGUF/resolve/main/Phi-3.5-mini-instruct-Q4_K_M.gguf',
    );
  });

  testWidgets('Host four-tab glass dock stays bottom anchored',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();

    final dock = find.byKey(const ValueKey<String>('host-section-dock'));
    expect(dock, findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Services'), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Network'), findsNothing);

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.extendBody, isTrue);
    expect(scaffold.bottomNavigationBar, isNotNull);

    final dockRect = tester.getRect(dock);
    final scaffoldRect = tester.getRect(find.byWidget(scaffold));
    final bottomNavigationBar =
        tester.getRect(find.byWidget(scaffold.bottomNavigationBar!));
    // Assert the navigation slot reaches the Scaffold's bottom edge and the
    // dock respects its configured bottom inset. Avoid assuming a particular
    // test viewport size or platform system-bar inset.
    expect(scaffoldRect.bottom - bottomNavigationBar.bottom, closeTo(0, 1));
    expect(
      bottomNavigationBar.bottom - dockRect.bottom,
      closeTo(MediaQuery.paddingOf(tester.element(dock)).bottom + 12, 1),
    );

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    expect(find.text('Return to Client / Home'), findsOneWidget);
  });
}
