import 'dart:async';

import 'package:flutter/foundation.dart';

/// Completes once [done] answers yes, asked again whenever [source] notifies.
Future<void> until(Listenable source, bool Function() done) async {
  if (done()) return;
  final reached = Completer<void>();
  void check() {
    if (done() && !reached.isCompleted) reached.complete();
  }

  source.addListener(check);
  try {
    await reached.future;
  } finally {
    source.removeListener(check);
  }
}
