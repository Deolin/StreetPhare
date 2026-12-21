// lib/features/map/presentation/navigation_smoothing.dart
//
// Utilitaires purs de navigation (sans dépendance UI) pour fluidifier le
// suivi GPS et fiabiliser la détection « hors itinéraire » :
//   * détection du mode « véhicule » (voiture) par la vitesse GPS, avec
//     hystérésis — en voiture le cap doit venir du déplacement GPS et non de
//     l'orientation physique du téléphone (l'appareil n'est pas forcément
//     pointé dans le sens de la marche) ;
//   * extrapolation de la position entre deux fixes GPS (dead reckoning
//     courte durée) pour que la carte et le marqueur avancent en continu au
//     lieu d'avancer par à-coups à chaque position reçue (≈1 Hz) ;
//   * seuils « hors itinéraire » adaptés à la précision du fix GPS.

import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Vitesse (m/s) à partir de laquelle l'utilisateur est considéré « en
/// véhicule » (~18 km/h) : le cap suit alors le déplacement GPS.
const double kVehicleEnterSpeedMps = 5.0;

/// Vitesse (m/s) sous laquelle on sort du mode véhicule (~11 km/h).
/// Hystérésis pour éviter les bascules intempestives (bouchons, feux).
const double kVehicleExitSpeedMps = 3.0;

/// Calcule le prochain état du mode « véhicule » avec hystérésis.
///
/// * vitesse ≥ [kVehicleEnterSpeedMps] → entre en mode véhicule ;
/// * vitesse ≤ [kVehicleExitSpeedMps] → en sort ;
/// * entre les deux → conserve l'état courant.
bool nextVehicleMode({
  required bool current,
  required double speedMps,
}) {
  if (speedMps >= kVehicleEnterSpeedMps) return true;
  if (speedMps <= kVehicleExitSpeedMps) return false;
  return current;
}

/// Extrapole [fix] selon la vitesse (m/s) et le cap (degrés, 0 = Nord,
/// sens horaire) pendant [elapsedSeconds].
///
/// L'extrapolation est plafonnée à [maxSeconds] (régime établi) pour ne pas
/// « décoller » si le GPS est perdu pendant plusieurs secondes.
LatLng extrapolatePosition({
  required LatLng fix,
  required double speedMps,
  required double headingDeg,
  required double elapsedSeconds,
  double maxSeconds = 1.5,
}) {
  if (speedMps <= 0 || elapsedSeconds <= 0 || maxSeconds <= 0) return fix;
  final clamped = elapsedSeconds > maxSeconds ? maxSeconds : elapsedSeconds;
  final distance = speedMps * clamped;
  final rad = headingDeg * math.pi / 180.0;
  const mPerDegLat = 111132.0;
  final mPerDegLng = 111320.0 * math.cos(fix.latitude * math.pi / 180.0);
  final dLat = distance * math.cos(rad) / mPerDegLat;
  final dLng =
      distance * math.sin(rad) / (mPerDegLng.abs() < 1.0 ? 1.0 : mPerDegLng);
  return LatLng(fix.latitude + dLat, fix.longitude + dLng);
}

/// Seuil (m) de détection « hors itinéraire » : jamais moins que
/// [baseMeters], et au moins la précision GPS courante — un fix imprécis
/// (perte de signal, tunnel, ville dense) ne doit pas déclencher un faux
/// écart, ni provoquer une demande de recalcul intempestive.
double offRouteThresholdMeters({
  required double gpsAccuracyMeters,
  double baseMeters = 10.0,
}) {
  if (!gpsAccuracyMeters.isFinite || gpsAccuracyMeters <= 0) return baseMeters;
  return math.max(baseMeters, gpsAccuracyMeters);
}

/// Rayon (m) d'arrivée à destination : en dessous, l'utilisateur est
/// considéré arrivé (félicitations + proposition de terminer la navigation).
const double kArrivalRadiusMeters = 25.0;

/// Précision GPS (m) au-delà de laquelle un fix n'est pas jugé fiable pour
/// conclure à une arrivée (ou, côté écran, à un écart de route).
const double kMaxTrustedAccuracyMeters = 40.0;

/// Vrai si [position] est à portée d'arrivée de [destination].
///
/// Un fix imprécis (précision > [kMaxTrustedAccuracyMeters]) ne conclut
/// jamais à l'arrivée : on attend un signal fiable plutôt que de féliciter
/// l'utilisateur à tort (ou de le faire à chaque fix bruité).
bool isWithinArrivalRadius({
  required LatLng position,
  required LatLng destination,
  required double gpsAccuracyMeters,
  double radiusMeters = kArrivalRadiusMeters,
}) {
  if (gpsAccuracyMeters.isFinite &&
      gpsAccuracyMeters > kMaxTrustedAccuracyMeters) {
    return false;
  }
  return const Distance().distance(position, destination) <= radiusMeters;
}

