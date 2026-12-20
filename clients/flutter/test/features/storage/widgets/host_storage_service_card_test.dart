import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/storage/widgets/host_storage_service_card.dart';

void main() {
  testWidgets('shows running state and delegates stop action', (tester) async {
    var stopCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStorageServiceCard(
          running: true,
          statusLoaded: true,
          canStart: true,
          busy: false,
          onStart: () {},
          onStop: () => stopCalls++,
        ),
      ),
    ));

    expect(find.text('Host service'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('PocketLink Host is running on this phone.'), findsOneWidget);
    expect(find.text('Stop Host service'), findsOneWidget);

    await tester.tap(find.text('Stop Host service'));
    expect(stopCalls, 1);
  });

  testWidgets('shows readiness guidance and disables start without access', (tester) async {
    var startCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStorageServiceCard(
          running: false,
          statusLoaded: true,
          canStart: false,
          busy: false,
          onStart: () => startCalls++,
          onStop: () {},
        ),
      ),
    ));

    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Complete server authentication before starting.'), findsOneWidget);
    expect(find.text('Configure server authentication before starting the Host service.'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(startCalls, 0);
  });

  testWidgets('enables start when access is ready and disables while busy', (tester) async {
    var startCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStorageServiceCard(
          running: false,
          statusLoaded: true,
          canStart: true,
          busy: false,
          onStart: () => startCalls++,
          onStop: () {},
        ),
      ),
    ));

    expect(find.text('Host configuration is ready. Start the service when needed.'), findsOneWidget);
    await tester.tap(find.text('Start Host service'));
    expect(startCalls, 1);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStorageServiceCard(
          running: false,
          statusLoaded: true,
          canStart: true,
          busy: true,
          onStart: () => startCalls++,
          onStop: () {},
        ),
      ),
    ));
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
  });

  testWidgets('shows checking state and disables controls before Host status loads', (tester) async {
    var startCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostStorageServiceCard(
          running: false,
          statusLoaded: false,
          canStart: false,
          busy: false,
          onStart: () => startCalls++,
          onStop: () {},
        ),
      ),
    ));

    expect(find.text('Checking'), findsOneWidget);
    expect(find.text('Checking Host status…'), findsOneWidget);
    expect(find.text('Stopped'), findsNothing);
    expect(find.text('Access above before starting'), findsNothing);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(startCalls, 0);
  });
}
