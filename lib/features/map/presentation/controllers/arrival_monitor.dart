// lib/features/map/presentation/controllers/arrival_monitor.dart
//
// Contrôleur « arrivée à destination » de l'écran carte : décide si le dernier
// fix GPS vaut une félicitation de fin de navigation, et une seule fois.
//
// Extrait de `_MapScreenState` le 30/12/2026 (audit §2.1 — palier 6). Il ne
// dépend ni de l'UI ni de `geolocator` : il reçoit une position (LatLng) et
// les caractéristiques du fix.
//
// Règles (inchangées depuis l'écran carte) :
//   * l'arrivée n'est conclue que sur un fix **fiable** à portée de la
//     destination (`isWithinArrivalRadius` : rayon 25 m, précision ≤ 40 m) ;
//   * délai de grâce [gracePeriod] (8 s) après l'acceptation de l'itinéraire :
//     évite une félicitation immédiate quand la destination était déjà à
//     portée au moment du calcul ;
//   * le dialogue de fin de navigation n'est proposé **qu'une fois** par
//     itinéraire (`promptShown`), et jamais pendant qu'il est déjà affiché
//     (`promptActive`).

import 'package:latlong2/latlong.dart';

import '../navigation_smoothing.dart';

/// Issue de l'évaluation d'arrivée pour un fix GPS.
enum ArrivalOutcome {
  /// Pas (encore) arrivé : hors rayon, fix peu fiable ou délai de grâce.
  notArrived,

  /// Arrivé, mais la félicitation a déjà été proposée (ou est en cours).
  arrived,

  /// Arrivé : proposer le dialogue de fin de navigation.
  arrivedWithPrompt,
}

/// Suit l'arrivée à destination (rayon + délai de grâce + « une seule fois »).
class ArrivalMonitor {
  ArrivalMonitor({
    this.gracePeriod = const Duration(seconds: 8),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Délai de grâce après le lancement d'un itinéraire avant de pouvoir
  /// déclencher l'arrivée.
  final Duration gracePeriod;

  final DateTime Function() _clock;

  bool _promptShown = false;

  /// `true` quand le dialogue de fin de navigation a déjà été proposé pour
  /// l'itinéraire courant.
  bool get promptShown => _promptShown;

  /// Évalue un fix GPS par rapport à [destination].
  ///
  /// [routeStartedAt] : date d'acceptation de l'itinéraire (`null` si
  /// inconnue → pas de délai de grâce). [promptActive] : `true` pendant
  /// l'affichage du dialogue de fin de navigation.
  ArrivalOutcome checkArrival({
    required LatLng position,
    required LatLng destination,
    required double accuracyMeters,
    required bool hasAccuracy,
    required DateTime? routeStartedAt,
    bool promptActive = false,
  }) {
    if (!isWithinArrivalRadius(
      position: position,
      destination: destination,
      gpsAccuracyMeters: accuracyMeters,
      hasAccuracy: hasAccuracy,
    )) {
      return ArrivalOutcome.notArrived;
    }

    if (routeStartedAt != null &&
        _clock().difference(routeStartedAt) < gracePeriod) {
      return ArrivalOutcome.notArrived;
    }

    if (_promptShown || promptActive) return ArrivalOutcome.arrived;
    _promptShown = true;
    return ArrivalOutcome.arrivedWithPrompt;
  }

  /// Autorise à nouveau la félicitation (nouvel itinéraire, navigation
  /// terminée).
  void reset() {
    _promptShown = false;
  }
}
