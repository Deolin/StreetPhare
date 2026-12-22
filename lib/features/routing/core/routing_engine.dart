// lib/features/routing/core/routing_engine.dart
//
// Moteur de routage central (Singleton).
//
// Point d'entrée unique pour tous les calculs d'itinéraire.
// Gère le chargement du graphe .spg, la cascade de connectivité
// et l'agrégation des résultats.
//
// Cascade de connectivité (ordre STRICT) :
//   1. SERVEUR StreetPhare  → /api/route (Dijkstra embarqué)        ← niveau 1
//   2. LOCAL (offline)      → SPG A*/Dijkstra / GraphHopper natif   ← niveau 2
//   3. OSMAND / OSRM public → dernier recours réseau                ← niveau 3
//
// Chaque niveau renseigne `source` : `server` | `local` | `osmand`.
// NOTE : il n'y a PAS de fallback « grille Dijkstra / vol d'oiseau ».
//   Un itinéraire proposé doit suivre la voirie réelle. Si tous les moteurs
//   routables échouent, on renvoie un échec.

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../../database/alert_visibility_policy.dart';
import '../../../database/hive_alert_database.dart';
import '../domain/models/avoidance_filters.dart';
import '../domain/models/route_result.dart' as legacy;
import '../infrastructure/open_trip_planner_service.dart';
import '../infrastructure/osmand_native_channel.dart';
import '../infrastructure/osmand_routing_service.dart';
import '../infrastructure/routing_isolate.dart';
import '../presentation/route_notifier.dart';
import 'danger_point.dart';
import 'graph/spg_graph.dart';
import 'graph/spg_loader.dart';
import 'graph/spg_types.dart';
import 'models/routing_profile.dart';
import 'risk_score.dart';

/// État du moteur de routage.
enum EngineState {
  /// Graphe non chargé.
  unloaded,

  /// Chargement en cours.
  loading,

  /// Graphe chargé et prêt.
  ready,

  /// Erreur de chargement.
  error,
}

/// Étape atteinte dans la cascade de connectivité.
enum CascadeStep {
  transit, // OpenTripPlanner (transports en commun — serveur)
  server, // serveur StreetPhare (Dijkstra embarqué)
  local, // moteur local (SPG A*/Dijkstra ou GraphHopper natif)
  osmand, // OsmAnd / OSRM public (dernier recours)
}

/// Timeout du niveau 1 (serveur StreetPhare) de la cascade.
///
/// Généralement < 100 ms (graphe statique), mais un premier appel hors de
/// cette zone déclenche côté serveur le téléchargement Overpass + la
/// construction du graphe des tuiles nécessaires (quelques secondes) ; les
/// appels suivants utilisent le cache disque (30 jours sans utilisation).
const Duration kServerRouteTimeout = Duration(seconds: 15);

/// Moteur de routage central.
class RoutingEngine {
  RoutingEngine._();
  static final RoutingEngine instance = RoutingEngine._();

  // ── État ───────────────────────────────────────────────────────────────

  EngineState _state = EngineState.unloaded;
  EngineState get state => _state;

  SpgGraph? _graph;
  String? _loadedRegionId;

  /// Région actuellement chargée (ex: "belgique", "fleurus").
  String? get loadedRegionId => _loadedRegionId;

  /// Notifieur de polyline pour l'UI.
  final RouteNotifier routeNotifier = RouteNotifier();

  // Callbacks
  ValueChanged<EngineState>? onStateChanged;
  ValueChanged<CascadeStep>? onCascadeStep;

  // ── Chargement du graphe ──────────────────────────────────────────────

  /// Charge un graphe .spg depuis le stockage local.
  ///
  /// [regionId] : identifiant de la région (ex: "belgique", "fleurus").
  /// Le fichier est cherché dans `regions/$regionId.spg`.
  Future<void> loadRegion(String regionId) async {
    _state = EngineState.loading;
    onStateChanged?.call(_state);

    try {
      _graph = await SpgLoader.loadFile('regions/$regionId.spg');
      _loadedRegionId = regionId;
      _state = EngineState.ready;
      if (kDebugMode) {
        debugPrint('[RoutingEngine] ✅ région "$regionId" chargée '
            '(${_graph!.nodeCount} nœuds, ${_graph!.edgeCount} arêtes, '
            '${_graph!.memoryMb.toStringAsFixed(1)} Mo)');
      }
    } catch (e) {
      _state = EngineState.error;
      if (kDebugMode) {
        debugPrint('[RoutingEngine] ❌ échec chargement "$regionId": $e');
      }
    }
    onStateChanged?.call(_state);
  }

