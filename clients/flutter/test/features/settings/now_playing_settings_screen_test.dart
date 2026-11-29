import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketlink_client/core/settings/app_settings.dart';
import 'package:pocketlink_client/features/settings/now_playing_settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    await AppSettings.instance.setMusicButtonOptions(
      swipeEnabled: true,
      swipeLeftAction: 'next',
      swipeRightAction: 'none',
    );
  });

  testWidgets('Now Playing settings search finds swipe action values', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: NowPlayingSettingsScreen(),
      ),
    );
    await tester.pump();

    final search = find.byType(TextField);
    expect(search, findsOneWidget);

    await tester.enterText(search, 'Next track');
    await tester.pump();
    expect(find.text('Swipe left'), findsOneWidget);
    expect(find.text('Swipe right'), findsNothing);
    expect(
      find.byWidgetPredicate((widget) => widget is Text && widget.data == 'Next track'),
      findsOneWidget,
    );

    await tester.enterText(search, 'No action');
    await tester.pump();
    expect(find.text('Swipe right'), findsOneWidget);
    expect(find.text('Swipe left'), findsNothing);
    expect(
      find.byWidgetPredicate((widget) => widget is Text && widget.data == 'No action'),
      findsOneWidget,
    );
  });
}
