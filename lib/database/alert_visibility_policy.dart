// lib/database/alert_visibility_policy.dart
//
// Politique de VISIBILITÉ d'une alerte sur la carte générale.
//
// Règle métier (Phase 2 - "Intelligence StreetPhare") :
//   Un point d'alerte ne s'affiche sur la carte que s'il cumule
//   AU MOINS 3 signalements / votes ACTIFS (de moins de 24h) ou
//   s'il a été validé collectivement. S'il tombe en dessous de
//   3 signalements/votes actifs, le marqueur disparaît.
//
// Cette politique se combine avec la politique de TTL (lib/database/
// alert_ttl_policy.dart) : un signalement "actif" est un signalement
// dont le TTL "Phase 2" n'est pas encore expiré. La fenêtre de
// 24h reste la limite dure (RGPD) pour la persistance en BDD locale.

import '../core/models/alert_model.dart';
import 'alert_ttl_policy.dart';

/// Politique de visibilité (filtrage 3-votes + TTL).
class AlertVisibilityPolicy {
  AlertVisibilityPolicy._();

  /// Nombre minimum de confirmations distinctes pour qu'une alerte
  /// apparaisse sur la carte générale.
  static int minConfirmationsToShow = 3;

  /// Seuil minimum d'utilisateurs proches requis pour déclencher et afficher
  /// une alerte de densité de foule (par défaut 25 utilisateurs, configurable).
  /// Corrige le bug où l'alerte de densité se déclenchait à tort dès 2 utilisateurs.
  static int minCrowdDensityThreshold = const int.fromEnvironment(
    'STREETPHARE_DENSITY_THRESHOLD',
    defaultValue: 25,
  );

  /// Permet de reconfigurer dynamiquement le seuil de densité de foule (ex: 20 à 50).
  static void setMinCrowdDensityThreshold(int threshold) {
    if (threshold >= 5) {
      minCrowdDensityThreshold = threshold;
    }
  }

  /// Indique si une alerte doit être visible sur la carte
  /// (carte générale) en appliquant les deux règles :
  ///   1. Au moins [minConfirmationsToShow] confirmations ACTIVES
  ///      (TTL Phase 2 non expiré).
  ///   2. OU statut `validated` par consensus.
  ///   3. Pour une alerte de type `density`, la valeur de densité doit
  ///      impérativement atteindre [minCrowdDensityThreshold] (≥ 25 par défaut).
  static bool isVisible(Alert alert, {DateTime? now}) {
    if (alert.type == AlertType.density) {
      return (alert.densityValue ?? 0) >= minCrowdDensityThreshold;
    }

    // Règle 1 : consensus collectif atteint (côté serveur ou éclaireur).
    if (alert.status == AlertStatus.active ||
        alert.status == AlertStatus.validated) {
      return true;
    }
    if (alert.isValidatedByConsensus) return true;

    // Règle 2 : seuil de 3 votes atteint.
    if (alert.confirmations.length >= minConfirmationsToShow) {
      return true;
    }

    return false;
  }

  /// Filtre une liste d'alertes pour ne garder que celles qui
  /// doivent être visibles.
  static List<Alert> filterVisible(Iterable<Alert> alerts, {DateTime? now}) {
    return alerts
        .where((a) => !a.isExpired(now)) // RGPD 24h hard
        .where((a) => AlertTtlPolicy.isAlertAlive(a, now: now))
        .where((a) => !AlertTtlPolicy.isPendingExpired(a,
            now: now)) // durée d'affichage pending
        .where((a) => isVisible(a, now: now))
        .toList();
  }

  /// Filtre les alertes à ÉVITER lors du routage.
  ///
  /// Contrairement à [filterVisible] (carte générale), on n'applique PAS
  /// le TTL court « Phase 2 » ([AlertTtlPolicy.isAlertAlive]) : un danger
  /// reste évité tant qu'il est visible sur la carte (statut actif ou
  /// consensus atteint), dans la limite stricte du TTL RGPD 24h.
  /// Cela garantit la cohérence entre les marqueurs affichés et les
  /// zones évitées par le moteur de routage.
  static List<Alert> filterAvoidable(Iterable<Alert> alerts, {DateTime? now}) {
    return alerts
        .where((a) => !a.isExpired(now))
        .where((a) => isVisible(a, now: now))
        .toList();
  }
}
