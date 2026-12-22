// lib/features/routing/core/safe_route_planner.dart
//
// PLANIFICATEUR D'ITINÉRAIRES SÛRS (SafeRoutePlanner).
//
// Orchestration de haut niveau au-dessus du RoutingEngine :
//   1. MULTI-ITINÉRAIRES : jusqu'à 3 itinéraires simultanés max, triés par
//      risque puis distance.
//   2. GARANTIE « 0 RISQUE » : si le trajet direct traverse des zones à
//      risque, force au moins une alternative qui évite TOUS les dangers.
//   3. PORTIONS RESTREINTES : détecte les segments franchissant une zone
//      bloquée (barrage / zone filtrée / nasse) pour le mode voiture/urgence.

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/models/alert_model.dart';
import '../../../database/alert_visibility_policy.dart';
import '../../../database/hive_alert_database.dart';
import '../domain/models/avoidance_filters.dart';
import '../domain/models/route_result.dart';
import 'danger_point.dart';
import 'graph/spg_types.dart';
import 'models/routing_profile.dart';
import 'risk_score.dart';
import 'routing_engine.dart';

/// Planificateur d'itinéraires sécurisés (multi-itinéraires + 0 risque).
class SafeRoutePlanner {
  SafeRoutePlanner._();
  static final SafeRoutePlanner instance = SafeRoutePlanner._();

  /// Nombre maximum d'itinéraires retournés.
  static const int maxRoutes = 3;

  /// Rayon (mètres) de détection d'une portion restreinte autour d'une
  /// alerte bloquante (barrage / zone filtrée / nasse).
  static const double restrictionThresholdMeters = 25.0;

