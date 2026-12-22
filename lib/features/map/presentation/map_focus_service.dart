// lib/features/map/presentation/map_focus_service.dart
//
// Canal global « centrer la carte ».
//
// Permet à des services hors widget (ex : tap sur une notification de
// signalement dans NotificationService) de demander à l'écran carte de se
// centrer sur une position précise. L'écran carte écoute [request] et
// consomme la demande (one-shot). Si la carte n'est pas encore affichée
// (application en cours de démarrage), la demande reste en attente et est
// appliquée dès l'initialisation de l'écran carte.

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

/// Demande de centrage de la carte sur une position.
class MapFocusRequest {
  const MapFocusRequest({
    required this.position,
    this.zoom = MapFocusService.defaultZoom,
  });

  /// Position sur laquelle centrer la carte.
  final LatLng position;

  /// Niveau de zoom cible.
  final double zoom;
}

/// Service singleton diffusant les demandes de centrage de la carte.
class MapFocusService {
  MapFocusService._();
  static final MapFocusService instance = MapFocusService._();

  /// Zoom par défaut d'un centrage sur un signalement (niveau rue).
  static const double defaultZoom = 17.0;

  /// Demande de centrage en attente (ou dernière demande émise).
  final ValueNotifier<MapFocusRequest?> request =
      ValueNotifier<MapFocusRequest?>(null);

  /// Demande le centrage de la carte sur [position].
  void focusOn(LatLng position, {double zoom = defaultZoom}) {
    request.value = MapFocusRequest(position: position, zoom: zoom);
  }

  /// Consomme la demande en attente (retourne `null` si aucune).
  MapFocusRequest? consume() {
    final pending = request.value;
    if (pending != null) request.value = null;
    return pending;
  }
}
