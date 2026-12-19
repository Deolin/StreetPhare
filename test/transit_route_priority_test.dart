// test/transit_route_priority_test.dart
//
// Vérifie que le planificateur « Safe Route » privilégie les itinéraires qui
// empruntent réellement les transports en commun : pour le profil transit,
// l'ordre TC-d'abord fourni par OTP est conservé (la marche seule reste en
// alternative, même si elle est plus courte et moins risquée) et les doublons
// de tracé sont éliminés. Les autres profils gardent leur tri par risque puis
// distance.

import 'package:flutter_streetphare/features/routing/core/models/routing_profile.dart';
import 'package:flutter_streetphare/features/routing/core/safe_route_planner.dart';
import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

RouteResult _route({
  required String id,
  required List<LatLng> points,
  required double distance,
  double risk = 0,
  List<RouteTransitLeg> legs = const [],
}) =>
    RouteResult(
      id: id,
      points: points,
      totalDistanceMeters: distance,
      totalRiskScore: risk,
      pois: const [],
      transitLegs: legs,
    );

void main() {
  group('SafeRoutePlanner — priorité aux transports en commun', () {
    final transit = _route(
      id: 'otp_primary',
      points: const [
        LatLng(50.47, 4.54),
        LatLng(50.43, 4.51),
        LatLng(50.41, 4.44),
      ],
      distance: 4500,
      legs: const [
        RouteTransitLeg(mode: 'BUS', isWalk: false, lineName: '710')
      ],
    );
    final walk = _route(
      id: 'otp_alt1',
      points: const [
        LatLng(50.47, 4.54),
        LatLng(50.45, 4.50),
        LatLng(50.41, 4.44),
      ],
      distance: 3000,
      legs: const [RouteTransitLeg(mode: 'WALK', isWalk: true)],
    );

    test('profil transit : la marche (plus courte) ne passe pas devant le TC',
        () {
      final out = SafeRoutePlanner.prioritizeRoutes(
        [transit, walk],
        RoutingProfile.transit,
      );
      expect(out.map((r) => r.id).toList(), ['otp_primary', 'otp_alt1']);
      expect(out.first.hasTransit, isTrue);
      expect(out.last.hasTransit, isFalse);
    });

    test('profil transit : doublons de tracé éliminés (premier conservé)', () {
      final duplicate = _route(
        id: 'otp_alt2',
        points: transit.points,
        distance: 4600,
        legs: transit.transitLegs,
      );
      final out = SafeRoutePlanner.prioritizeRoutes(
        [transit, walk, duplicate],
        RoutingProfile.transit,
      );
      expect(out.map((r) => r.id).toList(), ['otp_primary', 'otp_alt1']);
    });

    test('profil piéton : tri par distance inchangé (marche devant)', () {
      final out = SafeRoutePlanner.prioritizeRoutes(
        [transit, walk],
        RoutingProfile.pedestrian,
      );
      expect(out.map((r) => r.id).toList(), ['otp_alt1', 'otp_primary']);
    });
  });
}
