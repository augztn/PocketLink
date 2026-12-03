import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/settings/widgets/settings_components.dart';

void main() {
  group('settingsSearchableText', () {
    test('indexes standard setting title and subtitle', () {
      const tile = SettingsTile(
        title: 'Player style',
        subtitle: 'PocketLink, Poster or Lyrics',
      );

      final text = settingsSearchableText(tile);

      expect(text, contains('Player style'));
      expect(text, contains('Poster'));
    });

    test('indexes switch title and subtitle', () {
      const tile = SwitchListTile(
        title: Text('Mini-player'),
        subtitle: Text('Show compact playback controls'),
        value: true,
        onChanged: null,
      );

      final text = settingsSearchableText(tile);

      expect(text, contains('Mini-player'));
      expect(text, contains('playback controls'));
    });

    test('indexes nested parent and dependent setting rows', () {
      final group = SettingsNestedGroup(
        parent: const SwitchListTile(
          title: Text('Animations'),
          value: true,
          onChanged: null,
        ),
        children: const [
          SettingsTile(title: 'Page transitions'),
          SettingsTile(title: 'Lyrics animations'),
        ],
      );

      final text = settingsSearchableText(group);

      expect(text, contains('Animations'));
      expect(text, contains('Page transitions'));
      expect(text, contains('Lyrics animations'));
    });
  });
  testWidgets('search scrolls to and highlights the matching setting row', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            controller: controller,
            child: Column(
              children: [
                const SizedBox(height: 900),
                SettingsGroupCard(
                  searchQuery: 'sample rate',
                  children: const [
                    SettingsTile(title: 'Output device'),
                    SettingsTile(
                      title: 'Sample rate',
                      subtitle: 'Native output format',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(controller.offset, greaterThan(0));
    expect(tester.getTopLeft(find.text('Sample rate')).dy, lessThan(800));
    final highlight = tester.widget<AnimatedContainer>(
      find.ancestor(
        of: find.text('Sample rate'),
        matching: find.byType(AnimatedContainer),
      ).first,
    );
    expect(highlight.decoration, isA<BoxDecoration>());
    expect(
      (highlight.decoration! as BoxDecoration).border,
      isNotNull,
    );
  });

}
