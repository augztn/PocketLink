import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:pocketlink_client/features/home/widgets/host_device_metrics_card.dart';
import 'package:pocketlink_client/core/network/server_api.dart';

void main() {
  Widget buildSubject({
    required bool serverOnline,
    String? telemetryError,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: HostDeviceMetricsCard(
          telemetry: null,
          telemetryError: telemetryError,
          serverOnline: serverOnline,
          volumes: const [],
          cardDecoration: const BoxDecoration(),
          formatBytes: (bytes) => '$bytes B',
        ),
      ),
    );
  }

  testWidgets('shows connection guidance while the host is offline', (tester) async {
    await tester.pumpWidget(buildSubject(serverOnline: false));

    expect(find.text('HOST DEVICE HEALTH'), findsOneWidget);
    expect(
      find.text('System information appears when the host is connected.'),
      findsOneWidget,
    );
  });

  testWidgets('shows the telemetry error while the host is online', (tester) async {
    await tester.pumpWidget(
      buildSubject(
        serverOnline: true,
        telemetryError: 'Could not read host device health.',
      ),
    );

    expect(find.text('Could not read host device health.'), findsOneWidget);
  });
  testWidgets('warns when host storage is nearly full', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HostDeviceMetricsCard(
            telemetry: const HostSystemTelemetry(
              sampledAtMs: 1,
              manufacturer: 'Example',
              deviceModel: 'Device',
              androidVersion: '17',
              cpuModel: null,
              cpuCores: 8,
              cpuUsagePercent: null,
              cpuUsageStatus: 'sampling',
              memoryTotalBytes: null,
              memoryUsedBytes: null,
              memoryAvailableBytes: null,
              memoryUsagePercent: null,
              storageTotalBytes: 32 * 1024 * 1024 * 1024,
              storageUsedBytes: 31 * 1024 * 1024 * 1024,
              storageAvailableBytes: 512 * 1024 * 1024,
              storageUsagePercent: 98.4,
              batteryPercent: null,
              batteryStatus: 'unknown',
            ),
            telemetryError: null,
            serverOnline: true,
            volumes: const [],
            cardDecoration: const BoxDecoration(),
            formatBytes: (bytes) => '${(bytes / (1024 * 1024)).round()} MiB',
          ),
        ),
      ),
    );

    expect(find.textContaining('Low free space'), findsOneWidget);
  });

  testWidgets('shows battery health, temperature and voltage when available', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HostDeviceMetricsCard(
            telemetry: const HostSystemTelemetry(
              sampledAtMs: 1,
              manufacturer: 'Example',
              deviceModel: 'Device',
              androidVersion: '17',
              cpuModel: null,
              cpuCores: 8,
              cpuUsagePercent: null,
              cpuUsageStatus: 'sampling',
              memoryTotalBytes: null,
              memoryUsedBytes: null,
              memoryAvailableBytes: null,
              memoryUsagePercent: null,
              storageTotalBytes: null,
              storageUsedBytes: null,
              storageAvailableBytes: null,
              storageUsagePercent: null,
              batteryPercent: 80,
              batteryStatus: 'charging',
              batteryHealth: 'good',
              batteryTemperatureCelsius: 36.5,
              batteryVoltageMillivolts: 3920,
              thermalStatus: 'moderate',
            ),
            telemetryError: null,
            serverOnline: true,
            volumes: const [],
            cardDecoration: const BoxDecoration(),
            formatBytes: (bytes) => '$bytes B',
          ),
        ),
      ),
    );

    expect(find.text('80%'), findsOneWidget);
    expect(find.text('Charging · Health: Good · 36.5°C · 3.92 V'), findsOneWidget);
    expect(find.text('Device thermal status'), findsOneWidget);
    expect(find.text('Moderate'), findsOneWidget);
  });

}
