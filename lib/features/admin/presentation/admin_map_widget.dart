// lib/features/admin/presentation/admin_map_widget.dart
//
// Widget de carte partagé pour le Dashboard d'Administration Web.
//
// Ce widget est extrait des fonctionnalités de `map_screen.dart`
// pour être réutilisable dans le tableau de bord admin côté à côte
// avec les données analytiques.
//
// Fonctionnalités :
//   - flutter_map avec tuiles sombres (OSM + filtre invert) par défaut
//   - Écoute du flux d'alertes global (NetworkCoordinator.instance.alertsStream)
//   - Affichage temps réel des marqueurs d'alertes sur la carte
//   - Support du mode sombre (forcé à true dans le dashboard)
//   - Zoom/pan standard (rotation désactivée)
//   - Marqueurs colorés par type d'alerte

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/alert_model.dart';
import '../../../core/network/osm_tile_headers.dart';
import '../../../network/network_config.dart';
import '../../../network/network_coordinator.dart';
import '../../map/local_first_tile_provider.dart';

/// URL des tuiles : serveur StreetPhare en priorité. Le
/// [LocalFirstTileProvider] privilégie d'abord le cache local, puis cette URL,
/// avec repli OSM.
/// Le mode sombre est obtenu via `darkModeTileBuilder` (filtre invert+hue-rotate).
String get _kTileUrlDark => '${NetworkConfig.baseUrl}/tiles/{z}/{x}/{y}.png';
String get _kTileUrlLight => '${NetworkConfig.baseUrl}/tiles/{z}/{x}/{y}.png';

/// Widget de carte autonome pour le Dashboard Admin.
///
/// Affiche une carte flutter_map avec les alertes en temps réel.
/// S'intègre dans n'importe quel layout (colonne, ligne, Stack).
class AdminMapWidget extends StatefulWidget {
  const AdminMapWidget({
    super.key,
    this.height,
    this.width,
    this.initialCenter = const LatLng(50.4762, 4.5422),
    this.initialZoom = 14.0,
    this.darkMode = true,
    this.showAttribution = true,
  });

  /// Hauteur du widget (null = s'étend dans le parent).
  final double? height;

  /// Largeur du widget (null = s'étend dans le parent).
  final double? width;

  /// Centre initial de la carte.
  final LatLng initialCenter;

  /// Zoom initial.
  final double initialZoom;

  /// Force le mode sombre (true par défaut pour le dashboard).
  final bool darkMode;

  /// Affiche l'attribution des tuiles.
  final bool showAttribution;

  @override
  State<AdminMapWidget> createState() => _AdminMapWidgetState();
}

class _AdminMapWidgetState extends State<AdminMapWidget> {
  final MapController _mapController = MapController();
  late final LocalFirstTileProvider _tileProvider = LocalFirstTileProvider(
    headers: kStreetPhareTileHeaders,
  );

  @override
  void dispose() {
    _tileProvider.dispose();
    _mapController.dispose();
    super.dispose();
  }

  /// Convertit un [AlertType] en couleur de marqueur.
  Color _colorForAlertType(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return Colors.red;
      case AlertType.casseurs:
        return Colors.amber;
      case AlertType.danger:
        return Colors.purple;
      case AlertType.policiers:
        return Colors.blue;
      case AlertType.autopompes:
        return Colors.orange;
      case AlertType.gazLacrymogenes:
        return Colors.lime;
      case AlertType.filtre:
        return Colors.teal;
      case AlertType.panic:
        return Colors.deepOrange;
      case AlertType.dangerCollectif:
        return Colors.redAccent;
      case AlertType.density:
        return Colors.cyanAccent;
      case AlertType.autre:
        return Colors.grey;
    }
  }

  /// Icône pour le type d'alerte.
  IconData _iconForAlertType(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return Icons.block;
      case AlertType.casseurs:
        return Icons.groups;
      case AlertType.danger:
        return Icons.warning_amber;
      case AlertType.policiers:
        return Icons.local_police;
      case AlertType.autopompes:
        return Icons.fire_truck;
      case AlertType.gazLacrymogenes:
        return Icons.air;
      case AlertType.filtre:
        return Icons.filter_alt;
      case AlertType.panic:
        return Icons.emergency;
      case AlertType.dangerCollectif:
        return Icons.campaign;
      case AlertType.density:
        return Icons.people;
      case AlertType.autre:
        return Icons.error;
    }
  }

  /// Construit la liste des marqueurs à partir du flux d'alertes.
  List<Marker> _buildMarkers(List<Alert> alerts) {
    return alerts
        .where((a) =>
            a.status == AlertStatus.active ||
            a.status == AlertStatus.pending ||
            a.status == AlertStatus.validated)
        .map((alert) {
      final color = _colorForAlertType(alert.type);
      return Marker(
        point: LatLng(alert.latitude, alert.longitude),
        width: 36,
        height: 36,
        child: Tooltip(
          message: '${_describeAlertType(alert.type)} '
              '(${alert.createdAt.hour}:${alert.createdAt.minute.toString().padLeft(2, '0')})',
          child: Container(
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.9),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.5),
                  blurRadius: 8,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Icon(
              _iconForAlertType(alert.type),
              color: Colors.white,
              size: 18,
            ),
          ),
        ),
      );
    }).toList();
  }

  String _describeAlertType(AlertType type) {
    switch (type) {
      case AlertType.barrage:
        return 'Barrage';
      case AlertType.casseurs:
        return 'Casseurs';
      case AlertType.danger:
        return 'Danger';
      case AlertType.policiers:
        return 'Police';
      case AlertType.autopompes:
        return 'Autopompes';
      case AlertType.gazLacrymogenes:
        return 'Gaz lacrymogènes';
      case AlertType.filtre:
        return 'Filtre';
      case AlertType.panic:
        return 'Panic';
      case AlertType.dangerCollectif:
        return 'Panic collectif';
      case AlertType.density:
        return 'Densité';
      case AlertType.autre:
        return 'Autre';
    }
  }

  @override
  Widget build(BuildContext context) {
    final tileUrl = widget.darkMode ? _kTileUrlDark : _kTileUrlLight;

    return SizedBox(
      height: widget.height,
      width: widget.width,
      child: StreamBuilder<List<Alert>>(
        stream: NetworkCoordinator.instance.alertsStream,
        builder: (context, snapshot) {
          final alerts = snapshot.data ?? [];
          final markers = _buildMarkers(alerts);

          return FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: widget.initialCenter,
              initialZoom: widget.initialZoom,
              minZoom: 3,
              maxZoom: 19,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
            ),
            children: [
              TileLayer(
                urlTemplate: tileUrl,
                fallbackUrl: kStreetPhareOsmTileUrlTemplate,
                userAgentPackageName: 'com.streetphare.admin',
                tileProvider: _tileProvider,
                maxNativeZoom: 19,
                tileBuilder: widget.darkMode ? darkModeTileBuilder : null,
                tileDisplay: const TileDisplay.fadeIn(
                  duration: Duration(milliseconds: 200),
                ),
              ),
              if (markers.isNotEmpty) MarkerLayer(markers: markers),
              if (widget.showAttribution)
                ExpandableAttributionLayer(
                  alignment: Alignment.bottomLeft,
                  initialExpansionDuration: Duration.zero,
                  expandedBuilder: (context) =>
                      const Text('© OpenStreetMap contributors'),
                ),
            ],
          );
        },
      ),
    );
  }
}