  /// Calcule jusqu'à [maxRoutes] itinéraires routables, triés par risque
  /// puis distance. Ne renvoie que des tracés suivant la voirie réelle
  /// (SPG / GraphHopper / OSRM) — jamais de tracé « à vol d'oiseau ».
  Future<RouteComputeResult> computeRoutes({
    required LatLng start,
    required LatLng end,
    RoutingProfile profile = RoutingProfile.pedestrian,
    AvoidanceFilters filters = const AvoidanceFilters(),
  }) async {
    // 0) Collecte des dangers visibles :
    //    - `dangers`     : ceux dont le filtre d'évitement est activé
    //                      (contournement / pénalités dans le moteur) ;
    //    - `riskDangers` : TOUS les dangers visibles (catégories dont le
    //                      filtre est désactivé incluses) pour le score de
    //                      risque total : un danger traversé est compté même
    //                      s'il n'a pas été évité.
    final visibleAlerts = _collectVisibleAlerts();
    final riskDangers = visibleAlerts.map(DangerPoint.fromAlert).toList();
    final dangers = visibleAlerts
        .where((a) => filters.shouldAvoid(a.type))
        .map(DangerPoint.fromAlert)
        .toList();

    // 1) Demande les alternatives au moteur central (cascade routable
    //    SPG → natif GraphHopper → serveur/OSRM).
    final result = await RoutingEngine.instance.computeRoute(
      start: start,
      end: end,
      profile: profile,
      flags: const RoutingFlags(includeAlternatives: true, maxAlternatives: 3),
      avoidFilters: filters,
      avoidPoints: dangers,
      riskPoints: riskDangers,
    );

    var routes = List<RouteResult>.from(result.routes);

    // Attache une durée réaliste selon le profil : seuls les moteurs TC (OTP)
    // fournissent une durée réelle ; sinon on estime à partir d'une vitesse
    // moyenne par mode (voiture ≈ 40 km/h, piéton ≈ 4.5 km/h, …). Sans cela,
    // un trajet voiture affichait un temps calculé comme à pied.
    routes = routes.map((r) => _withEstimatedDuration(r, profile)).toList();

    // Trie + déduplique, puis tronque à [maxRoutes]. Pour le profil
    // « transports en commun », l'ordre fourni par OTP est conservé : les
    // itinéraires empruntant réellement les TC sont déjà en tête et la
    // marche seule reléguée en alternative (un tri par distance ferait
    // remonter le trajet « tout à pied », plus court, devant le bus).
    routes = prioritizeRoutes(routes, profile);
    if (routes.length > maxRoutes) {
      routes = routes.sublist(0, maxRoutes);
    }

    // Avertissements non bloquants : origine/destination dans une zone de
    // danger, absence de contournement sans danger, ou avertissements remontés
    // par le moteur (ex : repli transports en commun → piéton).
    final warnings = <String>[
      ...result.warnings,
      ..._computeWarnings(start, end, dangers, routes),
    ];

    return RouteComputeResult(
      routes: routes,
      source: result.source,
      errorMessage: result.errorMessage,
      warnings: warnings,
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ALTERNATIVES (calcul à la demande — JIT)
  // ══════════════════════════════════════════════════════════════════════════

  /// Fractions (0..1) de la longueur du tracé de référence où un « verrou »
  /// de contournement est posé pour forcer le moteur à trouver un autre
  /// passage (du milieu vers les extrémités).
  static const List<double> _detourFractions = <double>[0.5, 0.35, 0.65];

  /// Écart minimal (m) pour qu'un segment du candidat soit considéré comme
  /// divergent du tracé de référence.
  static const double _minDivergenceMeters = 40.0;

  /// Part minimale de la longueur du candidat qui doit diverger du tracé de
  /// référence pour en faire une vraie alternative (et non une micro-variante
  /// du même axe).
  static const double _minDivergenceShare = 0.15;

  /// Nombre maximal de segments échantillonnés lors de la comparaison de deux
  /// tracés (borne le coût de calcul sur les longues polylignes OSRM).
  static const int _maxSampledSegments = 240;

  /// Calcule, à la demande, des itinéraires alternatifs RÉELLEMENT distincts
  /// des itinéraires déjà proposés ([existingRoutes]).
  ///
  /// Principe : le tracé recommandé (premier élément de [existingRoutes]) est
  /// « verrouillé » en son milieu par une zone d'évitement que le moteur doit
  /// contourner, puis l'itinéraire est recalculé par la cascade habituelle
  /// (serveur StreetPhare → SPG → GraphHopper natif → OSRM). Les candidats
  /// identiques au tracé recommandé (même passage) sont écartés, puis les
  /// tracés restants sont triés par distance croissante : le premier retourné
  /// est donc la DEUXIÈME route la moins longue entre [start] et [end], le
  /// second la troisième.
  ///
  /// Ne renvoie JAMAIS l'itinéraire recommandé lui-même : une liste vide
  /// signifie qu'aucune alternative crédible n'existe (passage unique).
  Future<RouteComputeResult> computeAlternatives({
    required LatLng start,
    required LatLng end,
    required List<RouteResult> existingRoutes,
    RoutingProfile profile = RoutingProfile.pedestrian,
    AvoidanceFilters filters = const AvoidanceFilters(),
    int maxAlternatives = 2,
  }) async {
    final references =
        existingRoutes.where((r) => r.points.length >= 2).toList();
    if (references.isEmpty || maxAlternatives <= 0) {
      return const RouteComputeResult(routes: [], source: 'alternatives');
    }

    final visibleAlerts = _collectVisibleAlerts();
    final riskDangers = visibleAlerts.map(DangerPoint.fromAlert).toList();
    final dangers = visibleAlerts
        .where((a) => filters.shouldAvoid(a.type))
        .map(DangerPoint.fromAlert)
        .toList();

    final reference = references.first;
    final radius = detourRadiusFor(reference.totalDistanceMeters);
    final candidates = <RouteResult>[];
    var source = 'alternatives';

    for (final fraction in _detourFractions) {
      if (selectAlternatives(
            candidates: candidates,
            references: references,
            maxAlternatives: maxAlternatives,
          ).length >=
          maxAlternatives) {
        break;
      }

      final pivot = pickPointAlongRoute(reference.points, fraction);
      if (pivot == null) continue;

      // « Verrou » : zone infranchissable posée sur le tracé recommandé pour
      // forcer le moteur à chercher un autre passage. Ce n'est pas un danger
      // signalé : seulement une contrainte de calcul (le score de risque est
      // calculé sur les vrais dangers via `riskPoints`).
      final obstacle = DangerPoint(
        lat: pivot.latitude,
        lon: pivot.longitude,
        radiusMeters: radius,
        weight: kBlockingDangerWeight,
      );

      final result = await RoutingEngine.instance.computeRoute(
        start: start,
        end: end,
        profile: profile,
        flags: const RoutingFlags(
          includeAlternatives: true,
          maxAlternatives: maxRoutes,
        ),
        avoidFilters: filters,
        avoidPoints: [...dangers, obstacle],
        riskPoints: riskDangers,
      );
      if (result.routes.isNotEmpty) source = result.source;

      for (final route in result.routes) {
        candidates.add(_withEstimatedDuration(route, profile));
      }
    }

    return RouteComputeResult(
      routes: selectAlternatives(
        candidates: candidates,
        references: references,
        maxAlternatives: maxAlternatives,
      ),
      source: source,
    );
  }

  /// Rayon (m) du « verrou » de contournement posé sur le tracé de référence.
  ///
  /// Proportionnel à la longueur du trajet (5 %), borné entre 60 m et 300 m :
  /// assez large pour forcer un vrai détour, assez contenu pour ne pas
  /// bloquer tout le quartier sur un trajet court.
  @visibleForTesting
  static double detourRadiusFor(double routeDistanceMeters) {
    final radius = (routeDistanceMeters * 0.05).clamp(60.0, 300.0);
    return radius.toDouble();
  }

  /// Point situé à [fraction] (0..1) de la longueur cumulée du tracé
  /// [points] (interpolé le long du segment correspondant).
  ///
  /// Retourne `null` si le tracé compte moins de 2 points.
  @visibleForTesting
  static LatLng? pickPointAlongRoute(List<LatLng> points, double fraction) {
    if (points.length < 2) return null;
    const distance = Distance();
    final cumulated = <double>[0];
    for (var i = 1; i < points.length; i++) {
      cumulated.add(cumulated[i - 1] + distance(points[i - 1], points[i]));
    }
    final total = cumulated.last;
    if (total <= 0) return points.first;
    final target = total * fraction.clamp(0.0, 1.0).toDouble();
    for (var i = 1; i < points.length; i++) {
      if (cumulated[i] >= target) {
        final segLen = cumulated[i] - cumulated[i - 1];
        if (segLen <= 0) return points[i];
        final t = (target - cumulated[i - 1]) / segLen;
        return LatLng(
          points[i - 1].latitude +
              (points[i].latitude - points[i - 1].latitude) * t,
          points[i - 1].longitude +
              (points[i].longitude - points[i - 1].longitude) * t,
        );
      }
    }
    return points.last;
  }

  /// Vrai si [candidate] est un tracé réellement différent de TOUS les
  /// [references] : au moins [minShare] de sa longueur passe à plus de
  /// [minMeters] de chacun des tracés de référence.
  ///
  /// Un candidat qui reprend le même axe (mêmes rues, simples imprécisions de
  /// géométrie près) n'est PAS une alternative : il est rejeté.
  @visibleForTesting
  static bool isDistinctRoute(
    RouteResult candidate,
    List<RouteResult> references, {
    double minMeters = _minDivergenceMeters,
    double minShare = _minDivergenceShare,
  }) {
    final usableRefs = references.where((r) => r.points.length >= 2).toList();
    if (candidate.points.length < 2 || usableRefs.isEmpty) return false;

    const distance = Distance();
    final segmentCount = candidate.points.length - 1;
    final stride = (segmentCount / _maxSampledSegments)
        .ceil()
        .clamp(1, segmentCount)
        .toInt();
    var total = 0.0;
    var divergent = 0.0;
    for (var i = 0; i < segmentCount; i += stride) {
      final a = candidate.points[i];
      final b = candidate.points[i + 1];
      final segLen = distance(a, b);
      if (segLen <= 0) continue;
      total += segLen;
      final mid = LatLng(
        (a.latitude + b.latitude) / 2,
        (a.longitude + b.longitude) / 2,
      );
      final farFromAll = usableRefs.every(
        (ref) => minDistanceToPolyline(mid, ref.points) > minMeters,
      );
      if (farFromAll) divergent += segLen;
    }
    if (total <= 0) return false;
    return divergent / total >= minShare;
  }

  /// Sélectionne, parmi [candidates], les itinéraires réellement distincts
  /// des [references] (et distincts entre eux), triés par distance croissante.
  ///
  /// C'est la « deuxième route la moins longue » (puis la troisième) : les
  /// candidats sont ordonnés par distance et les tracés qui repassent par le
  /// même itinéraire que [references] sont écartés. Les tracés retenus sont
  /// re-étiquetés (`alt_1`, `alt_2`, …) pour être identifiables dans la
  /// feuille de sélection.
  @visibleForTesting
  static List<RouteResult> selectAlternatives({
    required List<RouteResult> candidates,
    required List<RouteResult> references,
    int maxAlternatives = 2,
  }) {
    final sorted = List<RouteResult>.from(candidates)
      ..sort((a, b) => a.totalDistanceMeters.compareTo(b.totalDistanceMeters));
    final accepted = <RouteResult>[];
    for (final candidate in sorted) {
      if (accepted.length >= maxAlternatives) break;
      if (!isDistinctRoute(candidate, [...references, ...accepted])) continue;
      final index = accepted.length + 1;
      accepted.add(candidate.copyWith(
        id: 'alt_$index',
        label: '🛤 Alternative $index',
      ));
    }
    return accepted;
  }

  /// Retourne une copie de [r] avec une durée estimée selon [profile],
  /// sauf si le moteur a déjà fourni une durée réelle (ex: OTP/OSRM).
  RouteResult _withEstimatedDuration(RouteResult r, RoutingProfile profile) {
    if (r.duration != null) return r;
    final seconds = (r.totalDistanceMeters / _averageSpeedMps(profile)).round();
    return r.copyWith(duration: Duration(seconds: seconds));
  }

  /// Vitesse moyenne (m/s) utilisée pour l'estimation de la durée de trajet.
  double _averageSpeedMps(RoutingProfile profile) {
    switch (profile) {
      case RoutingProfile.bicycle:
        return 4.17; // ~15 km/h
      case RoutingProfile.vehicle:
        return 11.11; // ~40 km/h urbain
      case RoutingProfile.emergency:
        return 13.89; // ~50 km/h
      case RoutingProfile.transit:
      case RoutingProfile.pedestrian:
        return 1.25; // ~4.5 km/h
    }
  }

  /// Détecte les segments de [points] qui franchissent une zone bloquée
  /// (barrage / zone filtrée / nasse) à moins de [thresholdMeters].
  List<RestrictedSegment> detectRestrictedSegments(
    List<LatLng> points, {
    double thresholdMeters = restrictionThresholdMeters,
  }) {
    final blocking = _collectBlockingAlerts();
    if (blocking.isEmpty || points.length < 2) return const [];

    final segments = <RestrictedSegment>[];
    for (final alert in blocking) {
      final run = <LatLng>[];
      for (final p in points) {
        final d = const Distance().distance(p, alert.position);
        if (d <= thresholdMeters) {
          run.add(p);
        } else {
          if (run.length >= 2) {
            segments.add(
              RestrictedSegment(
                points: List<LatLng>.from(run),
                reason: _restrictionReason(alert.type),
              ),
            );
          }
          run.clear();
        }
      }
      if (run.length >= 2) {
        segments.add(
          RestrictedSegment(
            points: List<LatLng>.from(run),
            reason: _restrictionReason(alert.type),
          ),
        );
      }
    }
    return segments;
  }

  /// Alertes visibles/évitables (tous types confondus).
  ///
  /// Contrairement à l'évitement (piloté par [AvoidanceFilters]), le score de
  /// risque total doit considérer TOUS les dangers visibles, y compris ceux
  /// dont le filtre est désactivé ou ceux finalement traversés.
  List<Alert> _collectVisibleAlerts() {
    try {
      return AlertVisibilityPolicy.filterAvoidable(
        HiveAlertDatabase.instance.getAllValid(),
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[SafeRoutePlanner] collecte dangers impossible : $e');
      }
      return const [];
    }
  }

  /// Alertes « bloquantes » physiques : barrage uniquement (infranchissable).
  /// Les filtres restent évitables mais franchissables (pondération douce).
  List<Alert> _collectBlockingAlerts() {
    try {
      final alerts = AlertVisibilityPolicy.filterAvoidable(
        HiveAlertDatabase.instance.getAllValid(),
      );
      return alerts.where((a) => a.type == AlertType.barrage).toList();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[SafeRoutePlanner] collecte blocages impossible : $e');
      }
      return const [];
    }
  }

  String _restrictionReason(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return 'Barrage';
      case AlertType.filtre:
        return 'Zone filtrée / nasse';
      default:
        return 'Zone restreinte';
    }
  }

