// test/routing_detour_test.dart
//
// Tests du garde-fou anti-détour « en arc » du RoutingEngine : sur un long
// trajet, un tracé local dont la polyligne dépasse 1,8× la ligne droite est
// jugé suspect (réseau Fleurus tronqué aux limites de l'extrait OSM) et le
// moteur bascule sur le moteur réseau (OSRM, données complètes).

import 'package:flutter_streetphare/features/routing/core/routing_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('RoutingEngine.hasSuspiciousDetour', () {
    test('trajet court (< 1,2 km) : jamais suspect, même en arc', () {
      const start = LatLng(50.4700, 4.5200);
      const end = LatLng(50.4720, 4.5200); // ~222 m
      const points = [
        start,
        LatLng(50.4710, 4.5300), // gros détour à l'est
        end,
      ];
      expect(
        RoutingEngine.hasSuspiciousDetour(
            start: start, end: end, points: points),
        isFalse,
      );
    });

    test('long trajet au tracé raisonnable : non suspect', () {
      const start = LatLng(50.4700, 4.5200);
      const end = LatLng(50.4870, 4.5200); // ~1,9 km au nord
      const points = [
        start,
        LatLng(50.4785, 4.5205),
        end,
      ];
      expect(
        RoutingEngine.hasSuspiciousDetour(
            start: start, end: end, points: points),
        isFalse,
      );
    });

    test('long trajet en « arc » (> 1,8× la ligne droite) : suspect', () {
      const start = LatLng(50.4700, 4.5200);
      const end = LatLng(50.4870, 4.5200); // ~1,89 km au nord
      const points = [
        start,
        LatLng(50.4785, 4.5450), // ~2 km à l'est
        end,
      ];
      expect(
        RoutingEngine.hasSuspiciousDetour(
            start: start, end: end, points: points),
        isTrue,
      );
    });

    test('moins de 2 points : non suspect', () {
      const start = LatLng(50.4700, 4.5200);
      const end = LatLng(50.4870, 4.5200);
      expect(
        RoutingEngine.hasSuspiciousDetour(
            start: start, end: end, points: const [LatLng(50.47, 4.52)]),
        isFalse,
      );
    });
  });
}
