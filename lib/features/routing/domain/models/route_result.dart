// lib/features/routing/domain/models/route_result.dart
//
// Modèle de données décrivant un itinéraire calculé par le moteur
// de routage "Safe Path" de StreetPhare.
//
// Un itinéraire est une POLYLINE (suite ordonnée de LatLng) tracée
// sur la carte entre un point de départ A et un point d'arrivée B.
// Il porte également un score de risque agrégé (somme des poids
// d'arêtes traversées) pour permettre à l'UI de comparer plusieurs
// alternatives et de recommander la moins dangereuse.

import 'package:latlong2/latlong.dart';

/// Un point d'intérêt (POI) rencontré le long d'un itinéraire
/// (point de rassemblement, point d'eau, sortie de métro, etc.).
class RoutePoi {
  const RoutePoi({
    required this.label,
    required this.position,
    this.icon = 'flag',
  });

  final String label;
  final LatLng position;
  final String icon;
}

/// Une portion restreinte d'un itinéraire (sens interdit, zone piétonne,
/// barrage, zone filtrée, nasse, etc.) que le conducteur devrait éviter.
///
/// En mode voiture/urgence, ces portions sont mises en surbrillance sur la
/// carte et déclenchent un avertissement visuel + sonore.
class RestrictedSegment {
  const RestrictedSegment({
    required this.points,
    required this.reason,
  });

  /// Suite ordonnée de points formant la sous-polyline restreinte.
  final List<LatLng> points;

  /// Raison lisible : "Barrage", "Zone filtrée", "Nasse", etc.
  final String reason;
}

/// Nature de la voie d'un segment d'itinéraire (tag OSM `highway=*`).
enum RouteRoadClass {
  motorway,
  motorwayLink,
  trunk,
  trunkLink,
  primary,
  secondary,
  tertiary,
  residential,
  service,
  path,
  other;

  /// Convertit un tag OSM `highway` (ex : `motorway_link`) en classe de voie.
  static RouteRoadClass fromOsm(String? highway) {
    switch ((highway ?? '').trim().toLowerCase()) {
      case 'motorway':
        return RouteRoadClass.motorway;
      case 'motorway_link':
        return RouteRoadClass.motorwayLink;
      case 'trunk':
        return RouteRoadClass.trunk;
      case 'trunk_link':
        return RouteRoadClass.trunkLink;
      case 'primary':
      case 'primary_link':
        return RouteRoadClass.primary;
      case 'secondary':
      case 'secondary_link':
        return RouteRoadClass.secondary;
      case 'tertiary':
      case 'tertiary_link':
        return RouteRoadClass.tertiary;
      case 'residential':
      case 'living_street':
      case 'unclassified':
        return RouteRoadClass.residential;
      case 'service':
      case 'track':
        return RouteRoadClass.service;
      case 'footway':
      case 'pedestrian':
      case 'path':
      case 'cycleway':
      case 'steps':
        return RouteRoadClass.path;
      default:
        return RouteRoadClass.other;
    }
  }

  /// Classe de voie déduite d'une référence de route OSRM (`ref`, ex :
  /// « A15 », « E42 », « N29 ») et du type de manœuvre.
  ///
  /// Heuristique (OSRM n'expose pas `highway=*` dans ses `steps`) :
  ///   * bretelle / rampe (`on ramp`, `off ramp`, `merge`) → [motorwayLink] ;
  ///   * référence A*/E*/M* (autoroute / route européenne) → [motorway] ;
  ///   * référence N*/R* (nationale / ring) → [trunk] ;
  ///   * sinon → [other].
  static RouteRoadClass fromOsrmRef(String? ref, {String? maneuverType}) {
    final type = (maneuverType ?? '').trim().toLowerCase();
    if (type == 'on ramp' || type == 'off ramp' || type == 'merge') {
      return RouteRoadClass.motorwayLink;
    }
    final tokens = (ref ?? '')
        .toUpperCase()
        .split(RegExp(r'[;,\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    for (final t in tokens) {
      if (RegExp(r'^(A|E|M)\d+').hasMatch(t)) return RouteRoadClass.motorway;
    }
    for (final t in tokens) {
      if (RegExp(r'^(N|R)\d+').hasMatch(t)) return RouteRoadClass.trunk;
    }
    return RouteRoadClass.other;
  }
}

/// Prédicats pratiques sur [RouteRoadClass].
extension RouteRoadClassX on RouteRoadClass {
  /// Autoroute ou voie rapide (ou leur bretelle).
  bool get isHighwayLike =>
      this == RouteRoadClass.motorway ||
      this == RouteRoadClass.motorwayLink ||
      this == RouteRoadClass.trunk ||
      this == RouteRoadClass.trunkLink;

