// test/route_alternatives_test.dart
//
// Tests des helpers « itinéraire alternatif » du SafeRoutePlanner :
//   - pickPointAlongRoute : position du « verrou » de contournement ;
//   - detourRadiusFor     : rayon borné du verrou ;
//   - isDistinctRoute     : rejet des faux alternatives (même tracé) ;
//   - selectAlternatives  : la 2e route la MOINS LONGUE, réellement distincte.

import 'package:flutter_streetphare/features/routing/core/risk_score.dart';
import 'package:flutter_streetphare/features/routing/core/safe_route_planner.dart';
import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

RouteResult _route({
  required String id,
  required List<LatLng> points,
  required double distance,
}) =>
    RouteResult(
      id: id,
      points: points,
      totalDistanceMeters: distance,
      totalRiskScore: 0,
      pois: const [],
    );

void main() {
  // Tracé de référence : ligne « est-ouest » à lat 50.48 (~710 m).
  const refStart = LatLng(50.4800, 4.5500);
  const refEnd = LatLng(50.4800, 4.5600);

  // Détour franc : monte de ~100 m au nord, longe, redescend.
  const detourShort = [
    LatLng(50.4800, 4.5500),
    LatLng(50.4809, 4.5515),
    LatLng(50.4809, 4.5585),
    LatLng(50.4800, 4.5600),
  ];

  // Détour plus large (~150 m au nord) : alternative plus longue.
  const detourLong = [
    LatLng(50.4800, 4.5500),
    LatLng(50.4814, 4.5520),
    LatLng(50.4814, 4.5580),
    LatLng(50.4800, 4.5600),
  ];

  // Quasi-identique : même axe, décalé de ~11 m (imprécision de géométrie).
  const sameAxisJittered = [
    LatLng(50.4801, 4.5500),
    LatLng(50.4801, 4.5600),
  ];

  group('SafeRoutePlanner — helpers alternatives', () {
    final reference = _route(
      id: 'primary',
      points: const [refStart, refEnd],
      distance: 709,
    );

    test('pickPointAlongRoute : milieu, extrémités et cas dégénérés', () {
      final mid = SafeRoutePlanner.pickPointAlongRoute(reference.points, 0.5);
      expect(mid, isNotNull);
      expect(mid!.latitude, closeTo(50.48, 1e-6));
      expect(mid.longitude, closeTo(4.5550, 1e-4));

      final start = SafeRoutePlanner.pickPointAlongRoute(reference.points, 0.0);
      expect(start!.longitude, closeTo(4.5500, 1e-6));

      final end = SafeRoutePlanner.pickPointAlongRoute(reference.points, 1.0);
      expect(end!.longitude, closeTo(4.5600, 1e-6));

      // Hors bornes : clampé aux extrémités.
      final over = SafeRoutePlanner.pickPointAlongRoute(reference.points, 2.0);
      expect(over!.longitude, closeTo(4.5600, 1e-6));

      expect(
        SafeRoutePlanner.pickPointAlongRoute(const [refStart], 0.5),
        isNull,
      );
    });

    test('pickPointAlongRoute interpole le long du segment (pas au sommet)',
        () {
      // Tracé en deux segments inégaux (1 m puis 19 m) : la moitié de la
      // longueur cumulée tombe dans le SECOND segment, pas au sommet.
      const poly = [
        LatLng(50.48000, 4.55000),
        LatLng(50.48000, 4.55001),
        LatLng(50.48000, 4.55029),
      ];
      final mid = SafeRoutePlanner.pickPointAlongRoute(poly, 0.5)!;
      expect(mid.longitude, greaterThan(4.55001));
      expect(mid.longitude, lessThan(4.55029));
      expect(mid.latitude, closeTo(50.48, 1e-7));
    });

    test('detourRadiusFor : proportionnel puis borné (60 m .. 300 m)', () {
      expect(SafeRoutePlanner.detourRadiusFor(0), 60.0);
      expect(SafeRoutePlanner.detourRadiusFor(500), 60.0);
      expect(SafeRoutePlanner.detourRadiusFor(3000), closeTo(150.0, 1e-9));
      expect(SafeRoutePlanner.detourRadiusFor(100000), 300.0);
    });

    test('isDistinctRoute : un tracé identique (même axe) est rejeté', () {
      final same = _route(
        id: 'same',
        points: reference.points,
        distance: 709,
      );
      expect(SafeRoutePlanner.isDistinctRoute(same, [reference]), isFalse);

      final jittered = _route(
        id: 'jitter',
        points: sameAxisJittered,
        distance: 712,
      );
      expect(
        SafeRoutePlanner.isDistinctRoute(jittered, [reference]),
        isFalse,
      );
    });

    test('isDistinctRoute : un vrai détour est accepté', () {
      final detour = _route(
        id: 'detour',
        points: detourShort,
        distance: 930,
      );
      expect(SafeRoutePlanner.isDistinctRoute(detour, [reference]), isTrue);
    });

    test('isDistinctRoute : il faut diverger de TOUTES les références', () {
      final detour = _route(
        id: 'detour',
        points: detourShort,
        distance: 930,
      );
      // Le détour est distinct du tracé de référence…
      expect(SafeRoutePlanner.isDistinctRoute(detour, [reference]), isTrue);
      // …mais pas d'un autre tracé qui suit exactement le même détour.
      final sameDetour = _route(
        id: 'same_detour',
        points: detourShort,
        distance: 940,
      );
      expect(
        SafeRoutePlanner.isDistinctRoute(detour, [reference, sameDetour]),
        isFalse,
      );
    });

    test(
        'selectAlternatives : 2e route la moins longue, sans doublon ni '
        'itinéraire recommandé déguisé', () {
      final sameAsRef = _route(
        id: 'cand_same',
        points: reference.points,
        distance: 700, // plus « court » mais c'est le même tracé
      );
      final short = _route(
        id: 'cand_short',
        points: detourShort,
        distance: 900,
      );
      final duplicateOfShort = _route(
        id: 'cand_dup',
        points: detourShort,
        distance: 950,
      );
      final long = _route(
        id: 'cand_long',
        points: detourLong,
        distance: 1100,
      );
      final jittered = _route(
        id: 'cand_jitter',
        points: sameAxisJittered,
        distance: 705,
      );

      // Volontairement en désordre.
      final out = SafeRoutePlanner.selectAlternatives(
        candidates: [long, jittered, sameAsRef, duplicateOfShort, short],
        references: [reference],
      );

      expect(out.map((r) => r.id).toList(), ['alt_1', 'alt_2']);
      expect(out.map((r) => r.totalDistanceMeters).toList(), [900, 1100]);
      expect(out.first.label, '🛤 Alternative 1');
      expect(out.last.label, '🛤 Alternative 2');
    });

    test('selectAlternatives : maxAlternatives=1 → uniquement la 2e route', () {
      final short = _route(
        id: 'cand_short',
        points: detourShort,
        distance: 900,
      );
      final long = _route(
        id: 'cand_long',
        points: detourLong,
        distance: 1100,
      );
      final out = SafeRoutePlanner.selectAlternatives(
        candidates: [long, short],
        references: [reference],
        maxAlternatives: 1,
      );
      expect(out, hasLength(1));
      expect(out.single.id, 'alt_1');
      expect(out.single.totalDistanceMeters, 900);
    });

    test('selectAlternatives : aucun candidat distinct → liste vide', () {
      final same = _route(
        id: 'cand_same',
        points: reference.points,
        distance: 709,
      );
      final out = SafeRoutePlanner.selectAlternatives(
        candidates: [same],
        references: [reference],
      );
      expect(out, isEmpty);
    });

    test('minDistanceToPolyline mesure l\'écart au tracé', () {
      const north = LatLng(50.4809, 4.5550); // ~100 m au nord de la ligne
      final d = minDistanceToPolyline(north, reference.points);
      expect(d, greaterThan(90));
      expect(d, lessThan(110));
    });
  });
}