  /// Vérifie si le graphe est chargé pour une région donnée.
  bool isRegionLoaded(String regionId) =>
      _state == EngineState.ready && _loadedRegionId == regionId;

  /// Seuil (m) de distance à vol d'oiseau en dessous duquel on ne suspecte
  /// jamais un détour : un trajet court peut légitimement zigzaguer.
  static const double _kDetourCheckMinStraightMeters = 1200.0;

  /// Ratio maximal polyligne / ligne droite jugé plausible pour un trajet
  /// long servi par un moteur local (réseau Fleurus limité).
  ///
  /// Au-delà, le tracé est presque certainement un détour « en arc » dû au
  /// réseau tronqué (l'extrait OSM s'arrête aux limites de la bbox : les
  /// routes de liaison sortent de l'extrait) : on préfère alors le moteur
  /// réseau (OSRM FOSSGIS, données OSM complètes).
  static const double _kMaxPlausibleDetourRatio = 1.8;

  /// Vrai si le tracé [points] est un détour manifestement excessif entre
  /// [start] et [end] — typiquement un itinéraire « en arc » contournant
  /// une zone absente du graphe local.
  @visibleForTesting
  static bool hasSuspiciousDetour({
    required LatLng start,
    required LatLng end,
    required List<LatLng> points,
  }) {
    if (points.length < 2) return false;
    const distance = Distance();
    final straight = distance(start, end);
    if (straight < _kDetourCheckMinStraightMeters) return false;
    double polyline = 0;
    for (int i = 1; i < points.length; i++) {
      polyline += distance(points[i - 1], points[i]);
    }
    return polyline > straight * _kMaxPlausibleDetourRatio;
  }

  static bool _candidateIsSuspicious(
    LatLng start,
    LatLng end,
    RouteComputeResult result,
  ) {
    if (result.routes.isEmpty) return false;
    return hasSuspiciousDetour(
      start: start,
      end: end,
      points: result.routes.first.points,
    );
  }

  // ── Calcul d'itinéraire avec cascade ──────────────────────────────────

