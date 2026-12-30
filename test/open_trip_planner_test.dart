// test/open_trip_planner_test.dart
//
// Tests du connecteur OpenTripPlanner migré vers l'API GTFS GraphQL
// (`/otp/gtfs/v1`) : parsing des itinéraires multi-paliers (marche + TC),
// détails des tronçons (ligne, direction, agence, arrêts, horaires).

import 'dart:convert';

import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_streetphare/features/routing/infrastructure/open_trip_planner_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

const int _t0 = 1766140800000; // 2025-12-19T08:00:00Z
const int _tWalkEnd = _t0 + 300000; // +5 min
const int _tEnd = _t0 + 1200000; // +20 min

Map<String, dynamic> _walkBusPlan() => {
      'data': {
        'plan': {
          'itineraries': [
            {
              'startTime': _t0,
              'endTime': _tEnd,
              'duration': 1200,
              'legs': [
                {
                  'mode': 'WALK',
                  'transitLeg': false,
                  'startTime': _t0,
                  'endTime': _tWalkEnd,
                  'duration': 300,
                  'distance': 350.0,
                  'from': {
                    'name': 'Rue de la Station',
                    'lat': 50.4716,
                    'lon': 4.5460,
                  },
                  'to': {
                    'name': 'Fleurus Centre',
                    'lat': 50.4710,
                    'lon': 4.5465,
                  },
                  'legGeometry': {
                    'coordinates': [
                      [4.5460, 50.4716],
                      [4.5465, 50.4710],
                    ],
                  },
                  'intermediateStops': <dynamic>[],
                },
                {
                  'mode': 'BUS',
                  'transitLeg': true,
                  'startTime': _tWalkEnd,
                  'endTime': _tEnd,
                  'duration': 900,
                  'distance': 4200.0,
                  'from': {
                    'name': 'Fleurus Centre',
                    'lat': 50.4710,
                    'lon': 4.5465,
                  },
                  'to': {
                    'name': 'Gilly Gare',
                    'lat': 50.4300,
                    'lon': 4.5100,
                  },
                  'legGeometry': {
                    'coordinates': [
                      [4.5465, 50.4710],
                      [4.5100, 50.4300],
                    ],
                  },
                  'route': {
                    'shortName': '17',
                    'longName': 'Fleurus - Gilly',
                    'color': 'FF6600',
                    'textColor': 'FFFFFF',
                  },
                  'trip': {'tripHeadsign': 'Gilly'},
                  'agency': {'name': 'TEC'},
                  'intermediateStops': [
                    {'name': 'A'},
                    {'name': 'B'},
                    {'name': 'C'},
                    {'name': 'D'},
                  ],
                },
              ],
            }
          ],
        },
      },
    };

