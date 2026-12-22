// test/navigation_zoom_test.dart
//
// Zoom automatique de navigation :
//   * 5 prochaines minutes de trajet visibles (le zoom suit la vitesse) ;
//   * approche d'une manœuvre en voiture (≤ 2000 m) : l'étape reste visible
//     et le zoom se resserre jusqu'au zoom maximal.

import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_streetphare/features/map/presentation/navigation_zoom.dart';
import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

const double _lat0 = 50.4700;
const double _lng0 = 4.5400;
const double _mPerDegLat = 111132.0;
final double _mPerDegLng = 111320.0 * math.cos(_lat0 * math.pi / 180.0);

/// Point situé à [eastMeters] à l'est et [northMeters] au nord de l'origine.
LatLng _offset(double eastMeters, double northMeters) => LatLng(
      _lat0 + northMeters / _mPerDegLat,
      _lng0 + eastMeters / _mPerDegLng,
    );

/// Tracé droit vers l'est, de 0 à [lengthMeters] (pas de [stepMeters]).
List<LatLng> _straightEast({
  double lengthMeters = 5000,
  double stepMeters = 100,
}) {
  final pts = <LatLng>[];
  for (var d = 0.0; d <= lengthMeters + 0.001; d += stepMeters) {
    pts.add(_offset(d, 0));
  }
  return pts;
}

/// Tracé en « L » : [eastMeters] vers l'est puis [northMeters] vers le nord.
List<LatLng> _elbow({
  double eastMeters = 1000,
  double northMeters = 1000,
  double stepMeters = 100,
}) {
  final pts = <LatLng>[];
  for (var d = 0.0; d < eastMeters - 0.001; d += stepMeters) {
    pts.add(_offset(d, 0));
  }
  pts.add(_offset(eastMeters, 0)); // sommet du virage
  for (var d = stepMeters; d <= northMeters + 0.001; d += stepMeters) {
    pts.add(_offset(eastMeters, d));
  }
  return pts;
}

const Size _viewport = Size(400, 800);

