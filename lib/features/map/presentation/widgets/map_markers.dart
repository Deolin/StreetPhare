// lib/features/map/presentation/widgets/map_markers.dart
//
// Markers et layers de l'écran carte.
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — découpage du
// fichier monolithique). Comportement inchangé : seuls les noms des classes
// ont été rendus publics (`_Foo` -> `MapFoo`) pour être partagés.

import 'package:flutter_map/flutter_map.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/i18n/app_locale.dart';
import '../../../../core/network/peer_counter_service.dart';
import '../../../../core/theme/streetphare_theme.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../network/server_heartbeat_service.dart';
import 'map_overlays.dart';

// ============================================================================
// Données des layers événements
// ============================================================================

class MapEventLayers {
  const MapEventLayers({required this.polylines, required this.markers});
  final List<Polyline> polylines;
  final List<Marker> markers;
}

// ============================================================================
// Markers
// ============================================================================

class MapWaypointMarker extends StatelessWidget {
  const MapWaypointMarker({
    super.key,
    required this.label,
    required this.timeStr,
    required this.color,
    required this.isCurrent,
  });

  final String label;
  final String timeStr;
  final Color color;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          constraints: const BoxConstraints(maxWidth: 100),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(8),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.5),
                blurRadius: 4,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Text(
            '$label\n$timeStr',
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            maxLines: 2,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9,
              fontWeight: FontWeight.bold,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(height: 2),
        Icon(
          isCurrent ? Icons.location_on : Icons.location_on_outlined,
          color: color,
          size: isCurrent ? 22 : 16,
        ),
      ],
    );
  }
}

class MapUserPointMarker extends StatelessWidget {
  const MapUserPointMarker({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF7B1FA2),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF7B1FA2).withValues(alpha: 0.5),
            blurRadius: 8,
            spreadRadius: 2,
          ),
        ],
      ),
      child: const Icon(Icons.place, color: Colors.white, size: 22),
    );
  }
}

// ============================================================================
// Widgets UI de l'écran carte
// ============================================================================

class MapPeerCounterBadge extends StatelessWidget {
  const MapPeerCounterBadge({super.key});
  @override
  Widget build(BuildContext context) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    return ValueListenableBuilder<int>(
      valueListenable: PeerCounterService.instance,
      builder: (context, count, _) {
        final isActive = count > 0;
        return ValueListenableBuilder<bool>(
          valueListenable: ServerHeartbeatService.instance.isServerConnected,
          builder: (context, serverConnected, _) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: StreetPhareTheme.surface.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isActive
                      ? StreetPhareTheme.primary.withValues(alpha: 0.6)
                      : StreetPhareTheme.textSecondary.withValues(alpha: 0.3),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isActive ? Icons.bolt : Icons.bolt_outlined,
                    size: 14,
                    color: isActive
                        ? StreetPhareTheme.primary
                        : StreetPhareTheme.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  // ⚠️ Texte variable (compteur + libellé localisé, ex.
                  // « 12 appareils proches » / « 12 Geräte in der Nähe ») :
                  // `Flexible` + ellipsis pour ne JAMAIS déborder quand la
                  // barre supérieure manque de place (écran étroit, texte
                  // agrandi en mode malvoyant, compteur à plusieurs chiffres).
                  Flexible(
                    child: Text(
                      '$count\u00A0${s.mapPeersNearby.toLowerCase()}',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isActive
                            ? StreetPhareTheme.textPrimary
                            : StreetPhareTheme.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  MapServerStatusDot(connected: serverConnected),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