  /// Construit les avertissements non bloquants du plan d'itinéraire :
  /// origine/destination située dans une zone de danger, ou absence de
  /// contournement sans danger (toutes les routes traversent une zone bloquante).
  List<String> _computeWarnings(
    LatLng start,
    LatLng end,
    List<DangerPoint> dangers,
    List<RouteResult> routes,
  ) {
    final warnings = <String>[];
    final blocking = dangers.where((d) => d.isBlocking).toList();
    if (blocking.isEmpty) return warnings;

    const distance = Distance();
    final startBlocked = blocking.any(
      (d) => distance.distance(start, d.latLng) <= d.radiusMeters,
    );
    final endBlocked = blocking.any(
      (d) => distance.distance(end, d.latLng) <= d.radiusMeters,
    );
    if (startBlocked) {
      warnings.add('Point de départ situé dans une zone de danger.');
    }
    if (endBlocked) {
      warnings.add("Point d'arrivée situé dans une zone de danger.");
    }

    // Contournement impossible : toutes les routes traversent une zone
    // bloquante (aucune alternative « 0 risque » n'existe).
    if (routes.isNotEmpty &&
        routes.every((r) => _routeCrossesBlocking(r, blocking))) {
      warnings.add(
        'Aucun itinéraire sans danger trouvé : le tracé traverse des zones '
        'bloquées.',
      );
    }
    return warnings;
  }

