import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/discover/discover_home_skeleton.dart';

void main() {
  testWidgets('renders the hero and four horizontal placeholder shelves', (tester) async {
    final shimmer = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(seconds: 2),
    );
    addTearDown(shimmer.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 400,
            child: DiscoverHomeSkeleton(shimmerAnimation: shimmer),
          ),
        ),
      ),
    ));

    expect(find.byType(ShaderMask), findsWidgets);
    expect(find.byType(ListView), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('rebuilds shimmer placeholders when the supplied animation changes', (tester) async {
    final shimmer = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(seconds: 2),
    );
    addTearDown(shimmer.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 400,
            child: DiscoverHomeSkeleton(shimmerAnimation: shimmer),
          ),
        ),
      ),
    ));

    shimmer.value = .5;
    await tester.pump();

    expect(find.byType(DiscoverHomeSkeleton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
