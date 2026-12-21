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
    test('précision fine → seuil de base 10 m', () {
      expect(offRouteThresholdMeters(gpsAccuracyMeters: 5), 10.0);
    });

    test('précision dégradée → le seuil suit la précision GPS', () {
      expect(offRouteThresholdMeters(gpsAccuracyMeters: 25), 25.0);
    });

    test('précision inconnue → seuil de base', () {
      expect(offRouteThresholdMeters(gpsAccuracyMeters: -1), 10.0);
      expect(offRouteThresholdMeters(gpsAccuracyMeters: double.nan), 10.0);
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
