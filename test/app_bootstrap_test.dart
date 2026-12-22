// test/app_bootstrap_test.dart
//
// AppBootstrap : point de synchronisation entre `main()` (runApp précoce +
// bootstrap en arrière-plan) et le SplashScreen (qui attend `ready`).

import 'package:flutter_streetphare/core/bootstrap/app_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ready ne se résout qu\'après complete()', () async {
    expect(AppBootstrap.isReady, isFalse);

    var resolved = false;
    final Future<void> waiter = AppBootstrap.ready.then((_) => resolved = true);

    await Future<void>.delayed(Duration.zero);
    expect(resolved, isFalse, reason: 'le splash doit attendre le bootstrap');

    AppBootstrap.complete();
    await waiter;

    expect(AppBootstrap.isReady, isTrue);
    expect(resolved, isTrue);

    // complete() est idempotent (appelable plusieurs fois sans erreur).
    expect(AppBootstrap.complete, returnsNormally);
  });
}