void main() {
  group('routeCumulativeDistances', () {
    test('distances cumulées d\'un tracé droit', () {
      final cum = routeCumulativeDistances(_straightEast(lengthMeters: 1000));
      expect(cum.first, 0.0);
      expect(cum.last, closeTo(1000, 1.0));
    });

    test('tracé vide ou à 1 point → zéros', () {
      expect(routeCumulativeDistances(const []), isEmpty);
      expect(routeCumulativeDistances([_offset(0, 0)]), [0.0]);
    });
  });

  group('projectOnRoute', () {
    test('point sur le tracé → distance cumulée exacte, écart nul', () {
      final route = _straightEast(lengthMeters: 2000);
      final proj = projectOnRoute(position: _offset(500, 0), route: route)!;
      expect(proj.alongMeters, closeTo(500, 1.0));
      expect(proj.distanceMeters, closeTo(0, 0.5));
    });

    test('point à ~40 m au nord du tracé → écart ~40 m', () {
      final route = _straightEast(lengthMeters: 2000);
      final proj = projectOnRoute(position: _offset(500, 40), route: route)!;
      expect(proj.alongMeters, closeTo(500, 2.0));
      expect(proj.distanceMeters, closeTo(40, 1.0));
    });

    test('tracé trop court → null', () {
      expect(projectOnRoute(position: _offset(0, 0), route: const []), isNull);
    });
  });

  group('extrapolateAlongRoute (extrapolation le long du tracé)', () {
    test('avance de vitesse × temps écoulé depuis le fix', () {
      final route = _straightEast(lengthMeters: 2000);
      final cum = routeCumulativeDistances(route);
      final p = extrapolateAlongRoute(
        route: route,
        cumulative: cum,
        alongAtFixMeters: 500,
        speedMps: 20,
        elapsedSeconds: 1.0,
      )!;
      expect((p.longitude - _lng0) * _mPerDegLng, closeTo(520, 1.5));
      expect((p.latitude - _lat0) * _mPerDegLat, closeTo(0, 0.5));
    });

    test('suit le virage du tracé (ne coupe pas dans le décor)', () {
      final route = _elbow(eastMeters: 1000, northMeters: 1000);
      final cum = routeCumulativeDistances(route);
      // 990 m sur la branche est, 25 m/s pendant 1 s → 1015 m : après le
      // virage (sommet à 1000 m), donc 15 m au NORD.
      final p = extrapolateAlongRoute(
        route: route,
        cumulative: cum,
        alongAtFixMeters: 990,
        speedMps: 25,
        elapsedSeconds: 1.0,
      )!;
      expect((p.longitude - _lng0) * _mPerDegLng, closeTo(1000, 1.5));
      expect((p.latitude - _lat0) * _mPerDegLat, closeTo(15, 1.5));
    });

    test('plafonnée à maxSeconds (GPS perdu → ne décolle pas)', () {
      final route = _straightEast(lengthMeters: 2000);
      final cum = routeCumulativeDistances(route);
      final p = extrapolateAlongRoute(
        route: route,
        cumulative: cum,
        alongAtFixMeters: 500,
        speedMps: 20,
        elapsedSeconds: 10.0, // 10 s sans fix → plafonné à 1,5 s
      )!;
      expect((p.longitude - _lng0) * _mPerDegLng, closeTo(530, 1.5));
    });

    test('bornée à la fin du tracé', () {
      final route = _straightEast(lengthMeters: 2000);
      final cum = routeCumulativeDistances(route);
      final p = extrapolateAlongRoute(
        route: route,
        cumulative: cum,
        alongAtFixMeters: 1990,
        speedMps: 30,
        elapsedSeconds: 1.5,
      )!;
      expect((p.longitude - _lng0) * _mPerDegLng, closeTo(2000, 1.0));
      expect(p, route.last);
    });

    test('temps nul, négatif ou vitesse nulle → position du fix', () {
      final route = _straightEast(lengthMeters: 2000);
      final cum = routeCumulativeDistances(route);
      for (final elapsed in <double>[0.0, -1.0, double.nan]) {
        final p = extrapolateAlongRoute(
          route: route,
          cumulative: cum,
          alongAtFixMeters: 500,
          speedMps: 20,
          elapsedSeconds: elapsed,
        )!;
        expect((p.longitude - _lng0) * _mPerDegLng, closeTo(500, 1.5));
      }
      final stopped = extrapolateAlongRoute(
        route: route,
        cumulative: cum,
        alongAtFixMeters: 500,
        speedMps: 0,
        elapsedSeconds: 1.0,
      )!;
      expect((stopped.longitude - _lng0) * _mPerDegLng, closeTo(500, 1.5));
    });

    test('tracé ou distances cumulées inexploitables → null', () {
      expect(
        extrapolateAlongRoute(
          route: const [],
          cumulative: const [],
          alongAtFixMeters: 0,
          speedMps: 10,
          elapsedSeconds: 1,
        ),
        isNull,
      );
      expect(
        extrapolateAlongRoute(
          route: _straightEast(lengthMeters: 500),
          cumulative: const [0.0],
          alongAtFixMeters: 0,
          speedMps: 10,
          elapsedSeconds: 1,
        ),
        isNull,
      );
    });

    test('pointAlongRoute interpole au bon endroit', () {
      final route = _straightEast(lengthMeters: 1000);
      final cum = routeCumulativeDistances(route);
      final p = pointAlongRoute(route, cum, 450);
      expect((p.longitude - _lng0) * _mPerDegLng, closeTo(450, 1.5));
    });
  });

  group('detectRouteManeuvers', () {
    test('tracé droit → aucune manœuvre', () {
      expect(detectRouteManeuvers(_straightEast()), isEmpty);
    });

    test('virage à 90° → une manœuvre au sommet (~1000 m)', () {
      final m = detectRouteManeuvers(_elbow(eastMeters: 1000));
      expect(m, hasLength(1));
      expect(m.first.turnAngleDeg, closeTo(90, 5));
      expect(m.first.distanceAlongRouteMeters, closeTo(1000, 5));
      expect(m.first.position.latitude, closeTo(_lat0, 0.0002));
    });

    test('léger changement de direction (< 30°) → ignoré', () {
      // Dérive de ~10° : on avance vers l'est en montant très légèrement.
      final pts = <LatLng>[];
      for (var i = 0; i <= 20; i++) {
        pts.add(_offset(i * 100.0, i * 18.0)); // ~10°
      }
      expect(detectRouteManeuvers(pts), isEmpty);
    });
  });

  group('nextManeuverAhead', () {
    final maneuvers = [
      const RouteManeuver(
        position: LatLng(50.47, 4.54),
        turnAngleDeg: 90,
        distanceAlongRouteMeters: 1000,
      ),
      const RouteManeuver(
        position: LatLng(50.48, 4.54),
        turnAngleDeg: 45,
        distanceAlongRouteMeters: 2500,
      ),
    ];

    test('renvoie la première manœuvre devant l\'utilisateur', () {
      expect(
        nextManeuverAhead(maneuvers: maneuvers, alongMeters: 500)
            ?.distanceAlongRouteMeters,
        1000,
      );
      expect(
        nextManeuverAhead(maneuvers: maneuvers, alongMeters: 1500)
            ?.distanceAlongRouteMeters,
        2500,
      );
    });

    test('plus rien devant → null', () {
      expect(
        nextManeuverAhead(maneuvers: maneuvers, alongMeters: 3000),
        isNull,
      );
    });
  });

  group('lookAheadDistanceMeters (5 minutes de trajet)', () {
    test('à l\'arrêt → distance minimale', () {
      expect(
          lookAheadDistanceMeters(speedMps: 0), kNavigationMinLookAheadMeters);
    });

    test('vitesse piétonne (1,4 m/s) → ~420 m', () {
      expect(lookAheadDistanceMeters(speedMps: 1.4), closeTo(420, 1));
    });

    test('en voiture (50 km/h ≈ 13,9 m/s) → ~4,2 km', () {
      expect(lookAheadDistanceMeters(speedMps: 13.9), closeTo(4170, 5));
    });

    test('vitesse aberrante → plafonnée', () {
      expect(
        lookAheadDistanceMeters(speedMps: 500),
        kNavigationMaxLookAheadMeters,
      );
    });
  });

  group('zoomToFitCenteredRadius', () {
    test('plus la distance est grande, plus le zoom est petit', () {
      final zNear = zoomToFitCenteredRadius(
        maxDistanceMeters: 200,
        viewportSize: _viewport,
        centerLatitude: _lat0,
      );
      final zFar = zoomToFitCenteredRadius(
        maxDistanceMeters: 2000,
        viewportSize: _viewport,
        centerLatitude: _lat0,
      );
      expect(zNear, greaterThan(zFar));
    });

    test('borné au zoom maximal / minimal', () {
      expect(
        zoomToFitCenteredRadius(
          maxDistanceMeters: 0.5,
          viewportSize: _viewport,
          centerLatitude: _lat0,
        ),
        kNavigationMaxZoom,
      );
      expect(
        zoomToFitCenteredRadius(
          maxDistanceMeters: 5000000,
          viewportSize: _viewport,
          centerLatitude: _lat0,
        ),
        kNavigationMinZoom,
      );
    });
  });

  group('maxDistanceAheadOnRoute', () {
    test('tracé droit : ≈ distance de lookahead', () {
      final route = _straightEast(lengthMeters: 5000);
      final d = maxDistanceAheadOnRoute(
        route: route,
        position: _offset(0, 0),
        alongMeters: 0,
        lookAheadMeters: 1000,
      );
      expect(d, closeTo(1000, 30));
    });
  });

  group('navigationZoomTarget', () {
    test('tracé trop court ou écran nul → null', () {
      expect(
        navigationZoomTarget(
          userPosition: _offset(0, 0),
          route: const [],
          speedMps: 5,
          vehicleMode: false,
          viewportSize: _viewport,
        ),
        isNull,
      );
      expect(
        navigationZoomTarget(
          userPosition: _offset(0, 0),
          route: _straightEast(),
          speedMps: 5,
          vehicleMode: false,
          viewportSize: const Size(0, 0),
        ),
        isNull,
      );
    });

    test('à pied : 5 minutes visibles, plus vite → dézoome', () {
      final route = _straightEast(lengthMeters: 5000);
      final slow = navigationZoomTarget(
        userPosition: _offset(0, 0),
        route: route,
        speedMps: 1.4,
        vehicleMode: false,
        viewportSize: _viewport,
      )!;
      final faster = navigationZoomTarget(
        userPosition: _offset(0, 0),
        route: route,
        speedMps: 5.0,
        vehicleMode: false,
        viewportSize: _viewport,
      )!;
      expect(slow.reason, NavigationZoomReason.lookAhead);
      expect(faster.reason, NavigationZoomReason.lookAhead);
      expect(faster.zoom, lessThan(slow.zoom));
    });

    test('en voiture, manœuvre à ~1800 m → zoom d\'approche', () {
      final route = _elbow(eastMeters: 1800, northMeters: 2000);
      final target = navigationZoomTarget(
        userPosition: _offset(0, 0),
        route: route,
        speedMps: 25, // 90 km/h
        vehicleMode: true,
        viewportSize: _viewport,
      )!;
      expect(target.reason, NavigationZoomReason.maneuverApproach);
      expect(target.distanceToManeuverMeters, closeTo(1800, 10));
    });

    test('en voiture, manœuvre très proche (≤ 60 m) → zoom maximal', () {
      final route = _elbow(eastMeters: 1800, northMeters: 2000);
      final target = navigationZoomTarget(
        userPosition: _offset(1770, 0), // 30 m avant le virage
        route: route,
        speedMps: 10,
        vehicleMode: true,
        viewportSize: _viewport,
      )!;
      expect(target.reason, NavigationZoomReason.maneuverApproach);
      expect(target.zoom, kNavigationMaxZoom);
    });

    test('en voiture, le zoom se resserre à mesure que l\'on approche', () {
      final route = _elbow(eastMeters: 1800, northMeters: 2000);
      final far = navigationZoomTarget(
        userPosition: _offset(0, 0), // 1800 m avant
        route: route,
        speedMps: 25,
        vehicleMode: true,
        viewportSize: _viewport,
      )!;
      final near = navigationZoomTarget(
        userPosition: _offset(1400, 0), // 400 m avant
        route: route,
        speedMps: 25,
        vehicleMode: true,
        viewportSize: _viewport,
      )!;
      expect(near.zoom, greaterThan(far.zoom));
    });

    test('en voiture, manœuvre au-delà de 2000 m → 5 minutes visibles', () {
      final route = _elbow(eastMeters: 3000, northMeters: 2000);
      final target = navigationZoomTarget(
        userPosition: _offset(0, 0),
        route: route,
        speedMps: 25,
        vehicleMode: true,
        viewportSize: _viewport,
      )!;
      expect(target.reason, NavigationZoomReason.lookAhead);
    });

    test('à pied, une manœuvre proche ne déclenche pas le zoom d\'approche',
        () {
      final route = _elbow(eastMeters: 500, northMeters: 1000);
      final target = navigationZoomTarget(
        userPosition: _offset(0, 0),
        route: route,
        speedMps: 1.4,
        vehicleMode: false,
        viewportSize: _viewport,
      )!;
      expect(target.reason, NavigationZoomReason.lookAhead);
    });
  });

  group('métadonnées highway / exit (steps & segments)', () {
    final straight = _straightEast(lengthMeters: 3000);

    test('étapes OSRM : sortie d\'autoroute (off ramp) reprise telle quelle',
        () {
      final maneuvers = navigationManeuvers(
        route: straight,
        steps: const [
          RouteStep(distanceAlongRouteMeters: 0, kind: RouteStepKind.none),
          RouteStep(
            distanceAlongRouteMeters: 1500,
            kind: RouteStepKind.offRamp,
            roadClass: RouteRoadClass.motorwayLink,
            roadRef: 'E42',
            exitNumber: 15,
          ),
        ],
      );
      expect(maneuvers, hasLength(1));
      final m = maneuvers.first;
      expect(m.kind, RouteStepKind.offRamp);
      expect(m.isHighwayExit, isTrue);
      expect(m.roadRef, 'E42');
      expect(m.exitNumber, 15);
      expect(m.distanceAlongRouteMeters, closeTo(1500, 5));
    });

    test('segments : sortie d\'autoroute détectée sans virage géométrique', () {
      // Tracé droit : aucune manœuvre géométrique. Les segments disent
      // autoroute → bretelle au point d'index 15 (1500 m).
      final n = straight.length - 1;
      final segments = <RouteSegmentInfo>[
        for (var i = 0; i < n; i++)
          RouteSegmentInfo(
            roadClass:
                i < 15 ? RouteRoadClass.motorway : RouteRoadClass.motorwayLink,
          ),
      ];
      final maneuvers = navigationManeuvers(
        route: straight,
        segments: segments,
      );
      expect(maneuvers, hasLength(1));
      expect(maneuvers.first.kind, RouteStepKind.offRamp);
      expect(maneuvers.first.isHighwayExit, isTrue);
      expect(maneuvers.first.distanceAlongRouteMeters, closeTo(1500, 5));
    });

    test('segments : sortie d\'autoroute utilisée par le zoom voiture', () {
      final n = straight.length - 1;
      final segments = <RouteSegmentInfo>[
        for (var i = 0; i < n; i++)
          RouteSegmentInfo(
            roadClass:
                i < 15 ? RouteRoadClass.motorway : RouteRoadClass.motorwayLink,
          ),
      ];
      final target = navigationZoomTarget(
        userPosition: _offset(0, 0),
        route: straight,
        speedMps: 25,
        vehicleMode: true,
        viewportSize: _viewport,
        segments: segments,
      )!;
      expect(target.reason, NavigationZoomReason.maneuverApproach);
      expect(target.distanceToManeuverMeters, closeTo(1500, 10));
    });

    test('segments sans voie rapide → pas de fausse sortie', () {
      final n = straight.length - 1;
      final segments = <RouteSegmentInfo>[
        for (var i = 0; i < n; i++)
          const RouteSegmentInfo(roadClass: RouteRoadClass.residential),
      ];
      expect(
        navigationManeuvers(route: straight, segments: segments),
        isEmpty,
      );
    });
  });
}
