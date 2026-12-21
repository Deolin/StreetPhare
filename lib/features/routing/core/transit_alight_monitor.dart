// lib/features/routing/core/transit_alight_monitor.dart
//
// Moniteur de descente en navigation « transports en commun ».
//
// Pour le tronçon TC en cours (bus/tram/train), il déclenche des événements :
//   * par la POSITION : l'utilisateur atteint l'avant-dernier arrêt → il doit
//     descendre à l'arrêt suivant (alerte forte : visuel + vibration + son) ;
//   * par le TEMPS : approche de l'heure d'arrivée prévue du tronçon
//     (−20 s → 1 son + 1 vibration ; −5 s → 2 sons + 2 vibrations).
//
// Les événements sont consommés par l'écran de carte (dialogue, SnackBar,
// vibration, son paramétrable). Les tronçons TC sont suivis dans l'ordre :
// quand l'arrivée d'un tronçon est passée (correspondance ou fin de trajet),
// le moniteur passe automatiquement au tronçon TC suivant.
//
// La logique est pure (aucune dépendance UI) pour être testable.

import 'package:latlong2/latlong.dart';

import '../domain/models/route_result.dart';

/// Événements émis par [TransitAlightMonitor].
enum TransitAlightEvent {
  /// L'utilisateur atteint l'avant-dernier arrêt du tronçon : il doit
  /// descendre à l'arrêt suivant.
  penultimateStopReached,

  /// L'arrivée prévue du tronçon est dans ~20 secondes.
  arrivalIn20s,

  /// L'arrivée prévue du tronçon est imminente (~5 secondes).
  arrivalIn5s,
}

/// Événement + tronçon TC concerné.
class TransitAlightNotification {
  const TransitAlightNotification({required this.event, required this.leg});

  final TransitAlightEvent event;
  final RouteTransitLeg leg;
}

/// Détecte l'approche de la descente du tronçon TC courant (position + temps).
class TransitAlightMonitor {
  TransitAlightMonitor({
    required List<RouteTransitLeg> transitLegs,
    this.penultimateRadiusMeters = 120.0,
    this.maxGpsAccuracyMeters = 40.0,
  }) : _legs = transitLegs.where((l) => !l.isWalk).toList(growable: false);

  /// Tronçons TC (hors marche), dans l'ordre du trajet.
  final List<RouteTransitLeg> _legs;

  /// Rayon (m) autour de l'avant-dernier arrêt déclenchant l'alerte.
  final double penultimateRadiusMeters;

  /// Précision GPS (m) au-delà de laquelle la détection par position est
  /// ignorée (fix imprécis).
  final double maxGpsAccuracyMeters;

  /// Marge après l'heure d'arrivée théorique d'un tronçon avant de passer au
  /// tronçon TC suivant (correspondance ou fin de parcours).
  static const Duration legGrace = Duration(seconds: 45);

  int _index = 0;
  bool _penultimateAlerted = false;
  bool _alert20sFired = false;
  bool _alert5sFired = false;

  /// Vrai s'il reste un tronçon TC à surveiller.
  bool get hasLegs => _index < _legs.length;

  /// Tronçon TC actuellement surveillé (null si trajet TC terminé).
  RouteTransitLeg? get currentLeg => hasLegs ? _legs[_index] : null;

  /// À appeler à chaque position GPS. Retourne les événements déclenchés
  /// (éventuellement aucun).
  ///
  /// [hasAccuracy] : `false` quand l'appareil n'a pas mesuré la précision du
  /// fix (le plugin geolocator met alors `0.0` par défaut). Dans ce cas la
  /// détection **par position** est ignorée — une précision inconnue n'est
  /// jamais interprétée comme parfaite ; les alertes **temporelles** restent
  /// actives.
  List<TransitAlightNotification> update({
    required DateTime now,
    required LatLng position,
    double? gpsAccuracyMeters,
    bool hasAccuracy = true,
  }) {
    final out = <TransitAlightNotification>[];

    while (hasLegs) {
      final leg = _legs[_index];
      // Précision réelle exigée : non mesurée (`hasAccuracy == false`),
      // absente, non finie ou ≤ 0 = inconnue → jamais jugée parfaite.
      final accurate = hasAccuracy &&
          gpsAccuracyMeters != null &&
          gpsAccuracyMeters.isFinite &&
          gpsAccuracyMeters > 0 &&
          gpsAccuracyMeters <= maxGpsAccuracyMeters;

      // ── 1) Position : avant-dernier arrêt ─────────────────────────────
      if (!_penultimateAlerted && accurate) {
        final penultimate = leg.penultimateStop;
        if (penultimate != null &&
            const Distance().distance(position, penultimate.latLng) <=
                penultimateRadiusMeters) {
          _penultimateAlerted = true;
          out.add(TransitAlightNotification(
            event: TransitAlightEvent.penultimateStopReached,
            leg: leg,
          ));
        }
      }

      // ── 2) Temps : approche de l'arrivée prévue ───────────────────────
      final arrival = leg.arrival;
      if (arrival != null) {
        final remaining = arrival.difference(now).inSeconds;
        if (!_alert5sFired && remaining <= 5 && remaining > -10) {
          _alert5sFired = true;
          out.add(TransitAlightNotification(
            event: TransitAlightEvent.arrivalIn5s,
            leg: leg,
          ));
        } else if (!_alert20sFired && remaining <= 20 && remaining > 5) {
          _alert20sFired = true;
          out.add(TransitAlightNotification(
            event: TransitAlightEvent.arrivalIn20s,
            leg: leg,
          ));
        }
      }

      // ── 3) Fin du tronçon → tronçon TC suivant ────────────────────────
      final bool legDone;
      if (arrival != null) {
        legDone = now.isAfter(arrival.add(legGrace));
      } else {
        // Sans horaire : on considère le tronçon terminé quand l'alerte
        // avant-dernier arrêt a eu lieu et qu'on s'est éloigné de l'arrêt
        // de descente.
        final alight = leg.alightingStop;
        legDone = _penultimateAlerted &&
            (alight == null ||
                const Distance().distance(position, alight.latLng) > 150);
      }
      if (!legDone) break;
      _advanceLeg();
    }

    return out;
  }

  void _advanceLeg() {
    _index++;
    _penultimateAlerted = false;
    _alert20sFired = false;
    _alert5sFired = false;
  }
}
