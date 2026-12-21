// test/routing_metadata_test.dart
//
// Métadonnées « highway / exit » de l'itinéraire :
//   * classes de voie OSM (autoroute / bretelle / nationale…),
//   * étapes OSRM (`off ramp`, `fork`, n° de sortie, `ref`…),
//   * parsing des `segments` / `steps` renvoyés par les moteurs.

import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_streetphare/features/routing/infrastructure/osmand_routing_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('RouteRoadClass.fromOsm', () {
    test('classes principales', () {
      expect(RouteRoadClass.fromOsm('motorway'), RouteRoadClass.motorway);
      expect(
          RouteRoadClass.fromOsm('motorway_link'), RouteRoadClass.motorwayLink);
      expect(RouteRoadClass.fromOsm('trunk'), RouteRoadClass.trunk);
      expect(RouteRoadClass.fromOsm('trunk_link'), RouteRoadClass.trunkLink);
      expect(RouteRoadClass.fromOsm('residential'), RouteRoadClass.residential);
      expect(RouteRoadClass.fromOsm('footway'), RouteRoadClass.path);
    });

    test('valeur inconnue ou absente → other', () {
      expect(RouteRoadClass.fromOsm(null), RouteRoadClass.other);
      expect(RouteRoadClass.fromOsm(''), RouteRoadClass.other);
      expect(RouteRoadClass.fromOsm('quelque_chose'), RouteRoadClass.other);
    });

    test('prédicats voie rapide / bretelle', () {
      expect(RouteRoadClass.motorway.isHighwayLike, isTrue);
      expect(RouteRoadClass.motorwayLink.isHighwayLike, isTrue);
      expect(RouteRoadClass.trunk.isHighwayLike, isTrue);
      expect(RouteRoadClass.residential.isHighwayLike, isFalse);
      expect(RouteRoadClass.motorwayLink.isLink, isTrue);
      expect(RouteRoadClass.motorway.isLink, isFalse);
    });
  });

  group('RouteRoadClass.fromOsrmRef', () {
    test('bretelle (manœuvre ramp) → motorwayLink', () {
      expect(
        RouteRoadClass.fromOsrmRef('E42', maneuverType: 'off ramp'),
        RouteRoadClass.motorwayLink,
      );
      expect(
        RouteRoadClass.fromOsrmRef(null, maneuverType: 'on ramp'),
        RouteRoadClass.motorwayLink,
      );
    });

    test('références A/E/M → motorway ; N/R → trunk', () {
      expect(RouteRoadClass.fromOsrmRef('A15'), RouteRoadClass.motorway);
      expect(RouteRoadClass.fromOsrmRef('E42'), RouteRoadClass.motorway);
      expect(RouteRoadClass.fromOsrmRef('N29'), RouteRoadClass.trunk);
      expect(RouteRoadClass.fromOsrmRef('R0'), RouteRoadClass.trunk);
      expect(
        RouteRoadClass.fromOsrmRef('A7;E19', maneuverType: 'continue'),
        RouteRoadClass.motorway,
      );
    });

    test('rue sans référence → other', () {
      expect(RouteRoadClass.fromOsrmRef(null), RouteRoadClass.other);
      expect(
        RouteRoadClass.fromOsrmRef('Rue de la Gare'),
        RouteRoadClass.other,
      );
    });
  });

  group('RouteStepKind.fromOsrmType', () {
    test('manœuvres reconnues', () {
      expect(RouteStepKind.fromOsrmType('off ramp'), RouteStepKind.offRamp);
      expect(RouteStepKind.fromOsrmType('on ramp'), RouteStepKind.onRamp);
      expect(RouteStepKind.fromOsrmType('fork'), RouteStepKind.fork);
      expect(RouteStepKind.fromOsrmType('merge'), RouteStepKind.merge);
      expect(
          RouteStepKind.fromOsrmType('roundabout'), RouteStepKind.roundabout);
      expect(RouteStepKind.fromOsrmType('exit roundabout'),
          RouteStepKind.roundaboutExit);
      expect(RouteStepKind.fromOsrmType('turn'), RouteStepKind.turn);
      expect(RouteStepKind.fromOsrmType('continue'),
          RouteStepKind.continueStraight);
    });

    test('départ / arrivée / inconnu → none', () {
      expect(RouteStepKind.fromOsrmType('depart'), RouteStepKind.none);
      expect(RouteStepKind.fromOsrmType('arrive'), RouteStepKind.none);
      expect(RouteStepKind.fromOsrmType('new name'), RouteStepKind.none);
      expect(RouteStepKind.fromOsrmType(null), RouteStepKind.none);
    });
  });

  group('RouteStep', () {
    test('sortie d\'autoroute : off ramp ou bifurcation de voie rapide', () {
      const offRamp = RouteStep(
        distanceAlongRouteMeters: 1000,
        kind: RouteStepKind.offRamp,
        roadClass: RouteRoadClass.motorwayLink,
        exitNumber: 15,
      );
      expect(offRamp.isHighwayExit, isTrue);
      expect(offRamp.isRamp, isTrue);

      const forkHighway = RouteStep(
        distanceAlongRouteMeters: 1000,
        kind: RouteStepKind.fork,
        roadClass: RouteRoadClass.motorway,
      );
      expect(forkHighway.isHighwayExit, isTrue);

      const forkStreet = RouteStep(
        distanceAlongRouteMeters: 1000,
        kind: RouteStepKind.fork,
        roadClass: RouteRoadClass.residential,
      );
      expect(forkStreet.isHighwayExit, isFalse);

      const turn = RouteStep(
        distanceAlongRouteMeters: 1000,
        kind: RouteStepKind.turn,
        roadClass: RouteRoadClass.residential,
      );
      expect(turn.isHighwayExit, isFalse);
      expect(turn.isRamp, isFalse);
    });
  });

  group('RouteResult — métadonnées conservées', () {
    test('copyWith préserve segments et steps', () {
      const pts = [LatLng(50.47, 4.54), LatLng(50.471, 4.54)];
      const r = RouteResult(
        id: 'r',
        points: pts,
        totalDistanceMeters: 100,
        totalRiskScore: 0,
        pois: [],
        segments: [RouteSegmentInfo(roadClass: RouteRoadClass.motorway)],
        steps: [
          RouteStep(
            distanceAlongRouteMeters: 0,
            kind: RouteStepKind.fork,
          ),
        ],
      );
      final copy = r.copyWith(totalRiskScore: 2);
      expect(copy.segments, hasLength(1));
      expect(copy.segments.first.roadClass, RouteRoadClass.motorway);
      expect(copy.steps, hasLength(1));
      expect(copy.steps.first.kind, RouteStepKind.fork);
    });
  });

  group('OsmAndRoutingService.parseRouteSegments', () {
    test('liste de chaînes OSM highway', () {
      final segs = OsmAndRoutingService.parseRouteSegments(
        ['motorway', 'motorway_link', 'residential'],
      );
      expect(segs.map((s) => s.roadClass).toList(), [
        RouteRoadClass.motorway,
        RouteRoadClass.motorwayLink,
        RouteRoadClass.residential,
      ]);
    });

    test('objets {highway, ref} et valeurs invalides', () {
      final segs = OsmAndRoutingService.parseRouteSegments([
        {'highway': 'motorway', 'ref': 'E42'},
        {'highway': null},
        42,
      ]);
      expect(segs, hasLength(3));
      expect(segs[0].roadClass, RouteRoadClass.motorway);
      expect(segs[0].roadRef, 'E42');
      expect(segs[1].roadClass, RouteRoadClass.other);
      expect(segs[2].roadClass, RouteRoadClass.other);
    });

    test('absent → vide', () {
      expect(OsmAndRoutingService.parseRouteSegments(null), isEmpty);
      expect(OsmAndRoutingService.parseRouteSegments('x'), isEmpty);
    });
  });

  group('OsmAndRoutingService.parseRouteSteps', () {
    test('étapes complètes (sortie, bifurcation, giratoire)', () {
      final steps = OsmAndRoutingService.parseRouteSteps([
        {
          'distanceAlongRouteMeters': 0,
          'kind': 'none',
          'highway': 'motorway',
          'roadRef': 'E42',
        },
        {
          'distanceAlongRouteMeters': 1500,
          'kind': 'offRamp',
          'highway': 'motorway_link',
          'name': 'Sortie 15',
          'exitNumber': 15,
        },
        {
          'distanceAlongRouteMeters': 2100,
          'kind': 'roundaboutExit',
          'highway': 'primary',
          'exitNumber': 2,
        },
      ]);
      expect(steps, hasLength(3));
      expect(steps[0].kind, RouteStepKind.none);
      expect(steps[0].roadClass, RouteRoadClass.motorway);
      expect(steps[1].kind, RouteStepKind.offRamp);
      expect(steps[1].roadClass, RouteRoadClass.motorwayLink);
      expect(steps[1].name, 'Sortie 15');
      expect(steps[1].exitNumber, 15);
      expect(steps[1].isHighwayExit, isTrue);
      expect(steps[2].kind, RouteStepKind.roundaboutExit);
      expect(steps[2].exitNumber, 2);
    });

    test('absent ou invalide → vide', () {
      expect(OsmAndRoutingService.parseRouteSteps(null), isEmpty);
      expect(OsmAndRoutingService.parseRouteSteps([1, 'x']), isEmpty);
    });
  });
}
