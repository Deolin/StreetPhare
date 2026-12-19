// lib/features/reports/domain/models/report_zone.dart
//
// Zone géographique dans laquelle un signalement peut être déposé : par
// anti-spam, l'utilisateur ne peut signaler qu'à moins de
// [kMaxReportDistanceMeters] de sa position réelle (garantit qu'il a
// réellement la zone en vue). Centralisé ici pour être partagé entre
// l'UI de placement (cercle affiché sur la carte) et la validation.

import 'package:latlong2/latlong.dart';

/// Distance maximale (mètres) entre l'utilisateur et son signalement.
const double kMaxReportDistanceMeters = 50.0;

/// Vrai si [candidate] se trouve dans la zone autorisée autour de [user]
/// (disque de rayon [maxMeters], bord inclus).
bool isWithinReportZone(
  LatLng user,
  LatLng candidate, {
  double maxMeters = kMaxReportDistanceMeters,
}) {
  return const Distance().distance(user, candidate) <= maxMeters;
}
