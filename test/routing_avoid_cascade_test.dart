// test/routing_avoid_cascade_test.dart
//
// Garde-fou d'évitement dans la cascade de routage : un tracé qui traverse
// encore une zone de danger ne doit pas être accepté comme succès d'un niveau
// (on poursuit vers un moteur au réseau plus complet — tuiles OSM, GraphHopper
// natif, OSRM — avant de s'y résoudre).

import 'package:flutter_streetphare/features/routing/core/danger_point.dart';
import 'package:flutter_streetphare/features/routing/core/routing_engine.dart';
import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

RouteResult _osrmRoute(String id, List<LatLng> points, double distance) =>
    RouteResult(
      id: id,
      points: points,
      totalDistanceMeters: distance,
      totalRiskScore: 0,
      pois: const [],
    );

void main() {
  // Trajet ouest → est le long du parallèle 50.48 (≈ 71 m par 0.001° lon).
  const route = [
    LatLng(50.48, 4.500),
    LatLng(50.48, 4.510), // ~714 m
  ];

  test('danger sur le tracé → traversée détectée', () {
    const danger = DangerPoint(lat: 50.48, lon: 4.505, radiusMeters: 25);
    expect(RoutingEngine.routeCrossesAnyDanger(route, [danger]), isTrue);
  });

  test('danger à ~67 m du tracé → pas de traversée', () {
    // 0.0006° de latitude ≈ 67 m au nord du tracé.
    const danger = DangerPoint(lat: 50.4806, lon: 4.505, radiusMeters: 25);
    expect(RoutingEngine.routeCrossesAnyDanger(route, [danger]), isFalse);
  });

  test('le rayon propre au danger est respecté', () {
    // ~33 m du tracé : hors du rayon 25 m…
    const near = DangerPoint(lat: 50.4803, lon: 4.505, radiusMeters: 25);
    expect(RoutingEngine.routeCrossesAnyDanger(route, [near]), isFalse);
    // …mais dans un rayon élargi à 50 m.
    const widened = DangerPoint(lat: 50.4803, lon: 4.505, radiusMeters: 50);
    expect(RoutingEngine.routeCrossesAnyDanger(route, [widened]), isTrue);
  });

  test('aucun danger / tracé trivial → jamais de traversée', () {
    expect(RoutingEngine.routeCrossesAnyDanger(route, const []), isFalse);
    expect(
      RoutingEngine.routeCrossesAnyDanger(
        const [LatLng(50.48, 4.5)],
        const [DangerPoint(lat: 50.48, lon: 4.5)],
      ),
      isFalse,
    );
  });

  group('RoutingEngine.filterRoutesAvoidingDangers (tracés OSRM)', () {
    // Obstacle au milieu du trajet de référence (rayon 25 m).
    const obstacle = DangerPoint(lat: 50.48, lon: 4.505, radiusMeters: 25);

    final direct = _osrmRoute('osrm_primary', route, 714);
    // Détour ~111 m au nord : évite le danger.
    final detour = _osrmRoute(
      'osrm_alt1',
      const [LatLng(50.48, 4.500), LatLng(50.481, 4.505), LatLng(50.48, 4.510)],
      950,
    );

    test('préfère le tracé qui évite le danger', () {
      final safe = RoutingEngine.filterRoutesAvoidingDangers(
        [direct, detour],
        const [obstacle],
      );
      expect(safe.map((r) => r.id).toList(), ['osrm_alt1']);
    });

    test(
        'tous les tracés traversent → liste vide (le moteur garde la liste '
        'complète en secours « traversée »)', () {
      final safe = RoutingEngine.filterRoutesAvoidingDangers(
        [direct],
        const [obstacle],
      );
      expect(safe, isEmpty);
      // La liste d'origine reste disponible pour le secours.
      expect(RoutingEngine.routeCrossesAnyDanger(direct.points, [obstacle]),
          isTrue);
    });

    test('aucun danger → tous les tracés sont sûrs', () {
      final safe = RoutingEngine.filterRoutesAvoidingDangers(
        [direct, detour],
        const [],
      );
      expect(safe.map((r) => r.id).toList(), ['osrm_primary', 'osrm_alt1']);
    });
  });
}
