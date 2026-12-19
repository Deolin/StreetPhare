// test/background_monitor_guard_test.dart
//
// Garde-fou « surveillance en arrière-plan » : vérifie que l'utilisateur est
// averti quand l'app passe en arrière-plan (changement d'app / sortie) alors
// que le service de surveillance n'est pas activé, et qu'aucun avertissement
// n'est émis quand le service est actif.

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_streetphare/services/background_monitor_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BackgroundMonitorGuard', () {
    late int showCount;
    late int dismissCount;
    late int inAppCount;
    var running = false;

    BackgroundMonitorGuard buildGuard() {
      showCount = 0;
      dismissCount = 0;
      inAppCount = 0;
      return BackgroundMonitorGuard.createForTesting(
        isMonitoringRunning: () async => running,
        showWarning: () async => showCount++,
        dismissWarning: () async => dismissCount++,
        showInAppWarning: () => inAppCount++,
      );
    }

    test('sortie sans service actif → un seul avertissement par sortie',
        () async {
      running = false;
      final guard = buildGuard();

      // Volet de notifications / dialogue système : pas une sortie d'app.
      await guard.handleLifecycleState(AppLifecycleState.inactive);
      expect(showCount, 0);

      // Sortie réelle : hidden puis paused (séquence Android).
      await guard.handleLifecycleState(AppLifecycleState.hidden);
      await guard.handleLifecycleState(AppLifecycleState.paused);
      expect(showCount, 1);
    });

    test('sortie avec service actif → aucun avertissement', () async {
      running = true;
      final guard = buildGuard();

      await guard.handleLifecycleState(AppLifecycleState.paused);
      await guard.handleLifecycleState(AppLifecycleState.resumed);
      expect(showCount, 0);
      expect(dismissCount, 0);
      expect(inAppCount, 0);
    });

    test('retour au premier plan → notification retirée + message in-app',
        () async {
      running = false;
      final guard = buildGuard();

      await guard.handleLifecycleState(AppLifecycleState.paused);
      expect(showCount, 1);

      await guard.handleLifecycleState(AppLifecycleState.resumed);
      expect(dismissCount, 1);
      expect(inAppCount, 1);
    });

    test('retour sans sortie préalable → rien', () async {
      running = false;
      final guard = buildGuard();

      await guard.handleLifecycleState(AppLifecycleState.resumed);
      expect(dismissCount, 0);
      expect(inAppCount, 0);
    });

    test('deuxième sortie → nouvel avertissement', () async {
      running = false;
      final guard = buildGuard();

      await guard.handleLifecycleState(AppLifecycleState.paused);
      await guard.handleLifecycleState(AppLifecycleState.resumed);
      await guard.handleLifecycleState(AppLifecycleState.paused);
      expect(showCount, 2);
      expect(inAppCount, 1);
    });

    test('service activé entre-temps → pas d\'avertissement à la sortie',
        () async {
      running = false;
      final guard = buildGuard();
      await guard.handleLifecycleState(AppLifecycleState.paused);
      await guard.handleLifecycleState(AppLifecycleState.resumed);

      running = true;
      await guard.handleLifecycleState(AppLifecycleState.paused);
      expect(showCount, 1); // pas de nouvel avertissement
    });

    test('message in-app non vide', () {
      expect(BackgroundMonitorGuard.kInAppWarningMessage,
          contains('Surveillance'));
    });
  });
}
