import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink/features/media/now_playing_overlay_controller.dart';

void main() {
  tearDown(NowPlayingOverlayController.unregister);

  test('open forwards requests while a previous transition is pending', () async {
    final pendingTransition = Completer<void>();
    var openRequests = 0;
    var closeRequests = 0;

    NowPlayingOverlayController.register(
      () {
        openRequests++;
        return pendingTransition.future;
      },
      collapseHandler: () async {
        closeRequests++;
      },
    );

    NowPlayingOverlayController.open();
    NowPlayingOverlayController.open();

    expect(openRequests, 2);

    await NowPlayingOverlayController.collapse();
    expect(closeRequests, 1);

    pendingTransition.complete();
    await Future<void>.delayed(Duration.zero);
  });
}
