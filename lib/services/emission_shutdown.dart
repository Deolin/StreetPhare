// lib/services/emission_shutdown.dart
//
// Coupure de TOUTES les émissions réseau de l'application.
//
// Deux dispositifs de protection s'appuient dessus :
//   - le **kill switch** (version obsolète) : le splash coupe le réseau avant
//     de laisser l'utilisateur sur le dialogue de mise à jour bloquant ;
//   - l'**effacement d'urgence** (mode PANIC) : `EmergencyWipeService` coupe le
//     réseau après avoir effacé les données personnelles.
//
// Chaque arrêt est isolé : un service non démarré, déjà arrêté ou en échec ne
// doit ni empêcher les autres de s'arrêter, ni lever.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../features/bug_report/presentation/bug_report_service.dart';
import '../features/events/presentation/event_manager.dart';
import '../features/geofencing/presentation/geofencing_service.dart';
import '../features/geofencing/presentation/proximity_validation_service.dart';
import '../features/messaging/presentation/hive_messaging_service.dart';
import '../network/network_coordinator.dart';
import '../network/server_heartbeat_service.dart';
import 'connectivity_service.dart';

/// Callback d'erreur : [service] est le libellé du service concerné.
typedef EmissionStopError = void Function(String service, Object error);

/// Coupe toutes les émissions réseau de l'application et retourne la liste des
/// services effectivement arrêtés (utile aux tests et aux journaux).
///
/// Ordre : d'abord le cœur réseau (maillage P2P + relais WebSocket + failover),
/// puis les services qui émettent périodiquement (heartbeat, messagerie,
/// géorepérage, validation de proximité, événements, rapports de bug,
/// connectivité).
Future<List<String>> stopAllEmissions({EmissionStopError? onError}) async {
  final stopped = <String>[];

  Future<void> stop(String label, FutureOr<void> Function() action) async {
    try {
      await action();
      stopped.add(label);
    } catch (e) {
      if (onError != null) {
        onError(label, e);
      } else {
        debugPrint('[EmissionShutdown] arrêt « $label » impossible : $e');
      }
    }
  }

  await stop('coordinateur réseau', () {
    return NetworkCoordinator.instance.dispose();
  });
  await stop('heartbeat serveur', () {
    ServerHeartbeatService.instance.stop();
  });
  await stop('messagerie P2P', () {
    HiveMessagingService.instance.stop();
  });
  await stop('géorepérage', () {
    GeofencingService.instance.stop();
  });
  await stop('validation de proximité', () {
    return ProximityValidationService.instance.dispose();
  });
  await stop('événements', () {
    EventManager.instance.stop();
  });
  await stop('rapports de bug', () {
    BugReportService.instance.stop();
  });
  await stop('connectivité', () {
    ConnectivityService.instance.dispose();
  });

  debugPrint('[EmissionShutdown] ${stopped.length} service(s) arrêté(s) : '
      '${stopped.join(', ')}');
  return stopped;
}