void main() {
  group('OTP GTFS GraphQL — parsing', () {
    test('itinéraire marche + bus : géométrie, durée et tronçons', () {
      final routes = OpenTripPlannerService.parseGraphQlPlan(
        jsonEncode(_walkBusPlan()),
      );
      expect(routes, hasLength(1));

      final r = routes.first;
      expect(r.id, 'otp_primary');
      // 2 points (marche) + 2 points (bus) − 1 point de correspondance
      // dédupliqué (même arrêt) = 3 points.
      expect(r.points.length, 3);
      expect(r.points.first, const LatLng(50.4716, 4.5460));
      expect(r.points.last, const LatLng(50.4300, 4.5100));
      expect(r.totalDistanceMeters, 4550.0);
      expect(r.duration, const Duration(seconds: 1200));
      expect(r.hasTransit, isTrue);
      expect(r.label, contains('17'));
      expect(r.transitLegs, hasLength(2));

      final walk = r.transitLegs[0];
      expect(walk.mode, 'WALK');
      expect(walk.isWalk, isTrue);
      expect(walk.stopCount, 0);
      expect(walk.fromName, 'Rue de la Station');
      expect(walk.duration, const Duration(seconds: 300));

      final bus = r.transitLegs[1];
      expect(bus.mode, 'BUS');
      expect(bus.isWalk, isFalse);
      expect(bus.lineName, '17');
      expect(bus.headsign, 'Gilly');
      expect(bus.agencyName, 'TEC');
      expect(bus.fromName, 'Fleurus Centre');
      expect(bus.toName, 'Gilly Gare');
      expect(bus.stopCount, 5); // 4 arrêts intermédiaires + 1
      expect(bus.colorHex, 'FF6600');
      expect(bus.departure, isNotNull);
      expect(bus.arrival, isNotNull);
    });

    test('itinéraire piéton seul : pas de TC, libellé piéton', () {
      final json = {
        'data': {
          'plan': {
            'itineraries': [
              {
                'startTime': _t0,
                'endTime': _tWalkEnd,
                'duration': 300,
                'legs': [
                  {
                    'mode': 'WALK',
                    'transitLeg': false,
                    'startTime': _t0,
                    'endTime': _tWalkEnd,
                    'duration': 300,
                    'distance': 350.0,
                    'from': {'name': 'A', 'lat': 50.4716, 'lon': 4.5460},
                    'to': {'name': 'B', 'lat': 50.4710, 'lon': 4.5465},
                    'legGeometry': {
                      'coordinates': [
                        [4.5460, 50.4716],
                        [4.5465, 50.4710],
                      ],
                    },
                    'intermediateStops': <dynamic>[],
                  },
                ],
              }
            ],
          },
        },
      };
      final routes = OpenTripPlannerService.parseGraphQlPlan(jsonEncode(json));
      expect(routes, hasLength(1));
      expect(routes.first.hasTransit, isFalse);
      expect(routes.first.label, contains('piéton'));
    });

    test('erreur GraphQL sans données → liste vide', () {
      final routes = OpenTripPlannerService.parseGraphQlPlan(
        jsonEncode({
          'errors': [
            {'message': 'Unknown field legGeometry'}
          ],
        }),
      );
      expect(routes, isEmpty);
    });

    test('JSON invalide → liste vide (aucune exception)', () {
      expect(OpenTripPlannerService.parseGraphQlPlan('pas du json'), isEmpty);
      expect(OpenTripPlannerService.parseGraphQlPlan('[]'), isEmpty);
    });

    test('la requête GraphQL cible bien plan + legGeometry', () {
      expect(OpenTripPlannerService.kPlanQuery, contains('plan('));
      expect(OpenTripPlannerService.kPlanQuery, contains('legGeometry'));
      expect(OpenTripPlannerService.kPlanQuery, contains('intermediateStops'));
      expect(OpenTripPlannerService.kPlanQuery, contains('tripHeadsign'));
    });
  });

  group('OTP — priorité aux transports en commun', () {
    Map<String, dynamic> walkOnlyItinerary() => {
          'startTime': _t0,
          'endTime': _tWalkEnd,
          'duration': 300,
          'legs': [
            {
              'mode': 'WALK',
              'transitLeg': false,
              'startTime': _t0,
              'endTime': _tWalkEnd,
              'duration': 300,
              'distance': 350.0,
              'from': {'name': 'A', 'lat': 50.4716, 'lon': 4.5460},
              'to': {'name': 'B', 'lat': 50.4710, 'lon': 4.5465},
              'legGeometry': {
                'coordinates': [
                  [4.5460, 50.4716],
                  [4.5465, 50.4710],
                ],
              },
              'intermediateStops': <dynamic>[],
            },
          ],
        };

    Map<String, dynamic> walkBusItinerary() {
      final data = _walkBusPlan()['data'] as Map<String, dynamic>;
      final plan = data['plan'] as Map<String, dynamic>;
      return (plan['itineraries'] as List).first as Map<String, dynamic>;
    }

    test('marche seule d\'abord dans la réponse OTP → le TC passe en tête', () {
      final json = {
        'data': {
          'plan': {
            'itineraries': [walkOnlyItinerary(), walkBusItinerary()],
          },
        },
      };
      final routes = OpenTripPlannerService.parseGraphQlPlan(jsonEncode(json));
      expect(routes, hasLength(2));

      final primary = routes[0];
      expect(primary.hasTransit, isTrue);
      expect(primary.id, 'otp_primary');
      expect(primary.label, startsWith('🚏 Transports'));
      expect(primary.label, contains('17'));

      final alternative = routes[1];
      expect(alternative.hasTransit, isFalse);
      expect(alternative.id, 'otp_alt1');
      expect(alternative.label, contains('piéton'));
    });

    test('rankTransitFirst : TC conservé en premier, marche en alternative',
        () {
      const walkLeg = RouteTransitLeg(mode: 'WALK', isWalk: true);
      const busLeg =
          RouteTransitLeg(mode: 'BUS', isWalk: false, lineName: '17');
      const walk = RouteResult(
        id: 'w',
        points: [LatLng(50.47, 4.54), LatLng(50.45, 4.50)],
        totalDistanceMeters: 500,
        totalRiskScore: 0,
        pois: [],
        transitLegs: [walkLeg],
      );
      const transit = RouteResult(
        id: 't',
        points: [LatLng(50.47, 4.54), LatLng(50.41, 4.44)],
        totalDistanceMeters: 4500,
        totalRiskScore: 0,
        pois: [],
        transitLegs: [walkLeg, busLeg],
      );

      final ranked = OpenTripPlannerService.rankTransitFirst([walk, transit]);
      expect(ranked, hasLength(2));
      expect(ranked.first.hasTransit, isTrue);
      expect(ranked.first.id, 'otp_primary');
      expect(ranked.first.label, '🚏 Transports : 🚌 17');
      expect(ranked.last.hasTransit, isFalse);
      expect(ranked.last.id, 'otp_alt1');
      expect(ranked.last.label, '🚶 Alternative piétonne 1');
    });

    test('deux trajets TC : libellé « Alternative TC » avec résumé des lignes',
        () {
      const busLeg =
          RouteTransitLeg(mode: 'BUS', isWalk: false, lineName: '710');
      const railLeg =
          RouteTransitLeg(mode: 'RAIL', isWalk: false, lineName: 'S61');
      RouteResult r(String id, List<LatLng> pts, List<RouteTransitLeg> legs) =>
          RouteResult(
            id: id,
            points: pts,
            totalDistanceMeters: 1000,
            totalRiskScore: 0,
            pois: const [],
            transitLegs: legs,
          );

      final ranked = OpenTripPlannerService.rankTransitFirst([
        r('a', const [LatLng(50.47, 4.54), LatLng(50.41, 4.44)],
            const [busLeg]),
        r('b', const [LatLng(50.47, 4.54), LatLng(50.42, 4.45)],
            const [busLeg, railLeg]),
      ]);
      expect(ranked.first.label, '🚏 Transports : 🚌 710');
      expect(ranked.last.label, '🛤 Alternative TC 1 : 🚌 710 → 🚆 S61');
    });
  });

  group('OTP — arrêts TC avec positions (détection descente)', () {
    test('la requête GraphQL demande lat/lon des arrêts intermédiaires', () {
      expect(OpenTripPlannerService.kPlanQuery,
          contains('intermediateStops { name lat lon }'));
    });

    test('stops, avant-dernier arrêt et arrêt de descente sont extraits', () {
      final json = {
        'data': {
          'plan': {
            'itineraries': [
              {
                'startTime': _t0,
                'endTime': _tEnd,
                'duration': 1200,
                'legs': [
                  {
                    'mode': 'BUS',
                    'transitLeg': true,
                    'startTime': _t0,
                    'endTime': _tEnd,
                    'duration': 1200,
                    'distance': 4200.0,
                    'from': {
                      'name': 'FLEURUS Camp Dandois',
                      'lat': 50.474401,
                      'lon': 4.54392,
                    },
                    'to': {
                      'name': 'CHARLEROI Palais',
                      'lat': 50.414917,
                      'lon': 4.444568,
                    },
                    'legGeometry': {
                      'coordinates': [
                        [4.54392, 50.474401],
                        [4.444568, 50.414917],
                      ],
                    },
                    'route': {
                      'shortName': '710',
                      'longName': 'Fleurus - Charleroi'
                    },
                    'trip': {'tripHeadsign': 'Charleroi'},
                    'agency': {'name': 'TEC'},
                    'intermediateStops': [
                      {
                        'name': 'FLEURUS Martinroux',
                        'lat': 50.466563,
                        'lon': 4.536983,
                      },
                      {
                        'name': 'CHARLEROI Rue du Fort',
                        'lat': 50.4158,
                        'lon': 4.4444,
                      },
                    ],
                  },
                ],
              }
            ],
          },
        },
      };
      final routes = OpenTripPlannerService.parseGraphQlPlan(jsonEncode(json));
      expect(routes, hasLength(1));
      final leg = routes.first.transitLegs.single;
      expect(leg.stops, hasLength(2));
      expect(leg.stops.first.name, 'FLEURUS Martinroux');
      expect(leg.penultimateStop?.name, 'CHARLEROI Rue du Fort');
      expect(leg.penultimateStop?.latitude, closeTo(50.4158, 1e-6));
      expect(leg.alightingStop?.name, 'CHARLEROI Palais');
      expect(leg.alightingStop?.latitude, closeTo(50.414917, 1e-6));
      expect(leg.fromLatitude, closeTo(50.474401, 1e-6));
      expect(leg.stopCount, 3); // 2 arrêts intermédiaires + 1
    });
  });
}
