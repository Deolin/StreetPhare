// lib/features/map/presentation/widgets/map_overlays.dart
//
// Bandeaux, overlay de debug et widgets « à propos ».
//
// Extrait de `map_screen.dart` le 30/12/2026 (audit §2.1 — découpage du
// fichier monolithique). Comportement inchangé : seuls les noms des classes
// ont été rendus publics (`_Foo` -> `MapFoo`) pour être partagés.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/i18n/app_locale.dart';
import '../../../../core/theme/streetphare_theme.dart';
import '../../../../database/hive_alert_database.dart';
import '../../../../debug/client_debug_logger.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../network/server_heartbeat_service.dart';
import '../../../../services/connectivity_service.dart';
import '../../../reports/domain/models/report_type.dart';
import '../../../reports/domain/models/report_zone.dart';

/// Point lumineux indiquant la connexion au serveur web.
/// Vert = connecte, Rouge = mode local.
/// Une micro-animation de pulsation rend le changement d'etat fluide.
class MapServerStatusDot extends StatefulWidget {
  const MapServerStatusDot({super.key, required this.connected});
  final bool connected;

  @override
  State<MapServerStatusDot> createState() => MapServerStatusDotState();
}

class MapServerStatusDotState extends State<MapServerStatusDot>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulse;
  late Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _scale = Tween<double>(begin: 1.0, end: 1.35).animate(
      CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
    );
  }

  @override
  void didUpdateWidget(covariant MapServerStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.connected != oldWidget.connected) {
      _pulse
        ..reset()
        ..forward();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color =
        widget.connected ? const Color(0xFF3FB950) : const Color(0xFFF85149);
    final tooltip = widget.connected
        ? 'Connecte au serveur'
        : 'Mode local : Serveur injoignable';

    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: () {
          final message = ServerHeartbeatService.instance.statusMessage;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(message),
                duration: const Duration(seconds: 2),
                behavior: SnackBarBehavior.floating,
              ),
            );
        },
        child: AnimatedBuilder(
          animation: _scale,
          builder: (context, child) => Transform.scale(
            scale: _scale.value,
            child: child,
          ),
          child: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.5),
                  blurRadius: 4,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Bannière affichée pendant le mode « placement » d'un signalement.
class MapPlacementBanner extends StatelessWidget {
  const MapPlacementBanner({
    super.key,
    required this.type,
    required this.outOfZone,
    required this.onCancel,
    required this.onConfirm,
  });

  final ReportType type;

