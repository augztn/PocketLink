import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/storage/widgets/host_mcp_clients_card.dart';

void main() {
  Widget buildCard({
    required bool serverEnabled,
    required ValueChanged<bool> onServerEnabledChanged,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: HostMcpClientsCard(
            clients: const [],
            pendingApprovals: const [],
            onApproveApproval: (_) {},
            onRejectApproval: (_) {},
            busy: false,
            error: null,
            serverEnabled: serverEnabled,
            serverAddresses: const [],
            serverBusy: false,
            serverError: null,
            onServerEnabledChanged: onServerEnabledChanged,
            onRefresh: () {},
            onPair: () {},
            onRotate: (_) {},
            onRevoke: (_) {},
          ),
        ),
      ),
    );
  }

  testWidgets('enabled MCP server can be disabled when no clients remain', (tester) async {
    var changedTo = true;
    await tester.pumpWidget(
      buildCard(
        serverEnabled: true,
        onServerEnabledChanged: (value) => changedTo = value,
      ),
    );

    final toggle = tester.widget<SwitchListTile>(
      find.byType(SwitchListTile).first,
    );
    expect(toggle.value, isTrue);
    expect(toggle.onChanged, isNotNull);

    toggle.onChanged!(false);
    expect(changedTo, isFalse);
  });

  testWidgets('pending MCP approval exposes exact action and owner controls', (tester) async {
    String? approved;
    String? rejected;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: HostMcpClientsCard(
            clients: const [],
            pendingApprovals: const [
              {
                'id': 'request-1',
                'clientId': 'client-a',
                'toolName': 'request_media_index_scan',
                'arguments': '{}',
                'approved': false,
              },
            ],
            onApproveApproval: (id) => approved = id,
            onRejectApproval: (id) => rejected = id,
            busy: false,
            error: null,
            serverEnabled: false,
            serverAddresses: const [],
            serverBusy: false,
            serverError: null,
            onServerEnabledChanged: (_) {},
            onRefresh: () {},
            onPair: () {},
            onRotate: (_) {},
            onRevoke: (_) {},
          ),
        ),
      ),
    ));

    expect(find.text('Pending owner approvals'), findsOneWidget);
    expect(find.text('request_media_index_scan'), findsOneWidget);
    await tester.tap(find.text('Approve once'));
    expect(approved, 'request-1');
    await tester.tap(find.text('Reject'));
    expect(rejected, 'request-1');
  });

  testWidgets('MCP server cannot be enabled until a client is paired', (tester) async {
    await tester.pumpWidget(
      buildCard(
        serverEnabled: false,
        onServerEnabledChanged: (_) {},
      ),
    );

    final toggle = tester.widget<SwitchListTile>(
      find.byType(SwitchListTile).first,
    );
    expect(toggle.value, isFalse);
    expect(toggle.onChanged, isNull);
  });
}
