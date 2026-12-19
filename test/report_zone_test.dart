// test/report_zone_test.dart
//
// Règle de la « zone maximum autorisée » d'un signalement (50 m autour de
// l'utilisateur) : utilisée à la fois pour le cercle affiché sur la carte
// pendant le placement et pour la validation avant envoi.

import 'package:flutter_streetphare/features/reports/domain/models/report_zone.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('Zone de signalement autorisée', () {
    const user = LatLng(50.4716, 4.5460);

    test('point proche (~44 m) → dans la zone', () {
      // 0.0004° de latitude ≈ 44 m.
      expect(
        isWithinReportZone(user, const LatLng(50.4720, 4.5460)),
        isTrue,
      );
    });

    test('point éloigné (~67 m) → hors de la zone', () {
      expect(
        isWithinReportZone(user, const LatLng(50.4722, 4.5460)),
        isFalse,
      );
    });

    test('bord du rayon inclus (rayon personnalisé)', () {
      const near = LatLng(50.4717, 4.5460); // ~11 m
      expect(isWithinReportZone(user, near, maxMeters: 11.2), isTrue);
      expect(isWithinReportZone(user, near, maxMeters: 5.0), isFalse);
    });

    test('rayon par défaut = 50 m', () {
      expect(kMaxReportDistanceMeters, 50.0);
    });
  });
}