  /// Calcule un itinéraire via la cascade de connectivité unifiée :
  ///
  ///   1. Serveur StreetPhare → /api/route (Dijkstra embarqué), timeout court.
  ///   2. Local (offline)      → SPG A*/Dijkstra puis GraphHopper natif.
  ///   3. OsmAnd / OSRM public → dernier recours réseau.
  ///
  /// [profile] : profil de déplacement.
  /// [flags] : options de routage.
  /// [avoidFilters] : filtres d'évitement (StreetPhare legacy).
  /// [avoidPoints] : points à éviter (dangers des catégories filtrées).
  /// [riskPoints] : dangers à compter dans le score de risque total — TOUS
  ///   les dangers visibles, y compris ceux d'une catégorie dont le filtre
  ///   d'évitement est désactivé ou ceux finalement traversés (contournement
  ///   impossible). Si vide, retombe sur [avoidPoints] (rétrocompatible).
  Future<RouteComputeResult> computeRoute({
    required LatLng start,
    required LatLng end,
    RoutingProfile profile = RoutingProfile.pedestrian,
    RoutingFlags flags = const RoutingFlags(),
    AvoidanceFilters avoidFilters = const AvoidanceFilters(),
    List<DangerPoint> avoidPoints = const [],
    List<DangerPoint> riskPoints = const [],
  }) async {
    // Met à jour le profil courant pour le label.
    _lastProfile = profile;

    // Points de danger à éviter : construits à partir des signalements
    // visibles ET des préférences utilisateur (filtres d'évitement).
    // Si l'appelant fournit déjà des points, on les utilise tels quels.
    final dangerPoints = avoidPoints.isNotEmpty
        ? avoidPoints
        : _collectDangerPoints(avoidFilters);

    // Dangers comptés dans le score de risque total : tous les dangers
    // visibles (même non évités / catégories non filtrées) pour que le total
    // reflète ce que le tracé traverse réellement.
    final scorePoints = riskPoints.isNotEmpty ? riskPoints : dangerPoints;

    // Avertissements accumulés pendant la cascade (ex : repli TC → piéton).
    final cascadeWarnings = <String>[];

    /// Ajoute les avertissements de cascade au résultat avant de le renvoyer.
    RouteComputeResult withWarnings(RouteComputeResult r) {
      if (cascadeWarnings.isEmpty) return r;
      return RouteComputeResult(
        routes: r.routes,
        source: r.source,
        errorMessage: r.errorMessage,
        warnings: [...r.warnings, ...cascadeWarnings],
      );
    }

    // Tracé local « en arc » (détour excessif) conservé en secours si le
    // moteur réseau (OSRM) échoue (ex : hors-ligne).
    RouteComputeResult? suspiciousCandidate;

    // Tracé valide mais qui traverse ENCORE une zone de danger : un moteur au
    // réseau incomplet (extrait Fleurus partiel : rue unique / pont sans
    // contournement) ne peut pas faire mieux. On le garde en secours et on
    // poursuit la cascade pour laisser une chance à un moteur au réseau plus
    // complet (tuiles OSM serveur, GraphHopper natif, OSRM).
    RouteComputeResult? dangerCandidate;

    /// Vrai si le tracé principal du résultat traverse une zone de danger.
    bool crossesDanger(RouteComputeResult c) =>
        dangerPoints.isNotEmpty &&
        c.routes.isNotEmpty &&
        routeCrossesAnyDanger(c.routes.first.points, dangerPoints);

    // ── TRANSIT : OpenTripPlanner (moteur serveur des transports en commun) ──
    // OTP est le moteur dédié aux trajets multi-paliers (marche + TC). S'il
    // échoue, on retombe sur la cascade ci-dessous (repli piéton de
    // rabattement : le profil transit est alors traité comme un piéton).
    if (profile == RoutingProfile.transit) {
      try {
        final otpRoutes = await OpenTripPlannerService.instance.plan(
          start: start,
          end: end,
        );
        if (otpRoutes.isNotEmpty) {
          onCascadeStep?.call(CascadeStep.transit);
          if (kDebugMode) {
            debugPrint(
                '[RoutingEngine] ✅ OTP → ${otpRoutes.length} itinéraire(s)');
          }
          // OTP peut ne proposer que la marche (trajet court, pas de service
          // TC à cette heure…) : on le signale sans masquer le tracé.
          final hasAnyTransit = otpRoutes.any((r) => r.hasTransit);
          return withWarnings(applyRiskScore(
            RouteComputeResult(
              routes: otpRoutes,
              source: 'server',
              warnings: hasAnyTransit
                  ? const []
                  : const [
                      'Aucun trajet en transports en commun trouvé : '
                          'itinéraire piéton proposé.'
                    ],
            ),
            scorePoints,
          ));
        }
      } catch (e) {
        if (kDebugMode) debugPrint('[RoutingEngine] OTP failed: $e');
      }
      if (kDebugMode) {
        debugPrint('[RoutingEngine] ⚠ OTP indisponible → repli piéton');
      }
      cascadeWarnings.add(
          'Transports en commun indisponibles : itinéraire piéton de repli.');
    }

    // ── NIVEAU 1 : SERVEUR StreetPhare (Dijkstra embarqué) ────────────────
    // Timeout court : on ne bloque pas longtemps sur un serveur lent/absent.
    try {
      final serverRoutes = await OsmAndRoutingService.instance.computeViaServer(
        start: start,
        end: end,
        profile: profile,
        avoidPoints: dangerPoints,
        timeout: kServerRouteTimeout,
      );
      if (serverRoutes.isNotEmpty) {
        final candidate = applyRiskScore(
          RouteComputeResult(routes: serverRoutes, source: 'server'),
          scorePoints,
        );
        if (!_candidateIsSuspicious(start, end, candidate)) {
          if (crossesDanger(candidate)) {
            // Le graphe serveur n'a pas pu éviter le danger (réseau partiel) :
            // on garde ce tracé en secours et on poursuit vers un moteur au
            // réseau plus complet qui pourra peut-être contourner.
            dangerCandidate ??= candidate;
            if (kDebugMode) {
              debugPrint('[RoutingEngine] ⚠ Serveur : tracé traversant une '
                  'zone de danger (contournement introuvable sur ce graphe) '
                  '→ moteur réseau');
            }
          } else {
            onCascadeStep?.call(CascadeStep.server);
            if (kDebugMode) {
              debugPrint('[RoutingEngine] ✅ Serveur StreetPhare → '
                  '${serverRoutes.first.points.length} points');
            }
            return withWarnings(candidate);
          }
        } else {
          // Détour « en arc » : le réseau Fleurus est coupé aux limites de
          // l'extrait OSM. On garde ce tracé en secours mais on poursuit vers
          // le moteur réseau (données OSM complètes).
          suspiciousCandidate ??= candidate;
          if (kDebugMode) {
            debugPrint('[RoutingEngine] ⚠ Tracé serveur en « arc » '
                '(détour > $_kMaxPlausibleDetourRatio× la ligne droite) '
                '→ moteur réseau');
          }
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[RoutingEngine] Serveur StreetPhare: $e');
    }

    // ── NIVEAU 2 : LOCAL — Graphe .spg (A*/Dijkstra) ─────────────────────
    if (_state == EngineState.ready && _graph != null) {
      try {
        final profileSettings = ProfileSettings.from(profile);
        final result = await RoutingIsolate.computeRoute(
          graph: _graph!,
          start: start,
          end: end,
          profile: profileSettings,
          flags: RoutingFlags(
            includeAlternatives: flags.includeAlternatives,
            maxAlternatives: flags.maxAlternatives,
            avoidPoints: dangerPoints
                .map((p) => RoutingAvoidPoint(
                    lat: p.lat,
                    lon: p.lon,
                    radiusMeters: p.radiusMeters,
                    weight: p.weight))
                .toList(),
            timeoutMs: flags.timeoutMs,
          ),
        );
        if (result.success) {
          final candidate =
              applyRiskScore(_toRouteComputeResult(result), scorePoints);
          if (!_candidateIsSuspicious(start, end, candidate)) {
            if (crossesDanger(candidate)) {
              dangerCandidate ??= candidate;
              if (kDebugMode) {
                debugPrint('[RoutingEngine] ⚠ SPG : tracé traversant une zone '
                    'de danger → moteur réseau');
              }
            } else {
              onCascadeStep?.call(CascadeStep.local);
              if (kDebugMode) {
                debugPrint(
                    '[RoutingEngine] ✅ SPG (${result.nodesExplored} nœuds, '
                    '${result.totalDistanceMeters.round()} m)');
              }
              return withWarnings(candidate);
            }
          } else {
            suspiciousCandidate ??= candidate;
            if (kDebugMode) {
              debugPrint(
                  '[RoutingEngine] ⚠ Tracé SPG en « arc » → moteur réseau');
            }
          }
        }
      } catch (e) {
        if (kDebugMode) debugPrint('[RoutingEngine] SPG failed: $e');
      }
    }

    // ── NIVEAU 2 : LOCAL — GraphHopper natif Android ─────────────────────
    final nativeChannel = OsmAndNativeChannel.instance;
    if (nativeChannel.isSupported) {
      try {
        final nativeResult = await nativeChannel.computeRoute(
          start: start,
          end: end,
          profile: profile,
          avoidPoints: dangerPoints
              .map((p) => AvoidPoint(
                  lat: p.lat,
                  lon: p.lon,
                  radiusMeters: p.radiusMeters,
                  weight: p.weight))
              .toList(),
        );
        if (!nativeResult.isEmpty) {
          final candidate = applyRiskScore(
            RouteComputeResult(
              routes: nativeResult.routes,
              source: 'local',
            ),
            scorePoints,
          );
          if (!_candidateIsSuspicious(start, end, candidate)) {
            if (crossesDanger(candidate)) {
              dangerCandidate ??= candidate;
              if (kDebugMode) {
                debugPrint('[RoutingEngine] ⚠ GraphHopper : tracé traversant '
                    'une zone de danger → moteur réseau');
              }
            } else {
              onCascadeStep?.call(CascadeStep.local);
              return withWarnings(candidate);
            }
          } else {
            suspiciousCandidate ??= candidate;
            if (kDebugMode) {
              debugPrint(
                  '[RoutingEngine] ⚠ Tracé GraphHopper en « arc » → moteur réseau');
            }
          }
        }
      } catch (e) {
        if (kDebugMode) debugPrint('[RoutingEngine] Native failed: $e');
      }
    }

    // ── NIVEAU 3 : OSMAND / OSRM public (dernier recours réseau) ─────────
    // OSRM ne sait pas éviter les zones de danger : on lui demande TOUS ses
    // tracés (filtrage fait ici). Ainsi, si aucun tracé n'évite les dangers,
    // on en conserve un en secours « traversée » (proposé avec avertissement)
    // au lieu de renvoyer un échec total — indispensable quand un obstacle
    // bloque la route et que les autres moteurs n'ont pas pu répondre
    // (serveur tuiles/Overpass indisponible, moteur embarqué absent…).
    try {
      final osrmRoutes = await OsmAndRoutingService.instance.computeViaOsrm(
        start: start,
        end: end,
        profile: profile,
        filterDanger: false,
      );
      if (osrmRoutes.isNotEmpty) {
        final safeRoutes =
            filterRoutesAvoidingDangers(osrmRoutes, dangerPoints);
        if (safeRoutes.isNotEmpty) {
          onCascadeStep?.call(CascadeStep.osmand);
          return withWarnings(applyRiskScore(
            RouteComputeResult(routes: safeRoutes, source: 'osmand'),
            scorePoints,
          ));
        }
        // Aucun tracé OSRM n'évite les dangers (OSRM ne peut pas les
        // contourner) : on garde la liste complète en secours.
        dangerCandidate ??= applyRiskScore(
          RouteComputeResult(routes: osrmRoutes, source: 'osmand'),
          scorePoints,
        );
        if (kDebugMode) {
          debugPrint('[RoutingEngine] ⚠ OSRM : aucun tracé sans danger — '
              'tracé de secours conservé (traversée)');
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[RoutingEngine] OSRM failed: $e');
    }

    // ── SECOURS HORS-LIGNE ───────────────────────────────────────────────
    // Le moteur réseau n'a pas répondu : on renvoie le meilleur tracé local
    // plutôt qu'un échec total, en signalant ses limites.
    // 1) Tracé « en arc » accepté s'il ne traverse aucune zone de danger.
    if (suspiciousCandidate != null && !crossesDanger(suspiciousCandidate)) {
      cascadeWarnings.add(
          'Itinéraire calculé sur un réseau local partiel : le tracé peut être approximatif.');
      return withWarnings(suspiciousCandidate);
    }
    // 2) Tracé valide mais qui n'a pu éviter aucune zone de danger (aucun
    //    contournement disponible sur les réseaux interrogés).
    if (dangerCandidate != null) {
      cascadeWarnings.add(
          'Impossible d\'éviter entièrement les zones de danger signalées : '
          'aucun contournement disponible, le tracé proposé en traverse une.');
      return withWarnings(dangerCandidate);
    }
    // 3) Dernier recours : tracé local approximatif (même traversant).
    if (suspiciousCandidate != null) {
      cascadeWarnings.add(
          'Itinéraire calculé sur un réseau local partiel : le tracé peut être approximatif.');
      return withWarnings(suspiciousCandidate);
    }

    // ── ÉCHEC TOTAL ─────────────────────────────────────────────────────
    return RouteComputeResult(
      routes: const [],
      source: 'all_failed',
      errorMessage: 'Aucun moteur de routage disponible. '
          'Vérifiez la connexion réseau ou les fichiers de carte.',
      warnings: cascadeWarnings,
    );
  }

  /// Collecte les points de danger à éviter à partir des signalements
  /// visibles et des préférences utilisateur ([AvoidanceFilters]).
  List<DangerPoint> _collectDangerPoints(AvoidanceFilters filters) {
    try {
      final alerts = AlertVisibilityPolicy.filterAvoidable(
        HiveAlertDatabase.instance.getAllValid(),
      );
      return alerts
          .where((a) => filters.shouldAvoid(a.type))
          .map(DangerPoint.fromAlert)
          .toList();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[RoutingEngine] collecte dangers impossible : $e');
      }
      return const [];
    }
  }

  /// Filtre les itinéraires qui évitent TOUS les [dangerPoints] (rayon propre
  /// à chaque danger). Retourne la liste d'origine si [dangerPoints] est vide.
  ///
  /// Utilisée pour les tracés OSRM (qui ne savent pas contourner les zones) :
  /// les tracés sûrs sont préférés, et s'il n'y en a aucun, l'appelant
  /// conserve la liste complète en secours « traversée ».
  @visibleForTesting
  static List<legacy.RouteResult> filterRoutesAvoidingDangers(
    List<legacy.RouteResult> routes,
    List<DangerPoint> dangerPoints,
  ) {
    if (dangerPoints.isEmpty) return routes;
    return routes
        .where((r) => !routeCrossesAnyDanger(r.points, dangerPoints))
        .toList();
  }

  /// Vrai si la polyligne [points] passe à moins de `radiusMeters` d'au moins
  /// un [DangerPoint] de [dangerPoints] (rayon propre à chaque danger).
  ///
  /// Garde-fou de la cascade : un tracé qui traverse encore une zone de danger
  /// n'est pas accepté comme succès d'un niveau — on tente les niveaux
  /// suivants (réseau OSM plus complet) avant de s'y résoudre.
  @visibleForTesting
  static bool routeCrossesAnyDanger(
    List<LatLng> points,
    List<DangerPoint> dangerPoints,
  ) {
    if (points.length < 2 || dangerPoints.isEmpty) return false;
    for (final danger in dangerPoints) {
      if (routeCrossesDanger(points, [danger.latLng],
          radiusMeters: danger.radiusMeters)) {
        return true;
      }
    }
    return false;
  }

  /// Applique le score de risque calculé aux itinéraires retournés.
  ///
  /// Le score est la somme des contributions des dangers traversés
  /// (1.0 au centre d'un danger, décroissant jusqu'à 0 au bord du rayon).
  /// [riskPoints] doit contenir TOUS les dangers visibles (y compris ceux
  /// dont le filtre d'évitement est désactivé ou ceux finalement traversés) :
  /// un danger traversé est compté même s'il n'a pas pu être évité.
  @visibleForTesting
  static RouteComputeResult applyRiskScore(
    RouteComputeResult result,
    List<DangerPoint> riskPoints,
  ) {
    if (riskPoints.isEmpty || result.routes.isEmpty) return result;
    final dangerLatLngs = riskPoints.map((p) => p.latLng).toList();
    final scored = result.routes
        .map((r) => r.copyWith(
              totalRiskScore: computeRiskScore(r.points, dangerLatLngs),
            ))
        .toList();
    return RouteComputeResult(
      routes: scored,
      source: result.source,
      errorMessage: result.errorMessage,
      warnings: result.warnings,
    );
  }

  /// Convertit un ComputeResult (Isolate) en RouteComputeResult.
  RouteComputeResult _toRouteComputeResult(ComputeResult result) {
    // Métadonnées `highway` par segment depuis les flags d'arête du graphe
    // local : `EdgeFlags.highway` = voie réservée aux motorisés (autoroute /
    // voie rapide) → classe « motorway ».
    final segments = <legacy.RouteSegmentInfo>[
      for (final flags in result.segmentFlags)
        legacy.RouteSegmentInfo(
          roadClass: EdgeFlags.has(flags, EdgeFlags.highway)
              ? legacy.RouteRoadClass.motorway
              : legacy.RouteRoadClass.other,
        ),
    ];

    final routeResult = legacy.RouteResult(
      id: _loadedRegionId ?? 'spg_route',
      points: result.points,
      totalDistanceMeters: result.totalDistanceMeters,
      totalRiskScore: 0,
      pois: const [],
      label: 'Itinéraire $profileLabel',
      segments: segments,
    );

    return RouteComputeResult(
      routes: [routeResult],
      source: 'local',
    );
  }

  String get profileLabel {
    if (_lastProfile == RoutingProfile.pedestrian) return 'piéton';
    if (_lastProfile == RoutingProfile.bicycle) return 'vélo';
    if (_lastProfile == RoutingProfile.vehicle) return 'véhicule';
    if (_lastProfile == RoutingProfile.transit) return 'transports en commun';
    return 'urgence';
  }

  RoutingProfile _lastProfile = RoutingProfile.pedestrian;

  /// Libère le graphe de la mémoire.
  void unloadRegion() {
    _graph = null;
    _loadedRegionId = null;
    _state = EngineState.unloaded;
    routeNotifier.clear();
    onStateChanged?.call(_state);
  }
}

/// Résultat d'un calcul via [RoutingEngine].
class RouteComputeResult {
  const RouteComputeResult({
    required this.routes,
    required this.source,
    this.errorMessage,
    this.warnings = const [],
  });

  /// Liste des itinéraires calculés.
  final List<legacy.RouteResult> routes;

  /// Source du calcul.
  final String source;

  /// Message d'erreur (si échec).
  final String? errorMessage;

  /// Avertissements non bloquants (ex: départ/arrivée dans une zone de danger,
  /// contournement impossible). Vide si aucun.
  final List<String> warnings;

  bool get hasError => errorMessage != null;
  bool get isEmpty => routes.isEmpty;
  bool get isNotEmpty => routes.isNotEmpty;
}
