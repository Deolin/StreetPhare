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

/// Durée maximale (s) d'extrapolation entre deux fixes GPS : au-delà (GPS
/// perdu, fix en retard), la position affichée ne progresse plus — elle ne
/// doit jamais « décoller » ni partir en ligne droite indéfiniment.
const double kNavigationMaxExtrapolationSeconds = 1.5;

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
  double maxSeconds = kNavigationMaxExtrapolationSeconds,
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

/// Marge de sécurité (m) ajoutée à la précision GPS avant de conclure à un
/// écart « hors itinéraire » : absorbe le bruit résiduel du fix et
/// l'imprécision du tracé (ex. précision 13,7 m → seuil 18,7 m).
const double kOffRouteSafetyMarginMeters = 5.0;

/// Seuil (m) de détection « hors itinéraire » : jamais moins que
/// [baseMeters], et au moins la précision GPS courante AUGMENTÉE de
/// [marginMeters] — un fix imprécis (perte de signal, tunnel, ville dense)
/// ne doit pas déclencher un faux écart, ni provoquer une demande de recalcul
/// intempestive. Exemple : précision 13,7 m (Motorola) → seuil 18,7 m.
double offRouteThresholdMeters({
  required double gpsAccuracyMeters,
  double baseMeters = 10.0,
  double marginMeters = kOffRouteSafetyMarginMeters,
}) {
  final accuracy = gpsAccuracyMeters.isFinite && gpsAccuracyMeters > 0
      ? gpsAccuracyMeters
      : 0.0;
  return math.max(baseMeters, accuracy + marginMeters);
}

/// Vrai si la précision GPS est jugée fiable pour conclure à une arrivée,
/// un écart de route ou une alerte de descente.
///
/// Une précision inconnue (`hasAccuracy == false` → le plugin geolocator met
/// `0.0` par défaut), non finie ou ≤ 0 n'est jamais jugée fiable ; au-delà de
/// [maxAccuracyMeters] (40 m par défaut), le fix est considéré comme imprécis.
/// Dans ces cas, l'utilisateur doit être prévenu du risque d'erreur.
bool isGpsAccuracyReliable({
  required double gpsAccuracyMeters,
  bool hasAccuracy = true,
  double maxAccuracyMeters = kMaxTrustedAccuracyMeters,
}) {
  if (!hasAccuracy) return false;
  if (!gpsAccuracyMeters.isFinite || gpsAccuracyMeters <= 0) return false;
  return gpsAccuracyMeters <= maxAccuracyMeters;
}

/// Évalue un écart « hors itinéraire » pour UN fix GPS réel.
///
/// La précision utilisée est celle du fix GPS **brut** de l'appareil en cours
/// d'utilisation (celle qui est affichée dans le panneau de débogage, ex.
/// 13,7 m sur un Motorola) : le seuil est recalculé à chaque fix
/// (`précision + marge de sécurité`, plancher au seuil de base).
///
/// Le calcul ne se fait jamais sur une position extrapolée entre deux fixes
/// (dead reckoning) : en voiture, où la carte extrapole la position pour la
/// fluidité, on attend l'arrivée du fix pour vérifier l'écart, avec la même
/// règle de seuil qu'à pied.
///
/// Retourne :
///   * `null` si le fix doit être ignoré (précision inconnue — `hasAccuracy`
///     faux — ou trop dégradée, ou fix périmé en véhicule : on attend alors
///     un nouveau fix GPS fiable) ;
///   * `true` si l'écart au tracé dépasse le seuil (fix hors itinéraire) ;
///   * `false` si le fix est sur l'itinéraire (écart ≤ seuil).
bool? evaluateOffRouteFix({
  required double distanceToRouteMeters,
  required double gpsAccuracyMeters,
  required double fixAgeSeconds,
  bool hasAccuracy = true,
  bool vehicleMode = false,
  double baseMeters = 10.0,
  double marginMeters = kOffRouteSafetyMarginMeters,
  double maxAccuracyMeters = kMaxTrustedAccuracyMeters,
  double maxVehicleFixAgeSeconds = 3.0,
}) {
  if (!distanceToRouteMeters.isFinite || distanceToRouteMeters < 0) return null;
  // Précision non mesurée par l'appareil (`hasAccuracy == false` → le plugin
  // met 0.0 par défaut), invalide ou trop dégradée : jamais interprétée comme
  // une précision parfaite — on attend un fix dont la précision est réelle.
  if (!isGpsAccuracyReliable(
    gpsAccuracyMeters: gpsAccuracyMeters,
    hasAccuracy: hasAccuracy,
    maxAccuracyMeters: maxAccuracyMeters,
  )) {
    return null;
  }
  // En véhicule, un fix trop ancien (rejoué / mis en cache / GPS coupé) ne
  // reflète plus la position réelle à la vitesse de déplacement : on attend
  // le prochain fix GPS frais avant de conclure à une sortie de route.
  if (vehicleMode &&
      fixAgeSeconds.isFinite &&
      fixAgeSeconds > maxVehicleFixAgeSeconds) {
    return null;
  }
  final threshold = offRouteThresholdMeters(
    gpsAccuracyMeters: gpsAccuracyMeters,
    baseMeters: baseMeters,
    marginMeters: marginMeters,
  );
  return distanceToRouteMeters > threshold;
}

/// Nombre minimal de fixes GPS consécutifs hors itinéraire avant de
/// solliciter l'utilisateur : en voiture notamment, un écart doit être
/// constaté sur plusieurs fixes réels successifs (jamais sur une position
/// extrapolée entre deux fixes).
const int kOffRouteMinConsecutiveFixes = 3;

/// Rayon (m) d'arrivée à destination : en dessous, l'utilisateur est
/// considéré arrivé (félicitations + proposition de terminer la navigation).
const double kArrivalRadiusMeters = 25.0;

/// Précision GPS (m) au-delà de laquelle un fix n'est pas jugé fiable pour
/// conclure à une arrivée (ou, côté écran, à un écart de route).
const double kMaxTrustedAccuracyMeters = 40.0;

/// Vrai si [position] est à portée d'arrivée de [destination].
///
/// Un fix imprécis (précision > [kMaxTrustedAccuracyMeters]) ou dont la
/// précision n'est pas mesurée par l'appareil (`hasAccuracy == false` → le
/// plugin met `0.0` par défaut, jamais une précision parfaite ; ou valeur
/// non finie / ≤ 0) ne conclut jamais à l'arrivée : on attend un signal
/// fiable plutôt que de féliciter l'utilisateur à tort (ou de le faire à
/// chaque fix bruité).
bool isWithinArrivalRadius({
  required LatLng position,
  required LatLng destination,
  required double gpsAccuracyMeters,
  bool hasAccuracy = true,
  double radiusMeters = kArrivalRadiusMeters,
}) {
  // Précision non mesurée (`hasAccuracy == false` → le plugin met 0.0 par
  // défaut), invalide ou trop dégradée : jamais interprétée comme une
  // précision parfaite.
  if (!isGpsAccuracyReliable(
    gpsAccuracyMeters: gpsAccuracyMeters,
    hasAccuracy: hasAccuracy,
  )) {
    return false;
  }
  return const Distance().distance(position, destination) <= radiusMeters;
}
