// lib/features/map/presentation/navigation_zoom.dart
//
// Calculs purs (sans dépendance UI) d'ajustement automatique du zoom de
// navigation pendant le suivi d'un itinéraire :
//
//   1. « 5 PROCHAINES MINUTES DE TRAJET » : le zoom est choisi pour que
//      l'utilisateur voie la portion de trajet qu'il parcourra dans les
//      5 minutes à sa vitesse courante — plus il va vite, plus la carte
//      dézoome ;
//   2. APPROCHE D'UNE MANŒUVRE EN VOITURE : à moins de 2000 m de la
//      prochaine manœuvre (virage significatif / sortie / embranchement
//      détecté sur le tracé), le zoom s'ajuste pour que cette étape reste
//      visible, puis se resserre à mesure que l'utilisateur avance, jusqu'au
//      zoom maximal pour bien voir l'endroit où il doit sortir.
//
// Le modèle d'itinéraire ne portant qu'une polyline (pas de « steps » du
// moteur de routage), les manœuvres sont déduites de la GÉOMÉTRIE du tracé
// (changements de direction significatifs).

import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:latlong2/latlong.dart';

import '../../routing/domain/models/route_result.dart';
import 'navigation_smoothing.dart';

/// Durée de trajet visible devant l'utilisateur (5 minutes).
const double kNavigationLookAheadSeconds = 300.0;

/// Distance minimale (m) de trajet visible devant l'utilisateur, même à
/// l'arrêt (sinon le zoom tendrait vers l'infini à vitesse nulle).
const double kNavigationMinLookAheadMeters = 120.0;

/// Distance maximale (m) de trajet visible devant l'utilisateur (plafond
/// anti-dézoom extrême : vitesse aberrante / GPS bruité).
const double kNavigationMaxLookAheadMeters = 25000.0;

/// Distance (m) à partir de laquelle la prochaine manœuvre déclenche le zoom
/// d'approche en voiture.
const double kNavigationManeuverZoomDistanceMeters = 2000.0;

/// Distance (m) à la manœuvre en dessous de laquelle le zoom maximal est
/// atteint (pour bien voir l'endroit où sortir).
const double kNavigationManeuverFullZoomMeters = 60.0;

/// Bornes du zoom automatique de navigation (la carte elle-même autorise
/// 3..19 ; `maxZoom` correspond au zoom maximal de la carte).
const double kNavigationMinZoom = 10.0;
const double kNavigationMaxZoom = 19.0;

/// Angle (degrés) minimal de changement de direction pour considérer un
/// sommet du tracé comme une manœuvre (sortie / embranchement / virage).
const double kNavigationManeuverMinTurnDeg = 30.0;

/// Hystérésis (niveaux de zoom) avant de remplacer la cible de zoom de
/// navigation : évite un « pompage » du zoom (et des rechargements de tuiles)
/// lorsque la cible oscille légèrement d'un fix GPS à l'autre (bruit de
/// vitesse, de projection…).
const double kNavigationZoomTargetHysteresis = 0.15;

/// Longueur minimale (m) des « jambes » prises en compte lors de la détection
/// des manœuvres (ignore les micro-segments du tracé du moteur de routage).
const double kNavigationManeuverMinLegMeters = 25.0;

const double _earthCircumferenceMeters = 40075016.686;
const double _tileSizePx = 256.0;

/// Manœuvre détectée le long d'un itinéraire (virage significatif / sortie /
/// embranchement), dérivée des métadonnées du moteur de routage quand elles
/// existent (`steps`, `segments`), sinon de la géométrie de la polyline.
class RouteManeuver {
  const RouteManeuver({
    required this.position,
    required this.turnAngleDeg,
    required this.distanceAlongRouteMeters,
    this.kind = RouteStepKind.none,
    this.roadClass = RouteRoadClass.other,
    this.roadRef,
    this.name,
    this.exitNumber,
    this.isHighwayExit = false,
  });

  /// Position du sommet où la direction change.
  final LatLng position;

  /// Angle absolu (degrés) de changement de direction (0 = tout droit).
  final double turnAngleDeg;

  /// Distance cumulée (m) le long du tracé depuis le début de l'itinéraire.
  final double distanceAlongRouteMeters;

  /// Nature de la manœuvre (métadonnées moteur : `turn`, `off ramp`,
  /// `fork`… ; `none` si issue de la seule géométrie).
  final RouteStepKind kind;

