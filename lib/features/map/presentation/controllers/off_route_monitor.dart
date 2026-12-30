// lib/features/map/presentation/controllers/off_route_monitor.dart
//
// Contrôleur « écart au tracé » de l'écran carte : décide QUAND solliciter
// l'utilisateur après une sortie d'itinéraire.
//
// Extrait de `_MapScreenState` le 30/12/2026 (audit §2.1 — palier 5). Il ne
// dépend ni de l'UI ni de `geolocator` : il reçoit le verdict d'un fix GPS
// (hors itinéraire ou non) et expose l'état du debounce.
//
// Règles (inchangées depuis l'écran carte) :
//   * l'écart doit **persister** : au moins [confirmDelay] (4 s) ET
//     [minConsecutiveFixes] fixes GPS réels consécutifs (jamais sur une
//     position extrapolée entre deux fixes) ;
//   * une fois l'utilisateur sollicité, la détection est **désarmée** jusqu'à
//     ce qu'il revienne sur le tracé (`armed == false`) ;
//   * au plus une sollicitation par [promptCooldown] (45 s, anti-spam) ;
//   * un fix ignoré (imprécis / trop ancien) ou un trou de signal (> 4 s) ne
//     doit ni déclencher ni réarmer la détection : seul le debounce repart
//     de zéro (`clearDebounce`).

import '../navigation_smoothing.dart';

/// Suit l'écart au tracé (debounce + armement + anti-spam).
class OffRouteMonitor {
  OffRouteMonitor({
    this.confirmDelay = const Duration(seconds: 4),
    this.promptCooldown = const Duration(seconds: 45),
    this.minConsecutiveFixes = kOffRouteMinConsecutiveFixes,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Durée minimale pendant laquelle l'écart doit persister avant de
  /// solliciter l'utilisateur.
  final Duration confirmDelay;

  /// Intervalle minimal entre deux sollicitations (anti-spam).
  final Duration promptCooldown;

  /// Nombre minimal de fixes GPS consécutifs hors itinéraire.
  final int minConsecutiveFixes;

  final DateTime Function() _clock;

  bool _armed = true;
  DateTime? _since;
  int _consecutiveFixes = 0;
  DateTime? _lastPromptAt;

  /// `true` quand la détection attend un retour sur le tracé avant de pouvoir
  /// re-signaler un écart.
  bool get armed => _armed;

  /// Fixes GPS consécutifs constatés hors itinéraire.
  int get consecutiveFixes => _consecutiveFixes;

  /// Enregistre le verdict d'un fix GPS et renvoie `true` quand il faut
  /// **solliciter l'utilisateur** (recalcul automatique en voiture, demande
  /// d'itinéraire sinon).
  ///
  /// * [offRoute] == `null` : fix ignoré (précision insuffisante ou fix trop
  ///   ancien) → debounce remis à zéro, armement conservé ;
  /// * `true` : écart au tracé → debounce + confirmation + cooldown ;
  /// * `false` : de retour sur le tracé → réarmement et debounce remis à zéro.
  ///
  /// [promptActive] (`true` pendant l'affichage du dialogue « hors
  /// itinéraire ») et [recalculating] (un recalcul est déjà en cours)
  /// bloquent la sollicitation sans perdre l'état du debounce.
  bool registerFix({
    required bool? offRoute,
    bool promptActive = false,
    bool recalculating = false,
  }) {
    if (offRoute == null) {
      clearDebounce();
      return false;
    }
    if (!offRoute) {
      rearm();
      return false;
    }

    _consecutiveFixes++;
    final now = _clock();
    _since ??= now;
    final confirmed = now.difference(_since!) >= confirmDelay &&
        _consecutiveFixes >= minConsecutiveFixes;
    final cooldownOk = _lastPromptAt == null ||
        now.difference(_lastPromptAt!) >= promptCooldown;
    if (!_armed || !confirmed || !cooldownOk || promptActive || recalculating) {
      return false;
    }

    _armed = false;
    _lastPromptAt = now;
    return true;
  }

  /// Remet le debounce à zéro sans toucher à l'armement (trou de signal GPS).
  void clearDebounce() {
    _since = null;
    _consecutiveFixes = 0;
  }

  /// Réarme la détection et remet le debounce à zéro (retour sur le tracé,
  /// tracé supprimé, suivi arrêté).
  void rearm() {
    _armed = true;
    clearDebounce();
  }

  /// Réinitialise tout, y compris le cooldown (nouvelle navigation, arrivée
  /// confirmée).
  void reset() {
    rearm();
    _lastPromptAt = null;
  }
}
