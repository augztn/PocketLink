// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/storage/widgets/host_media_library_issues_card.dart';

void main() {
  testWidgets('offers checkpoint retry when the Host reports issues', (tester) async {
    var retries = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostMediaLibraryIssuesCard(
          status: const {
            'state': 'partial',
            'last_error': 'A folder could not be read',
            'skipped_items': [
              {'volume': 'internal', 'path': 'Music/Live', 'reason': 'Permission denied'},
            ],
            'scan_history': [],
            'volumes': [],
          },
          retryBusy: false,
          scanning: false,
          onRetry: () => retries++,
        ),
      ),
    ));
    expect(find.text('Retry failed indexing work'), findsOneWidget);
    await tester.tap(find.text('Retry failed indexing work'));
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disables retry while a scan is active', (tester) async {
    var retries = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostMediaLibraryIssuesCard(
          status: const {
            'state': 'scanning',
            'last_error': 'A folder could not be read',
            'skipped_items': [],
            'scan_history': [],
            'volumes': [],
          },
          retryBusy: false,
          scanning: true,
          onRetry: () => retries++,
        ),
      ),
    ));
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Retry failed indexing work'),
    );
    expect(button.onPressed, isNull);
    expect(retries, 0);
  });
}
