// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/storage/widgets/host_media_library_overview_card.dart';

void main() {
  testWidgets('shows native media index totals and scan timestamp', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: HostMediaLibraryOverviewCard(status: {
        'state': 'complete',
        'regular_file_count': 120,
        'media_count': 42,
        'photo_count': 20,
        'video_count': 8,
        'music_count': 14,
        'media_bytes': 10485760,
        'last_successful_at': 1796385600000,
        'volumes': [
          {'volume': 'internal'},
          {'volume': 'usb1'},
        ],
      })),
    )));
    expect(find.text('Library Overview'), findsOneWidget);
    expect(find.text('COMPLETE'), findsOneWidget);
    expect(find.text('120'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expect(find.text('20'), findsOneWidget);
    expect(find.text('8'), findsOneWidget);
    expect(find.text('14'), findsOneWidget);
    expect(find.text('10 MB'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('SCANNED SOURCES'), findsOneWidget);
    expect(find.textContaining('Last successful scan:'), findsOneWidget);
  });

  testWidgets('handles an empty status and indicates active indexing', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: HostMediaLibraryOverviewCard(status: {'state': 'scanning'}),
    )));
    expect(find.text('SCANNING'), findsOneWidget);
    expect(find.text('—'), findsNWidgets(6));
    expect(find.textContaining('No completed scan recorded'), findsOneWidget);
    expect(find.textContaining('Indexing is running'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
