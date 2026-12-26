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