  /// Bretelle / rampe d'accès ou de sortie (link OSM).
  bool get isLink =>
      this == RouteRoadClass.motorwayLink || this == RouteRoadClass.trunkLink;
}

/// Arrêt d'un tronçon en transports en commun (nom + position GPS).
///
/// Utilisé pour détecter par la position l'avant-dernier arrêt d'un trajet
/// TC (alerte « descendez à l'arrêt suivant »).
class RouteTransitStop {
  const RouteTransitStop({
    required this.name,
    required this.latitude,
    required this.longitude,
  });

  /// Nom de l'arrêt tel que fourni par le réseau (OTP/GTFS).
  final String name;

  /// Latitude de l'arrêt (degrés).
  final double latitude;

  /// Longitude de l'arrêt (degrés).
  final double longitude;

  LatLng get latLng => LatLng(latitude, longitude);
}

/// Un tronçon (leg) d'un itinéraire en transports en commun :
/// marche d'accès, trajet en bus/tram/train, correspondance, etc.
class RouteTransitLeg {
  const RouteTransitLeg({
    required this.mode,
    required this.isWalk,
    this.lineName,
    this.headsign,
    this.agencyName,
    this.fromName,
    this.toName,
    this.departure,
    this.arrival,
    this.duration,
    this.distanceMeters = 0,
    this.stopCount = 0,
    this.colorHex,
    this.stops = const <RouteTransitStop>[],
    this.fromLatitude,
    this.fromLongitude,
    this.toLatitude,
    this.toLongitude,
  });

  /// Mode de déplacement : `WALK`, `BUS`, `TRAM`, `RAIL`, `SUBWAY`, `FERRY`…
  final String mode;

  /// Vrai pour un tronçon à pied (accès / correspondance / sortie).
  final bool isWalk;

  /// Nom court de la ligne (ex : « 17 », « IC »). Null pour la marche.
  final String? lineName;

  /// Direction / destination affichée par le véhicule (ex : « Gilly »).
  final String? headsign;

  /// Opérateur (ex : « TEC », « SNCB »).
  final String? agencyName;

  /// Nom de l'arrêt / du lieu de départ du tronçon.
  final String? fromName;

  /// Nom de l'arrêt / du lieu d'arrivée du tronçon.
  final String? toName;

  /// Heure de départ (heure locale).
  final DateTime? departure;

  /// Heure d'arrivée (heure locale).
  final DateTime? arrival;

  /// Durée du tronçon.
  final Duration? duration;

  /// Distance parcourue (mètres).
  final double distanceMeters;

  /// Nombre d'arrêts desservis (tronçons TC uniquement).
  final int stopCount;

  /// Couleur de la ligne au format hexadécimal `RRGGBB` (optionnel).
  final String? colorHex;

  /// Arrêts intermédiaires du tronçon (dans l'ordre de parcours, avec leur
  /// position GPS). Le DERNIER élément est l'avant-dernier arrêt du trajet
  /// (juste avant l'arrêt de descente, qui est [toName]/[toLatitude]).
  final List<RouteTransitStop> stops;

  /// Position GPS de l'arrêt de montée (optionnelle).
  final double? fromLatitude;
  final double? fromLongitude;

  /// Position GPS de l'arrêt de descente (optionnelle).
  final double? toLatitude;
  final double? toLongitude;

  /// Avant-dernier arrêt du tronçon (celui juste avant la descente).
  ///
  /// C'est le dernier arrêt intermédiaire connu ; à défaut (tronçon sans
  /// arrêt intermédiaire listé) l'arrêt de montée si sa position est connue.
  RouteTransitStop? get penultimateStop {
    if (stops.isNotEmpty) return stops.last;
    final lat = fromLatitude;
    final lon = fromLongitude;
    if (lat == null || lon == null) return null;
    return RouteTransitStop(
      name: fromName ?? '',
      latitude: lat,
      longitude: lon,
    );
  }

  /// Arrêt de descente (destination du tronçon), avec sa position si connue.
  RouteTransitStop? get alightingStop {
    final lat = toLatitude;
    final lon = toLongitude;
    if (lat == null || lon == null) return null;
    return RouteTransitStop(
      name: toName ?? '',
      latitude: lat,
      longitude: lon,
    );
  }

