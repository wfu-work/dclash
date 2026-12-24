import 'dart:async';

import 'package:flutter/foundation.dart';

/// GetX notifies listeners synchronously. A failing listener must not turn a
/// successful disk commit into a write failure and trigger staged-file cleanup.
/// Report outside the write queue so the remaining signals still get updated.
void publishCommitted(VoidCallback publish) {
  try {
    publish();
  } catch (error, stack) {
    scheduleMicrotask(() {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'dclash',
          context: ErrorDescription('while notifying listeners after a commit'),
        ),
      );
    });
  }
}
