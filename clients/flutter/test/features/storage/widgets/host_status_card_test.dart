import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/storage/widgets/host_status_card.dart';

void main() {
  testWidgets('shows checking state while host status is loading', (tester) async {
    var refreshCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: false,
          running: false,
          apiRunning: false,
          serverPasswordConfigured: false,
          bridgeRunning: false,
          internalGranted: false,
          storageReady: false,
          removableStorageReady: false,
          usbStatus: 'Not connected',
          selectedVolumeCount: 0,
          detectedVolumeCount: 0,
          refreshing: false,
          busy: false,
          statusCheckedLabel: 'Status has not been checked yet',
          onRefresh: () => refreshCalls++,
        ),
      ),
    ));

    expect(find.text('Host readiness'), findsOneWidget);
    expect(find.text('Checking'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Host service'), findsNothing);
    await tester.tap(find.byTooltip('Refresh host status'));
    expect(refreshCalls, 1);
  });

  testWidgets('renders service, API, bridge and storage states', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: true,
          apiRunning: true,
          serverPasswordConfigured: true,
          bridgeRunning: false,
          internalGranted: true,
          storageReady: true,
          removableStorageReady: true,
          usbStatus: '2 ready',
          selectedVolumeCount: 2,
          detectedVolumeCount: 2,
          refreshing: false,
          busy: false,
          statusCheckedLabel: 'Updated 21/11 · 6:30 AM',
          onRefresh: _noop,
        ),
      ),
    ));

    expect(find.text('Host service'), findsOneWidget);
    expect(find.text('Native server API'), findsOneWidget);
    expect(find.text('Android storage bridge'), findsOneWidget);
    expect(find.text('Storage access'), findsOneWidget);
    expect(find.text('USB / external drives'), findsOneWidget);
    expect(find.text('2 ready'), findsOneWidget);
    expect(find.text('Updated 21/11 · 6:30 AM'), findsOneWidget);
    expect(find.text('Running'), findsNWidgets(2));
    // The aggregate state must distinguish partial availability from a fully
    // stopped Host while preserving the failed listener's individual state.
    expect(find.text('Partial'), findsOneWidget);
    expect(find.text('Stopped'), findsOneWidget);
    expect(
      find.textContaining('One listener is running while the other is unavailable'),
      findsOneWidget,
    );
  });

  testWidgets('shows password setup state and disables refresh when busy', (tester) async {
    var refreshCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: false,
          apiRunning: false,
          serverPasswordConfigured: false,
          bridgeRunning: false,
          internalGranted: false,
          storageReady: false,
          removableStorageReady: false,
          usbStatus: 'Not connected',
          selectedVolumeCount: 0,
          detectedVolumeCount: 0,
          refreshing: false,
          busy: true,
          statusCheckedLabel: 'Updated just now',
          onRefresh: () => refreshCalls++,
        ),
      ),
    ));

    expect(find.text('Password not set'), findsOneWidget);
    expect(tester.widgetList<IconButton>(find.byType(IconButton)).single.onPressed, isNull);
    await tester.tap(find.byTooltip('Refresh host status'));
    expect(refreshCalls, 0);
  });

  testWidgets('shows progress indicator while refreshing', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: false,
          apiRunning: false,
          serverPasswordConfigured: true,
          bridgeRunning: false,
          internalGranted: false,
          storageReady: false,
          removableStorageReady: false,
          usbStatus: 'Not connected',
          selectedVolumeCount: 0,
          detectedVolumeCount: 0,
          refreshing: true,
          busy: false,
          statusCheckedLabel: 'Updated just now',
          onRefresh: _noop,
        ),
      ),
    ));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
  testWidgets('reports partial when only File Bridge remains active', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: true,
          apiRunning: false,
          serverPasswordConfigured: true,
          bridgeRunning: true,
          internalGranted: true,
          storageReady: true,
          removableStorageReady: false,
          usbStatus: 'Not connected',
          selectedVolumeCount: 0,
          detectedVolumeCount: 0,
          refreshing: false,
          busy: false,
          statusCheckedLabel: 'Updated just now',
          onRefresh: _noop,
        ),
      ),
    ));

    expect(find.text('Partial'), findsOneWidget);
    expect(find.text('Ready'), findsNothing);
    expect(find.text('Native server API'), findsOneWidget);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.textContaining('One listener is running while the other is unavailable'), findsOneWidget);
  });

  testWidgets('reports stopped when neither configured listener is active', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: false,
          apiRunning: false,
          serverPasswordConfigured: true,
          bridgeRunning: false,
          internalGranted: true,
          storageReady: true,
          removableStorageReady: false,
          usbStatus: 'Not connected',
          selectedVolumeCount: 0,
          detectedVolumeCount: 0,
          refreshing: false,
          busy: false,
          statusCheckedLabel: 'Updated just now',
          onRefresh: _noop,
        ),
      ),
    ));

    // The pill and each of the three service rows independently report Stopped.
    expect(find.text('Stopped'), findsNWidgets(4));
    expect(find.text('Configuration is present; start the host service to accept connections.'), findsOneWidget);
  });

  testWidgets('reports storage limitation separately when both listeners are healthy', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: true,
          apiRunning: true,
          serverPasswordConfigured: true,
          bridgeRunning: true,
          internalGranted: false,
          storageReady: false,
          removableStorageReady: false,
          usbStatus: 'Not connected',
          selectedVolumeCount: 0,
          detectedVolumeCount: 0,
          refreshing: false,
          busy: false,
          statusCheckedLabel: 'Updated just now',
          onRefresh: _noop,
        ),
      ),
    ));

    expect(find.text('Storage needed'), findsOneWidget);
    expect(find.text('Host services are running, but file access needs an approved storage source.'), findsOneWidget);
    expect(find.text('Running'), findsNWidgets(3));
  });

  testWidgets('approved removable storage satisfies Host readiness without internal all-files access', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: HostStatusCard(
          statusLoaded: true,
          running: true,
          apiRunning: true,
          serverPasswordConfigured: true,
          bridgeRunning: true,
          internalGranted: false,
          storageReady: true,
          removableStorageReady: true,
          usbStatus: '1 ready',
          selectedVolumeCount: 1,
          detectedVolumeCount: 1,
          refreshing: false,
          busy: false,
          statusCheckedLabel: 'Updated just now',
          onRefresh: _noop,
        ),
      ),
    ));

    expect(find.text('Ready'), findsOneWidget);
    expect(find.text('Grant internal storage access to make host files available.'), findsNothing);
  });

}

void _noop() {}
