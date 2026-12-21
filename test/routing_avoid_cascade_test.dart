// test/routing_avoid_cascade_test.dart
//
// Garde-fou d'évitement dans la cascade de routage : un tracé qui traverse
// encore une zone de danger ne doit pas être accepté comme succès d'un niveau
// (on poursuit vers un moteur au réseau plus complet — tuiles OSM, GraphHopper
// natif, OSRM — avant de s'y résoudre).

import 'package:flutter_streetphare/features/routing/core/danger_point.dart';
import 'package:flutter_streetphare/features/routing/core/routing_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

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
}
