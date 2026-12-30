// lib/features/map/presentation/event_layer_signature.dart
//
// Signature de mémoïsation des couches « événements » de la carte.
//
// Extrait de `_MapScreenState` le 30/12/2026 (audit §2.1 — palier 7) : la
// construction de la géométrie des événements (décodage GeoJSON, recherche de
// segments, marqueurs détaillés) est coûteuse et n'est refaite que lorsque
// cette signature change. La fonction est **pure** (aucun accès à l'état) et
// donc testable : si elle « oubliait » un paramètre, la carte garderait des
// tracés obsolètes.
//
// Ce que la signature capture, pour chaque événement :
//   * la langue (les libellés traduits font partie des couches) ;
//   * le code et l'identité de l'instance (un rechargement recrée l'objet) ;
//   * la visibilité du tracé (`now >= visibleAt`) ;
//   * l'étape active (`activeStepIndex` : dépend de l'heure ET de la position
//     GPS de l'utilisateur), ou `-1` si le tracé n'est pas encore visible.

import 'package:latlong2/latlong.dart';

import '../../events/domain/models/event_model.dart';

/// Signature peu coûteuse des couches événements (voir le fichier pour le
/// détail de ce qui est capturé).
String computeEventGeometrySignature({
  required String localeCode,
  required List<EventModel> events,
  required DateTime now,
  LatLng? userLatLng,
}) {
  final sb = StringBuffer()
    ..write(localeCode)
    ..write('#');
  for (final e in events) {
    final visible = e.isRouteVisible(now);
    sb
      ..write(e.code)
      ..write('|')
      ..write(identityHashCode(e))
      ..write('|')
      ..write(visible ? '1' : '0')
      ..write('|')
      ..write(visible && e.waypoints.isNotEmpty
          ? e.activeStepIndex(now: now, userPos: userLatLng)
          : -1)
      ..write(';');
  }
  return sb.toString();
}
