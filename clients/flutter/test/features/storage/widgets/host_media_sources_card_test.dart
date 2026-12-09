// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/storage/widgets/host_media_sources_card.dart';

void main() {
  testWidgets('shows source health, last scan and recovery guidance', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: HostMediaSourcesCard(
        sources: [
          {
            'volume': 'usb1',
            'enabled': true,
            'available': false,
            'state': 'unavailable',
            'last_scanned_at': 1796385600000,
            'error': 'Storage volume disconnected; indexed content is retained',
            'excluded_paths': <String>[],
          },
          {
            'volume': 'internal',
            'enabled': true,
            'available': true,
            'state': 'complete',
            'last_scanned_at': 1796385600000,
            'error': '',
            'excluded_paths': <String>[],
          },
        ],
        busy: false,
        available: true,
        error: null,
        onSourceEnabledChanged: (_, __) async => true,
        onExcludedPathChanged: (_, __, ___) async => true,
      ),
    )));
    expect(find.text('Storage disconnected'), findsOneWidget);
    expect(find.textContaining('Last indexed:'), findsNWidgets(2));
    expect(find.textContaining('Storage volume disconnected'), findsOneWidget);
    expect(find.textContaining('Reconnect this storage location'), findsOneWidget);
    expect(find.text('Indexed successfully'), findsOneWidget);
  });

  testWidgets('shows failed source error without discarding catalog guidance', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: HostMediaSourcesCard(
        sources: [
          {
            'volume': 'internal',
            'enabled': true,
            'available': true,
            'state': 'failed',
            'last_scanned_at': 0,
            'error': 'Permission denied',
            'excluded_paths': <String>[],
          },
        ],
        busy: false,
        available: true,
        error: null,
        onSourceEnabledChanged: (_, __) async => true,
        onExcludedPathChanged: (_, __, ___) async => true,
      ),
    )));
    expect(find.text('Indexing failed'), findsOneWidget);
    expect(find.text('Permission denied'), findsOneWidget);
    expect(find.textContaining('run a Media Library scan'), findsOneWidget);
  });
  testWidgets('excluded folders expansion stays on the dark source surface', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        body: HostMediaSourcesCard(
          sources: [
            {
              'volume': 'internal',
              'enabled': true,
              'available': true,
              'state': 'complete',
              'excluded_paths': <String>[],
            },
          ],
          busy: false,
          available: true,
          error: null,
          onSourceEnabledChanged: (_, __) async => true,
          onExcludedPathChanged: (_, __, ___) async => true,
        ),
      ),
    ));

    final tile = tester.widget<ExpansionTile>(find.byType(ExpansionTile));
    final surface = ThemeData.dark(useMaterial3: true).colorScheme.surfaceContainerLow;
    expect(tile.backgroundColor, surface);
    expect(tile.collapsedBackgroundColor, surface);

    await tester.tap(find.text('Excluded folders'));
    await tester.pumpAndSettle();
    expect(find.text('No folders excluded'), findsOneWidget);
    expect(find.text('Folder path'), findsOneWidget);
  });

}
