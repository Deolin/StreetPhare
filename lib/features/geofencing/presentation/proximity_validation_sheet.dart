// lib/features/geofencing/presentation/proximity_validation_sheet.dart
//
// Feuille d'ancrage (BottomSheet) affichée à l'utilisateur quand
// il entre dans un rayon de proximité d'un signalement actif.
//
// Contenu :
//   * Type de danger détecté + icône
//   * Distance à laquelle il a été détecté
//   * Deux boutons d'action : [OUI] (valider, allonge le TTL)
//     et [NON] (invalider, supprime le marqueur).
//
// Cette feuille est affichée par `MapScreen` à chaque `GeofenceEvent`
// filtré (anti-spam 5 min géré par `ProximityValidationService`).

import 'package:material_ui/material_ui.dart';

import '../../../core/models/alert_model.dart';
import '../../../core/theme/streetphare_theme.dart';
import '../../../database/alert_ttl_policy.dart';
import '../domain/models/geofence_event.dart';
import 'proximity_validation_service.dart';

class ProximityValidationSheet extends StatelessWidget {
  const ProximityValidationSheet({super.key, required this.event});

  final GeofenceEvent event;

  /// Affiche la feuille d'ancrage modale et renvoie le vote :
  ///   * `true`  → OUI
  ///   * `false` → NON
  ///   * `null`  → fermé sans voter (croix, « Fermer sans voter », glissement
  ///     vers le bas, tap hors de la feuille ou bouton retour)
  static Future<bool?> show(BuildContext context, GeofenceEvent event) {
    return showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      // Fermeture libre : aucun vote n'est enregistré si l'utilisateur
      // choisit de ne pas intervenir.
      isDismissible: true,
      enableDrag: true,
      builder: (_) => ProximityValidationSheet(event: event),
    );
  }

  String _labelForType(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return 'un barrage';
      case AlertType.casseurs:
        return 'un rassemblement à risque';
      case AlertType.danger:
        return 'un danger / accident';
      case AlertType.policiers:
        return 'un contrôle de police';
      case AlertType.autopompes:
        return 'des autopompes';
      case AlertType.gazLacrymogenes:
        return 'des gaz lacrymogènes';
      case AlertType.filtre:
        return 'un filtre';
      case AlertType.panic:
        return 'une alerte panic';
      case AlertType.dangerCollectif:
        return 'une alerte panic collective';
      case AlertType.density:
        return 'un rapport de densité Bluetooth';
      case AlertType.autre:
        return 'un danger';
    }
  }

  IconData _iconForType(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return Icons.block;
      case AlertType.casseurs:
        return Icons.groups;
      case AlertType.danger:
        return Icons.warning_amber;
      case AlertType.policiers:
        return Icons.local_police;
      case AlertType.autopompes:
        return Icons.fire_truck;
      case AlertType.gazLacrymogenes:
        return Icons.air;
      case AlertType.filtre:
        return Icons.filter_alt;
      case AlertType.panic:
        return Icons.emergency;
      case AlertType.dangerCollectif:
        return Icons.campaign;
      case AlertType.density:
        return Icons.bolt;
      case AlertType.autre:
        return Icons.error_outline;
    }
  }

  Color _colorForType(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return const Color(0xFFE53935);
      case AlertType.casseurs:
        return const Color(0xFF7B1FA2);
      case AlertType.danger:
        return const Color(0xFFFF6F00);
      case AlertType.policiers:
        return const Color(0xFF3F51B5);
      case AlertType.autopompes:
        return const Color(0xFFE65100);
      case AlertType.gazLacrymogenes:
        return const Color(0xFFCDDC39);
      case AlertType.filtre:
        return const Color(0xFF00695C);
      case AlertType.panic:
        return const Color(0xFFBF360C);
      case AlertType.dangerCollectif:
        return const Color(0xFFE53935);
      case AlertType.density:
        return const Color(0xFFFFB300);
      case AlertType.autre:
        return const Color(0xFF607D8B);
    }
  }

  String _reasonBannerText() {
    switch (event.reason) {
      case ValidationTriggerReason.contradictoryReport:
        final otherLabel = event.conflictingAlertType != null
            ? ' (${_labelForType(event.conflictingAlertType!)})'
            : '';
        return '⚡ Signalement contradictoire émis au même endroit$otherLabel — Arbitrage requis';
      case ValidationTriggerReason.staleNoVote5Min:
        return '⏱ Aucun vote enregistré depuis plus de 5 min — Vérification requise';
      case ValidationTriggerReason.proximityEntry:
        return '📍 Signalement détecté à proximité';
    }
  }

  @override
  Widget build(BuildContext context) {
    final alert = event.alert;
    final color = _colorForType(alert.type);
    final expiry = AlertTtlPolicy.expiryInstant(alert);
    final remaining = expiry.difference(DateTime.now().toUtc());

    return Container(
      decoration: BoxDecoration(
        color: StreetPhareTheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Poignée centrée + croix de fermeture à droite.
            // Fermer la feuille (croix, glissement, tap extérieur, retour) ne
            // vote PAS : `pop()` sans résultat → `showAndProcessProximityVote`
            // renvoie `null` et n'appelle ni `castYes` ni `castNo`.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  const SizedBox(width: 48),
                  Expanded(
                    child: Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: StreetPhareTheme.textSecondary
                              .withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Fermer sans voter',
                    icon: Icon(Icons.close,
                        color: StreetPhareTheme.textSecondary),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            // Bandeau de raison dynamique (inactivité 5 min / conflit / proximité)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: color.withValues(alpha: 0.5)),
                ),
                child: Text(
                  _reasonBannerText(),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: StreetPhareTheme.primary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            // Icône
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.2),
                shape: BoxShape.circle,
                border: Border.all(color: color, width: 2),
              ),
              child: Icon(_iconForType(alert.type), color: color, size: 32),
            ),
            const SizedBox(height: 12),
            // Question principale — formulation exacte requise
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Le danger est-il toujours présent ?',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: StreetPhareTheme.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                '${_labelForType(alert.type)[0].toUpperCase()}${_labelForType(alert.type).substring(1)} signalé${alert.type == AlertType.barrage || alert.type == AlertType.policiers ? '' : 'e'} à ${event.distanceMeters.toStringAsFixed(0)} m.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: StreetPhareTheme.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Détecté à ${event.distanceMeters.toStringAsFixed(0)} m. '
                'Disparaît dans ${remaining.inMinutes + 1} min.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: StreetPhareTheme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
            const SizedBox(height: 20),
            // Boutons
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).pop(false),
                      icon: Icon(Icons.close, color: StreetPhareTheme.danger),
                      label: Text(
                        'Non, disparu',
                        style: TextStyle(
                          color: StreetPhareTheme.danger,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                          color: StreetPhareTheme.danger,
                          width: 2,
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => Navigator.of(context).pop(true),
                      icon: const Icon(Icons.check, color: Colors.black),
                      label: const Text(
                        'Oui, toujours là',
                        style: TextStyle(
                          color: Colors.black,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: StreetPhareTheme.primary,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(
                'Fermer sans voter',
                style: TextStyle(color: StreetPhareTheme.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Helper qui combine l'affichage de la feuille et le traitement
/// du vote via `ProximityValidationService`. Retourne un
/// `Future<bool?>` (`true` = OUI, `false` = NON, `null` = ignoré).
Future<bool?> showAndProcessProximityVote(
  BuildContext context,
  GeofenceEvent event,
) async {
  final result = await ProximityValidationSheet.show(
    context,
    event,
  );
  if (result == true) {
    await ProximityValidationService.instance.castYes(event);
    return true;
  } else if (result == false) {
    await ProximityValidationService.instance.castNo(event);
    return false;
  }
  return null;
}