  /// Classe de voie de l'étape / du segment qui suit la manœuvre.
  final RouteRoadClass roadClass;

  /// Référence de route (ex : « E42 »), si connue.
  final String? roadRef;

  /// Nom de la rue / route, si connu.
  final String? name;

  /// Numéro de sortie (ex : 15), si connu.
  final int? exitNumber;

  /// Vrai pour une sortie d'autoroute / voie rapide ou un embranchement
  /// entre voies rapides (métadonnées moteur ou transition de classe).
  final bool isHighwayExit;
}

/// Raison pour laquelle un zoom de navigation a été calculé.
enum NavigationZoomReason {
  /// Zoom « 5 prochaines minutes de trajet » (fonction de la vitesse).
  lookAhead,

  /// Zoom d'approche d'une manœuvre (en voiture).
  maneuverApproach,
}

/// Cible de zoom automatique de navigation.
class NavigationZoomTarget {
  const NavigationZoomTarget({
    required this.zoom,
    required this.reason,
    this.distanceToManeuverMeters,
  });

  /// Zoom (Web Mercator) à atteindre.
  final double zoom;

  /// Pourquoi ce zoom a été retenu.
  final NavigationZoomReason reason;

  /// Distance restante (m) jusqu'à la manœuvre (si [reason] vaut
  /// [NavigationZoomReason.maneuverApproach]).
  final double? distanceToManeuverMeters;
}

/// Distances cumulées (m) le long de [route] (même longueur que [route],
/// premier élément = 0).
List<double> routeCumulativeDistances(List<LatLng> route) {
  final cum = List<double>.filled(route.length, 0.0);
  if (route.length < 2) return cum;
  const distance = Distance();
  for (var i = 1; i < route.length; i++) {
    cum[i] = cum[i - 1] + distance.distance(route[i - 1], route[i]);
  }
  return cum;
}

/// Projection de [position] sur la polyline [route] (projection
/// équirectangulaire locale, comme le suivi de parcours).
///
/// Retourne `null` si [route] compte moins de 2 points.
({double alongMeters, double distanceMeters, int segmentIndex})?
    projectOnRoute({
  required LatLng position,
  required List<LatLng> route,
}) {
  if (route.length < 2) return null;
  final cum = routeCumulativeDistances(route);

  final refLat = position.latitude;
  const mPerDegLat = 111132.0;
  final mPerDegLng = 111320.0 * math.cos(refLat * math.pi / 180.0);
  final px = position.longitude * mPerDegLng;
  final py = position.latitude * mPerDegLat;

  var bestI = 0;
  var bestT = 0.0;
  var bestDist = double.infinity;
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
      bestI = i;
      bestT = t;
    }
  }

  final segmentLength = cum[bestI + 1] - cum[bestI];
  final along = cum[bestI] + segmentLength * bestT;
  return (alongMeters: along, distanceMeters: bestDist, segmentIndex: bestI);
}

/// Point du tracé situé à [alongMeters] de distance cumulée (interpolé).
LatLng pointAlongRoute(
  List<LatLng> route,
  List<double> cum,
  double alongMeters,
) =>
    _pointAtAlong(route, cum, alongMeters);

/// Extrapole la progression de l'utilisateur LE LONG de l'itinéraire entre
/// deux fixes GPS.
///
/// Avance de `vitesse × temps écoulé depuis la MESURE du dernier fix` (borné
/// à [maxSeconds] puis à la fin du tracé) depuis [alongAtFixMeters], et
/// retourne la position correspondante sur la polyline.
///
/// Contrairement à une extrapolation en ligne droite ([extrapolatePosition]),
/// le point extrapolé suit les virages du tracé : en voiture, le marqueur
/// reste collé à la route et épouse la courbe au lieu de la couper puis de
/// « revenir » au fix suivant.
///
/// Retourne `null` si [route] ou [cumulative] sont inexploitables.
LatLng? extrapolateAlongRoute({
  required List<LatLng> route,
  required List<double> cumulative,
  required double alongAtFixMeters,
  required double speedMps,
  required double elapsedSeconds,
  double maxSeconds = kNavigationMaxExtrapolationSeconds,
}) {
  if (route.length < 2 || cumulative.length < route.length) return null;
  final elapsed = elapsedSeconds.isFinite
      ? elapsedSeconds.clamp(0.0, maxSeconds).toDouble()
      : 0.0;
  final speed = speedMps.isFinite && speedMps > 0 ? speedMps : 0.0;
  var along =
      (alongAtFixMeters.isFinite ? alongAtFixMeters : 0.0) + speed * elapsed;
  if (along < 0) along = 0;
  if (along > cumulative.last) along = cumulative.last;
  return _pointAtAlong(route, cumulative, along);
}

