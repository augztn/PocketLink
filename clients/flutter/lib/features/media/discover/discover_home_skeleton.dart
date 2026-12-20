import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/pocketlink_design_tokens.dart';

/// Presentation-only loading placeholder for the Discover home feed.
///
/// The parent owns the shimmer controller so lifecycle and motion preferences
/// remain coordinated with the rest of DiscoverScreen.
class DiscoverHomeSkeleton extends StatelessWidget {
  const DiscoverHomeSkeleton({
    super.key,
    required this.shimmerAnimation,
  });

  final Animation<double> shimmerAnimation;

  Widget _block({
    double? width,
    double? height,
    double radius = 8,
  }) {
    return AnimatedBuilder(
      animation: shimmerAnimation,
      builder: (context, child) {
        // Mochy's ShimmerHost uses an 800ms linear sweep with a 250ms
        // pause between sweeps and a 25/50/25 alpha shimmer profile.
        final phase = ((shimmerAnimation.value * 2000 - 250) / 800)
            .clamp(0.0, 1.0)
            .toDouble();
        final shift = -1.4 + (phase * 2.8);
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment(shift, 0),
            end: Alignment(shift + 1.2, 0),
            colors: const [
              Color(0x401A1A1E),
              Color(0x802A2A30),
              Color(0x401A1A1E),
            ],
            stops: const [0.0, 0.5, 1.0],
          ).createShader(bounds),
          child: child,
        );
      },
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: PocketLinkDesignTokens.surface,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }

  Widget _line({required double width, double height = 10}) =>
      _block(width: width, height: height, radius: 6);

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final heroHeight = MediaQuery.sizeOf(context).height * .60;

    // Preserve the hero/shelf geometry while fading the placeholders into
    // the feed, matching the original Discover loading presentation.
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.black, Colors.transparent],
      ).createShader(bounds),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: heroHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x1F2A2A30), Colors.transparent],
                    ),
                  ),
                ),
                Positioned(
                  left: 36,
                  bottom: 64,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _line(width: 72, height: 14),
                      const SizedBox(height: 8),
                      _line(
                        width: math.min(220.0, screenWidth * .65).toDouble(),
                        height: 22,
                      ),
                      const SizedBox(height: 13),
                      _block(width: 93, height: 33, radius: 50),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 26),
          for (var shelf = 0; shelf < 4; shelf++) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 0, 28, 10),
              child: _line(width: 128, height: 15),
            ),
            SizedBox(
              height: 190,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                scrollDirection: Axis.horizontal,
                itemCount: 3,
                separatorBuilder: (_, __) => const SizedBox(width: 15),
                itemBuilder: (_, __) => SizedBox(
                  width: 137,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _block(width: 137, height: 137, radius: 14),
                      const SizedBox(height: 8),
                      _line(width: 85, height: 15),
                      const SizedBox(height: 3),
                      _line(width: 38, height: 11),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 22),
          ],
        ],
      ),
    );
  }
}
