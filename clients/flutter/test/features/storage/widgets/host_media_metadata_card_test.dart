// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/storage/widgets/host_media_metadata_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pocketlink/saf');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('loads catalog metadata and requests the next page', (tester) async {
    final requests = <Map<Object?, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'mediaIndexMedia') return null;
      final arguments = Map<Object?, Object?>.from(call.arguments as Map);
      requests.add(arguments);
      final offset = arguments['offset'] as int;
      final items = offset == 0
          ? [
              {'name': 'track.flac', 'title': 'Track title', 'artist': 'Artist', 'path': '/Music/track.flac'},
            ]
          : [
              {'name': 'second.flac', 'title': 'Second track', 'path': '/Music/second.flac'},
            ];
      return jsonEncode({
        'items': items,
        'total_count': 2,
        'limit': 50,
        'offset': offset,
      });
    });

    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: HostMediaMetadataCard()),
    )));
    await tester.pumpAndSettle();

    expect(find.text('Metadata Catalog'), findsOneWidget);
    expect(find.text('Track title'), findsOneWidget);
    expect(find.textContaining('Artist'), findsOneWidget);
    expect(requests, hasLength(1));
    expect(requests.first['category'], 'music');
    expect(requests.first['offset'], 0);

    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();

    expect(find.text('Second track'), findsOneWidget);
    expect(requests, hasLength(2));
    expect(requests.last['offset'], 1);
  });

  testWidgets('search submits the current query and resets pagination', (tester) async {
    final requests = <Map<Object?, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'mediaIndexMedia') return null;
      final arguments = Map<Object?, Object?>.from(call.arguments as Map);
      requests.add(arguments);
      return jsonEncode({
        'items': [
          {'name': 'matching.flac', 'title': 'Matching track', 'path': '/Music/matching.flac'},
        ],
        'total_count': 1,
        'limit': 50,
        'offset': 0,
      });
    });

    await tester.pumpWidget(const MaterialApp(home: Scaffold(
      body: SingleChildScrollView(child: HostMediaMetadataCard()),
    )));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'matching');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(requests, hasLength(2));
    expect(requests.last['query'], 'matching');
    expect(requests.last['offset'], 0);
    expect(find.text('Matching track'), findsOneWidget);
  });
}
