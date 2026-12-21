// test/navigation_smoothing_test.dart
//
// Utilitaires de navigation : mode véhicule (hystérésis sur la vitesse GPS),
// extrapolation de position entre deux fixes GPS (fluidité), seuil « hors
// itinéraire » adapté à la précision du fix (anti-spam en perte de GPS).

import 'package:flutter_streetphare/features/map/presentation/navigation_smoothing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('nextVehicleMode (hystérésis)', () {
    test('entre en mode véhicule au-dessus du seuil', () {
      expect(nextVehicleMode(current: false, speedMps: 5.0), isTrue);
      expect(nextVehicleMode(current: false, speedMps: 14.0), isTrue);
    });

    test('entre les deux seuils → conserve l\'état courant', () {
      expect(nextVehicleMode(current: true, speedMps: 4.0), isTrue);
      expect(nextVehicleMode(current: false, speedMps: 4.0), isFalse);
    });

    test('sort du mode véhicule sous le seuil de sortie', () {
      expect(nextVehicleMode(current: true, speedMps: 3.0), isFalse);
      expect(nextVehicleMode(current: true, speedMps: 0.0), isFalse);
    });

    test('seuils cohérents (hystérésis dans le bon sens)', () {
      expect(kVehicleExitSpeedMps, lessThan(kVehicleEnterSpeedMps));
    });
  });

  group('extrapolatePosition', () {
    const fix = LatLng(50.4716, 4.5460);

    test('vitesse nulle ou temps nul → position inchangée', () {
      expect(
        extrapolatePosition(
            fix: fix, speedMps: 0, headingDeg: 90, elapsedSeconds: 1),
        fix,
      );
      expect(
        extrapolatePosition(
            fix: fix, speedMps: 10, headingDeg: 90, elapsedSeconds: 0),
        fix,
      );
    });

    test('cap 90° (Est) → déplacement vers l\'est, latitude stable', () {
      final p = extrapolatePosition(
          fix: fix, speedMps: 10, headingDeg: 90, elapsedSeconds: 1);
      expect(p.latitude, closeTo(fix.latitude, 1e-7));
      expect(const Distance().distance(fix, p), closeTo(10.0, 0.2));
      expect(p.longitude, greaterThan(fix.longitude));
    });

    test('cap 0° (Nord) → déplacement vers le nord', () {
      final p = extrapolatePosition(
          fix: fix, speedMps: 10, headingDeg: 0, elapsedSeconds: 1);
      expect(p.latitude, greaterThan(fix.latitude));
      expect(p.longitude, closeTo(fix.longitude, 1e-7));
      expect(const Distance().distance(fix, p), closeTo(10.0, 0.2));
    });

    test('plafonné à maxSeconds (GPS perdu → ne décolle pas)', () {
      final p1 = extrapolatePosition(
          fix: fix, speedMps: 10, headingDeg: 0, elapsedSeconds: 1.5);
      final p2 = extrapolatePosition(
          fix: fix, speedMps: 10, headingDeg: 0, elapsedSeconds: 30);
      expect(p2.latitude, closeTo(p1.latitude, 1e-9));
      expect(p2.longitude, closeTo(p1.longitude, 1e-9));
    });
  });

  group('offRouteThresholdMeters', () {
    test('précision fine → seuil de base 10 m (marge absorbée)', () {
      expect(offRouteThresholdMeters(gpsAccuracyMeters: 5), 10.0);
    });

    test('précision 13,7 m (Motorola) → seuil 18,7 m (précision + 5 m)', () {
      expect(
        offRouteThresholdMeters(gpsAccuracyMeters: 13.7),
        closeTo(18.7, 1e-9),
      );
      expect(kOffRouteSafetyMarginMeters, 5.0);
    });

    test('précision dégradée → précision GPS + marge de 5 m', () {
      expect(offRouteThresholdMeters(gpsAccuracyMeters: 25), 30.0);
    });

    test('précision inconnue → seuil de base', () {
      expect(offRouteThresholdMeters(gpsAccuracyMeters: -1), 10.0);
      expect(offRouteThresholdMeters(gpsAccuracyMeters: double.nan), 10.0);
    });

    test('marge et seuil de base personnalisables', () {
      expect(
        offRouteThresholdMeters(gpsAccuracyMeters: 13.7, marginMeters: 0),
        closeTo(13.7, 1e-9),
      );
      expect(
        offRouteThresholdMeters(gpsAccuracyMeters: 13.7, marginMeters: 10),
        closeTo(23.7, 1e-9),
      );
      expect(
        offRouteThresholdMeters(gpsAccuracyMeters: 5, baseMeters: 20),
        20.0,
      );
    });
  });

  group('evaluateOffRouteFix (fix GPS brut uniquement)', () {
    test('écart sous le seuil (précision 13,7 m + 5 m) → pas hors itinéraire',
        () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 18.0,
          gpsAccuracyMeters: 13.7,
          fixAgeSeconds: 0.5,
        ),
        isFalse,
      );
    });

    test('écart au-delà de 18,7 m (précision 13,7 m) → hors itinéraire', () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 19.0,
          gpsAccuracyMeters: 13.7,
          fixAgeSeconds: 0.5,
        ),
        isTrue,
      );
    });

    test('fix imprécis (> 40 m) → ignoré (null)', () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 100.0,
          gpsAccuracyMeters: 80.0,
          fixAgeSeconds: 0.5,
        ),
        isNull,
      );
    });

    test('précision non mesurée par l\'appareil (hasAccuracy faux) → ignoré',
        () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 100.0,
          gpsAccuracyMeters: 0.0,
          hasAccuracy: false,
          fixAgeSeconds: 0.5,
        ),
        isNull,
      );
    });

    test('précision 0 ou NaN (valeur factice) → ignoré, jamais 0 m', () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 100.0,
          gpsAccuracyMeters: 0.0,
          fixAgeSeconds: 0.5,
        ),
        isNull,
      );
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 100.0,
          gpsAccuracyMeters: double.nan,
          fixAgeSeconds: 0.5,
        ),
        isNull,
      );
    });

    test('distance invalide → ignoré (null)', () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: double.nan,
          gpsAccuracyMeters: 5.0,
          fixAgeSeconds: 0.5,
        ),
        isNull,
      );
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: -3.0,
          gpsAccuracyMeters: 5.0,
          fixAgeSeconds: 0.5,
        ),
        isNull,
      );
    });

    test('en voiture, fix frais → même règle de calcul (précision + marge)',
        () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 19.0,
          gpsAccuracyMeters: 13.7,
          fixAgeSeconds: 1.0,
          vehicleMode: true,
        ),
        isTrue,
      );
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 18.0,
          gpsAccuracyMeters: 13.7,
          fixAgeSeconds: 1.0,
          vehicleMode: true,
        ),
        isFalse,
      );
    });

    test('en voiture, fix périmé (> 3 s) → ignoré, on attend le prochain fix',
        () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 80.0,
          gpsAccuracyMeters: 5.0,
          fixAgeSeconds: 5.0,
          vehicleMode: true,
        ),
        isNull,
      );
    });

    test('hors véhicule, la fraîcheur exigée en voiture ne bloque rien', () {
      expect(
        evaluateOffRouteFix(
          distanceToRouteMeters: 80.0,
          gpsAccuracyMeters: 5.0,
          fixAgeSeconds: 5.0,
          vehicleMode: false,
        ),
        isTrue,
      );
    });

    test('confirmation : au moins 3 fixes consécutifs requis', () {
      expect(kOffRouteMinConsecutiveFixes, 3);
    });
  });

  group('isGpsAccuracyReliable (fiabilité de la position)', () {
    test('précision fine (≤ 40 m) → fiable', () {
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: 5), isTrue);
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: 13.7), isTrue);
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: 40), isTrue);
    });

    test('précision dégradée (> 40 m) → peu fiable', () {
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: 40.1), isFalse);
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: 85), isFalse);
    });

    test('précision inconnue (hasAccuracy faux, 0 ou NaN) → peu fiable', () {
      expect(
        isGpsAccuracyReliable(gpsAccuracyMeters: 0.0, hasAccuracy: false),
        isFalse,
      );
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: 0.0), isFalse);
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: double.nan), isFalse);
      expect(isGpsAccuracyReliable(gpsAccuracyMeters: -3), isFalse);
    });

    test('seuil de fiabilité personnalisable', () {
      expect(
        isGpsAccuracyReliable(gpsAccuracyMeters: 25, maxAccuracyMeters: 20),
        isFalse,
      );
      expect(
        isGpsAccuracyReliable(gpsAccuracyMeters: 25, maxAccuracyMeters: 30),
        isTrue,
      );
    });
  });

  group('isWithinArrivalRadius (arrivée à destination)', () {
    const dest = LatLng(50.4716, 4.5460);
    // ~10 m au nord de la destination (1° latitude ≈ 111 132 m).
    const near = LatLng(50.4716 + 0.00009, 4.5460);
    // ~67 m au nord.
    const far = LatLng(50.4716 + 0.0006, 4.5460);

    test('rayon par défaut = 25 m', () {
      expect(kArrivalRadiusMeters, 25.0);
    });

    test('position à ~10 m, fix fiable → arrivé', () {
      expect(
        isWithinArrivalRadius(
            position: near, destination: dest, gpsAccuracyMeters: 5),
        isTrue,
      );
    });

    test('position à ~67 m → pas encore arrivé', () {
      expect(
        isWithinArrivalRadius(
            position: far, destination: dest, gpsAccuracyMeters: 5),
        isFalse,
      );
    });

    test('fix imprécis (> 40 m) → ne conclut jamais à l\'arrivée', () {
      expect(
        isWithinArrivalRadius(
            position: near, destination: dest, gpsAccuracyMeters: 80),
        isFalse,
      );
      expect(kMaxTrustedAccuracyMeters, 40.0);
    });

    test('précision non mesurée (hasAccuracy faux) → pas d\'arrivée conclue',
        () {
      expect(
        isWithinArrivalRadius(
          position: near,
          destination: dest,
          gpsAccuracyMeters: 0.0,
          hasAccuracy: false,
        ),
        isFalse,
      );
    });

    test('précision 0 ou NaN (valeur factice) → pas d\'arrivée conclue', () {
      expect(
        isWithinArrivalRadius(
            position: near, destination: dest, gpsAccuracyMeters: 0.0),
        isFalse,
      );
      expect(
        isWithinArrivalRadius(
            position: near, destination: dest, gpsAccuracyMeters: double.nan),
        isFalse,
      );
    });

    test('rayon personnalisable', () {
      expect(
        isWithinArrivalRadius(
          position: far,
          destination: dest,
          gpsAccuracyMeters: 5,
          radiusMeters: 100,
        ),
        isTrue,
      );
    });
  });
}
