// lib/services/emergency_wipe_service.dart
//
// EFFACEMENT D'URGENCE (« kill switch PANIC »).
//
// Objectif : en cas d'arrestation ou de saisie de l'appareil, ne laisser AUCUNE
// information permettant de remonter à l'utilisateur ou à ses proches :
//   - contacts d'urgence PANIC (noms + numéros de téléphone réels) ;
//   - groupe de confiance : alias, ID fixes, positions, photos des amis ;
//   - pseudo + photo de profil partagés, ID fixe local (roté) ;
//   - messages P2P (Hive), outbox persistée, fils temporaires, blocages ;
//   - alertes locales, file d'attente du maillage, rapports de bug ;
//   - journal de debug local (adresses serveur, identifiants) ;
//   - dernier point utilisateur mémorisé (latitude/longitude).
//
// Deux déclencheurs :
//   1. **Bouton PANIC** (`MapScreen._triggerPanic`) → `wipe()` sans couper le
//      réseau : l'alerte doit encore partir (SMS aux contacts + diffusion
//      maillage). Les numéros sont lus AVANT l'effacement par l'appelant.
//   2. **Paramètres → Effacement d'urgence** → `wipe(stopNetwork: true)` :
//      efface PUIS coupe toutes les émissions ; l'identité éphémère (UUID)
//      n'étant jamais persistée, le prochain lancement repart d'une identité
//      neuve.
//
// Chaque étape est isolée : une étape en échec n'empêche pas les suivantes et
// le rapport d'exécution est retourné à l'appelant.

import 'package:flutter/foundation.dart';

import '../database/hive_alert_database.dart';
import '../debug/client_debug_logger.dart';
import '../features/bug_report/presentation/bug_report_database.dart';
import '../features/messaging/presentation/hive_messaging_service.dart';
import '../features/settings/data/app_preferences_store.dart';
import '../features/settings/data/panic_contact_store.dart';
import '../features/trust_group/presentation/trust_group_photo_store.dart';
import '../features/trust_group/presentation/trust_group_service.dart';
import '../network/mesh_outbox.dart';
import 'emission_shutdown.dart';

/// Une étape d'effacement : un libellé lisible + l'action à exécuter.
@immutable
class EmergencyWipeStep {
  const EmergencyWipeStep(this.label, this.run);

  /// Libellé de l'étape (rapport d'exécution, journaux).
  final String label;

  /// Action d'effacement.
  final Future<void> Function() run;
}

/// Compte rendu d'un effacement d'urgence.
@immutable
class EmergencyWipeReport {
  const EmergencyWipeReport({
    required this.wiped,
    required this.failed,
    required this.networkStopped,
  });

  /// Étapes exécutées avec succès (libellés).
  final List<String> wiped;

  /// Étapes en échec : libellé → exception.
  final Map<String, Object> failed;

  /// Services réseau arrêtés (vide si `stopNetwork` était `false`).
  final List<String> networkStopped;

  /// Vrai si toutes les étapes ont réussi.
  bool get isComplete => failed.isEmpty;

  @override
  String toString() => 'EmergencyWipeReport('
      'wiped: ${wiped.length}, failed: ${failed.length}, '
      'networkStopped: ${networkStopped.length})';
}

/// Callback de coupure réseau (injectable pour les tests).
typedef EmissionStop = Future<List<String>> Function();

/// Orchestrateur de l'effacement d'urgence (voir l'en-tête du fichier).
class EmergencyWipeService {
  EmergencyWipeService._({
    required List<EmergencyWipeStep> steps,
    EmissionStop? stopEmissions,
  })  : _steps = steps,
        _stopEmissions = stopEmissions ?? stopAllEmissions;

  /// Instance isolée pour les tests (étapes et coupure réseau injectées).
  @visibleForTesting
  EmergencyWipeService.forTesting({
    required List<EmergencyWipeStep> steps,
    EmissionStop? stopEmissions,
  }) : this._(steps: steps, stopEmissions: stopEmissions);

  /// Instance de production (toutes les données personnelles + amis).
  static final EmergencyWipeService instance =
      EmergencyWipeService._(steps: _defaultSteps());

  final List<EmergencyWipeStep> _steps;
  final EmissionStop _stopEmissions;

  /// Libellés des étapes configurées (documentation / tests).
  @visibleForTesting
  List<String> get stepLabels => _steps.map((s) => s.label).toList();

  /// Exécute l'effacement d'urgence.
  ///
  /// [stopNetwork] : `true` coupe en plus toutes les émissions réseau
  /// (`stopAllEmissions`). À `false` (bouton PANIC), le réseau reste actif le
  /// temps d'émettre l'alerte.
  Future<EmergencyWipeReport> wipe({bool stopNetwork = false}) async {
    final wiped = <String>[];
    final failed = <String, Object>{};

    for (final step in _steps) {
      try {
        await step.run();
        wiped.add(step.label);
      } catch (e) {
        failed[step.label] = e;
        debugPrint('[EmergencyWipe] étape « ${step.label} » en échec : $e');
      }
    }

    var networkStopped = const <String>[];
    if (stopNetwork) {
      networkStopped = await _stopEmissions();
    }

    debugPrint('[EmergencyWipe] terminé — ${wiped.length} étape(s) effacée(s), '
        '${failed.length} échec(s)'
        '${stopNetwork ? ', ${networkStopped.length} service(s) coupé(s)' : ''}');

    return EmergencyWipeReport(
      wiped: wiped,
      failed: failed,
      networkStopped: networkStopped,
    );
  }
}

/// Étapes par défaut, de la donnée la plus sensible à la moins sensible.
List<EmergencyWipeStep> _defaultSteps() => <EmergencyWipeStep>[
      EmergencyWipeStep(
        'contacts d\'urgence PANIC',
        () => PanicContactStore.instance.clear(),
      ),
      EmergencyWipeStep(
        'groupe de confiance (amis, positions, photos)',
        () => TrustGroupService.instance.panicWipe(),
      ),
      EmergencyWipeStep(
        'pseudo et photo de profil',
        () async {
          // La photo d'abord : sa suppression ne doit pas dépendre de la
          // diffusion du profil (`setAlias` → `broadcastMyProfile`), qui peut
          // échouer si le réseau n'est pas prêt.
          await TrustGroupPhotoStore.instance.deleteProfilePhoto();
          try {
            await TrustGroupService.instance.setAlias('Ami');
          } catch (e) {
            debugPrint('[EmergencyWipe] reset du pseudo impossible : $e');
          }
        },
      ),
      EmergencyWipeStep(
        'messages P2P (fils, blocages, outbox)',
        () => HiveMessagingService.instance.wipeAll(),
      ),
      EmergencyWipeStep(
        'alertes locales',
        () => HiveAlertDatabase.instance.clearAll(),
      ),
      EmergencyWipeStep(
        'file d\'attente du maillage',
        () => MeshOutbox.instance.clearAll(),
      ),
      EmergencyWipeStep(
        'rapports de bug en attente',
        () => BugReportDatabase.instance.clearAll(),
      ),
      EmergencyWipeStep(
        'journal de debug local',
        () => ClientDebugLogger.instance.wipe(),
      ),
      EmergencyWipeStep(
        'point utilisateur mémorisé',
        () => AppPreferencesStore.instance.clearUserPoint(),
      ),
    ];