/// Point du tracé situé à [alongMeters] de distance cumulée (interpolé).
LatLng _pointAtAlong(List<LatLng> route, List<double> cum, double along) {
  if (route.isEmpty) return const LatLng(0, 0);
  if (along <= 0 || route.length < 2) return route.first;
  if (along >= cum.last) return route.last;
  for (var i = 1; i < route.length; i++) {
    if (cum[i] >= along) {
      final segLen = cum[i] - cum[i - 1];
      final t = segLen <= 0 ? 0.0 : (along - cum[i - 1]) / segLen;
      final a = route[i - 1];
      final b = route[i];
      return LatLng(
        a.latitude + (b.latitude - a.latitude) * t,
        a.longitude + (b.longitude - a.longitude) * t,
      );
    }
  }
  return route.last;
}

/// Cap (degrés, 0 = Nord, sens horaire) entre [from] et [to].
double _bearingDeg(LatLng from, LatLng to) {
  final lat1 = from.latitude * math.pi / 180.0;
  final lat2 = to.latitude * math.pi / 180.0;
  final dLng = (to.longitude - from.longitude) * math.pi / 180.0;
  final y = math.sin(dLng) * math.cos(lat2);
  final x = math.cos(lat1) * math.sin(lat2) -
      math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
  return math.atan2(y, x) * 180.0 / math.pi;
}

/// Normalise un écart d'angle dans ]-180, 180].
double _normalizeTurnDelta(double delta) {
  var d = delta % 360.0;
  if (d > 180.0) d -= 360.0;
  if (d < -180.0) d += 360.0;
  return d;
}

/// Détecte les manœuvres (virages significatifs / sorties / embranchements)
/// d'une polyline d'itinéraire.
///
/// Le tracé est d'abord simplifié (un sommet par « jambe » d'au moins
/// [minLegMeters]) pour ignorer les micro-segments du moteur de routage,
/// puis chaque changement de direction ≥ [minTurnDeg] est retenu.
List<RouteManeuver> detectRouteManeuvers(
  List<LatLng> route, {
  double minTurnDeg = kNavigationManeuverMinTurnDeg,
  double minLegMeters = kNavigationManeuverMinLegMeters,
}) {
  if (route.length < 3) return const [];
  final cum = routeCumulativeDistances(route);

  // Simplification : indices des sommets espacés d'au moins minLegMeters.
  final kept = <int>[0];
  for (var i = 1; i < route.length - 1; i++) {
    if (cum[i] - cum[kept.last] >= minLegMeters) kept.add(i);
  }
  if (route.length - 1 > kept.last) {
    if (cum.last - cum[kept.last] >= minLegMeters) {
      kept.add(route.length - 1);
    } else if (kept.length > 1) {
      // Dernier sommet trop proche du précédent : on le remplace.
      kept[kept.length - 1] = route.length - 1;
    } else {
      kept.add(route.length - 1);
    }
  }
  if (kept.length < 3) return const [];

  final maneuvers = <RouteManeuver>[];
  double? previousBearing;
  for (var k = 0; k < kept.length - 1; k++) {
    final a = route[kept[k]];
    final b = route[kept[k + 1]];
    final bearing = _bearingDeg(a, b);
    if (previousBearing != null) {
      final turn = _normalizeTurnDelta(bearing - previousBearing).abs();
      if (turn >= minTurnDeg) {
        maneuvers.add(
          RouteManeuver(
            position: a,
            turnAngleDeg: turn,
            distanceAlongRouteMeters: cum[kept[k]],
          ),
        );
      }
    }
    previousBearing = bearing;
  }
  return maneuvers;
}

/// Prochaine manœuvre devant l'utilisateur.
///
/// [alongMeters] : distance cumulée de l'utilisateur sur le tracé (issue de
/// [projectOnRoute]). Retourne `null` s'il n'y en a plus devant.
RouteManeuver? nextManeuverAhead({
  required List<RouteManeuver> maneuvers,
  required double alongMeters,
  double passedToleranceMeters = 10.0,
}) {
  for (final m in maneuvers) {
    if (m.distanceAlongRouteMeters > alongMeters + passedToleranceMeters) {
      return m;
    }
  }
  return null;
}

