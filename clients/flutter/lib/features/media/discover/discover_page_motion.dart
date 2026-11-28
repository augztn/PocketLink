import 'package:flutter/widgets.dart';

/// Reads the current page only when the controller has one unambiguous client.
///
/// PageController.page delegates to ScrollController.position, which throws
/// when an outgoing and incoming PageView temporarily share the controller.
double safePageControllerPage(PageController controller, double fallback) {
  if (!controller.hasClients || controller.positions.length != 1) {
    return fallback;
  }
  try {
    final page = controller.page;
    return page != null && page.isFinite ? page : fallback;
  } on StateError {
    return fallback;
  }
}

bool hasSinglePageControllerClient(PageController controller) =>
    controller.hasClients && controller.positions.length == 1;