  /// Durée formatée : « 4 min », « 1h05 ».
  String get durationLabel {
    final d = duration;
    if (d == null) return '';
    if (d.inMinutes < 1) return '1 min';
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (h == 0) return '$m min';
    return '${h}h${m.toString().padLeft(2, '0')}';
  }

  /// Heure locale au format `HH:mm` (ou chaîne vide si inconnue).
  String formatClock(DateTime? t) {
    if (t == null) return '';
    final local = t.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }
}

/// Nature d'une manœuvre / bifurcation (issue des `steps` du moteur de
/// routage, ex : OSRM).
enum RouteStepKind {
  none,
  turn,
  fork,
  merge,
  onRamp,
  offRamp,
  roundabout,
  roundaboutExit,
  endOfRoad,
  continueStraight;

  /// Convertit un `maneuver.type` OSRM en nature d'étape.
  static RouteStepKind fromOsrmType(String? type) {
    switch ((type ?? '').trim().toLowerCase()) {
      case 'on ramp':
        return RouteStepKind.onRamp;
      case 'off ramp':
        return RouteStepKind.offRamp;
      case 'fork':
        return RouteStepKind.fork;
      case 'merge':
        return RouteStepKind.merge;
      case 'roundabout':
      case 'rotary':
        return RouteStepKind.roundabout;
      case 'exit roundabout':
      case 'exit rotary':
        return RouteStepKind.roundaboutExit;
      case 'end of road':
        return RouteStepKind.endOfRoad;
      case 'turn':
        return RouteStepKind.turn;
      case 'continue':
        return RouteStepKind.continueStraight;
      case 'depart':
      case 'arrive':
      case 'new name':
      case 'notification':
      default:
        return RouteStepKind.none;
    }
  }
}

/// Étape explicite d'un itinéraire (bifurcation, sortie, bretelle…),
/// fournie par le moteur de routage (ex : `steps` OSRM).
class RouteStep {
  const RouteStep({
    required this.distanceAlongRouteMeters,
    this.kind = RouteStepKind.none,
    this.roadClass = RouteRoadClass.other,
    this.roadRef,
    this.name,
    this.exitNumber,
  });

  /// Distance cumulée (m) le long du tracé où commence l'étape.
  final double distanceAlongRouteMeters;

  /// Nature de la manœuvre à l'entrée de l'étape.
  final RouteStepKind kind;

  /// Classe de voie de l'étape (autoroute, bretelle, route…).
  final RouteRoadClass roadClass;

  /// Référence de route (ex : « E42 », « A15 », « N29 »), si connue.
  final String? roadRef;

  /// Nom de la rue / route, si connu.
  final String? name;

  /// Numéro de sortie (ex : 15 pour une sortie d'autoroute / giratoire).
  final int? exitNumber;

  /// Vrai pour une sortie d'autoroute / voie rapide (bretelle de sortie) ou
  /// une bifurcation entre voies rapides (embranchement).
  bool get isHighwayExit =>
      kind == RouteStepKind.offRamp ||
      (kind == RouteStepKind.fork && roadClass.isHighwayLike);

  /// Vrai pour une bretelle (entrée ou sortie de voie rapide).
  bool get isRamp =>
      kind == RouteStepKind.onRamp ||
      kind == RouteStepKind.offRamp ||
      roadClass.isLink;
}

/// Métadonnées d'un segment de l'itinéraire, alignées sur
/// `RouteResult.points` : l'élément `i` décrit le segment
/// `points[i] → points[i+1]`.
class RouteSegmentInfo {
  const RouteSegmentInfo({
    this.roadClass = RouteRoadClass.other,
    this.roadRef,
  });

  /// Classe de voie (tag OSM `highway=*` du segment).
  final RouteRoadClass roadClass;

  /// Référence de route (ex : « E42 »), si connue.
  final String? roadRef;

  bool get isHighwayLike => roadClass.isHighwayLike;
  bool get isRamp => roadClass.isLink;
}

/// Un résultat de calcul d'itinéraire.
class RouteResult {
  const RouteResult({
    required this.id,
    required this.points,
    required this.totalDistanceMeters,
    required this.totalRiskScore,
    required this.pois,
    this.duration,
    this.label = '',
    this.restrictedSegments = const [],
    this.transitLegs = const [],
    this.segments = const [],
    this.steps = const [],
  });