/// Distance (m) à vol d'oiseau maximale entre [position] et les points du
/// tracé situés dans les [lookAheadMeters] prochains mètres de route (à
/// partir de [alongMeters]).
///
/// Si l'utilisateur reste centré sur la carte, garantir que tous ces points
/// sont à moins de `R` mètres de lui revient à garantir qu'ils tiennent dans
/// le cercle inscrit de l'écran de rayon `R`.
double maxDistanceAheadOnRoute({
  required List<LatLng> route,
  required LatLng position,
  required double alongMeters,
  required double lookAheadMeters,
}) {
  if (route.isEmpty) return 0.0;
  final cum = routeCumulativeDistances(route);
  const distance = Distance();
  final endAlong = math.min(alongMeters + lookAheadMeters, cum.last);
  var maxDist = 0.0;

  final startPoint = _pointAtAlong(route, cum, alongMeters);
  var d = distance.distance(position, startPoint);
  if (d > maxDist) maxDist = d;

  for (var i = 0; i < route.length; i++) {
    if (cum[i] <= alongMeters || cum[i] > endAlong) continue;
    d = distance.distance(position, route[i]);
    if (d > maxDist) maxDist = d;
  }

  final endPoint = _pointAtAlong(route, cum, endAlong);
  d = distance.distance(position, endPoint);
  if (d > maxDist) maxDist = d;
  return maxDist;
}

/// Distance (m) de trajet à rendre visible devant l'utilisateur : 5 minutes
/// à sa vitesse courante, bornée pour rester exploitable (arrêt, vitesse
/// aberrante).
double lookAheadDistanceMeters({
  required double speedMps,
  double seconds = kNavigationLookAheadSeconds,
  double minMeters = kNavigationMinLookAheadMeters,
  double maxMeters = kNavigationMaxLookAheadMeters,
}) {
  final speed = speedMps.isFinite && speedMps > 0 ? speedMps : 0.0;
  final raw = speed * seconds;
  if (raw <= minMeters) return minMeters;
  if (raw >= maxMeters) return maxMeters;
  return raw;
}

/// Zoom Web Mercator nécessaire pour que des points situés à au plus
/// [maxDistanceMeters] du centre de l'écran restent visibles dans
/// [viewportSize] (l'utilisateur restant centré par le suivi), en utilisant
/// [fillRatio] de la demi-dimension utile de l'écran.
double zoomToFitCenteredRadius({
  required double maxDistanceMeters,
  required Size viewportSize,
  required double centerLatitude,
  double fillRatio = 0.85,
  double minZoom = kNavigationMinZoom,
  double maxZoom = kNavigationMaxZoom,
}) {
  final halfMinPx =
      math.min(viewportSize.width, viewportSize.height) / 2.0 * fillRatio;
  if (!maxDistanceMeters.isFinite ||
      maxDistanceMeters <= 0.0 ||
      halfMinPx <= 0.0) {
    return maxZoom;
  }
  final metersPerPixel = maxDistanceMeters / halfMinPx;
  final cosLat =
      math.cos(centerLatitude * math.pi / 180.0).abs().clamp(1e-6, 1.0);
  final zoom = math.log(
        (_earthCircumferenceMeters * cosLat) / (_tileSizePx * metersPerPixel),
      ) /
      math.ln2;
  return zoom.clamp(minZoom, maxZoom);
}

