// lib/features/map/presentation/map_geo_utils.dart
//
// Utilitaires **purs** (sans état ni `BuildContext`) de l'écran carte :
// cap GPS entre deux fixes, projection d'une position sur un tracé, et
// conversion mode de transport → profil de routage.
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — palier 2).
// Comportement inchangé (le seul accès à l'état, le cache des distances
// cumulées, est désormais injecté par l'appelant via [cumulative]).

import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../routing/core/models/routing_profile.dart';
import '../../routing/presentation/route_result_sheet.dart';
import 'heading_fusion.dart';

/// Cap GPS (boussole réelle calculée depuis les positions satellites),
/// en degrés [0, 360), 0 = Nord.
double computeBearingDeg(Position from, Position to) {
  final lat1 = from.latitude * math.pi / 180.0;
  final lat2 = to.latitude * math.pi / 180.0;
  final dLng = (to.longitude - from.longitude) * math.pi / 180.0;
  final y = math.sin(dLng) * math.cos(lat2);
  final x = math.cos(lat1) * math.sin(lat2) -
      math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
  return normalizeDeg360(math.atan2(y, x) * 180.0 / math.pi);
}

/// Projette [user] sur la polyline [route] et renvoie :
///   - [passed] : sous-polyline déjà parcourue (départ → point projeté) ;
///   - [distanceMeters] : distance de l'utilisateur au tracé ;
///   - [alongMeters] : distance cumulée (m) du point projeté depuis le début
///     du tracé (ancre de l'extrapolation le long de l'itinéraire).
///
/// [cumulative] : distances cumulées de [route] (voir
/// `routeCumulativeDistances`), mises en cache par l'appelant.
/// [route] doit contenir au moins 2 points.
({List<LatLng> passed, double distanceMeters, double alongMeters})
    splitRouteAtUser({
  required LatLng user,
  required List<LatLng> route,
  required List<double> cumulative,
}) {
  // Projection équirectangulaire locale (plan XY en mètres autour du point).
  final refLat = user.latitude;
  const mPerDegLat = 111132.0;
  final mPerDegLng = 111320.0 * math.cos(refLat * math.pi / 180.0);
  final px = user.longitude * mPerDegLng;
  final py = user.latitude * mPerDegLat;

  int bestSeg = 0;
  double bestT = 0.0;
  double bestDist = double.infinity;

  for (var i = 0; i < route.length - 1; i++) {
    final a = route[i];
    final b = route[i + 1];
    final ax = a.longitude * mPerDegLng;
    final ay = a.latitude * mPerDegLat;
    final bx = b.longitude * mPerDegLng;
    final by = b.latitude * mPerDegLat;

    final dx = bx - ax;
    final dy = by - ay;
    double t;
    if (dx == 0.0 && dy == 0.0) {
      t = 0.0;
    } else {
      t = (((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy))
          .clamp(0.0, 1.0);
    }
    final cx = ax + t * dx;
    final cy = ay + t * dy;
    final d = math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
    if (d < bestDist) {
      bestDist = d;
      bestSeg = i;
      bestT = t;
    }
  }

  // Point projeté (position utilisateur ramenée sur le tracé).
  final a = route[bestSeg];
  final b = route[bestSeg + 1];
  final proj = LatLng(
    a.latitude + (b.latitude - a.latitude) * bestT,
    a.longitude + (b.longitude - a.longitude) * bestT,
  );

  // Sous-polyline « déjà parcourue » : départ → … → point projeté.
  final passed = <LatLng>[route.first];
  for (var i = 1; i <= bestSeg; i++) {
    passed.add(route[i]);
  }
  passed.add(proj);

  return (
    passed: passed,
    distanceMeters: bestDist,
    alongMeters: cumulative[bestSeg] + const Distance().distance(a, proj),
  );
}

/// Mode de transport (chaîne « wire » : `pedestrian`, `car`, `transit`) →
/// profil de routage correspondant.
///
/// Le mode `transit` reste un profil piéton pour OSRM : le trajet en commun
/// est calculé par OpenTripPlanner ; si OTP est indisponible, le
/// RoutingEngine retombe sur un tracé piéton de rabattement, jamais sur un
/// profil voiture.
RoutingProfile transportModeToRoutingProfile(String mode) =>
    TransportMode.fromWire(mode).toRoutingProfile();
