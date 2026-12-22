// lib/features/routing/infrastructure/open_trip_planner_service.dart
//
// Connecteur OpenTripPlanner (OTP) — profil « transports en commun ».
//
// OpenTripPlanner est le moteur de référence pour les itinéraires
// multi-paliers (marche + bus/métro/tram/train). Ce service interroge
// l'API **GTFS GraphQL** d'une instance OTP2 (POST JSON sur `/otp/gtfs/v1`)
// et convertit les itinéraires retournés (qui combinent plusieurs "legs")
// en une liste de `RouteResult` directement traçable par SafeRouteLayer :
//   * les géométries de chaque leg (polyline encodée) sont concaténées
//     dans l'ordre du trajet ;
//   * la distance est déduite de la somme des legs ;
//   * la durée réelle (avec correspondances/attente) est conservée dans
//     `RouteResult.duration` afin que l'UI n'affiche pas une estimation
//     "à pied" erronée ;
//   * chaque tronçon (marche, bus, train, correspondance…) est conservé
//     dans `RouteResult.transitLegs` (ligne, direction, arrêts, horaires)
//     pour être détaillé dans la feuille de résultat.
//
// ⚠️ L'ancienne API REST (`/otp/routers/default/plan`) a été SUPPRIMÉE
// d'OTP en 2025 : le seul endpoint de calcul TC est `/otp/gtfs/v1`.
//
// Configuration :
//   L'URL de base est fournie par `NetworkConfig.otpBaseUrl` (l'endpoint
//   GraphQL est `NetworkConfig.otpGraphQlUrl`), surchargeable via
//   `--dart-define=STREETPHARE_OTP_URL=...`. Si OTP est indisponible ou
//   non configuré, `plan()` retourne une liste vide et l'appelant retombe
//   sur un profil piéton de rabattement (cascade habituelle du RoutingEngine).

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/network/shared_http_client.dart';
import '../../../network/network_config.dart';
import '../domain/models/route_result.dart';

/// Service de calcul d'itinéraires en transports en commun via OpenTripPlanner.
class OpenTripPlannerService {
  OpenTripPlannerService._();
  static final OpenTripPlannerService instance = OpenTripPlannerService._();

  /// Timeout HTTP — OTP peut être lent lors de la première requête.
  static const Duration _kHttpTimeout = Duration(seconds: 25);

  /// Précision de l'encodage polyline (Google/OTP) : 1e5.
  static const double _kPolylinePrecision = 1e5;

  /// Requête GraphQL (API GTFS d'OTP 2) — plan multi-paliers marche + TC.
  ///
  /// `transportModes` est volontairement omis : OTP applique par défaut
  /// `["WALK", "TRANSIT"]` (marche d'accès + tous modes TC).
  static const String kPlanQuery = r'''
query plan(
  $from: InputCoordinates!,
  $to: InputCoordinates!,
  $date: String!,
  $time: String!,
  $numItineraries: Int!
) {
  plan(
    from: $from
    to: $to
    date: $date
    time: $time
    numItineraries: $numItineraries
  ) {
    itineraries {
      startTime
      endTime
      duration
      legs {
        mode
        transitLeg
        startTime
        endTime
        duration
        distance
        from { name lat lon }
        to { name lat lon }
        legGeometry { points }
        route { shortName longName color textColor }
        trip { tripHeadsign }
        agency { name }
        intermediateStops { name lat lon }
      }
    }
  }
}
''';

  /// Vrai si une URL OTP est configurée (le service est alors actif).
  bool get isConfigured => NetworkConfig.otpBaseUrl.isNotEmpty;

  /// Calcule jusqu'à [maxItineraries] itinéraires TC entre [start] et [end].
  ///
  /// [departureTime] permet de planifier un départ à une heure donnée
  /// (défaut : maintenant).
  ///
  /// Retourne une liste vide si OTP n'est pas configuré, est injoignable ou
  /// ne trouve aucun trajet (l'appelant doit alors dégrader en piéton).
  Future<List<RouteResult>> plan({
    required LatLng start,
    required LatLng end,
    int maxItineraries = 3,
    DateTime? departureTime,
  }) async {
    if (!isConfigured) {
      if (kDebugMode) {
        debugPrint('[OTP] OpenTripPlanner non configuré — repli piéton.');
      }
      return const [];
    }

    final when = departureTime ?? DateTime.now();
    final uri = Uri.parse(NetworkConfig.otpGraphQlUrl);
    final body = jsonEncode({
      'query': kPlanQuery,
      'operationName': 'plan',
      'variables': {
        'from': {'lat': start.latitude, 'lon': start.longitude},
        'to': {'lat': end.latitude, 'lon': end.longitude},
        'date': _formatDate(when),
        'time': _formatTime(when),
        'numItineraries': maxItineraries,
      },
    });

    if (kDebugMode) {
      debugPrint('[OTP] Requête TC GraphQL → $uri');
    }

    try {
      final resp = await sharedHttpClient
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'OTPTimeout': '20000',
            },
            body: body,
          )
          .timeout(_kHttpTimeout);