  /// Identifiant unique de l'itinéraire (utilisé pour les
  /// distinctions dans la liste d'alternatives).
  final String id;

  /// Suite ordonnée de coordonnées formant la polyline.
  final List<LatLng> points;

  /// Distance cumulée en mètres.
  final double totalDistanceMeters;

  /// Score de risque agrégé (somme des poids d'arêtes).
  /// Plus il est BAS, plus l'itinéraire est "safe".
  final double totalRiskScore;

  /// Points d'intérêt traversés.
  final List<RoutePoi> pois;

  /// Durée réelle du trajet fournie par le moteur de routage (ex: OTP pour
  /// les transports en commun). `null` = non fournie → on retombe sur une
  /// estimation à pied (`estimatedWalkDuration`).
  final Duration? duration;

  /// Libellé optionnel (ex: "Chemin rapide", "Contourne le centre").
  final String label;

  /// Portions restreintes identifiées le long de l'itinéraire
  /// (sens interdit / zone piétonne / barrage…). Vide si aucune.
  final List<RestrictedSegment> restrictedSegments;

  /// Détail des tronçons pour un itinéraire en transports en commun
  /// (marche + bus/tram/train + correspondances). Vide pour les itinéraires
  /// piéton / voiture classiques.
  final List<RouteTransitLeg> transitLegs;

  /// Métadonnées `highway` / `exit` par segment (alignées sur [points] :
  /// l'élément `i` décrit `points[i] → points[i+1]`). Vide quand le moteur
  /// de routage ne fournit pas ces métadonnées.
  final List<RouteSegmentInfo> segments;

  /// Étapes explicites du moteur de routage (bifurcations, sorties
  /// d'autoroute, bretelles…) avec distance cumulée le long du tracé.
  /// Vide quand le moteur ne fournit pas ses `steps` (ex : SPG local).
  final List<RouteStep> steps;

  /// Vrai si l'itinéraire comporte au moins un tronçon en transport en commun.
  bool get hasTransit => transitLegs.any((l) => !l.isWalk);

  /// Vrai si l'itinéraire franchit au moins une portion restreinte.
  bool get hasViolations => restrictedSegments.isNotEmpty;

  /// Durée estimée à pied (3 km/h ≈ 0.83 m/s).
  Duration get estimatedWalkDuration {
    final secs = (totalDistanceMeters / 0.83).round();
    return Duration(seconds: secs);
  }

  /// Durée effective : la durée réelle du moteur si fournie (OTP/TC),
  /// sinon l'estimation à pied.
  Duration get effectiveDuration => duration ?? estimatedWalkDuration;

  /// Qualifie la durée affichée : "à pied" quand c'est une estimation de
  /// marche, vide quand la durée est fournie par un moteur (ex: TC via OTP).
  String get durationQualifier => duration == null ? 'à pied' : '';

  /// Format lisible de la distance : "1.2 km" / "850 m".
  String get distanceLabel {
    if (totalDistanceMeters < 1000) {
      return '${totalDistanceMeters.round()} m';
    }
    return '${(totalDistanceMeters / 1000).toStringAsFixed(2)} km';
  }

  /// Format lisible de la durée estimée : "12 min", "1h05".
  String get durationLabel {
    final d = effectiveDuration;
    if (d.inMinutes < 1) return '1 min';
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (h == 0) return '$m min';
    return '${h}h${m.toString().padLeft(2, '0')}';
  }

  /// Copie de l'itinéraire avec des champs mis à jour.
  RouteResult copyWith({
    String? id,
    String? label,
    double? totalRiskScore,
    List<RestrictedSegment>? restrictedSegments,
    Duration? duration,
    List<RouteTransitLeg>? transitLegs,
    List<RouteSegmentInfo>? segments,
    List<RouteStep>? steps,
  }) {
    return RouteResult(
      id: id ?? this.id,
      points: points,
      totalDistanceMeters: totalDistanceMeters,
      totalRiskScore: totalRiskScore ?? this.totalRiskScore,
      pois: pois,
      duration: duration ?? this.duration,
      label: label ?? this.label,
      restrictedSegments: restrictedSegments ?? this.restrictedSegments,
      transitLegs: transitLegs ?? this.transitLegs,
      segments: segments ?? this.segments,
      steps: steps ?? this.steps,
    );
  }
}
