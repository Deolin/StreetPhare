// test/routing_osrm_test.dart
//
// Tests du fallback OSRM (FOSSGIS) et du filtre de cohérence des réponses
// du serveur StreetPhare.
//
// Contexte des régressions couvertes :
//  1. `router.project-osrm.org` n'exécute qu'un seul profil (voiture) et
//     ignore `/route/v1/foot/…` → une demande piéton recevait une route
//     voiture. Il faut passer par les instances FOSSGIS `routed-foot`,
//     `routed-bike`, `routed-car` de routing.openstreetmap.de.
//  2. Hors de la zone couverte par le graphe serveur (Fleurus), l'ancien
//     serveur renvoyait HTTP 200 avec une ligne droite de 2 points
//     (`distanceMeters: 0`) ou un tracé « sautant » vers Fleurus, bloquant
//     la cascade de fallback.

import 'package:flutter_streetphare/features/routing/core/models/routing_profile.dart';
import 'package:flutter_streetphare/features/routing/infrastructure/osmand_routing_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  const start = LatLng(50.4716, 4.5460);
  const end = LatLng(50.4704, 4.5418);

  group('URL OSRM FOSSGIS (fallback réseau)', () {
    test('piéton → instance routed-foot', () {
      final uri = OsmAndRoutingService.buildOsrmUri(
        start: start,
        end: end,
        profile: RoutingProfile.pedestrian,
      );
      expect(uri.host, 'routing.openstreetmap.de');
      expect(uri.pathSegments.first, 'routed-foot');
      expect(uri.path, contains('/route/v1/driving/'));
      // Coordonnées OSRM : lon,lat;lon,lat
      expect(uri.path, contains('4.546000,50.471600;4.541800,50.470400'));
      expect(uri.queryParameters['overview'], 'full');
      expect(uri.queryParameters['geometries'], 'geojson');
      expect(uri.queryParameters['alternatives'], 'true');
    });

    test('voiture → instance routed-car', () {
      final uri = OsmAndRoutingService.buildOsrmUri(
        start: start,
        end: end,
        profile: RoutingProfile.vehicle,
      );
      expect(uri.pathSegments.first, 'routed-car');
    });

    test('urgence → instance routed-car', () {
      final uri = OsmAndRoutingService.buildOsrmUri(
        start: start,
        end: end,
        profile: RoutingProfile.emergency,
      );
      expect(uri.pathSegments.first, 'routed-car');
    });

    test('vélo → instance routed-bike', () {
      final uri = OsmAndRoutingService.buildOsrmUri(
        start: start,
        end: end,
        profile: RoutingProfile.bicycle,
      );
      expect(uri.pathSegments.first, 'routed-bike');
    });

    test('ne pointe jamais vers router.project-osrm.org (profil ignoré)', () {
      for (final profile in RoutingProfile.values) {
        final uri = OsmAndRoutingService.buildOsrmUri(
          start: start,
          end: end,
          profile: profile,
        );
        expect(uri.host, isNot('router.project-osrm.org'));
        expect(uri.host, 'routing.openstreetmap.de');
      }
    });
  });

  group('Cohérence géométrique des réponses serveur', () {
    test('accepte une polyligne cohérente avec la distance annoncée', () {
      final points = [
        const LatLng(50.4716, 4.5460),
        const LatLng(50.4720, 4.5460),
        const LatLng(50.4724, 4.5460),
      ]; // ~89 m
      expect(
        OsmAndRoutingService.isPlausibleRouteGeometry(points, 90),
        isTrue,
      );
    });

    test('rejette la ligne droite hors zone (distance 0 pour un trajet réel)',
        () {
      final points = [
        const LatLng(50.4108, 4.4446),
        const LatLng(50.4118, 4.4466),
      ]; // ~180 m
      expect(
        OsmAndRoutingService.isPlausibleRouteGeometry(points, 0),
        isFalse,
      );
    });

    test('accepte un micro-déplacement (< 50 m) même avec distance 0', () {
      final points = [
        const LatLng(50.4716, 4.5460),
        const LatLng(50.4717, 4.5461),
      ]; // ~14 m
      expect(
        OsmAndRoutingService.isPlausibleRouteGeometry(points, 0),
        isTrue,
      );
    });

    test('rejette un tracé qui « saute » vers la zone de couverture', () {
      // Départ Charleroi → nœud Fleurus → nœud Fleurus → arrivée Charleroi,
      // avec une distance annoncée (774 m) très inférieure à la polyligne.
      final points = [
        const LatLng(50.4108, 4.4446),
        const LatLng(50.4716, 4.5460),
        const LatLng(50.4704, 4.5418),
        const LatLng(50.4108, 4.4446),
      ];
      expect(
        OsmAndRoutingService.isPlausibleRouteGeometry(points, 774),
        isFalse,
      );
    });

    test('rejette une polyligne de moins de 2 points', () {
      expect(
        OsmAndRoutingService.isPlausibleRouteGeometry(
            const [LatLng(50.4716, 4.5460)], 100),
        isFalse,
      );
    });
  });
}
