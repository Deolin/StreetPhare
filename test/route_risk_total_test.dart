// test/route_risk_total_test.dart
//
// Score de risque total : un danger traversé est compté même s'il n'a pas été
// évité (filtre d'évitement désactivé pour sa catégorie, ou contournement
// impossible). L'évitement reste piloté par les filtres, mais le total des
// risques reflète TOUS les dangers visibles traversés.

import 'package:flutter_streetphare/features/routing/core/danger_point.dart';
import 'package:flutter_streetphare/features/routing/core/risk_score.dart';
import 'package:flutter_streetphare/features/routing/core/routing_engine.dart';
import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

// Trajet ouest → est le long du parallèle 50.48 (≈ 714 m).
const _route = [
  LatLng(50.48, 4.500),
  LatLng(50.48, 4.510),
];

RouteResult _routeResult(String id, List<LatLng> points) => RouteResult(
      id: id,
      points: points,
      totalDistanceMeters: 714,
      totalRiskScore: 0,
      pois: const [],
      label: id,
    );

void main() {
  group('computeRiskScore', () {
    test('danger traversé au centre → contribution 1.0', () {
      final score = computeRiskScore(_route, const [LatLng(50.48, 4.505)]);
      expect(score, closeTo(1.0, 0.02));
    });

    test('danger à ~11 m du tracé (rayon 25 m) → contribution partielle', () {
      // 0.0001° de latitude ≈ 11,1 m → 1 - 11,1/25 ≈ 0,555.
      final score = computeRiskScore(_route, const [LatLng(50.4801, 4.505)]);
      expect(score, closeTo(0.555, 0.03));
    });

    test('danger à ~33 m (hors rayon 25 m) → 0', () {
      final score = computeRiskScore(_route, const [LatLng(50.4803, 4.505)]);
      expect(score, 0);
    });
  });

  group('RoutingEngine.applyRiskScore — total des risques', () {
    test('un danger traversé non évité est compté quand même', () {
      // Dangers visibles : le tracé passe en plein dedans. Le danger n'est
      // PAS dans la liste d'évitement (filtre désactivé pour sa catégorie).
      const crossed = DangerPoint(lat: 50.48, lon: 4.505);
      const far = DangerPoint(lat: 50.49, lon: 4.505);
      final result = RouteComputeResult(
        routes: [_routeResult('r1', _route)],
        source: 'server',
        warnings: const ['w'],
      );

      final scored = RoutingEngine.applyRiskScore(result, const [crossed, far]);
      expect(scored.routes.first.totalRiskScore, closeTo(1.0, 0.02));
      expect(scored.source, 'server');
      expect(scored.warnings, const ['w']);
    });

    test('plusieurs dangers traversés → somme des contributions', () {
      const d1 = DangerPoint(lat: 50.48, lon: 4.502); // centre → 1.0
      const d2 = DangerPoint(lat: 50.4801, lon: 4.508); // ~11 m → ~0.55
      final result = RouteComputeResult(
        routes: [_routeResult('r1', _route)],
        source: 'local',
      );
      final scored = RoutingEngine.applyRiskScore(result, const [d1, d2]);
      expect(scored.routes.first.totalRiskScore, closeTo(1.555, 0.05));
    });

    test('route qui ne traverse aucun danger → 0', () {
      const danger = DangerPoint(lat: 50.49, lon: 4.505);
      final result = RouteComputeResult(
        routes: [_routeResult('r1', _route)],
        source: 'server',
      );
      final scored = RoutingEngine.applyRiskScore(result, const [danger]);
      expect(scored.routes.first.totalRiskScore, 0);
    });

    test('tri par risque : une alternative qui contourne passe devant', () {
      // Route directe (traverse le danger) vs route qui l'évite.
      const direct = [LatLng(50.48, 4.500), LatLng(50.48, 4.510)];
      const detour = [
        LatLng(50.48, 4.500),
        LatLng(50.484, 4.505),
        LatLng(50.48, 4.510),
      ];
      const danger = DangerPoint(lat: 50.48, lon: 4.505);
      final result = RouteComputeResult(
        routes: [
          _routeResult('direct', direct),
          _routeResult('detour', detour),
        ],
        source: 'server',
      );
      final scored = RoutingEngine.applyRiskScore(result, const [danger]);
      final byId = {
        for (final r in scored.routes) r.id: r.totalRiskScore,
      };
      expect(byId['direct'], closeTo(1.0, 0.02));
      expect(byId['detour'], lessThan(0.01));
    });
  });
}