/// Calcule le zoom cible de la carte pendant le suivi d'un itinéraire.
///
/// * En voiture, si la prochaine manœuvre est à moins de
///   [kNavigationManeuverZoomDistanceMeters] (2000 m) : zoom d'approche — la
///   manœuvre reste visible et le zoom se resserre à mesure que l'utilisateur
///   avance, jusqu'à [maxZoom] à moins de
///   [kNavigationManeuverFullZoomMeters] de l'étape.
/// * Sinon : zoom pour voir les 5 prochaines minutes de trajet à [speedMps].
///
/// Retourne `null` si le calcul est impossible (tracé trop court, écran nul).
NavigationZoomTarget? navigationZoomTarget({
  required LatLng userPosition,
  required List<LatLng> route,
  required double speedMps,
  required bool vehicleMode,
  required Size viewportSize,
  List<RouteManeuver>? maneuvers,
  List<RouteStep> steps = const [],
  List<RouteSegmentInfo> segments = const [],
  double? alongMeters,
  double minZoom = kNavigationMinZoom,
  double maxZoom = kNavigationMaxZoom,
}) {
  if (route.length < 2 || viewportSize.width <= 0 || viewportSize.height <= 0) {
    return null;
  }
  final proj = projectOnRoute(position: userPosition, route: route);
  if (proj == null) return null;
  final along = alongMeters ?? proj.alongMeters;

  // 1) Approche d'une manœuvre en voiture.
  if (vehicleMode) {
    final list = maneuvers ??
        navigationManeuvers(route: route, steps: steps, segments: segments);
    final next = nextManeuverAhead(maneuvers: list, alongMeters: along);
    if (next != null) {
      final dAlong = next.distanceAlongRouteMeters - along;
      if (dAlong > 0 && dAlong <= kNavigationManeuverZoomDistanceMeters) {
        final dStraight =
            const Distance().distance(userPosition, next.position);
        final zoom = dAlong <= kNavigationManeuverFullZoomMeters
            ? maxZoom
            : zoomToFitCenteredRadius(
                maxDistanceMeters: dStraight,
                viewportSize: viewportSize,
                centerLatitude: userPosition.latitude,
                minZoom: minZoom,
                maxZoom: maxZoom,
              );
        return NavigationZoomTarget(
          zoom: zoom,
          reason: NavigationZoomReason.maneuverApproach,
          distanceToManeuverMeters: dAlong,
        );
      }
    }
  }

  // 2) Sinon : les 5 prochaines minutes de trajet à la vitesse courante.
  final lookAhead = lookAheadDistanceMeters(speedMps: speedMps);
  final maxDist = maxDistanceAheadOnRoute(
    route: route,
    position: userPosition,
    alongMeters: along,
    lookAheadMeters: lookAhead,
  );
  final zoom = zoomToFitCenteredRadius(
    maxDistanceMeters: maxDist,
    viewportSize: viewportSize,
    centerLatitude: userPosition.latitude,
    minZoom: minZoom,
    maxZoom: maxZoom,
  );
  return NavigationZoomTarget(
    zoom: zoom,
    reason: NavigationZoomReason.lookAhead,
  );
}

/// Classification d'une transition de classe de voie (segment avant →
/// segment après) en manœuvre : sortie d'autoroute, insertion, bifurcation.
({RouteStepKind kind, bool isHighwayExit}) _classifyRoadTransition(
  RouteRoadClass before,
  RouteRoadClass after,
) {
  if (before == after) {
    return (kind: RouteStepKind.none, isHighwayExit: false);
  }
  // Quitte une voie rapide par une bretelle → sortie d'autoroute.
  if (before.isHighwayLike && !before.isLink && after.isLink) {
    return (kind: RouteStepKind.offRamp, isHighwayExit: true);
  }
  // Quitte une voie rapide directement vers une route ordinaire → sortie.
  if (before.isHighwayLike && !after.isHighwayLike) {
    return (kind: RouteStepKind.offRamp, isHighwayExit: true);
  }
  // Entre sur une voie rapide depuis une bretelle → insertion.
  if (before.isLink && after.isHighwayLike && !after.isLink) {
    return (kind: RouteStepKind.onRamp, isHighwayExit: false);
  }
  // Bifurcation entre deux voies rapides (autoroute ↔ nationale…).
  if (before.isHighwayLike && after.isHighwayLike) {
    return (kind: RouteStepKind.fork, isHighwayExit: true);
  }
  return (kind: RouteStepKind.none, isHighwayExit: false);
}

/// Angle de changement de direction (degrés) au point situé à [along] mètres
/// du début du tracé (utilisé pour les manœuvres issues des `steps`).
double _turnAngleAtAlong(List<LatLng> route, List<double> cum, double along) {
  const window = 25.0;
  final a = _pointAtAlong(route, cum, math.max(0.0, along - window));
  final b = _pointAtAlong(route, cum, along);
  final c = _pointAtAlong(route, cum, math.min(cum.last, along + window));
  return _normalizeTurnDelta(_bearingDeg(b, c) - _bearingDeg(a, b)).abs();
}

