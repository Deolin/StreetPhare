// lib/features/map/presentation/controllers/gps_reliability_monitor.dart
//
// Contrôleur « fiabilité de la position GPS » de l'écran carte.
//
// Extrait de `_MapScreenState` le 30/12/2026 (audit §2.1 — palier 4). Il ne
// dépend ni de l'UI ni de `geolocator` : il prend les caractéristiques d'un
// fix (précision + drapeau `hasAccuracy`) et expose l'état « position peu
// fiable » de la carte.
//
// Règles (inchangées depuis l'écran carte) :
//   * un fix est peu fiable quand la précision est inconnue
//     (`hasAccuracy == false` → le plugin geolocator met `0.0` par défaut),
//     non finie, ≤ 0, ou > [maxAccuracyMeters] (40 m) ;
//   * l'alerte n'est déclenchée qu'après [confirmFixes] fixes peu fiables
//     consécutifs (hystérésis : pas de clignotement sur un fix isolé) ;
//   * une fois l'état établi, l'alerte n'est réaffichée qu'au plus une fois
//     par [warnCooldown] tant que la situation persiste (anti-spam) ;
//   * un fix fiable lève l'état (et l'alerte repart de zéro à la prochaine
//     dégradation).

import 'package:flutter/foundation.dart';

import '../navigation_smoothing.dart';

/// Issue de l'enregistrement d'un fix GPS ([GpsReliabilityMonitor.registerFix]).
enum GpsReliabilityEvent {
  /// Fix fiable, état inchangé : rien à faire.
  reliable,

  /// Fix fiable : l'état « position peu fiable » vient d'être levé.
  recovered,

  /// Fix peu fiable isolé : en attente du fix de confirmation.
  pending,

  /// Fix peu fiable confirmé, mais aucune (nouvelle) alerte à montrer
  /// (déjà affichée dans la fenêtre anti-spam).
  throttled,

  /// Fix peu fiable : afficher l'avertissement utilisateur.
  warn,
}

/// Suit la fiabilité de la position GPS courante (état « position peu fiable »)
/// et décide quand l'utilisateur doit être averti.
class GpsReliabilityMonitor extends ChangeNotifier {
  GpsReliabilityMonitor({
    this.confirmFixes = 2,
    this.warnCooldown = const Duration(seconds: 60),
    double maxAccuracyMeters = kMaxTrustedAccuracyMeters,
    DateTime Function()? clock,
  })  : _maxAccuracyMeters = maxAccuracyMeters,
        _clock = clock ?? DateTime.now;

  /// Nombre de fixes peu fiables consécutifs avant de prévenir l'utilisateur
  /// (évite un clignotement sur un fix isolé / bruité).
  final int confirmFixes;

  /// Intervalle minimal entre deux avertissements tant que la situation
  /// persiste (anti-spam).
  final Duration warnCooldown;

  final double _maxAccuracyMeters;
  final DateTime Function() _clock;

  bool _unreliable = false;
  double? _accuracyMeters;
  int _streak = 0;
  DateTime? _lastWarnAt;

  /// Vrai quand la position GPS courante est jugée peu fiable : la navigation
  /// (écart de route, arrivée, alerte de descente TC) est suspendue et
  /// l'utilisateur est prévenu du risque d'erreur.
  bool get unreliable => _unreliable;

  /// Précision (m) du dernier fix peu fiable (`null` si non mesurée).
  double? get accuracyMeters => _accuracyMeters;

  /// Fixes peu fiables consécutifs (hystérésis de l'alerte).
  int get streak => _streak;

  /// Enregistre un fix GPS et renvoie l'événement correspondant.
  ///
  /// [accuracyMeters] et [hasAccuracy] viennent tels quels du plugin de
  /// géolocalisation (`Position.accuracy` / `Position.hasAccuracy`).
  GpsReliabilityEvent registerFix({
    required double accuracyMeters,
    required bool hasAccuracy,
  }) {
    final reliable = isGpsAccuracyReliable(
      gpsAccuracyMeters: accuracyMeters,
      hasAccuracy: hasAccuracy,
      maxAccuracyMeters: _maxAccuracyMeters,
    );

    if (reliable) {
      _streak = 0;
      if (!_unreliable) return GpsReliabilityEvent.reliable;
      _unreliable = false;
      _accuracyMeters = null;
      notifyListeners();
      return GpsReliabilityEvent.recovered;
    }

    _streak++;
    final accuracyKnown =
        hasAccuracy && accuracyMeters.isFinite && accuracyMeters > 0;
    _accuracyMeters = accuracyKnown ? accuracyMeters : null;

    final wasUnreliable = _unreliable;
    if (!wasUnreliable && _streak < confirmFixes) {
      // Attend un 2e fix peu fiable avant de prévenir l'utilisateur.
      return GpsReliabilityEvent.pending;
    }
    if (!wasUnreliable) {
      _unreliable = true;
      notifyListeners();
    }

    final now = _clock();
    final cooldownOk =
        _lastWarnAt == null || now.difference(_lastWarnAt!) >= warnCooldown;
    if (wasUnreliable && !cooldownOk) return GpsReliabilityEvent.throttled;

    _lastWarnAt = now;
    return GpsReliabilityEvent.warn;
  }

  /// Remet l'état à zéro (nouvelle session GPS, arrêt du suivi…).
  void reset() {
    if (!_unreliable && _accuracyMeters == null && _streak == 0) return;
    _unreliable = false;
    _accuracyMeters = null;
    _streak = 0;
    _lastWarnAt = null;
    notifyListeners();
  }
}
