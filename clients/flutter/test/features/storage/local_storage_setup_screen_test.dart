import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/storage/local_storage_setup_screen.dart';
import 'package:pocketlink_client/core/navigation/pocketlink_navigation.dart';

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

  testWidgets('Host back button pops the standalone Host route', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const LocalStorageSetupScreen(),
                ),
              ),
              child: const Text('Open Host'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Host'));
    await tester.pumpAndSettle();
    expect(find.text('Host PocketLink'), findsOneWidget);

    // Exercise the actual three-dot overflow action, not only the callback.
    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    expect(find.text('Return to Login'), findsOneWidget);
    await tester.tap(find.text('Return to Login'));
    await tester.pumpAndSettle();
    expect(find.text('Open Host'), findsOneWidget);
    expect(find.text('Host PocketLink'), findsNothing);
  });

  testWidgets('dismissing the app-bar popover does not pop standalone Host', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const LocalStorageSetupScreen(),
                ),
              ),
              child: const Text('Open Host'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Host'));
    await tester.pumpAndSettle();
    expect(find.text('Host PocketLink'), findsOneWidget);

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    expect(find.text('Return to Login'), findsOneWidget);

    // Dismiss the transparent-barrier popup outside its top-right menu.
    await tester.tapAt(const Offset(12, 180));
    await tester.pumpAndSettle();

    expect(find.text('Host PocketLink'), findsOneWidget);
    expect(find.text('Open Host'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('embedded Host returns to Client Home through its callback', (tester) async {
    var returnedHome = false;
    await tester.pumpWidget(
      MaterialApp(
        home: LocalStorageSetupScreen(onHome: () => returnedHome = true),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    expect(find.text('Return to Client / Home'), findsOneWidget);
    await tester.tap(find.text('Return to Client / Home'));
    expect(returnedHome, isTrue);
  });

  testWidgets('Host back button pops the standalone Host route through Back', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const LocalStorageSetupScreen(),
                ),
              ),
              child: const Text('Open Host'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Host'));
    await tester.pumpAndSettle();
    expect(find.text('Host PocketLink'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Open Host'), findsOneWidget);
    expect(find.text('Host PocketLink'), findsNothing);
  });

  testWidgets('Android system Back unwinds Host module history before Login', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const LocalStorageSetupScreen(),
                ),
              ),
              child: const Text('Open Host'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Host'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage Manager'));
    await tester.pumpAndSettle();
    expect(find.text('External Drives'), findsOneWidget);

    // The first system Back must return Storage → Modules, not pop Host.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('External Drives'), findsNothing);
    expect(find.text('Files & Storage'), findsWidgets);
    expect(find.text('Open Host'), findsNothing);

    // The next system Back returns Modules → Overview.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Host PocketLink'), findsOneWidget);
    expect(find.text('Open Host'), findsNothing);
  });

  testWidgets('Server Setup deep links preserve the previous page on system Back', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server Setup'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Storage & Permissions'));
    await tester.tap(find.text('Storage & Permissions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open Storage Manager'));
    await tester.pumpAndSettle();

    expect(find.text('External Drives'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Server setup'), findsOneWidget);
    expect(find.text('Storage & Permissions'), findsOneWidget);
    expect(find.text('External Drives'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Server Setup auto-start preference can be enabled and saved', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server Setup'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Startup'));
    await tester.tap(find.text('Startup'));
    await tester.pumpAndSettle();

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
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': true,
            'bridgeRunning': true,
            'internalStorageGranted': false,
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
    expect(find.text('Approved removable storage selected'), findsOneWidget);
    expect(find.text('Ready'), findsOneWidget);
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage Manager'));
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

  testWidgets('Files & Storage exposes its destinations independently of Host API',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': false,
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
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();

    expect(find.text('Media Library'), findsOneWidget);
    expect(find.text('Storage Manager'), findsOneWidget);
    expect(find.text('File Server'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Host service can start without storage access', (tester) async {
    var serviceStarted = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': serviceStarted,
            'apiRunning': false,
            'bridgeRunning': serviceStarted,
            'internalStorageGranted': false,
            'backgroundAccessGranted': false,
            'serverPasswordConfigured': false,
            'discoveredVolumes': <Object?>[],
          };
        case 'token':
          return 'test-token';
        case 'getAutoStartOnBoot':
          return false;
        case 'start':
          serviceStarted = true;
          return true;
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server Setup').last);
    await tester.pumpAndSettle();
    final serverControl = find.text('Server Control').last;
    await tester.ensureVisible(serverControl);
    await tester.pumpAndSettle();
    await tester.tap(serverControl);
    await tester.pumpAndSettle();

    final startButton = find.widgetWithText(FilledButton, 'Start Host service');
    expect(tester.widget<FilledButton>(startButton).onPressed, isNotNull);
    await tester.tap(startButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();

    expect(serviceStarted, isTrue);
    expect(find.text('Stop Host service'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Server Setup readiness includes File Bridge independently', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return <String, Object?>{
            'running': true,
            'apiRunning': true,
            'bridgeRunning': false,
            'internalStorageGranted': true,
            'backgroundAccessGranted': true,
            'serverPasswordConfigured': true,
            'discoveredVolumes': <Object?>[],
          };
        case 'token':
          return 'test-token';
        case 'getAutoStartOnBoot':
          return false;
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();

    expect(find.text('Needs attention'), findsOneWidget);
    await tester.tap(find.text('Server Setup'));
    await tester.pumpAndSettle();
    expect(find.text('File Bridge is unavailable'), findsOneWidget);
    expect(find.text('Unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Server Setup and Storage show checking before Host status loads', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final statusCompleter = Completer<Map<String, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return statusCompleter.future;
        case 'token':
          return 'test-token';
        case 'getAutoStartOnBoot':
          return false;
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pump();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server Setup').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Server Control').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server Control').last);
    await tester.pumpAndSettle();

    expect(find.text('Checking Host status…'), findsWidgets);
    expect(find.text('Checking'), findsWidgets);
    expect(find.text('Stopped'), findsNothing);
    expect(find.text('Complete a storage permission above before starting.'), findsNothing);

    await tester.tap(find.text('Modules').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage Manager'));
    await tester.pumpAndSettle();

    expect(find.text('External Drives'), findsOneWidget);
    expect(find.text('Checking'), findsWidgets);
    expect(find.text('Checking connected storage'), findsOneWidget);
    expect(find.text('No removable drive detected'), findsNothing);
    expect(find.text('Access needed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('File Bridge status is shown inside Server Setup', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final statusCompleter = Completer<Map<String, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'status':
          return statusCompleter.future;
        case 'token':
          return 'test-token';
        case 'getAutoStartOnBoot':
          return false;
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pump();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server Setup'));
    await tester.pumpAndSettle();

    expect(find.text('File Bridge'), findsOneWidget);
    expect(find.text('Checking'), findsOneWidget);
    expect(find.text('Unavailable'), findsNothing);
    expect(tester.takeException(), isNull);

    statusCompleter.complete({
      'running': true,
      'apiRunning': false,
      'bridgeRunning': true,
      'internalStorageGranted': true,
      'backgroundAccessGranted': true,
      'serverPasswordConfigured': true,
      'discoveredVolumes': <Object?>[],
    });
    await tester.pumpAndSettle();
    expect(find.text('Available'), findsOneWidget);
    expect(find.text('Checking'), findsNothing);
  });

  testWidgets(
    'Host navigation groups file capabilities under Files & Storage',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MaterialUiCompatibilityBridge(
            child: child ?? const SizedBox.shrink(),
          ),
          home: const LocalStorageSetupScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Overview'), findsOneWidget);
      expect(find.text('Modules'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Setup'), findsNothing);
      expect(find.text('Services'), findsNothing);
      expect(find.text('Storage'), findsNothing);
      expect(find.text('Host readiness'), findsOneWidget);

      await tester.tap(find.text('Modules'));
      await tester.pumpAndSettle();
      expect(find.text('Server Setup'), findsOneWidget);
      expect(find.text('Files & Storage'), findsOneWidget);
      expect(find.text('File Server'), findsNothing);
      expect(find.text('Media Library'), findsNothing);
      expect(find.text('Storage Manager'), findsNothing);
      expect(find.text('Local AI'), findsOneWidget);
      expect(find.text('Remote Access'), findsOneWidget);
      expect(find.text('MCP Integration'), findsOneWidget);
      expect(find.text('Check status'), findsOneWidget);

      await tester.tap(find.text('Files & Storage'));
      await tester.pumpAndSettle();
      expect(find.text('Media Library'), findsOneWidget);
      expect(find.text('Storage Manager'), findsOneWidget);
      expect(find.text('File Server'), findsNothing);
      await tester.tap(find.text('Modules').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Server Setup'));
      await tester.pumpAndSettle();
      expect(find.text('Storage & Permissions'), findsOneWidget);
      expect(find.text('Security & Authentication'), findsOneWidget);
      expect(find.text('Server Control'), findsOneWidget);
      expect(find.text('Network & Remote Access'), findsOneWidget);
      expect(find.text('MCP & Integrations'), findsOneWidget);
      expect(find.text('Startup'), findsOneWidget);

      // Re-selecting Modules while a detail is open returns to the directory.
      await tester.tap(find.text('Modules').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage Manager'));
      await tester.pumpAndSettle();
      expect(find.text('External Drives'), findsOneWidget);
      await tester.tap(find.text('Modules').last);
      await tester.pumpAndSettle();
      expect(find.text('External Drives'), findsNothing);
      expect(find.text('Server Setup'), findsOneWidget);
      expect(find.text('File Server'), findsNothing);

      await tester.tap(find.text('Remote Access'));
      await tester.pumpAndSettle();
      expect(find.text('Cloudflare remote access'), findsOneWidget);
      expect(find.text('Permanent Connect'), findsOneWidget);
      expect(find.text('Quick Connect'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('General'), findsNothing);
      expect(find.text('Network & Remote Access'), findsOneWidget);
      expect(find.text('Diagnostics & Logs'), findsOneWidget);
      expect(find.text('About PocketLink Host'), findsOneWidget);
      expect(find.text('Backend bridge token'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Host Back unwinds each navigation state before leaving Host', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => MaterialUiCompatibilityBridge(
          child: child ?? const SizedBox.shrink(),
        ),
        home: const LocalStorageSetupScreen(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage Manager'));
    await tester.pumpAndSettle();
    expect(find.text('External Drives'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Files & Storage'), findsWidgets);
    expect(find.text('External Drives'), findsNothing);

    expect(PocketLinkNavigation.dispatchHostBack(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Server Setup'), findsOneWidget);
    expect(find.text('Storage Manager'), findsNothing);

    expect(PocketLinkNavigation.dispatchHostBack(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Overview'), findsWidgets);
    expect(PocketLinkNavigation.dispatchHostBack(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings shortcuts open Server Setup and Modules screens', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('General'), findsNothing);
    expect(find.text('Start server on device boot'), findsNothing);
    expect(find.text('Network & Remote Access'), findsOneWidget);
    expect(find.text('Security & Access'), findsOneWidget);
    expect(find.text('Diagnostics & Logs'), findsOneWidget);
    expect(find.text('About PocketLink Host'), findsOneWidget);

    await tester.tap(find.text('Server authentication'));
    await tester.pumpAndSettle();
    expect(find.text('Storage & Permissions'), findsOneWidget);
    await tester.tap(find.text('Security & Authentication'));
    await tester.pumpAndSettle();
    expect(find.text('Server login credentials'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote access and connection'));
    await tester.pumpAndSettle();
    expect(find.text('Cloudflare remote access'), findsOneWidget);
  });

  testWidgets('module-specific status is loaded only when its detail opens', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var mediaStatusCalls = 0;
    var remoteStatusCalls = 0;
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
          mediaStatusCalls++;
          return jsonEncode({'state': 'idle'});
        case 'mediaIndexSettings':
          return jsonEncode({
            'enabled': true,
            'interval_minutes': 60,
            'scan_on_startup': true,
            'scan_on_storage_change': true,
          });
        case 'cloudflareGetConfig':
          return <String, Object?>{};
        case 'cloudflareGetStatus':
          remoteStatusCalls++;
          return <String, Object?>{'state': 'STOPPED'};
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => MaterialUiCompatibilityBridge(
          child: child ?? const SizedBox.shrink(),
        ),
        home: const LocalStorageSetupScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(mediaStatusCalls, 0);
    expect(remoteStatusCalls, 0);

    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Media Library'));
    await tester.pumpAndSettle();
    expect(mediaStatusCalls, 1);
    expect(remoteStatusCalls, 0);

    await tester.tap(find.text('Modules').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote Access'));
    await tester.pumpAndSettle();
    expect(remoteStatusCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI model storage is owned by Local AI, not Storage Manager', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: LocalStorageSetupScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Files & Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage Manager'));
    await tester.pumpAndSettle();
    expect(find.text('AI Model Storage'), findsNothing);

    await tester.tap(find.text('Modules').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local AI'));
    await tester.pumpAndSettle();
    expect(find.text('AI Model Storage'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Local AI deduplicates inventory and tolerates invalid runtime settings', (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const modelName = 'SmolLM2-360M-Instruct-Q4_K_M.gguf';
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
        case 'aiModelsList':
          return jsonEncode({
            'directory': 'PocketLink/AI Models',
            'items': <Object?>[
              {'name': modelName, 'size_bytes': 258100000, 'valid_gguf': true},
              {'name': modelName, 'size_bytes': 258100000, 'valid_gguf': true},
              {'name': '   ', 'size_bytes': 1, 'valid_gguf': false},
              {'name': 'notes.txt', 'size_bytes': 10, 'valid_gguf': false},
            ],
          });
        case 'aiRuntimeStatus':
          return <String, Object?>{'available': true, 'loaded': false};
        case 'aiRuntimeSettings':
          // Malformed/stale preferences must not create a release ErrorWidget.
          return <String, Object?>{
            'contextSize': 8192,
            'threads': 64,
            'maxThreads': 0,
          };
        default:
          return null;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local AI'));
    await tester.pumpAndSettle();

    final scrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-module-detail-3')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text(modelName),
      240,
      scrollable: scrollable,
    );

    expect(find.text(modelName), findsOneWidget);
    expect(find.text('Internal storage / PocketLink / AI Models'), findsOneWidget);
    expect(tester.takeException(), isNull);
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
    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local AI'));
    await tester.pumpAndSettle();

    final modulesScrollable = find.descendant(
      of: find.byKey(const PageStorageKey<String>('host-module-detail-3')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(
      find.text('Available Models'),
      280,
      scrollable: modulesScrollable,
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

  testWidgets('Host three-destination glass dock stays bottom anchored',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();

    final dock = find.byKey(const ValueKey<String>('host-section-dock'));
    expect(dock, findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.text('Overview'), findsOneWidget);
    expect(find.text('Modules'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Setup'), findsNothing);
    expect(find.text('Services'), findsNothing);
    expect(find.text('Storage'), findsNothing);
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
    expect(find.text('Return to Login'), findsOneWidget);
  });
  testWidgets(
    'Media Library exposes persisted automatic indexing controls',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var saved = <String, Object?>{
        'enabled': true,
        'interval_minutes': 60,
        'scan_on_startup': true,
        'scan_on_storage_change': true,
        'next_scan_at': 0,
      };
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
          case 'cloudflareGetConfig':
            return <String, Object?>{};
          case 'cloudflareGetStatus':
            return <String, Object?>{'state': 'STOPPED'};
          case 'mediaIndexStatus':
            return jsonEncode({'state': 'idle'});
          case 'mediaIndexSettings':
            return jsonEncode(saved);
          case 'updateMediaIndexSettings':
            final args = Map<String, Object?>.from(call.arguments as Map);
            saved = {
              'enabled': args['enabled'],
              'interval_minutes': args['intervalMinutes'],
              'scan_on_startup': args['scanOnStartup'],
              'scan_on_storage_change': args['scanOnStorageChange'],
              'next_scan_at': 0,
            };
            return jsonEncode(saved);
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        const MaterialApp(home: LocalStorageSetupScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Modules'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files & Storage'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Media Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Automatic indexing'));
      await tester.pumpAndSettle();

      expect(find.text('Automatic scanning'), findsOneWidget);
      expect(find.text('Scan when Host starts'), findsOneWidget);
      expect(find.text('Scan when storage changes'), findsOneWidget);

      await tester.tap(find.text('Automatic scanning'));
      await tester.pumpAndSettle();

      expect(saved['enabled'], isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Local AI runtime settings are persisted before model loading',
    (tester) async {
      // Keep the Host detail viewport small so scrolling persists a non-zero
      // PageStorage offset before the Local AI detail page is recreated.
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var savedContextSize = 8192;
      var savedThreads = 2;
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
          case 'cloudflareGetConfig':
            return <String, Object?>{};
          case 'cloudflareGetStatus':
            return <String, Object?>{'state': 'STOPPED'};
          case 'mediaIndexStatus':
            return jsonEncode({'state': 'idle'});
          case 'mediaIndexSettings':
            return jsonEncode({
              'enabled': true,
              'interval_minutes': 60,
              'scan_on_startup': true,
              'scan_on_storage_change': true,
            });
          case 'aiModelsList':
            return jsonEncode({'items': <Object?>[]});
          case 'aiRuntimeStatus':
            return <String, Object?>{'available': true, 'loaded': false};
          case 'aiRuntimeSettings':
            return <String, Object?>{
              'contextSize': savedContextSize,
              'threads': savedThreads,
              'maxThreads': 4,
            };
          case 'aiRuntimeSaveSettings':
            final args = Map<String, Object?>.from(call.arguments as Map);
            savedContextSize = args['contextSize']! as int;
            savedThreads = args['threads']! as int;
            return <String, Object?>{
              'contextSize': savedContextSize,
              'threads': savedThreads,
              'maxThreads': 4,
            };
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        const MaterialApp(home: LocalStorageSetupScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Modules'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Local AI'));
      await tester.pumpAndSettle();

      final aiScrollable = find.descendant(
        of: find.byKey(const PageStorageKey<String>('host-module-detail-3')),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.text('Runtime settings'),
        240,
        scrollable: aiScrollable,
      );
      // Recreate the detail ListView after its scroll offset has been saved.
      // Without a key on the ExpansionTile, it can read that double offset as
      // its bool expanded state and crash in _ExpansibleState.initState.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Local AI'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Runtime settings'));
      await tester.pumpAndSettle();
      expect(find.text('8192 tokens'), findsNothing);
      expect(find.text('Context: 4096 tokens · CPU threads: 2'), findsOneWidget);

      await tester.tap(find.text('4096 tokens'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2048 tokens').last);
      await tester.pumpAndSettle();

      expect(savedContextSize, 2048);
      expect(savedThreads, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'generating a Cloudflare secret refreshes a stopped tunnel state',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var generated = false;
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
          case 'cloudflareGetConfig':
            return <String, Object?>{
              'workerUrl': 'https://pocketlink.example.workers.dev',
              'hasSecret': true,
              'autoStart': false,
              'mode': 'permanent',
            };
          case 'cloudflareGetStatus':
            return generated
                ? <String, Object?>{
                    'mode': 'permanent',
                    'state': 'STOPPED',
                    'running': false,
                    'connected': false,
                  }
                : <String, Object?>{
                    'mode': 'permanent',
                    'state': 'CONNECTED',
                    'running': true,
                    'connected': true,
                    'publicUrl': 'https://pocketlink.example.workers.dev',
                  };
          case 'cloudflareGenerateSecret':
            generated = true;
            return 'new-generated-secret';
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        const MaterialApp(home: LocalStorageSetupScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Modules'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remote Access'));
      await tester.pumpAndSettle();

      expect(find.text('Cloudflare remote access'), findsOneWidget);
      await tester.tap(find.text('Generate secret'));
      await tester.pumpAndSettle();

      expect(find.text('Stopped'), findsOneWidget);
      expect(find.text('Cloudflare remote access'), findsOneWidget);
      expect(
        find.textContaining('Tunnel stopped because its secret changed.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'lifecycle refresh does not clear an in-flight server action',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final finishStart = Completer<void>();
      var startFinished = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'status':
            return <String, Object?>{
              'running': startFinished,
              'apiRunning': startFinished,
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
          case 'cloudflareGetConfig':
            return <String, Object?>{};
          case 'cloudflareGetStatus':
            return <String, Object?>{'state': 'STOPPED'};
          case 'mediaIndexStatus':
            return jsonEncode({'state': 'idle'});
          case 'start':
            await finishStart.future;
            startFinished = true;
            return true;
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        const MaterialApp(home: LocalStorageSetupScreen()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Modules'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Server Setup'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Server Control'));
      await tester.pumpAndSettle();

      final startButton = find.widgetWithText(FilledButton, 'Start Host service');
      expect(tester.widget<FilledButton>(startButton).onPressed, isNotNull);
      await tester.tap(startButton);
      await tester.pump();
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);

      const codec = StandardMethodCodec();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('storageChanged')),
        (_) {},
      );
      await tester.pump();
      await tester.pump();
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('storageSelectionCompleted')),
        (_) {},
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(startButton).onPressed, isNull);

      finishStart.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump();
      expect(find.text('Stop Host service'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );


  testWidgets('disposing Host releases its global navigation and native handlers', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LocalStorageSetupScreen()));
    await tester.pumpAndSettle();

    expect(PocketLinkNavigation.dispatchHostBack(), isFalse);

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Client'))));
    await tester.pumpAndSettle();

    expect(PocketLinkNavigation.dispatchHostBack(), isFalse);
    expect(find.text('Client'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Host root destinations fit a narrow phone viewport', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(home: LocalStorageSetupScreen()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Modules'));
    await tester.pumpAndSettle();
    expect(find.text('MCP Integration'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('General'), findsNothing);
    expect(tester.takeException(), isNull);
  });


}