/// Ajoute (ou enrichit) les manœuvres déduites des classes de voie
/// (`segments`) : sorties d'autoroute / bretelles / bifurcations, y compris
/// celles qu'un virage trop doux ne permet pas de détecter géométriquement.
void _addRoadClassManeuvers({
  required List<LatLng> route,
  required List<double> cum,
  required List<RouteSegmentInfo> segments,
  required List<RouteManeuver> out,
  double mergeToleranceMeters = 40.0,
}) {
  final count = math.min(segments.length, route.length - 1);
  for (var i = 1; i < count; i++) {
    final t = _classifyRoadTransition(
      segments[i - 1].roadClass,
      segments[i].roadClass,
    );
    if (t.kind == RouteStepKind.none) continue;
    final along = cum[i];
    final existingIdx = out.indexWhere(
      (m) => (m.distanceAlongRouteMeters - along).abs() <= mergeToleranceMeters,
    );
    if (existingIdx >= 0) {
      final m = out[existingIdx];
      out[existingIdx] = RouteManeuver(
        position: m.position,
        turnAngleDeg: m.turnAngleDeg,
        distanceAlongRouteMeters: m.distanceAlongRouteMeters,
        kind: t.kind,
        roadClass: segments[i].roadClass,
        roadRef: segments[i].roadRef ?? m.roadRef,
        name: m.name,
        exitNumber: m.exitNumber,
        isHighwayExit: t.isHighwayExit || m.isHighwayExit,
      );
      continue;
    }
    out.add(
      RouteManeuver(
        position: route[i],
        turnAngleDeg: 0,
        distanceAlongRouteMeters: along,
        kind: t.kind,
        roadClass: segments[i].roadClass,
        roadRef: segments[i].roadRef,
        isHighwayExit: t.isHighwayExit,
      ),
    );
  }
  out.sort(
    (a, b) => a.distanceAlongRouteMeters.compareTo(b.distanceAlongRouteMeters),
  );
}

/// Construit la liste des manœuvres d'un itinéraire à partir des métadonnées
/// du moteur de routage quand elles existent, avec repli géométrique :
///
///   1. `steps` explicites (OSRM) : nature (`off ramp`, `fork`…), `ref`,
///      nom, n° de sortie — source la plus fiable ;
///   2. `segments` (`highway` par segment : serveur StreetPhare, graphe
///      local .spg) : sorties d'autoroute / bretelles / embranchements
///      déduits des changements de classe de voie, en complément des
///      virages détectés géométriquement ;
///   3. sinon : détection purement géométrique.
List<RouteManeuver> navigationManeuvers({
  required List<LatLng> route,
  List<RouteStep> steps = const [],
  List<RouteSegmentInfo> segments = const [],
  double minTurnDeg = kNavigationManeuverMinTurnDeg,
  double minLegMeters = kNavigationManeuverMinLegMeters,
}) {
  if (route.length < 2) return const [];
  final cum = routeCumulativeDistances(route);

  // 1) Étapes explicites du moteur de routage (OSRM `steps`).
  final fromSteps = <RouteManeuver>[];
  for (final s in steps) {
    if (s.distanceAlongRouteMeters <= 0.5) continue;
    if (s.distanceAlongRouteMeters >= cum.last - 0.5) continue;
    if (s.kind == RouteStepKind.none ||
        s.kind == RouteStepKind.continueStraight) {
      continue;
    }
    fromSteps.add(
      RouteManeuver(
        position: _pointAtAlong(route, cum, s.distanceAlongRouteMeters),
        turnAngleDeg: _turnAngleAtAlong(route, cum, s.distanceAlongRouteMeters),
        distanceAlongRouteMeters: s.distanceAlongRouteMeters,
        kind: s.kind,
        roadClass: s.roadClass,
        roadRef: s.roadRef,
        name: s.name,
        exitNumber: s.exitNumber,
        isHighwayExit: s.isHighwayExit,
      ),
    );
  }
  if (fromSteps.isNotEmpty) return fromSteps;

  // 2) Détection géométrique des virages significatifs.
  final maneuvers = List<RouteManeuver>.from(
    detectRouteManeuvers(
      route,
      minTurnDeg: minTurnDeg,
      minLegMeters: minLegMeters,
    ),
  );

  // 3) Enrichissement / complément par les classes de voie (highway).
  if (segments.isNotEmpty) {
    _addRoadClassManeuvers(
      route: route,
      cum: cum,
      segments: segments,
      out: maneuvers,
    );
  }
  return maneuvers;
}