  /// Vrai quand l'icône glissée est sortie de la zone autorisée (cercle de
  /// [kMaxReportDistanceMeters] autour de l'utilisateur).
  final bool outOfZone;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: StreetPhareTheme.surface,
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(type.icon, color: type.color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Placer « ${type.label} »',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                    ).copyWith(color: StreetPhareTheme.textPrimary),
                  ),
                ),
                IconButton(
                  icon:
                      Icon(Icons.close, color: StreetPhareTheme.textSecondary),
                  onPressed: onCancel,
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              'Faites glisser l\'icône sur la carte jusqu\'au lieu exact.',
              style: TextStyle(
                color: StreetPhareTheme.textSecondary,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 6),
            // Rappel discret de la zone autorisée (matérialisée sur la carte
            // par un cercle autour de la position de l'utilisateur).
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  outOfZone
                      ? Icons.wrong_location_outlined
                      : Icons.track_changes,
                  size: 14,
                  color: outOfZone
                      ? StreetPhareTheme.danger
                      : StreetPhareTheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    outOfZone
                        ? 'Hors zone autorisée : replacez l\'icône dans le '
                            'cercle (${kMaxReportDistanceMeters.round()} m '
                            'autour de vous).'
                        : 'Zone autorisée : cercle de '
                            '${kMaxReportDistanceMeters.round()} m autour '
                            'de votre position.',
                    style: TextStyle(
                      color: outOfZone
                          ? StreetPhareTheme.danger
                          : StreetPhareTheme.textSecondary,
                      fontSize: 12,
                      fontWeight:
                          outOfZone ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: onConfirm,
                style: ElevatedButton.styleFrom(
                  backgroundColor: type.color,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.check),
                label: const Text('Confirmer le signalement'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================================
// Widget auxiliaire "À propos" (ligne label / valeur)
// ============================================================================

class MapAboutRow extends StatelessWidget {
  const MapAboutRow(
      {super.key, required this.label, required this.value, required this.ctx});
  final String label;
  final String value;
  final BuildContext ctx;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(ctx).colorScheme.onSurface;
    return Row(
      children: [
        Text(
          '$label : ',
          style: TextStyle(
            color: onSurface.withValues(alpha: 0.65),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: onSurface,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// [DEBUG] Bouton et panneau de débogage
// ============================================================================

class MapDebugButton extends StatelessWidget {
  const MapDebugButton({
    super.key,
    required this.userPosition,
    required this.safeRoutePoints,
    required this.mapReady,
    required this.isTracking,
  });

  final Position? userPosition;
  final List<LatLng>? safeRoutePoints;
  final bool mapReady;
  final bool isTracking;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 12,
      shape: const CircleBorder(),
      color: Colors.redAccent,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => _showDebugOverlay(context),
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Icon(Icons.bug_report, color: Colors.white, size: 22),
        ),
      ),
    );
  }

  void _showDebugOverlay(BuildContext context) {
    final pos = userPosition;
    final routeLen = safeRoutePoints?.length ?? 0;
    final loggerSnapshot = ClientDebugLogger.instance.getSnapshot();
    final allLines = loggerSnapshot.split('\n');
    final recentLines = allLines.length > 40
        ? allLines.sublist(allLines.length - 40)
        : allLines;
    final recent = recentLines.join('\n');

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => MapDebugOverlaySheet(
        mapReady: mapReady,
        isTracking: isTracking,
        position: pos,
        routePointCount: routeLen,
        loggerSnapshot: recent,
      ),
    );
  }
}

/// BottomSheet de débogage (overlay kDebugMode).
class MapDebugOverlaySheet extends StatelessWidget {
  const MapDebugOverlaySheet({
    super.key,
    required this.mapReady,
    required this.isTracking,
    required this.position,
    required this.routePointCount,
    required this.loggerSnapshot,
  });

  final bool mapReady;
  final bool isTracking;
  final Position? position;
  final int routePointCount;
  final String loggerSnapshot;

  @override
  Widget build(BuildContext context) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    final routeLabel =
        routePointCount == 0 ? 'Aucun point' : '$routePointCount points';

    return Container(
      height: MediaQuery.of(context).size.height * 0.7,
      decoration: const BoxDecoration(
        color: Color(0xFF1A1A2E),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(Icons.bug_report, color: Colors.redAccent, size: 20),
                SizedBox(width: 8),
                Text(
                  'DEBUG OVERLAY',
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    letterSpacing: 1.2,
                  ),
                ),
                Spacer(),
                Text(
                  'kDebugMode',
                  style: TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
          ),
          const Divider(color: Colors.white12, height: 16),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _debugRow(Icons.access_time, 'Timestamp', ts),
                  _debugRow(
                    Icons.map,
                    'Carte',
                    mapReady ? '✅ Prête' : '⏳ Chargement…',
                  ),
                  _debugRow(
                    Icons.gps_fixed,
                    'GPS',
                    isTracking
                        ? (position != null ? '✅ Actif' : '⚠️ En attente')
                        : '❌ Arrêté',
                  ),
                  if (position != null) ...[
                    _debugRow(
                      Icons.my_location,
                      'Latitude',
                      position!.latitude.toStringAsFixed(7),
                    ),
                    _debugRow(
                      Icons.my_location,
                      'Longitude',
                      position!.longitude.toStringAsFixed(7),
                    ),
                    _debugRow(
                      Icons.straighten,
                      'Précision',
                      '${position!.accuracy.toStringAsFixed(1)} m',
                    ),
                    _debugRow(
                      Icons.speed,
                      'Vitesse',
                      '${(position!.speed * 3.6).toStringAsFixed(1)} km/h',
                    ),
                  ],
                  _debugRow(Icons.route, 'Route Safe', routeLabel),
                  const Divider(color: Colors.white12, height: 20),
                  const Text(
                    '📋 CLIENT_DEBUG.md (dernières lignes)',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      loggerSnapshot,
                      style: const TextStyle(
                        color: Colors.greenAccent,
                        fontSize: 10,
                        fontFamily: 'monospace',
                        height: 1.4,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white12,
                    ),
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copier le snapshot'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: loggerSnapshot));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Snapshot copié !'),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.redAccent,
                    ),
                    icon: const Icon(Icons.close, size: 16),
                    label: Text(s.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _debugRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 14, color: Colors.white54),
          const SizedBox(width: 8),
          Text(
            '$label : ',
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// Bandeau de connectivité critique
// ============================================================================

class MapConnectivityBanner extends StatefulWidget {
  const MapConnectivityBanner({super.key, required this.strings});
  final AppLocalizations strings;

  @override
  State<MapConnectivityBanner> createState() => MapConnectivityBannerState();
}

class MapConnectivityBannerState extends State<MapConnectivityBanner> {
  bool _wasIsolated = false;

  /// Affiche la popup « vous êtes isolé » (une seule fois par isolement).
  Future<void> _showIsolationDialog() async {
    final s = widget.strings;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFFF85149)),
            const SizedBox(width: 10),
            Expanded(child: Text(s.mapIsolatedTitle)),
          ],
        ),
        content: Text(s.mapIsolatedMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ConnectivityService.instance,
      builder: (context, _) {
        try {
          final isIsolated = ConnectivityService.instance.isIsolated;

          // Transition vers l'isolement → sauvegarde immédiate dans Hive.
          if (isIsolated && !_wasIsolated) {
            _wasIsolated = true;
            // Sauvegarde non-bloquante des alertes critiques en mémoire.
            unawaited(_saveCriticalDataToHive());
            // Popup d'isolement affichée une seule fois (post-frame pour ne
            // pas modifier l'état pendant la phase de build).
            SchedulerBinding.instance.addPostFrameCallback((_) {
              if (mounted) unawaited(_showIsolationDialog());
            });
          }
          if (!isIsolated) {
            _wasIsolated = false;
          }

          // Structure stable : Positioned + Offstage toujours présents pour
          // éviter l'assertion framework « !semantics.parentDataDirty ».
          return Positioned(
            top: 120,
            left: 12,
            right: 12,
            child: Offstage(
              offstage: !isIsolated,
              child: Material(
                elevation: 8,
                borderRadius: BorderRadius.circular(12),
                color: const Color(0xFFF85149),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      const Icon(Icons.wifi_off, color: Colors.white, size: 24),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.strings.mapIsolatedTitle,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              widget.strings.mapIsolatedMessage,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        } catch (e) {
          // Toute exception lors d'un basculement Wi-Fi/BLE est capturée
          // pour éviter le crash de l'application.
          if (kDebugMode) {
            debugPrint('[ConnectivityBanner] erreur: $e');
          }
          return const Positioned(
            top: 120,
            left: 12,
            right: 12,
            child: Offstage(offstage: true, child: SizedBox.shrink()),
          );
        }
      },
    );
  }

  Future<void> _saveCriticalDataToHive() async {
    try {
      // Force la sauvegarde des alertes Hive en attente.
      final db = HiveAlertDatabase.instance;
      if (db.isInitialized) {
        final pending = db.getPendingUpload();
        if (pending.isNotEmpty && kDebugMode) {
          debugPrint(
              '[Offline] ${pending.length} alertes sauvegardées dans Hive');
        }
      }
    } catch (_) {
      // Silencieux — la priorité est de ne pas bloquer l'UI.
    }
  }
}
