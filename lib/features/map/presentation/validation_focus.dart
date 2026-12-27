// lib/features/map/presentation/validation_focus.dart
//
// Règle de zoom pour le centrage sur un signalement à confirmer.
//
// Lors d'une demande de confirmation (`GeofenceEvent`), la carte est centrée
// sur le signalement concerné. Pour qu'il soit bien visible et **jamais
// confondu avec un signalement voisin**, le zoom augmente à mesure qu'un autre
// signalement se trouve près de la cible.

import 'package:latlong2/latlong.dart';

/// Zoom par défaut quand aucun autre signalement n'est proche.
const double kValidationDefaultZoom = 18.0;

/// Zoom maximal quand un autre signalement est très proche
/// (≤ [kValidationVeryCloseMeters]).
const double kValidationMaxZoom = 20.0;

/// Distances (en mètres) au signalement le plus proche faisant changer le
/// palier de zoom.
const double kValidationVeryCloseMeters = 15.0;
const double kValidationCloseMeters = 30.0;
const double kValidationNearMeters = 60.0;
const double kValidationFarMeters = 120.0;

const Distance _distance = Distance();

/// Zoom de centrage pour une demande de confirmation de signalement.
///
/// Plus un autre signalement est proche du point à confirmer, plus on zoome
/// afin que les deux points soient nettement séparés à l'écran :
///
/// | distance au plus proche voisin | zoom |
/// | ------------------------------ | ---- |
/// | ≤ 15 m                         | 20.0 |
/// | ≤ 30 m                         | 19.5 |
/// | ≤ 60 m                         | 19.0 |
/// | ≤ 120 m                        | 18.5 |
/// | sinon                          | 18.0 |
double validationZoomFor({
  required LatLng target,
  required Iterable<LatLng> otherAlertPositions,
}) {
  var nearest = double.infinity;
  for (final other in otherAlertPositions) {
    final d = _distance.as(LengthUnit.Meter, target, other);
    if (d < nearest) nearest = d;
  }
  if (nearest <= kValidationVeryCloseMeters) return kValidationMaxZoom;
  if (nearest <= kValidationCloseMeters) return 19.5;
  if (nearest <= kValidationNearMeters) return 19.0;
  if (nearest <= kValidationFarMeters) return 18.5;
  return kValidationDefaultZoom;
}
