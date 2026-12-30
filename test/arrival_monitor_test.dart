// test/arrival_monitor_test.dart
//
// Contrôleur « arrivée à destination » (extrait de l'écran carte le
// 30/12/2026, audit §2.1 palier 6) : rayon d'arrivée sur fix fiable, délai de
// grâce après acceptation de l'itinéraire, et félicitation proposée une
// seule fois par itinéraire.

import 'package:flutter_streetphare/features/map/presentation/controllers/arrival_monitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('ArrivalMonitor', () {
    const destination = LatLng(50.4716, 4.5460);
    // ~11 m de la destination (dans le rayon de 25 m).
    const near = LatLng(50.4717, 4.5460);
    // ~111 m de la destination (hors rayon).
    const far = LatLng(50.4726, 4.5460);

    late DateTime now;
    late ArrivalMonitor monitor;

    setUp(() {
      now = DateTime(2026, 1, 1, 12);
      monitor = ArrivalMonitor(clock: () => now);
    });

    ArrivalOutcome check({
      LatLng position = near,
      double accuracyMeters = 8.0,
      bool hasAccuracy = true,
      DateTime? routeStartedAt,
      bool promptActive = false,
    }) {
      return monitor.checkArrival(
        position: position,
        destination: destination,
        accuracyMeters: accuracyMeters,
        hasAccuracy: hasAccuracy,
        routeStartedAt: routeStartedAt,
        promptActive: promptActive,
      );
    }

    test('hors du rayon d\'arrivée → notArrived', () {
      expect(check(position: far), ArrivalOutcome.notArrived);
      expect(monitor.promptShown, isFalse);
    });

    test('dans le rayon sur fix fiable → arrivedWithPrompt', () {
      expect(check(), ArrivalOutcome.arrivedWithPrompt);
      expect(monitor.promptShown, isTrue);
    });

    test('délai de grâce non écoulé → notArrived', () {
      expect(
        check(routeStartedAt: now.subtract(const Duration(seconds: 3))),
        ArrivalOutcome.notArrived,
      );
      expect(monitor.promptShown, isFalse);
    });

    test('délai de grâce écoulé → arrivedWithPrompt', () {
      expect(
        check(routeStartedAt: now.subtract(const Duration(seconds: 9))),
        ArrivalOutcome.arrivedWithPrompt,
      );
    });

    test('félicitation proposée une seule fois par itinéraire', () {
      expect(check(), ArrivalOutcome.arrivedWithPrompt);
      expect(check(), ArrivalOutcome.arrived);
      expect(check(), ArrivalOutcome.arrived);
    });

    test('dialogue déjà affiché (promptActive) → arrived sans consommer', () {
      expect(check(promptActive: true), ArrivalOutcome.arrived);
      expect(monitor.promptShown, isFalse);
      // Le fix suivant, dialogue refermé, propose bien la félicitation.
      expect(check(), ArrivalOutcome.arrivedWithPrompt);
    });

    test('précision inconnue → jamais arrivé', () {
      expect(
        check(accuracyMeters: 0.0, hasAccuracy: false),
        ArrivalOutcome.notArrived,
      );
    });

    test('précision dégradée (> 40 m) → jamais arrivé', () {
      expect(
        check(accuracyMeters: 55.0),
        ArrivalOutcome.notArrived,
      );
    });

    test('reset() autorise une nouvelle félicitation', () {
      expect(check(), ArrivalOutcome.arrivedWithPrompt);
      monitor.reset();
      expect(monitor.promptShown, isFalse);
      expect(check(), ArrivalOutcome.arrivedWithPrompt);
    });

    test('délai de grâce configurable', () {
      final m = ArrivalMonitor(
        gracePeriod: const Duration(seconds: 2),
        clock: () => now,
      );
      expect(
        m.checkArrival(
          position: near,
          destination: destination,
          accuracyMeters: 8.0,
          hasAccuracy: true,
          routeStartedAt: now.subtract(const Duration(seconds: 3)),
        ),
        ArrivalOutcome.arrivedWithPrompt,
      );
    });
  });
}