      if (resp.statusCode != 200) {
        if (kDebugMode) {
          debugPrint('[OTP] ⚠ HTTP ${resp.statusCode} — repli piéton.');
        }
        return const [];
      }
      return parseGraphQlPlan(resp.body);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OTP] ❌ Échec OpenTripPlanner: $e — repli piéton.');
      }
      return const [];
    }
  }

  // ── Parsing ───────────────────────────────────────────────────────────────

  /// Parse une réponse JSON de l'API GTFS GraphQL d'OTP (`data.plan`).
  ///
  /// Exposé pour les tests unitaires. Retourne une liste vide si la réponse
  /// est vide, en erreur ou inexploitable (jamais d'exception).
  @visibleForTesting
  static List<RouteResult> parseGraphQlPlan(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return const [];

      final errors = decoded['errors'];
      if (errors is List && errors.isNotEmpty && kDebugMode) {
        final first = errors.first;
        final msg = first is Map ? (first['message'] ?? first) : first;
        debugPrint('[OTP] ⚠ Erreurs GraphQL : $msg');
      }

      final data = decoded['data'];
      final plan = data is Map<String, dynamic> ? data['plan'] : null;
      if (plan is! Map<String, dynamic>) return const [];

      final itineraries = plan['itineraries'];
      if (itineraries is! List) return const [];

      final results = <RouteResult>[];
      for (final itin in itineraries) {
        if (itin is! Map<String, dynamic>) continue;
        final route = _itineraryToRoute(itin);
        if (route != null) results.add(route);
      }
      return rankTransitFirst(results);
    } catch (e) {
      if (kDebugMode) debugPrint('[OTP] ❌ Erreur parsing plan: $e');
      return const [];
    }
  }

  /// Ordonne les itinéraires OTP : ceux qui empruntent réellement les
  /// transports en commun passent en tête (recommandé en premier), les
  /// itinéraires « tout à pied » sont relégués en alternatives. L'ordre
  /// relatif de chaque groupe est conservé (OTP les trie déjà par
  /// pertinence : heure d'arrivée / durée).
  ///
  /// Les identifiants (`otp_primary`, `otp_alt1`…) et libellés sont
  /// réattribués selon le rang final, afin que le trajet proposé garde un
  /// libellé cohérent (« 🚏 Transports : … ») et jamais « Alternative ».
  @visibleForTesting
  static List<RouteResult> rankTransitFirst(List<RouteResult> routes) {
    final withTransit = <RouteResult>[];
    final walkOnly = <RouteResult>[];
    for (final r in routes) {
      (r.hasTransit ? withTransit : walkOnly).add(r);
    }
    final ordered = [...withTransit, ...walkOnly];
    final out = <RouteResult>[];
    for (var i = 0; i < ordered.length; i++) {
      final r = ordered[i];
      final transitOnly = r.transitLegs.where((l) => !l.isWalk).toList();
      out.add(RouteResult(
        id: i == 0 ? 'otp_primary' : 'otp_alt$i',
        points: r.points,
        totalDistanceMeters: r.totalDistanceMeters,
        totalRiskScore: r.totalRiskScore,
        pois: r.pois,
        duration: r.duration,
        label: _buildLabel(i, transitOnly),
        transitLegs: r.transitLegs,
      ));
    }
    return out;
  }

  static RouteResult? _itineraryToRoute(Map<String, dynamic> itin) {
    final legs = itin['legs'];
    if (legs is! List) return null;

    final points = <LatLng>[];
    final transitLegs = <RouteTransitLeg>[];
    double distanceM = 0;

    for (final rawLeg in legs) {
      if (rawLeg is! Map<String, dynamic>) continue;
      final leg = _parseLeg(rawLeg);
      transitLegs.add(leg.info);
      distanceM += leg.info.distanceMeters;

      // Concatène la géométrie du leg en évitant les doublons de jonction.
      for (final p in leg.points) {
        if (points.isEmpty || const Distance().distance(points.last, p) > 0.5) {
          points.add(p);
        }
      }
    }

    if (points.length < 2) return null;

    // Distance de repli : si aucun leg ne fournit de distance, on mesure
    // la géométrie décodée (haversine cumulée).
    if (distanceM <= 0) {
      distanceM = _geometryDistance(points);
    }

    Duration? duration;
    final startMs = _parseEpochMillis(itin['startTime']);
    final endMs = _parseEpochMillis(itin['endTime']);
    if (startMs != null && endMs != null && endMs >= startMs) {
      duration = Duration(milliseconds: endMs - startMs);
    } else {
      final dSec = _parseDurationSeconds(itin['duration']);
      if (dSec != null) duration = Duration(seconds: dSec);
    }

    // L'identifiant et le libellé définitifs sont attribués après tri par
    // `rankTransitFirst` (les trajets en TC doivent précéder la marche seule).
    return RouteResult(
      id: '',
      points: points,
      totalDistanceMeters: distanceM,
      totalRiskScore: 0,
      pois: const [],
      duration: duration,
      label: '',
      transitLegs: transitLegs,
    );
  }

  /// Convertit un leg GraphQL en géométrie + informations d'affichage.
  static _ParsedLeg _parseLeg(Map<String, dynamic> rawLeg) {
    final mode = (rawLeg['mode'] as String? ?? 'WALK').toUpperCase();
    final isTransit = rawLeg['transitLeg'] == true ||
        (mode != 'WALK' && mode != 'BICYCLE' && mode != 'CAR');

    final from = rawLeg['from'] is Map<String, dynamic>
        ? rawLeg['from'] as Map<String, dynamic>
        : null;
    final to = rawLeg['to'] is Map<String, dynamic>
        ? rawLeg['to'] as Map<String, dynamic>
        : null;
    final route = rawLeg['route'] is Map<String, dynamic>
        ? rawLeg['route'] as Map<String, dynamic>
        : null;
    final trip = rawLeg['trip'] is Map<String, dynamic>
        ? rawLeg['trip'] as Map<String, dynamic>
        : null;
    final agency = rawLeg['agency'] is Map<String, dynamic>
        ? rawLeg['agency'] as Map<String, dynamic>
        : null;

    final shortName = _clean(route?['shortName']);
    final longName = _clean(route?['longName']);
    final lineName = shortName ?? longName;

    final startMs = _parseEpochMillis(rawLeg['startTime']);
    final endMs = _parseEpochMillis(rawLeg['endTime']);
    Duration? duration;
    if (startMs != null && endMs != null && endMs >= startMs) {
      duration = Duration(milliseconds: endMs - startMs);
    } else {
      final dSec = _parseDurationSeconds(rawLeg['duration']);
      if (dSec != null) duration = Duration(seconds: dSec);
    }

    final stops = rawLeg['intermediateStops'];
    final stopCount = isTransit ? ((stops is List ? stops.length : 0) + 1) : 0;
    final distanceMeters = (rawLeg['distance'] as num?)?.toDouble() ?? 0;

    // Arrêts intermédiaires avec position GPS (détection par position de
    // l'avant-dernier arrêt pour l'alerte de descente en navigation TC).
    final parsedStops = <RouteTransitStop>[];
    if (stops is List) {
      for (final rawStop in stops) {
        if (rawStop is! Map<String, dynamic>) continue;
        final lat = _parseDouble(rawStop['lat']);
        final lon = _parseDouble(rawStop['lon']);
        if (lat == null || lon == null) continue;
        parsedStops.add(RouteTransitStop(
          name: _clean(rawStop['name']) ?? '',
          latitude: lat,
          longitude: lon,
        ));
      }
    }

    final info = RouteTransitLeg(
      mode: mode,
      isWalk: !isTransit,
      lineName: lineName,
      headsign: _clean(trip?['tripHeadsign']),
      agencyName: _clean(agency?['name']),
      fromName: _clean(from?['name']),
      toName: _clean(to?['name']),
      departure:
          startMs == null ? null : DateTime.fromMillisecondsSinceEpoch(startMs),
      arrival:
          endMs == null ? null : DateTime.fromMillisecondsSinceEpoch(endMs),
      duration: duration,
      distanceMeters: distanceMeters,
      stopCount: stopCount,
      colorHex: _clean(route?['color']),
      stops: parsedStops,
      fromLatitude: _parseDouble(from?['lat']),
      fromLongitude: _parseDouble(from?['lon']),
      toLatitude: _parseDouble(to?['lat']),
      toLongitude: _parseDouble(to?['lon']),
    );

    return _ParsedLeg(points: _decodeLegGeometry(rawLeg), info: info);
  }

  /// Convertit une valeur JSON numérique en double fini (sinon null).
  static double? _parseDouble(dynamic value) {
    if (value is num) {
      final d = value.toDouble();
      return d.isFinite ? d : null;
    }
    return null;
  }

  /// Retourne null pour une chaîne vide / absente / sentinelle OTP.
  static String? _clean(dynamic value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed == '__unset') return null;
    return trimmed;
  }

  /// Convertit un horodatage OTP (millisecondes epoch) en entier ms.
  ///
  /// Par robustesse, accepte aussi des secondes (valeurs < 1e12).
  static int? _parseEpochMillis(dynamic value) {
    if (value is! num) return null;
    final n = value.toDouble();
    if (!n.isFinite || n <= 0) return null;
    return n < 1e12 ? (n * 1000).round() : n.round();
  }

  /// Convertit une durée OTP (secondes) en entier de secondes.
  static int? _parseDurationSeconds(dynamic value) {
    if (value is! num) return null;
    final n = value.toDouble();
    if (!n.isFinite || n < 0) return null;
    return n > 100000 ? (n / 1000).round() : n.round();
  }

  /// Décode la géométrie d'un leg, en supportant indifféremment :
  ///   1. GeoJSON `legGeometry.coordinates` ([[lon, lat], ...])
  ///   2. Polyline encodée `legGeometry.points` (chaîne Google/OTP)
  ///
  /// L'ordre de coordonnées GeoJSON est [longitude, latitude] — inversé ici.
  static List<LatLng> _decodeLegGeometry(Map<String, dynamic> leg) {
    final src = leg['legGeometry'];
    final geometry = src is Map<String, dynamic>
        ? src
        : (leg['geometry'] is Map<String, dynamic>
            ? leg['geometry'] as Map<String, dynamic>
            : null);
    if (geometry == null) return const [];

    // 1) GeoJSON LineString.
    final coords = geometry['coordinates'];
    if (coords is List) {
      final pts = <LatLng>[];
      for (final c in coords) {
        if (c is! List || c.length < 2) continue;
        final lon = (c[0] as num).toDouble();
        final lat = (c[1] as num).toDouble();
        if (lat.isFinite && lon.isFinite) pts.add(LatLng(lat, lon));
      }
      if (pts.isNotEmpty) return pts;
    }

    // 2) Polyline encodée.
    final encoded = geometry['points'];
    if (encoded is String && encoded.isNotEmpty) {
      return _decodePolyline(encoded);
    }

    return const [];
  }

  /// Décode une polyline encodée (algorithme Google, ordre lat/lon).
  static List<LatLng> _decodePolyline(String encoded) {
    final pts = <LatLng>[];
    var idx = 0;
    var lat = 0;
    var lng = 0;

    while (idx < encoded.length) {
      var shift = 0;
      var result = 0;
      var b = 0;
      do {
        b = encoded.codeUnitAt(idx++) - 63;
        result |= (b & 0x1F) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dLat = (result & 1) != 0 ? ~(result >> 1) : result >> 1;
      lat += dLat;

      shift = 0;
      result = 0;
      do {
        b = encoded.codeUnitAt(idx++) - 63;
        result |= (b & 0x1F) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dLng = (result & 1) != 0 ? ~(result >> 1) : result >> 1;
      lng += dLng;

      pts.add(LatLng(lat / _kPolylinePrecision, lng / _kPolylinePrecision));
    }
    return pts;
  }

  static double _geometryDistance(List<LatLng> points) {
    var total = 0.0;
    for (var i = 1; i < points.length; i++) {
      total += const Distance().distance(points[i - 1], points[i]);
    }
    return total;
  }

  /// Libellé lisible de l'itinéraire, selon le rang final (0 = recommandé).
  ///
  /// Pour un trajet TC : résumé des lignes empruntées (icône du mode + nom
  /// court), ex. « 🚏 Transports : 🚌 17 → 🚆 IC ». Pour un trajet « tout à
  /// pied » : libellé piéton explicite (jamais présenté comme un trajet TC).
  static String _buildLabel(int index, List<RouteTransitLeg> transitLegs) {
    if (transitLegs.isEmpty) {
      return index == 0
          ? '🚶 Itinéraire piéton (OTP)'
          : '🚶 Alternative piétonne $index';
    }
    final parts = <String>[];
    for (final leg in transitLegs) {
      final icon = _modeIcon(leg.mode);
      final name = leg.lineName;
      parts.add(name == null || name.isEmpty ? icon : '$icon $name');
    }
    final summary = parts.join(' → ');
    if (index == 0) return '🚏 Transports : $summary';
    return '🛤 Alternative TC $index : $summary';
  }

  static String _modeIcon(String mode) {
    switch (mode) {
      case 'BUS':
        return '🚌';
      case 'TRAM':
        return '🚊';
      case 'RAIL':
      case 'TRAIN':
        return '🚆';
      case 'SUBWAY':
        return '🚇';
      case 'FERRY':
        return '⛴';
      case 'GONDOLA':
      case 'FUNICULAR':
      case 'CABLE_CAR':
        return '🚡';
      default:
        return '🚍';
    }
  }

  // ── Formatage datation ────────────────────────────────────────────────────

  static String _formatDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String _formatTime(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}:'
      '${d.second.toString().padLeft(2, '0')}';
}

/// Leg GraphQL parsé : géométrie + informations d'affichage.
class _ParsedLeg {
  const _ParsedLeg({required this.points, required this.info});

  final List<LatLng> points;
  final RouteTransitLeg info;
}