  /// Vrai si au moins un point du [route] tombe dans une zone bloquante.
  bool _routeCrossesBlocking(RouteResult route, List<DangerPoint> blocking) {
    const distance = Distance();
    for (final p in route.points) {
      for (final d in blocking) {
        if (distance.distance(p, d.latLng) <= d.radiusMeters) return true;
      }
    }
    return false;
  }

  /// Déduplique et ordonne [routes] selon le [profile] de déplacement.
  ///
  /// * `transit` : l'ordre est conservé tel quel (TC d'abord, marche seule
  ///   en alternative — cf. `OpenTripPlannerService.rankTransitFirst`) ;
  /// * autres profils : tri par risque croissant puis distance croissante.
  ///
  /// Exposé pour les tests unitaires.
  @visibleForTesting
  static List<RouteResult> prioritizeRoutes(
    List<RouteResult> routes,
    RoutingProfile profile,
  ) {
    return _dedupe(routes, sort: profile != RoutingProfile.transit);
  }

  static List<RouteResult> _dedupe(
    List<RouteResult> routes, {
    required bool sort,
  }) {
    final ordered = List<RouteResult>.from(routes);
    if (sort) {
      ordered.sort((a, b) {
        final riskCompare = a.totalRiskScore.compareTo(b.totalRiskScore);
        if (riskCompare != 0) return riskCompare;
        return a.totalDistanceMeters.compareTo(b.totalDistanceMeters);
      });
    }

    final seen = <String>{};
    final out = <RouteResult>[];
    for (final r in ordered) {
      final sig = _signature(r.points);
      if (seen.contains(sig)) continue;
      seen.add(sig);
      out.add(r);
    }
    return out;
  }

  static String _signature(List<LatLng> pts) {
    if (pts.isEmpty) return '';
    final n = pts.length;
    final idxs = <int>[
      0,
      n ~/ 5,
      (2 * n) ~/ 5,
      (3 * n) ~/ 5,
      (4 * n) ~/ 5,
      n - 1,
    ];
    return idxs
        .where((i) => i >= 0 && i < n)
        .map((i) =>
            '${pts[i].latitude.toStringAsFixed(3)},${pts[i].longitude.toStringAsFixed(3)}')
        .join('|');
  }
}
