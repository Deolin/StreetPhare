// lib/features/map/presentation/map_screen.dart
//
// Écran principal de StreetPhare — v2.2
//
// Nouvelles fonctionnalités v2.2 :
//   1. Bouton "Recentrer la carte" → zoom 16 (≈100 m au sol).
//   2. Chips d'événements cliquables pour sélectionner l'événement actif.
//   3. Sélecteur de destination (manif / soins / sortie / point utilisateur).
//   4. Appui long (≥ 3 s) sur la carte → point utilisateur + Route Safe auto.
//   5. Stratégie de repli (failover) si le premier calcul échoue.
//   6. Diffusion du signal panic sur le maillage P2P lors de PANIC.
//   7. Notification UI quand une alerte panic collective est créée.
//   8. Écran de chargement carte jusqu'à l'init complète des tuiles.
//   9. Marqueur directionnel (flèche) uniquement si heading/vitesse valides.
//  10. Zoom & Bounding Box dynamiques calculés lors du trajet.
//  11. Popup "À propos" sur appui du titre StreetPhare.
//  12. Signalement : marqueur local immédiat sur carte de l'émetteur.
//  13. Messagerie Hive P2P (bouton FAB dédié).
//  14. Mode Malvoyant : cache le titre, interface accessible.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/i18n/app_locale.dart';
import '../../../core/models/alert_model.dart';
import '../../../core/network/osm_tile_headers.dart';
import '../../../core/network/peer_counter_service.dart';
import '../../../core/theme/app_skin.dart';
import '../../../core/theme/skin_controller.dart';
import '../../../core/theme/streetphare_theme.dart';
import '../../../core/theme/theme_controller.dart';
import '../../../core/utils/app_version.dart';
import '../../../database/alert_ttl_policy.dart';
import '../../../database/alert_visibility_policy.dart';
import '../../../database/hive_alert_database.dart';
import '../../../debug/debug_log.dart';
import '../../../l10n/app_localizations.dart';
import '../../../network/collective_panic_service.dart';
import '../../../network/network_config.dart';
import '../../../network/network_coordinator.dart';
import '../../../services/emergency_wipe_service.dart';
import '../../../services/greeting_service.dart';
import '../../../services/sound_service.dart';
import '../../../services/version_check_service.dart';
import '../../events/domain/models/event_model.dart';
import '../../events/presentation/event_manager.dart';
import '../../geofencing/domain/models/geofence_event.dart';
import '../../geofencing/presentation/geofencing_service.dart';
import '../../geofencing/presentation/proximity_validation_service.dart';
import '../../geofencing/presentation/proximity_validation_sheet.dart';
import '../../messaging/presentation/hive_messaging_screen.dart';
import '../../reports/domain/models/report_type.dart';
import '../../reports/domain/models/report_zone.dart';
import '../../reports/presentation/report_bottom_sheet.dart';
import '../../routing/core/models/routing_profile.dart';
import '../../routing/core/safe_route_planner.dart';
import '../../routing/core/transit_alight_monitor.dart';
import '../../routing/data/avoidance_filter_store.dart';
import '../../routing/domain/models/avoidance_filters.dart';
import '../../routing/domain/models/route_result.dart';
import '../../routing/presentation/route_result_sheet.dart';
import '../../scout/scout_certified_badge.dart';
import '../../settings/data/app_preferences_store.dart';
import '../../settings/data/panic_contact_store.dart';
import '../../settings/presentation/settings_categories.dart';
import '../../settings/presentation/settings_screen.dart';
import '../../streetmedic/presentation/streetmedic_overlay.dart';
import '../../streetmedic/presentation/streetmedic_service.dart';
import '../../trust_group/presentation/trust_friend_avatar.dart';
import '../../trust_group/presentation/trust_group_service.dart';
import '../local_first_tile_provider.dart';
import 'controllers/arrival_monitor.dart';
import 'controllers/gps_reliability_monitor.dart';
import 'controllers/off_route_monitor.dart';
import 'event_layer_signature.dart';
import 'heading_fusion.dart';
import 'map_focus_service.dart';
import 'map_geo_utils.dart';
import 'memoized_value.dart';
import 'navigation_smoothing.dart';
import 'navigation_zoom.dart';
import 'validation_focus.dart';
import 'widgets/long_press_detector.dart';
import 'widgets/map_alert_style.dart';
import 'widgets/map_controls.dart';
import 'widgets/map_dialogs.dart';
import 'widgets/map_event_colors.dart';
import 'widgets/map_markers.dart';
import 'widgets/map_overlays.dart';
import 'widgets/map_snacks.dart';
import 'widgets/restricted_segment_layer.dart';
import 'widgets/safe_route_layer.dart';
import 'widgets/user_heading_marker.dart';
import 'widgets/welcome_greeting_toast.dart';

// ── Couleurs des 3 événements : voir `widgets/map_event_colors.dart` ─────────
// (`kMapEventColors` — partagées avec l'écran Événements et `map_dialogs`.)

// Tuiles OpenStreetMap servies par le serveur StreetPhare (proxy /tiles).
// Conforme à la politique d'utilisation des tuiles OSM :
//   https://operations.osmfoundation.org/policies/tiles/
// Le client ne sollicite jamais tile.openstreetmap.org directement : il passe
// par le proxy du serveur (priorité local → serveur → OSM en dernier recours).
// Le mode sombre est obtenu via `darkModeTileBuilder` (filtre invert+hue-rotate)
// fourni par flutter_map, appliqué aux tuiles uniquement (pas aux marqueurs).
String get _kTileUrlLight => '${NetworkConfig.baseUrl}/tiles/{z}/{x}/{y}.png';
String get _kTileUrlDark => '${NetworkConfig.baseUrl}/tiles/{z}/{x}/{y}.png';

// ============================================================================
// MapScreen
// ============================================================================

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});
  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen>
    with SingleTickerProviderStateMixin {
  final MapController _mapController = MapController();

  /// Fournisseur de tuiles réutilisé (identité stable) pour éviter de
  /// recréer/déposer les streams d'images de tuiles à chaque rebuild.
  late final LocalFirstTileProvider _tileProvider = LocalFirstTileProvider(
    headers: kStreetPhareTileHeaders,
    onTileRateLimited: (waitFor) => showTileRateLimitedSnack(context, waitFor),
  );
  static const LatLng _defaultCenter = LatLng(48.8566, 2.3522);
  static const double _defaultZoom = 13.0;

  /// Seuil d'écart à la Route Safe (mètres) au-delà duquel on propose de
  /// recalculer l'itinéraire pendant le tracking. Le seuil effectif tient
  /// compte de la précision du fix GPS + une marge de sécurité de 5 m
  /// (cf. `offRouteThresholdMeters` / `evaluateOffRouteFix`).
  /// (La distance maximale de signalement est `kMaxReportDistanceMeters`,
  /// définie dans `features/reports/domain/models/report_zone.dart`.)
  static const double _kOffRouteThresholdMeters = 10.0;

  /// Précision GPS (m) au-delà de laquelle un fix est ignoré pour la
  /// détection « hors itinéraire » (signal dégradé / reprise après coupure).
  static const double _kMaxAccuracyForOffRouteMeters = 40.0;

  Position? _userPosition;
  String? _positionError;
  bool _locating = true;
  StreamSubscription<Position>? _positionSub;

  /// Fiabilité de la position GPS courante : hystérésis de l'alerte et
  /// anti-spam (voir [GpsReliabilityMonitor]).
  final GpsReliabilityMonitor _gpsReliability = GpsReliabilityMonitor();

  /// Vrai quand la position GPS courante est jugée peu fiable (précision
  /// inconnue ou > `kMaxTrustedAccuracyMeters`) : la navigation (écart de
  /// route, arrivée, alerte de descente TC) est suspendue et l'utilisateur
  /// est prévenu du risque d'erreur.
  bool get _gpsUnreliable => _gpsReliability.unreliable;

  /// Précision (m) du dernier fix peu fiable (`null` si non mesurée).
  double? get _gpsUnreliableAccuracy => _gpsReliability.accuracyMeters;

  /// [3] Tracking actif — `false` dès que l'utilisateur clique X.
  bool _isTracking = false;

  /// Mode « suivre l'utilisateur » : la carte reste centrée sur la position
  /// GPS (comme Google Maps). Désactivé automatiquement dès que l'utilisateur
  /// déplace la carte manuellement.
  bool _followUser = false;

  /// Mode « orientation selon le cap » : la carte pivote pour que la flèche
  /// de l'utilisateur pointe vers le haut (heading-up), comme en navigation.
  bool _followHeading = false;

  StreamSubscription<CollectivePanicEvent>? _collectivePanicSub;
  VoidCallback? _trustPositionsListener;

  /// `true` une fois que FlutterMap est prêt (tuiles initialisées).
  bool _mapReady = false;

  /// Marqueur du point utilisateur (appui long).
  LatLng? _userPointMarker;

  /// Cap de déplacement de l'utilisateur en degrés (0 = Nord, sens horaire).
  /// Champ logique (voir `_compassHeading`) : mis à jour sans `setState`
  /// par le flux compas ; ne pas lire dans `build()`.
  double _userHeading = 0.0;

  /// Abonnement au compas/gyroscope du téléphone (orientation physique).
  StreamSubscription<CompassEvent>? _compassSub;

  /// Cap boussole du téléphone en degrés (0..360, 0 = Nord), ou -1 si le
  /// capteur est indisponible. Utilisé en priorité sur le cap GPS pour que la
  /// carte et la flèche suivent l'orientation physique du téléphone.
  ///
  /// ⚠️ Champ purement logique : il est mis à jour à haute fréquence par le
  /// flux compas SANS `setState` (cf. `_startCompassListener`). Ne jamais le
  /// lire dans `build()` — exposer la valeur via un notifier si besoin.
  double _compassHeading = -1;

  /// Vitesse GPS en m/s (pour valider l'affichage de la flèche directionnelle).
  double _userSpeed = 0.0;

  /// Fusion des capteurs (gyroscope + accéléromètre + références absolues
  /// compas / cap GPS) pour un cap fluide et corrigé.
  final HeadingFusion _headingFusion = HeadingFusion();

  /// Cap GPS réel calculé depuis les positions satellites (degrés, -1 si absent).
  double _gpsBearing = -1;

  /// Abonnements aux capteurs inertiels bruts (gyroscope / accéléromètre).
  StreamSubscription<GyroscopeEvent>? _gyroSub;
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<UserAccelerometerEvent>? _userAccelSub;

  /// Ticker de lissage : interpole la rotation et le centrage de la carte.
  Ticker? _smoothTicker;
  Duration? _lastSmoothTick;

  /// Position précédente pour calculer le déplacement effectif (seuil 5 m).
  Position? _previousPosition;

  /// Distance cumulée de déplacement depuis le dernier arrêt (mètres).
  double _movementAccumulator = 0.0;

  /// Indique si l'utilisateur a effectivement bougé de plus de 5 m.
  bool _hasMovedBeyondThreshold = false;

  /// Points de la Route Safe active.
  List<LatLng>? _safeRoutePoints;

  /// Portion de la Route Safe déjà parcourue (affichée en gris).
  List<LatLng>? _passedRoutePoints;

  /// Destination mémorisée du dernier itinéraire (pour le recalcul).
  LatLng? _routeDestination;
  String _routeDestinationLabel = '';

  /// Manœuvres (virages significatifs / sorties / embranchements) détectées
  /// sur l'itinéraire actif — sert au zoom d'approche en voiture.
  List<RouteManeuver> _routeManeuvers = const [];

  /// Cible de zoom automatique de navigation (calculée à chaque fix GPS,
  /// animée en douceur par le ticker de suivi). `null` = pas d'ajustement.
  double? _navigationTargetZoom;

  /// Mode de transport de l'itinéraire actif (`pedestrian` | `car` |
  /// `transit`) — conservé pour relancer un calcul (repli / recalcul hors
  /// itinéraire) dans le même mode, sans re-proposer la popup de choix.
  String? _activeRouteMode;

  /// Détection d'écart au tracé : debounce, armement et anti-spam
  /// (voir [OffRouteMonitor]).
  final OffRouteMonitor _offRoute = OffRouteMonitor();

  /// `true` pendant l'affichage du dialogue « hors itinéraire ».
  bool _offRoutePromptActive = false;

  /// Horodatage d'acceptation de l'itinéraire courant (délai de grâce avant
  /// la détection d'arrivée).
  DateTime? _routeStartedAt;

  /// Détection d'arrivée à destination : rayon, délai de grâce et
  /// « une seule félicitation par itinéraire » (voir [ArrivalMonitor]).
  final ArrivalMonitor _arrival = ArrivalMonitor();

  /// Vrai pendant l'affichage du dialogue « Vous êtes arrivé(e) ».
  bool _arrivalPromptActive = false;

  /// Moniteur de descente TC du tronçon en cours (navigation transports en
  /// commun) : alerte à l'avant-dernier arrêt + approche de l'arrivée.
  TransitAlightMonitor? _transitMonitor;

  /// Mode « véhicule » (voiture) : vitesse GPS élevée → le cap suit le
  /// déplacement GPS, pas l'orientation physique du téléphone.
  bool _vehicleMode = false;

  /// Horodatage de MESURE du dernier fix GPS (et non sa réception) :
  /// l'extrapolation entre deux fixes est ancrée sur l'heure du fix lui-même
  /// (`Position.timestamp`) pour absorber la latence GNSS (sinon la cible
  /// « reculait » de `vitesse × latence` à chaque nouveau fix — saccades en
  /// voiture). Sert aussi à la détection des trous de signal.
  DateTime? _lastFixAt;

  /// Position affichée (lissée + extrapolée entre deux fixes) pour le
  /// marqueur utilisateur et le centrage de la carte.
  LatLng? _displayPosition;

  /// Notifie le `MarkerLayer` de la position lissée (évite un rebuild
  /// complet de l'écran à chaque frame du ticker de suivi).
  final ValueNotifier<LatLng?> _displayPositionNotifier =
      ValueNotifier<LatLng?>(null);

  /// Cap affiché lissé (flèche utilisateur), mis à jour par le ticker à
  /// chaque frame : la flèche pivote en continu au lieu de tourner par
  /// paliers d'un fix GPS à l'autre (≈ 1 Hz).
  final ValueNotifier<double> _displayHeadingNotifier =
      ValueNotifier<double>(0.0);
  bool _displayHeadingInitialized = false;

  /// Progression (m) de l'utilisateur sur l'itinéraire actif, issue de la
  /// projection du dernier fix GPS : sert d'ancre à l'extrapolation LE LONG
  /// du tracé (le marqueur suit les virages de la route entre deux fixes).
  double? _routeAlongAtFixMeters;

  /// Écart (m) entre l'utilisateur et l'itinéraire actif au dernier fix GPS.
  double? _routeDistanceAtFixMeters;

  /// Cache des distances cumulées de l'itinéraire actif (pour l'extrapolation
  /// le long du tracé, sans recalcul à chaque frame).
  List<double>? _routeCumulative;
  List<LatLng>? _routeCumulativeSource;

  /// Vrai pendant un recalcul d'itinéraire (anti double-déclenchement, ex :
  /// recalcul automatique en voiture après confirmation d'une sortie de
  /// trajet).
  bool _routeRecalculating = false;

  /// Portions restreintes (sens interdit / barrage…) du dernier itinéraire
  /// voiture/urgence, à surligner en rouge sur la carte.
  List<RestrictedSegment> _restrictedSegments = const [];

  /// Marqueur local immédiat d'un signalement tout juste émis (avant consensus).
  LatLng? _localReportMarker;
  AlertType? _localReportType;

  /// Durée d'affichage du marqueur local temporaire après un signalement
  /// (5 minutes : le temps de s'éloigner / d'être confirmé par les pairs).
  static const Duration _kLocalReportMarkerLifetime = Duration(minutes: 5);

  /// Timer d'effacement du marqueur local temporaire (annulé/remplacé à
  /// chaque nouveau signalement pour qu'un ancien timer n'efface pas un
  /// marqueur plus récent).
  Timer? _localReportTimer;

  /// Type de signalement en cours de placement (mode « choisir l'endroit »).
  ReportType? _pendingReportType;

  /// Position de l'icône glissable pendant le placement du signalement.
  LatLng? _placementPoint;

  /// Vrai pendant que l'utilisateur fait glisser l'icône de placement :
  /// la carte est verrouillée pour ne pas se déplacer en même temps.
  bool _draggingPlacement = false;

  /// Alertes réseau (validées par consensus ou simulées côté admin)
  /// à afficher sur la carte citoyenne.
  List<Alert> _remoteAlerts = const [];

  /// Abonnement au flux d'alertes réseau.
  StreamSubscription<List<Alert>>? _alertsSub;

  /// Écouteur de mise à jour de la liste des street-medics actifs.
  VoidCallback? _streetMedicListener;

  /// Abonnement aux demandes dynamiques de validation de proximité.
  StreamSubscription<GeofenceEvent>? _proximityValidationSub;
  bool _validationSheetOpen = false;

  /// Signalement en cours de confirmation : la carte est centrée dessus, le
  /// point est mis en surbrillance (halo + marqueur agrandi) pendant que la
  /// feuille de confirmation est affichée. `null` = aucune demande en cours.
  Alert? _validationHighlightAlert;

  /// Demande de centrage de la carte en attente de disponibilité de la carte
  /// (ex : application lancée par le tap sur une notification d'alerte).
  MapFocusRequest? _pendingMapFocus;

  // --------------------------------------------------------------------------
  // Cycle de vie
  // --------------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    PeerCounterService.instance.start();
    GeofencingService.instance.start();
    ProximityValidationService.instance.start();
    _initUserLocation();
    _startCompassListener();
    _startInertialSensors();
    _collectivePanicSub =
        CollectivePanicService.instance.collectivePanicEvents.listen(
      _onCollectivePanicAlert,
    );
    _proximityValidationSub =
        ProximityValidationService.instance.filteredEvents.listen(
      _onProximityValidationRequested,
    );
    _alertsSub = NetworkCoordinator.instance.alertsStream.listen(
      (alerts) {
        if (!mounted) return;
        setState(() => _remoteAlerts = alerts);
      },
    );
    // Le stream broadcast ne rejoue pas la dernière valeur : on charge
    // immédiatement les alertes déjà présentes dans Hive.
    if (HiveAlertDatabase.instance.isInitialized) {
      _remoteAlerts = HiveAlertDatabase.instance.getAllValid();
    }

    // Street-medic : init + rafraîchissement de la carte médicale.
    StreetMedicService.instance.init();
    _streetMedicListener = () {
      if (!mounted) return;
      // Diffère le setState APRÈS le frame courant : évite tout rebuild
      // pendant la phase de layout (crash `!_debugDoingThisLayout`).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    };
    StreetMedicService.instance.activeStreetmedics
        .addListener(_streetMedicListener!);
    unawaited(StreetMedicService.instance.refreshActiveStreetMedics());

    // Groupe de confiance : rafraîchit les marqueurs amis à chaque position.
    _trustPositionsListener = () {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    };
    TrustGroupService.instance.positions.addListener(_trustPositionsListener!);

    // Street-medic : calcul automatique d'une « route safe » vers le blessé
    // lorsque le medic accepte une mission d'intervention.
    StreetMedicService.instance.medicNavigationTarget
        .addListener(_onMedicNavigationTarget);

    // Centrage de la carte à la demande (ex : tap sur une notification de
    // signalement → la carte se centre sur la position du signalement).
    MapFocusService.instance.request.addListener(_onMapFocusRequested);
    // Demande émise avant l'ouverture de la carte (application lancée depuis
    // une notification) : mémorisée puis appliquée dès que la carte est prête.
    final pendingFocus = MapFocusService.instance.consume();
    if (pendingFocus != null) {
      _applyMapFocus(pendingFocus);
    }

    // Tick temporel des événements (1 Hz) : la carte n'est reconstruite que
    // si une donnée temporelle affichée change réellement (tracé devenu
    // visible, étape active franchie) — plus de rebuild complet chaque
    // seconde (cf. `EventManager.tick`).
    EventManager.instance.tick.addListener(_onEventsTick);
  }

  /// Réagit à une demande de centrage de la carte émise depuis l'extérieur
  /// (ex : tap sur une notification d'alerte signalement).
  void _onMapFocusRequested() {
    if (!mounted) return;
    final request = MapFocusService.instance.consume();
    if (request == null) return;
    _applyMapFocus(request);
  }

  /// Centre la carte sur la position demandée et coupe le suivi automatique
  /// de la position utilisateur (pour ne pas ramener aussitôt la carte sur
  /// l'utilisateur).
  void _applyMapFocus(MapFocusRequest request) {
    if (!mounted) return;
    if (kDebugMode) {
      debugPrint('[MapScreen] centrage carte sur '
          '${request.position.latitude}, ${request.position.longitude} '
          '(zoom=${request.zoom})');
    }
    if (_followUser || _followHeading) {
      setState(() {
        _followUser = false;
        _followHeading = false;
      });
      _stopSmoothTickerIfIdle();
    }
    if (!_mapReady) {
      // Carte pas encore prête (premier frame) : la demande sera appliquée
      // dans `onMapReady`.
      _pendingMapFocus = request;
      return;
    }
    _moveMapTo(request);
  }

  /// Déplace la caméra de la carte sur la position d'une demande de centrage.
  void _moveMapTo(MapFocusRequest request) {
    try {
      _mapController.move(request.position, request.zoom);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[MapScreen] Échec centrage carte: $e');
      }
    }
  }

  /// Réagit à la demande de navigation émise à l'acceptation d'une mission
  /// street-medic : calcule et affiche une « route safe » vers le blessé.
  void _onMedicNavigationTarget() {
    final target = StreetMedicService.instance.medicNavigationTarget.value;
    if (target == null) return;
    // Consomme l'événement (one-shot) pour ne pas le rejouer.
    StreetMedicService.instance.medicNavigationTarget.value = null;
    if (!mounted) return;
    unawaited(_computeAndShowRoute(
      target,
      'Blessé',
      transportMode: 'pedestrian',
    ));
  }

  Future<void> _onProximityValidationRequested(GeofenceEvent event) async {
    if (!mounted || _validationSheetOpen) return;
    _validationSheetOpen = true;
    try {
      // 1) Centrage de la carte sur le signalement à confirmer, avec un zoom
      //    ajusté pour qu'il soit bien visible et non confondu avec un
      //    signalement voisin (le zoom augmente quand un autre point est
      //    proche).
      _focusOnValidationAlert(event.alert);
      // 2) Mise en surbrillance du point à confirmer (halo + marqueur
      //    agrandi) tant que la feuille de confirmation est ouverte.
      if (mounted) {
        setState(() => _validationHighlightAlert = event.alert);
      }
      // 3) Feuille de confirmation : l'utilisateur peut voter OUI / NON, ou
      //    fermer sans voter (croix, « Plus tard », glissement, retour).
      await showAndProcessProximityVote(context, event);
    } finally {
      _validationSheetOpen = false;
      if (mounted && _validationHighlightAlert != null) {
        setState(() => _validationHighlightAlert = null);
      }
    }
  }

  /// Zoom de centrage pour une demande de confirmation : plus un autre
  /// signalement est proche du point à confirmer, plus on zoome afin que les
  /// deux points ne puissent pas être confondus.
  ///
  /// Seuils (distance au signalement visible le plus proche, hors cible) :
  ///   ≤ 15 m → 20.0 | ≤ 30 m → 19.5 | ≤ 60 m → 19.0 | ≤ 120 m → 18.5 | sinon 18.0
  double _zoomForValidationAlert(Alert alert) => validationZoomFor(
        target: alert.position,
        otherAlertPositions:
            _remoteAlerts.where((a) => a.id != alert.id).map((a) => a.position),
      );

  /// Centre la carte sur le signalement à confirmer (coupe le suivi de la
  /// position utilisateur pour ne pas ramener la carte ailleurs).
  void _focusOnValidationAlert(Alert alert) {
    _applyMapFocus(MapFocusRequest(
      position: alert.position,
      zoom: _zoomForValidationAlert(alert),
    ));
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _desktopPollingTimer?.cancel();
    _compassSub?.cancel();
    _gyroSub?.cancel();
    _accelSub?.cancel();
    _userAccelSub?.cancel();
    _smoothTicker?.dispose();
    _displayPositionNotifier.dispose();
    _displayHeadingNotifier.dispose();
    _gpsReliability.dispose();
    _localReportTimer?.cancel();
    unawaited(WakelockPlus.disable());
    _collectivePanicSub?.cancel();
    _proximityValidationSub?.cancel();
    _alertsSub?.cancel();
    if (_streetMedicListener != null) {
      StreetMedicService.instance.activeStreetmedics
          .removeListener(_streetMedicListener!);
    }
    if (_trustPositionsListener != null) {
      TrustGroupService.instance.positions
          .removeListener(_trustPositionsListener!);
    }
    StreetMedicService.instance.medicNavigationTarget
        .removeListener(_onMedicNavigationTarget);
    MapFocusService.instance.request.removeListener(_onMapFocusRequested);
    EventManager.instance.tick.removeListener(_onEventsTick);
    _tileProvider.dispose();
    _mapController.dispose();
    super.dispose();
  }

  // --------------------------------------------------------------------------
  // GPS
  // --------------------------------------------------------------------------

  Future<void> _initUserLocation() async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    setState(() {
      _locating = true;
      _positionError = null;
    });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        setState(() {
          _locating = false;
          _positionError = s.mapGpsOff;
        });
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) {
          setState(() {
            _locating = false;
            _positionError = s.mapGpsDenied;
          });
          return;
        }
      }
      if (perm == LocationPermission.deniedForever) {
        setState(() {
          _locating = false;
          _positionError = s.mapGpsDeniedForever;
        });
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      if (!mounted) return;
      setState(() {
        _userPosition = pos;
        _locating = false;
      });
      StreetMedicService.instance.updatePosition(pos.latitude, pos.longitude);
      _animateToUser();
      unawaited(_positionSub?.cancel());
      _isTracking = true;
      // Suit l'utilisateur par défaut : la carte reste centrée sur la position
      // GPS pendant les déplacements (comme Google Maps).
      _followUser = true;
      if (_isDesktop) {
        // Desktop : polling thread-safe (getCurrentPosition). Évite le crash
        // "non-platform thread" du flux getPositionStream (geolocator_windows).
        _startDesktopPolling();
      } else {
        _positionSub = Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 2, // Ecoute fine pour détecter les micro-mouvements
          ),
        ).listen(
          _onPositionUpdate,
          onError: (Object e) {
            // Localisation coupée / service GPS désactivé : dégradation
            // propre, SANS crash. (L'absence d'onError ici faisait que
            // l'erreur non gérée du flux plantait toute l'app.)
            if (kDebugMode) debugPrint('[MapScreen] Flux GPS en erreur : $e');
            if (!mounted) return;
            _isTracking = false;
            _followUser = false;
            setState(() {
              _locating = false;
              _positionError = '${s.mapGpsError} $e';
            });
          },
          cancelOnError: true,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _locating = false;
          _positionError = '${s.mapGpsError} $e';
        });
      }
    }
  }

  /// Traite une nouvelle position GPS (appelé par le flux natif sur
  /// mobile/web ET par le polling thread-safe sur Desktop).
  void _onPositionUpdate(Position p) {
    if (!mounted) return;

    final now = DateTime.now();
    // Horodatage de MESURE du fix (et non sa réception) : les positions GNSS
    // sont délivrées avec une latence (≈ 0,2 à 1 s). Ancrer l'extrapolation
    // sur la réception faisait « reculer » la cible de `vitesse × latence` à
    // chaque nouveau fix (saccades en voiture) : on utilise l'heure du fix,
    // bornée pour ignorer une horloge aberrante.
    final fixMeasuredAt = _fixMeasuredAt(p, now);
    final prev = _previousPosition;
    final prevFixAt = _lastFixAt;
    double speed = p.speed > 0 ? p.speed : 0.0; // m/s (négatif/0 = inconnu)
    double distFromPrev = 0;
    double dtPrev = 0;

    if (prev != null) {
      distFromPrev = Geolocator.distanceBetween(
        prev.latitude,
        prev.longitude,
        p.latitude,
        p.longitude,
      );
      if (prevFixAt != null) {
        dtPrev = fixMeasuredAt.difference(prevFixAt).inMicroseconds / 1e6;
      }
      // Fallback vitesse : certains appareils renvoient speed = 0/absent.
      if (speed <= 0 && dtPrev > 0.2 && dtPrev < 5.0 && distFromPrev > 1.0) {
        final computed = distFromPrev / dtPrev;
        if (computed <= 70.0) speed = computed;
      }
    }

    // ── Mode véhicule (hystérésis sur la vitesse GPS) ──────────────────
    // En voiture : le cap de l'utilisateur suit le déplacement GPS, pas
    // l'orientation physique du téléphone (phone en poche / sur support).
    final vehicle = nextVehicleMode(current: _vehicleMode, speedMps: speed);
    if (vehicle != _vehicleMode) {
      _vehicleMode = vehicle;
      if (kDebugMode) {
        debugPrint('[MapScreen] mode véhicule: $_vehicleMode '
            '(${(speed * 3.6).round()} km/h)');
      }
    }

    // Trous de signal GPS (> 4 s) : on réinitialise les debounces et on ne
    // dérive pas de cap à partir de deux fixes trop éloignés dans le temps.
    if (dtPrev > 4.0) {
      _offRoute.clearDebounce();
      _movementAccumulator = 0.0;
    }

    if (prev != null) {
      // [2] Seuil GPS 5 m : calcule le déplacement effectif depuis la
      // dernière position connue. Si < 5 m → cache la flèche directionnelle.
      _movementAccumulator += distFromPrev;
      if (_movementAccumulator >= 5.0) {
        _hasMovedBeyondThreshold = true;
      }

      // Saut GPS impossible (trou de signal, fix aberrant) : on ignore ce
      // fix pour le calcul de cap plutôt que de faire sauter l'orientation.
      final plausibleJump =
          !(dtPrev > 3.0 || (dtPrev > 0 && distFromPrev / dtPrev > 70.0));

      if (_vehicleMode) {
        // Cap = direction du déplacement (course GPS), référence prioritaire.
        if (p.heading >= 0) {
          _gpsBearing = p.heading;
        } else if (plausibleJump && distFromPrev > 2.0) {
          _gpsBearing = computeBearingDeg(prev, p);
        }
        if (_gpsBearing >= 0) {
          _headingFusion.feedAbsolute(_gpsBearing, 0.7);
        }
      } else if (plausibleJump && distFromPrev > 2.0 && speed > 1.0) {
        // À pied / vélo : le cap GPS corrige en douceur le cap fusionné.
        _gpsBearing = computeBearingDeg(prev, p);
        _headingFusion.feedAbsolute(_gpsBearing, 0.35);
      }
    } else {
      // Première position — réinitialise l'accumulateur.
      _movementAccumulator = 0.0;
      _hasMovedBeyondThreshold = false;
    }

    // Réinitialise l'accumulateur si l'appareil s'est arrêté (speed ≈ 0).
    if (speed < 0.3) {
      _movementAccumulator = 0.0;
      _hasMovedBeyondThreshold = false;
    }

    _previousPosition = p;
    _lastFixAt = fixMeasuredAt;
    StreetMedicService.instance.updatePosition(p.latitude, p.longitude);
    // On diffère le setState au prochain frame pour garantir l'exécution
    // sur le thread principal Flutter (UI Thread).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Fiabilité de la position : prévient l'utilisateur du risque d'erreur
      // si le GPS est imprécis (précision inconnue ou > 40 m).
      _updateGpsReliability(p);
      // Tracking Route Safe : progression grisée + détection d'écart.
      _updateRouteTracking(p);
      // Navigation TC : alerte avant-dernier arrêt + approche de l'arrivée.
      _updateTransitAlightAlerts(p);
      // Zoom automatique : 5 prochaines minutes visibles (vitesse) et
      // approche de la prochaine manœuvre en voiture.
      _updateNavigationZoom(p, speed);

      // Position affichée : recalage direct sur le fix s'il est très loin de
      // la position lissée (reprise après perte de GPS), sinon le ticker
      // interpole/extrapole en douceur. Hors suivi (pas de ticker actif), le
      // marqueur reste strictement sur le dernier fix.
      final fix = LatLng(p.latitude, p.longitude);
      final smoothingActive = _followUser || _followHeading || _isTracking;
      if (!smoothingActive) {
        _displayPosition = fix;
        _displayPositionNotifier.value = fix;
      } else if (_displayPosition == null ||
          const Distance().distance(_displayPosition!, fix) > 100) {
        _displayPosition = fix;
        _displayPositionNotifier.value = fix;
      }

      setState(() {
        _userPosition = p;
        _userSpeed = speed;
        // Fallback : cap GPS si aucun compas/mag disponible (hors véhicule).
        if (!_vehicleMode && p.heading >= 0 && _compassHeading < 0) {
          _headingFusion.feedAbsolute(p.heading, 0.5);
        }
        _userHeading = _headingFusion.heading;
      });
      // Suivi fluide : la rotation et le centrage sont interpolés par le
      // ticker (chemin angulaire le plus court + extrapolation GPS).
      //
      // ⚠️ Ne relance le lissage que si la position a VRAIMENT bougé : au
      // repos, le jitter GPS de quelques mètres ne doit pas déclencher une
      // animation à 60 fps à chaque fix (1 Hz) — sinon le CPU reste saturé
      // même quand rien ne bouge.
      final shown = _displayPosition;
      final movedSinceShown = shown == null
          ? double.infinity
          : const Distance().distance(shown, fix);
      final restartMeters =
          speed < 0.5 ? _kSmoothRestartIdleMeters : _kSmoothRestartMovingMeters;
      if ((_followUser || _followHeading || _isTracking) &&
          (movedSinceShown > restartMeters || speed > 1.5 || _followHeading)) {
        _ensureSmoothTicker();
      }
    });
  }

  /// Horodatage de MESURE d'un fix GPS (`Position.timestamp`), avec repli sur
  /// l'heure de réception [receivedAt] si l'horodatage est manifestement
  /// inexploitable (date sentinelle, horloge dans le futur).
  DateTime _fixMeasuredAt(Position p, DateTime receivedAt) {
    final raw = p.timestamp;
    if (raw.year < 2000) return receivedAt;
    if (raw.isAfter(receivedAt.add(const Duration(seconds: 1)))) {
      return receivedAt;
    }
    return raw;
  }

  /// `true` sur un OS Desktop (Windows / macOS / Linux).
  bool get _isDesktop {
    try {
      return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    } catch (_) {
      return false; // web : dart:io indisponible
    }
  }

  Timer? _desktopPollingTimer;

  /// Polling GPS thread-safe sur Desktop : appelle `getCurrentPosition` toutes
  /// les 5 s au lieu du flux `getPositionStream` (crash « non-platform thread »
  /// du plugin geolocator_windows).
  void _startDesktopPolling() {
    _desktopPollingTimer?.cancel();
    _desktopPollingTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _pollDesktopPosition(),
    );
    _pollDesktopPosition(); // premier appel immédiat
    if (kDebugMode) {
      debugPrint('[MapScreen] Mode Desktop — polling GPS 5 s (thread-safe)');
    }
  }

  Future<void> _pollDesktopPosition() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );
      if (mounted) _onPositionUpdate(pos);
    } catch (e) {
      if (kDebugMode) debugPrint('[MapScreen] erreur polling GPS : $e');
    }
  }

  /// Recentre la carte sur la position GPS en CONSERVANT le zoom courant.
  /// Le niveau de zoom reste libre : on recentre simplement sans l'écraser.
  void _animateToUser() {
    final pos = _userPosition;
    if (pos == null) return;
    void doMove() {
      try {
        final zoom = _mapController.camera.zoom;
        _mapController.move(LatLng(pos.latitude, pos.longitude), zoom);
      } catch (e) {
        debugPrint('[MapScreen] Échec recentrage caméra: $e');
      }
    }

    try {
      doMove();
    } catch (_) {
      WidgetsBinding.instance.addPostFrameCallback((_) => doMove());
    }
    // Le ticker de lissage s'arrête dès convergence : on le relance pour que
    // la remise en suivi (recentrage / bouton « me suivre ») reste interpolée.
    if (_mapReady) _ensureSmoothTicker();
  }

  /// Oriente la carte selon le cap (mode « heading-up »). La rotation est
  /// interpolée en douceur par le ticker de suivi (_onSmoothTick), qui utilise
  /// le chemin angulaire le plus court et les corrections GPS.
  void _rotateMapToHeading() {
    _ensureSmoothTicker();
  }

  /// Écoute le compas (gyroscope + magnétomètre) du téléphone et oriente la
  /// carte en conséquence. Le cap boussole devient prioritaire sur le cap GPS
  /// de déplacement, afin que la flèche et la carte suivent l'orientation
  /// physique du téléphone, même à l'arrêt.
  void _startCompassListener() {
    // flutter_compass n'a d'implémentation native que sur Android/iOS. Sur les
    // autres plateformes (Windows, web…), on ne tente pas d'ouvrir le flux du
    // compas (sinon MissingPluginException) ; on s'appuie sur le cap GPS seul.
    if (!kIsWeb && !(Platform.isAndroid || Platform.isIOS)) return;
    final events = FlutterCompass.events;
    if (events == null) return;
    _compassSub = events.listen((event) {
      final h = event.heading;
      if (h == null || !mounted) return;
      // En véhicule : le cap suit le déplacement GPS (calculé depuis les
      // positions), PAS l'orientation physique du téléphone — en voiture
      // l'appareil n'est pas forcément pointé dans le sens de la marche.
      if (_vehicleMode) return;
      // Le compas est fusionné avec le cap GPS, puis la carte est orientée de
      // façon fluide par le ticker (plus aucune rotation brutale).
      double trust = 0.18;
      if (!_headingFusion.level) trust *= 0.5;
      if (_headingFusion.turnRateDegPerSec.abs() > 20.0) {
        trust = math.min(trust * 1.8, 0.9);
      }
      _headingFusion.feedAbsolute(h, trust);
      // ⚠️ PAS de setState ici : le flux compas émet à haute fréquence
      // (~15 Hz sur Android) et chaque setState reconstruisait tout l'écran
      // (FlutterMap + marqueurs) sans nécessité — `_compassHeading` et
      // `_userHeading` ne sont lus que par la logique interne (jamais dans
      // `build()`). La rotation de la flèche est déjà poussée frame par frame
      // par le ticker via `_displayHeadingNotifier` (cf. `_buildUserMarker`).
      // Seul le choix d'affichage « point vs flèche » (`_shouldShowArrow`)
      // dépend de ces champs : si ce choix change (ex : première acquisition
      // du compas), on planifie alors UN SEUL rebuild différé après le frame.
      final wasShowingArrow = _shouldShowArrow;
      _compassHeading = h;
      _userHeading = _headingFusion.heading;
      if (!wasShowingArrow && _shouldShowArrow && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
      // Relance le lissage (donc le ticker, arrêté dès convergence) si le cap
      // de la carte ou la flèche s'écarte FRANCHEMENT de ce qui est affiché.
      // L'hystérésis est indispensable : le magnétomètre émet ~15 Hz et son
      // bruit ne doit pas relancer une frame à chaque échantillon.
      if (shouldRestartHeadingSmoothing(
        displayedDeg: _displayHeadingNotifier.value,
        fusedDeg: _headingFusion.heading,
        followHeading: _followHeading,
        arrowVisible: _shouldShowArrow,
        restartThresholdDeg: _kSmoothHeadingRestartDeg,
      )) {
        _ensureSmoothTicker();
      }
    }, onError: (_) {
      // Capteur indisponible : on conserve le cap GPS (heading de déplacement).
    });
  }

  // --------------------------------------------------------------------------
  // Capteurs inertiels & fusion de cap
  // --------------------------------------------------------------------------

  /// Démarre l'écoute brute du gyroscope et de l'accéléromètre (sensors_plus),
  /// en complément du compas `flutter_compass`. Ces capteurs permettent de
  /// lisser l'orientation sans dépendre uniquement du magnétomètre, qui peut
  /// sembler « bloqué » dans certaines directions.
  void _startInertialSensors() {
    // sensors_plus ne prend pas en charge Windows/Linux/macOS.
    if (!kIsWeb && !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      _gyroSub = gyroscopeEventStream().listen((e) {
        if (!mounted) return;
        _headingFusion.onGyroscope(e.x, e.y, e.z, DateTime.now());
      }, onError: (_) {});
    } catch (e) {
      debugIgnored('map_screen', e);
    }
    try {
      _accelSub = accelerometerEventStream().listen((e) {
        if (!mounted) return;
        _headingFusion.onAccelerometer(e.x, e.y, e.z);
      }, onError: (_) {});
    } catch (e) {
      debugIgnored('map_screen', e);
    }
    try {
      _userAccelSub = userAccelerometerEventStream().listen((e) {
        if (!mounted) return;
        _headingFusion.onUserAccelerometer(e.x, e.y, e.z);
      }, onError: (_) {});
    } catch (e) {
      debugIgnored('map_screen', e);
    }
  }

  /// Démarre le ticker de lissage (rotation + centrage interpolés par frame).
  void _ensureSmoothTicker() {
    _smoothTicker ??= createTicker(_onSmoothTick);
    if (!_smoothTicker!.isActive) {
      _lastSmoothTick = null;
      _smoothTicker!.start();
    }
  }

  /// Arrête le ticker dès qu'aucun suivi n'est plus nécessaire.
  void _stopSmoothTickerIfIdle() {
    if (_followUser || _followHeading || _isTracking) return;
    _smoothTicker?.stop();
  }

  // ── Convergence du lissage (anti-boucle de rendu) ───────────────────────
  //
  // ⚠️ Sans ces seuils, le ticker de lissage tournait à 60 fps EN PERMANENCE :
  // `_followUser` est vrai dès la première localisation, et `_onSmoothTick`
  // appelait `_mapController.move()` + la notification du marqueur à CHAQUE
  // frame, même carte immobile. Mesuré au repos sur le moto g06 (debug) :
  // ~50 % CPU sur le thread UI + ~45 % sur le raster (1 cœur en continu),
  // batterie vidée, et — le thread plateforme/UI étant fusionné — ANR
  // « Input dispatching timed out » quand le thread est saturé
  // (T65Plus 17:21, moto g06 17:22, RSS ~500 Mo + swap).
  //
  // Principe : le ticker s'arrête dès que la carte a rejoint sa cible, et
  // n'est relancé que par un événement réel (fix GPS, cap qui change
  // franchement) — avec hystérésis pour que le bruit du magnétomètre /
  // gyroscope ne relance pas la boucle.

  /// En deçà, considérer la position affichée / la caméra comme sur sa cible.
  static const double _kSmoothPosEpsilonMeters = 0.05;

  /// En deçà, considérer le zoom comme sur sa cible.
  static const double _kSmoothZoomEpsilon = 0.002;

  /// Zone morte du cap (degrés) : en dessous, la flèche / la carte en mode
  /// « cap » ne sont PAS réanimées. Le magnétomètre bruite de ±0,5-1° en
  /// permanence : sans cette zone morte, le lissage ne convergeait jamais et
  /// le ticker tournait à 60 fps au repos (mesuré : ~95 % d'un cœur CPU).
  static const double _kSmoothHeadingDeadbandDeg = 0.5;

  /// Écart de cap (degrés) au-delà duquel un événement compas relance le
  /// lissage. Doit rester NETTEMENT supérieur au bruit du magnétomètre pour
  /// ne pas relancer une frame à chaque échantillon (≈15 Hz).
  static const double _kSmoothHeadingRestartDeg = 1.5;

  /// Déplacement minimal (m) du fix GPS pour relancer le lissage en mouvement.
  static const double _kSmoothRestartMovingMeters = 0.5;

  /// Déplacement minimal (m) pour relancer le lissage à l'arrêt : au repos, le
  /// jitter GPS de quelques mètres ne doit pas déclencher d'animation.
  static const double _kSmoothRestartIdleMeters = 4.0;

  /// Interpole, à chaque frame, la rotation et le centrage de la carte vers
  /// leurs cibles courantes (rotation fluide + suivi GPS fluide).
  ///
  /// La cible de position est extrapolée entre deux fixes GPS (dead
  /// reckoning court, vitesse + cap) : sans cela la carte avançait par
  /// saccades d'un fix à l'autre (≈1 Hz), surtout visible en voiture.
  void _onSmoothTick(Duration elapsed) {
    if (!mounted || !_mapReady) return;
    final dt = _lastSmoothTick == null
        ? 0.016
        : ((elapsed - _lastSmoothTick!).inMicroseconds / 1e6)
            .clamp(0.0, 0.1)
            .toDouble();
    _lastSmoothTick = elapsed;

    // Vrai tant qu'une animation est encore en cours : si rien ne bouge plus
    // à la fin du tick, le ticker est arrêté (aucune frame tant qu'un
    // événement réel — fix GPS, cap modifié — ne le relance). Voir les seuils
    // `_kSmooth*` : sans cela, 60 fps en continu même carte immobile.
    var stillAnimating = false;

    if (_followHeading) {
      final target = -_headingFusion.heading;
      try {
        final current = _mapController.camera.rotation;
        final delta = shortestAngleDelta(current, target);
        // Zone morte : sous ~0,5° (bruit du magnétomètre), la carte est
        // considérée réglée → aucune frame.
        if (delta.abs() > _kSmoothHeadingDeadbandDeg) {
          stillAnimating = true;
          // En véhicule, rotation un peu plus douce pour absorber le bruit du
          // cap GPS (1 Hz) sans à-coups.
          final rate = _vehicleMode ? 7.0 : 14.0;
          final t = 1.0 - math.exp(-dt * rate);
          final next = current + delta * t;
          // Pas de `rotate()` inutile : chaque appel redessine la carte.
          if ((next - current).abs() > 0.0005) _mapController.rotate(next);
        }
      } catch (e) {
        debugIgnored('map_screen', e);
      }
    }

    final pos = _userPosition;
    if (pos != null && (_followUser || _followHeading || _isTracking)) {
      final fix = LatLng(pos.latitude, pos.longitude);
      final fixAt = _lastFixAt;
      // Temps écoulé depuis la MESURE du dernier fix (latence GNSS incluse) :
      // l'extrapolation reste continue d'un fix à l'autre.
      var elapsedSinceFix = fixAt == null
          ? 0.0
          : DateTime.now().difference(fixAt).inMicroseconds / 1e6;
      if (!elapsedSinceFix.isFinite || elapsedSinceFix < 0) {
        elapsedSinceFix = 0.0;
      }

      // Cap LIVE issu de la fusion de capteurs (gyroscope + cap GPS) : mis à
      // jour en continu entre deux fixes, contrairement à `_userHeading`
      // (copie figée à chaque fix). La flèche et l'extrapolation pivotent donc
      // dans les virages au lieu de « sauter » au fix suivant.
      final headingNow = _headingFusion.heading;
      _updateDisplayHeading(headingNow, dt);

      // Cible de position : extrapolation LE LONG DU TRACÉ quand un itinéraire
      // est suivi (le marqueur épouse les virages et reste collé à la route) ;
      // sinon extrapolation en ligne droite (cap + vitesse).
      final target = _extrapolatedTarget(
        fix: fix,
        elapsedSinceFix: elapsedSinceFix,
        headingDeg: headingNow,
      );

      var display = _displayPosition ?? fix;
      // Saut GPS important (reprise après perte de signal) → recalage direct.
      if (const Distance().distance(display, fix) > 100) {
        display = fix;
      }
      // Lissage exponentiel de la position affichée : absorbe les micro-sauts
      // des fixes GPS et fait glisser le marqueur en continu.
      final tPos = 1.0 - math.exp(-dt * 5.5);
      final nextDisplay = LatLng(
        display.latitude + (target.latitude - display.latitude) * tPos,
        display.longitude + (target.longitude - display.longitude) * tPos,
      );
      // Le marqueur n'est reconstruit que s'il bouge vraiment (> 1 cm) :
      // inutile de notifier à chaque frame quand la position est stabilisée.
      final moved = const Distance().distance(display, nextDisplay);
      _displayPosition = nextDisplay;
      if (moved > 0.01) {
        _displayPositionNotifier.value = nextDisplay;
      }
      if (const Distance().distance(nextDisplay, target) >
          _kSmoothPosEpsilonMeters) {
        stillAnimating = true;
      }
      // La flèche de cap est lissée elle aussi : tant qu'elle s'écarte du cap
      // fusionné de plus que la zone morte (bruit du magnétomètre), il reste
      // une animation en cours.
      if (_shouldShowArrow &&
          shortestAngleDelta(
                      _displayHeadingNotifier.value, _headingFusion.heading)
                  .abs() >
              _kSmoothHeadingDeadbandDeg) {
        stillAnimating = true;
      }

      if (_followUser) {
        try {
          final camera = _mapController.camera;
          final c = camera.center;
          final t = 1.0 - math.exp(-dt * 10.0);
          final lat = c.latitude + (nextDisplay.latitude - c.latitude) * t;
          final lng = c.longitude + (nextDisplay.longitude - c.longitude) * t;
          var zoom = camera.zoom;
          final targetZoom = _navigationTargetZoom;
          if (targetZoom != null) {
            // Zoom de navigation (5 prochaines minutes visibles / approche
            // d'une manœuvre en voiture) : animé en douceur, jamais sauté.
            final tz = 1.0 - math.exp(-dt * 3.0);
            zoom = zoom + (targetZoom - zoom) * tz;
          }
          final centerErr = const Distance().distance(c, nextDisplay);
          final zoomErr =
              targetZoom == null ? 0.0 : (targetZoom - camera.zoom).abs();
          if (centerErr > _kSmoothPosEpsilonMeters ||
              zoomErr > _kSmoothZoomEpsilon) {
            stillAnimating = true;
            _mapController.move(LatLng(lat, lng), zoom);
          }
        } catch (e) {
          debugIgnored('map_screen', e);
        }
      }
    }

    // Convergé : la carte, le marqueur et la flèche ont rejoint leurs cibles.
    // On arrête le ticker — plus AUCUNE frame tant qu'un fix GPS / un
    // changement de cap ne relance pas le lissage (`_ensureSmoothTicker`).
    if (!stillAnimating) {
      _lastSmoothTick = null;
      _smoothTicker?.stop();
    }
  }

  /// Lisse le cap affiché de la flèche utilisateur (chemin angulaire le plus
  /// court) et notifie le marqueur sans rebuild de l'écran.
  void _updateDisplayHeading(double headingDeg, double dt) {
    if (!_displayHeadingInitialized) {
      _displayHeadingInitialized = true;
      _displayHeadingNotifier.value = normalizeDeg360(headingDeg);
      return;
    }
    final current = _displayHeadingNotifier.value;
    final delta = shortestAngleDelta(current, headingDeg);
    // Zone morte : sous ~0,5°, c'est du bruit de magnétomètre — on ne touche
    // pas à la flèche (et donc aucune frame n'est nécessaire).
    if (delta.abs() <= _kSmoothHeadingDeadbandDeg) return;
    // En véhicule : rotation un peu plus douce pour absorber le bruit du cap
    // GPS (correction à chaque fix) sans à-coups.
    final rate = _vehicleMode ? 10.0 : 14.0;
    final t = 1.0 - math.exp(-dt * rate);
    final next = normalizeDeg360(current + delta * t);
    if (shortestAngleDelta(current, next).abs() > 0.01) {
      _displayHeadingNotifier.value = next;
    }
  }

  /// Distance (m) maximale entre l'utilisateur et l'itinéraire pour extrapoler
  /// la position LE LONG du tracé. Au-delà, l'utilisateur est hors route :
  /// extrapolation en ligne droite classique (cap + vitesse).
  static const double _kRouteFollowMaxDistanceMeters = 45.0;

  /// Cible de position entre deux fixes GPS (voir [_onSmoothTick]).
  LatLng _extrapolatedTarget({
    required LatLng fix,
    required double elapsedSinceFix,
    required double headingDeg,
  }) {
    if (_userSpeed <= 1.5) return fix;
    final route = _safeRoutePoints;
    final alongAtFix = _routeAlongAtFixMeters;
    final distanceAtFix = _routeDistanceAtFixMeters;
    if (_isTracking &&
        route != null &&
        route.length >= 2 &&
        alongAtFix != null &&
        distanceAtFix != null &&
        distanceAtFix <= _kRouteFollowMaxDistanceMeters) {
      final along = extrapolateAlongRoute(
        route: route,
        cumulative: _routeCumulativeFor(route),
        alongAtFixMeters: alongAtFix,
        speedMps: _userSpeed,
        elapsedSeconds: elapsedSinceFix,
      );
      if (along != null) return along;
    }
    return extrapolatePosition(
      fix: fix,
      speedMps: _userSpeed,
      headingDeg: headingDeg,
      elapsedSeconds: elapsedSinceFix,
    );
  }

  /// Distances cumulées de [route] (cache invalidé dès que le tracé change).
  List<double> _routeCumulativeFor(List<LatLng> route) {
    final cached = _routeCumulative;
    if (cached != null &&
        identical(_routeCumulativeSource, route) &&
        cached.length == route.length) {
      return cached;
    }
    final cum = routeCumulativeDistances(route);
    _routeCumulative = cum;
    _routeCumulativeSource = route;
    return cum;
  }

  /// Réinitialise l'état d'extrapolation le long du tracé (nouveau tracé ou
  /// itinéraire supprimé).
  void _resetRouteFollowState() {
    _routeAlongAtFixMeters = null;
    _routeDistanceAtFixMeters = null;
    _routeCumulative = null;
    _routeCumulativeSource = null;
  }

  // --------------------------------------------------------------------------
  // Gestion dynamique du curseur (flèche vs point)
  // --------------------------------------------------------------------------

  /// [2] Affiche la flèche directionnelle uniquement si l'appareil a
  /// effectivement bougé de plus de 5 m (seuil effectif anti-oscillations GPS).
  /// Avec la boussole (gyroscope) active, on l'affiche aussi à l'arrêt car
  /// l'orientation physique du téléphone est connue.
  bool get _shouldShowArrow {
    if (_compassHeading >= 0) return true;
    if (_headingFusion.isMoving) return true;
    return _hasMovedBeyondThreshold && _userHeading >= 0 && _userSpeed > 0.5;
  }

  Marker _buildUserMarker([LatLng? displayPosition]) {
    final pos = _userPosition!;
    final point = displayPosition ?? LatLng(pos.latitude, pos.longitude);
    final showArrow = _shouldShowArrow;
    final accuracy = pos.accuracy;
    return Marker(
      point: point,
      width: 56,
      height: 56,
      // Cap lissé mis à jour à chaque frame par le ticker : la flèche pivote
      // en continu (plus de rotation par paliers d'un fix GPS à l'autre).
      child: ValueListenableBuilder<double>(
        valueListenable: _displayHeadingNotifier,
        builder: (context, heading, _) => UserHeadingMarker(
          heading: heading,
          accuracy: accuracy,
          showArrow: showArrow,
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Marqueur local de signalement immédiat
  // --------------------------------------------------------------------------

  Marker? _buildLocalReportMarker() {
    final pos = _localReportMarker;
    if (pos == null) return null;
    // Couleur basée sur le type d'alerte (utilise _localReportType).
    final color = _localReportType == AlertType.autre
        ? const Color(0xFF2E7D32)
        : _localReportType == AlertType.barrage
            ? const Color(0xFFD32F2F)
            : StreetPhareTheme.primary;
    return Marker(
      point: pos,
      // Garde l'icône droite quand la carte tourne (garde le nord).
      rotate: true,
      width: 44,
      height: 44,
      child: Container(
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.85),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.4),
              blurRadius: 8,
              spreadRadius: 2,
            ),
          ],
        ),
        child: const Icon(Icons.add_alert, color: Colors.white, size: 22),
      ),
    );
  }

  /// Icône glissable/déposable affichée pendant le mode « placement ».
  ///
  /// La POINTE (bas du widget) doit coïncider exactement avec [point], la
  /// coordonnée du signalement. Pour cela :
  ///   - `alignment: Alignment.topCenter` place le bord bas du marqueur sur
  ///     [point] (au lieu du centre par défaut) ;
  ///   - le contenu est ancré en bas afin que la pointe de `arrow_drop_down`
  ///     soit au bord bas ;
  ///   - une petite cible semi-transparente est dessinée exactement sous la
  ///     flèche, centrée sur la position de dépôt.
  Marker? _buildPlacementMarker() {
    final type = _pendingReportType;
    final point = _placementPoint;
    if (type == null || point == null) return null;

    const double targetSize = 14;

    return Marker(
      point: point,
      // Garde l'icône droite quand la carte tourne (garde le nord).
      rotate: true,
      // Ancrage : la pointe (bas) coïncide avec la coordonnée exacte.
      alignment: Alignment.topCenter,
      width: 64,
      // Hauteur confortable : cercle (~46) + flèche (28). Le contenu est
      // ancré en bas ; la cible dépasse légèrement sous la pointe
      // (clipBehavior: none l'autorise).
      height: 96,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          // Pin (cercle + flèche) : draggable, pointe alignée sur le point.
          Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPlacementDragStart,
            onPointerMove: _onPlacementDragMove,
            onPointerUp: (_) => _onPlacementDragEnd(),
            onPointerCancel: (_) => _onPlacementDragEnd(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: type.color,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: [
                      BoxShadow(
                        color: type.color.withValues(alpha: 0.5),
                        blurRadius: 12,
                        spreadRadius: 3,
                      ),
                    ],
                  ),
                  child: Icon(type.icon, color: Colors.white, size: 30),
                ),
                // Pointe visuelle indiquant le point exact de dépôt.
                Icon(Icons.arrow_drop_down, color: type.color, size: 28),
              ],
            ),
          ),
          // Petite cible fine, centrée exactement sous la flèche.
          // Décale de la moitié de la taille (targetSize / 2) pour que le
          // centre de la cible coïncide avec la pointe (= position exacte).
          Transform.translate(
            offset: const Offset(0.0, 7.0),
            child: IgnorePointer(child: _buildPlacementTarget(targetSize)),
          ),
        ],
      ),
    );
  }

  /// Petite cible fine et semi-transparente (anneau + point central) qui
  /// matérialise le point EXACT où le signalement sera posé.
  Widget _buildPlacementTarget(double size) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.9),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 2,
            spreadRadius: 0.5,
          ),
        ],
      ),
      child: Center(
        child: Container(
          width: size * 0.3,
          height: size * 0.3,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: 0.95),
          ),
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Zone de signalement autorisée (cercle discret autour de l'utilisateur)
  // --------------------------------------------------------------------------

  /// Vrai si l'icône de placement se trouve hors de la zone autorisée
  /// (au-delà de [kMaxReportDistanceMeters] de la position de l'utilisateur).
  bool get _isPlacementOutOfZone {
    final userPos = _userPosition;
    final point = _placementPoint;
    if (userPos == null || point == null) return false;
    return !isWithinReportZone(
      LatLng(userPos.latitude, userPos.longitude),
      point,
    );
  }

  /// Cercle de la zone de signalement maximale autorisée, centré sur la
  /// position de l'utilisateur. Rendu discret (remplissage très léger,
  /// contour fin) pour rester lisible sans masquer la carte ; le contour
  /// passe en rouge dès que l'icône glissée sort de la zone.
  List<CircleMarker> _buildReportZoneCircles() {
    final pos = _userPosition;
    if (pos == null) return const [];
    final center = LatLng(pos.latitude, pos.longitude);
    final outOfZone = _isPlacementOutOfZone;
    final color =
        outOfZone ? StreetPhareTheme.danger : StreetPhareTheme.primary;
    return [
      CircleMarker(
        point: center,
        radius: kMaxReportDistanceMeters,
        useRadiusInMeter: true,
        color: color.withValues(alpha: 0.10),
        borderColor: color.withValues(alpha: outOfZone ? 0.75 : 0.55),
        borderStrokeWidth: outOfZone ? 2.0 : 1.5,
      ),
    ];
  }

  /// Halo du signalement en cours de confirmation : cercle au sol autour du
  /// point à confirmer (couleur du type), affiché pendant que la feuille de
  /// validation est ouverte. Vide s'il n'y a aucune demande en cours.
  List<CircleMarker> _buildValidationHighlightCircles() {
    final alert = _validationHighlightAlert;
    if (alert == null) return const [];
    final color = alertMarkerColor(alert.type);
    return [
      CircleMarker(
        point: alert.position,
        radius: 22,
        useRadiusInMeter: true,
        color: color.withValues(alpha: 0.20),
        borderColor: const Color(0xFFFFEB3B),
        borderStrokeWidth: 3,
      ),
    ];
  }

  // --------------------------------------------------------------------------
  // Appui long sur la carte → point utilisateur + Route Safe
  // --------------------------------------------------------------------------

  void _onMapLongPress(TapPosition tapPos, LatLng latlng) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    HapticFeedback.heavyImpact();
    AppPreferencesStore.instance.setUserPoint(
      latlng.latitude,
      latlng.longitude,
    );
    setState(() => _userPointMarker = latlng);

    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          backgroundColor: StreetPhareTheme.surface,
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          content: Row(
            children: [
              Icon(Icons.location_on,
                  color: StreetPhareTheme.primary, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  s.mapUserPointDefined,
                  style: TextStyle(color: StreetPhareTheme.textPrimary),
                ),
              ),
            ],
          ),
        ),
      );
    _triggerRouteSafe(overrideDestination: latlng);
  }

  // --------------------------------------------------------------------------
  // Route Safe — calcul avec failover
  // --------------------------------------------------------------------------

  Future<void> _triggerRouteSafe({LatLng? overrideDestination}) async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final prefs = AppPreferencesStore.instance.value;
    final events = EventManager.instance.value;

    LatLng? destination = overrideDestination;
    String destinationLabel = s.mapDestinationUserPoint;

    if (destination == null) {
      final userLatLng = _userPosition != null
          ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
          : null;

      switch (prefs.routeDestinationType) {
        case RouteDestinationType.eventPoint:
          // [1] Verrouillage : aucun événement chargé → avertissement
          if (events.isEmpty) {
            showEventNoEventWarningDialog(context);
            return;
          }
          final idx0 = prefs.activeEventIndex.clamp(0, events.length - 1);
          destination = events[idx0].destination;
          destinationLabel = '${s.mapDestinationEvent} (${events[idx0].title})';

        case RouteDestinationType.safeZoneOrCareCenter:
          // [1] Priorité absolue : Zone Safe OU Centre de soins le plus proche
          if (userLatLng != null && events.isNotEmpty) {
            final idx = prefs.activeEventIndex.clamp(0, events.length - 1);
            final safeZone = events[idx].nearestSafeZone(userLatLng);
            if (safeZone != null) {
              destination = safeZone.position;
              destinationLabel =
                  '🛡 ${s.mapDestinationSafeZone} : ${safeZone.label}';
            } else {
              final center = events[idx].nearestCareCenter(userLatLng);
              if (center != null) {
                destination = center.position;
                destinationLabel =
                    '🏥 ${s.mapDestinationCareCenter} : ${center.label}';
              }
            }
          }

        case RouteDestinationType.careCenter:
          if (userLatLng != null && events.isNotEmpty) {
            final idx = prefs.activeEventIndex.clamp(0, events.length - 1);
            final center = events[idx].nearestCareCenter(userLatLng);
            if (center != null) {
              destination = center.position;
              destinationLabel =
                  '${s.mapDestinationCareCenter} : ${center.label}';
            }
          }

        case RouteDestinationType.exitPoint:
          if (userLatLng != null && events.isNotEmpty) {
            final idx = prefs.activeEventIndex.clamp(0, events.length - 1);
            final exit = events[idx].nearestExitPoint(userLatLng);
            if (exit != null) {
              destination = exit.position;
              destinationLabel = '${s.mapDestinationExit} : ${exit.label}';
            }
          }

        case RouteDestinationType.userPoint:
          if (prefs.userPointLatitude != null &&
              prefs.userPointLongitude != null) {
            destination = LatLng(
              prefs.userPointLatitude!,
              prefs.userPointLongitude!,
            );
            destinationLabel = s.mapDestinationUserPoint;
          }
      }
    }

    if (destination == null) {
      await _triggerRouteSafeFailover();
      return;
    }
    await _computeAndShowRoute(destination, destinationLabel);
  }

  Future<void> _triggerRouteSafeFailover() async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final prefs = AppPreferencesStore.instance.value;
    final events = EventManager.instance.value;
    final userLatLng = _userPosition != null
        ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
        : null;

    if (userLatLng == null || events.isEmpty) {
      showNoDestinationErrorSnack(context);
      return;
    }

    final idx = prefs.activeEventIndex.clamp(0, events.length - 1);
    final event = events[idx];

    final safeZone = event.nearestSafeZone(userLatLng);
    if (safeZone != null) {
      await _computeAndShowRoute(
        safeZone.position,
        '${s.mapDestinationSafeZone} : ${safeZone.label}',
        isFailover: true,
      );
      return;
    }

    final careCenter = event.nearestCareCenter(userLatLng);
    if (careCenter != null) {
      await _computeAndShowRoute(
        careCenter.position,
        '${s.mapDestinationCareCenter} : ${careCenter.label}',
        isFailover: true,
      );
      return;
    }

    showNoDestinationErrorSnack(context);
  }

  /// Met à jour la fiabilité de la position GPS courante et prévient
  /// l'utilisateur du risque d'erreur si elle est jugée peu fiable :
  ///   - précision inconnue (`hasAccuracy == false` → le plugin geolocator
  ///     met `0.0` par défaut), non finie ou ≤ 0 ;
  ///   - ou précision > `kMaxTrustedAccuracyMeters` (40 m).
  ///
  /// La décision (hystérésis de 2 fixes, anti-spam d'une alerte par minute,
  /// levée de l'état sur un fix fiable) est prise par [GpsReliabilityMonitor] ;
  /// cet écran se contente d'afficher l'avertissement demandé et de
  /// journaliser les changements d'état en debug. Un bandeau discret reste
  /// affiché sur la carte tant que la position est peu fiable.
  ///
  /// Les décisions de navigation (écart de route, arrivée, alerte TC) sont
  /// déjà suspendues pour ces fixes par les gardes `isGpsAccuracyReliable`.
  void _updateGpsReliability(Position p) {
    final event = _gpsReliability.registerFix(
      accuracyMeters: p.accuracy,
      hasAccuracy: p.hasAccuracy,
    );
    if (kDebugMode) {
      switch (event) {
        case GpsReliabilityEvent.recovered:
          debugPrint('[MapScreen] position GPS fiable rétablie '
              '(± ${p.accuracy.toStringAsFixed(1)} m)');
        case GpsReliabilityEvent.warn:
          final accuracy = _gpsReliability.accuracyMeters;
          debugPrint('[MapScreen] position GPS peu fiable — '
              '${accuracy != null ? '± ${accuracy.toStringAsFixed(1)} m' : 'précision inconnue'}');
        case GpsReliabilityEvent.reliable:
        case GpsReliabilityEvent.pending:
        case GpsReliabilityEvent.throttled:
          break;
      }
    }
    if (event == GpsReliabilityEvent.warn) {
      unawaited(
          _warnGpsUnreliable(accuracyMeters: _gpsReliability.accuracyMeters));
    }
  }

  /// Libellé du bandeau « position GPS peu fiable » (précision réelle si
  /// connue, sinon « précision inconnue »).
  String _gpsUnreliableBadge(AppLocalizations s) {
    final accuracy = _gpsUnreliableAccuracy;
    if (accuracy == null) return s.mapGpsUnreliableBadgeUnknown;
    return s.mapGpsUnreliableBadge(accuracy.round().toString());
  }

  /// Recalcule la cible de zoom automatique de navigation (à chaque fix GPS) :
  ///   * 5 prochaines minutes de trajet visibles (le zoom suit la vitesse :
  ///     plus l'utilisateur est rapide, plus la carte dézoome) ;
  ///   * en voiture, approche de la prochaine manœuvre (≤ 2000 m) : l'étape
  ///     reste visible et le zoom se resserre à mesure que l'utilisateur
  ///     avance, jusqu'au zoom maximal.
  ///
  /// Actif uniquement quand un itinéraire est lancé ET que le suivi de
  /// l'utilisateur est actif (`_followUser`). Le zoom est ensuite animé en
  /// douceur par le ticker de suivi (`_onSmoothTick`), jamais sauté d'un coup.
  void _updateNavigationZoom(Position p, double speedMps) {
    final route = _safeRoutePoints;
    if (!_mapReady ||
        !_isTracking ||
        !_followUser ||
        route == null ||
        route.length < 2) {
      _navigationTargetZoom = null;
      return;
    }

    double width;
    double height;
    try {
      final viewport = _mapController.camera.nonRotatedSize;
      width = viewport.width;
      height = viewport.height;
    } catch (_) {
      return;
    }
    if (width <= 0 || height <= 0) return;

    final target = navigationZoomTarget(
      userPosition: LatLng(p.latitude, p.longitude),
      route: route,
      speedMps: speedMps,
      vehicleMode: _vehicleMode,
      viewportSize: Size(width, height),
      maneuvers: _routeManeuvers,
    );
    if (target == null) return;
    // Hystérésis : on ne remplace la cible que si elle s'écarte nettement de
    // la précédente — évite un « pompage » du zoom (et des rechargements de
    // tuiles) quand la cible oscille légèrement d'un fix à l'autre.
    final previous = _navigationTargetZoom;
    if (previous != null &&
        (target.zoom - previous).abs() < kNavigationZoomTargetHysteresis) {
      return;
    }
    _navigationTargetZoom = target.zoom;
  }

  /// Avertit l'utilisateur que la position GPS est peu fiable : l'itinéraire
  /// et les alertes (sortie de route, arrivée, descente TC) peuvent être
  /// erronés tant que la précision n'est pas rétablie.
  Future<void> _warnGpsUnreliable({double? accuracyMeters}) async {
    if (!mounted) return;
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final message = accuracyMeters != null
        ? s.mapGpsUnreliableAccuracy(accuracyMeters.round().toString())
        : s.mapGpsUnreliableUnknown;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFFFF6F00),
          duration: const Duration(seconds: 6),
          behavior: SnackBarBehavior.floating,
          content: Row(
            children: [
              const Icon(Icons.gps_not_fixed, color: Colors.white, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.mapGpsUnreliableTitle,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      message,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
  }

  /// Met à jour le suivi de la Route Safe à partir d'un fix GPS :
  ///   - grise la portion déjà parcourue (pour éviter de rebrousser chemin),
  ///   - détecte un écart > seuil et le signale, avec garde-fous GPS
  ///     (fix imprécis ignoré, écart à confirmer ~4 s sur plusieurs fixes,
  ///     cooldown anti-spam).
  ///
  /// ⚠️ N'est appelée QUE depuis `_onPositionUpdate`, avec le fix GPS **brut**
  /// (jamais avec la position extrapolée/lissée du ticker) : en voiture
  /// notamment, la sortie de route n'est vérifiée qu'à l'arrivée d'un fix GPS
  /// réel et frais, avec la même règle de seuil (précision + marge 5 m).
  void _updateRouteTracking(Position p) {
    final route = _safeRoutePoints;
    if (!_isTracking || route == null || route.length < 2) {
      _passedRoutePoints = null;
      _offRoute.rearm();
      _routeAlongAtFixMeters = null;
      _routeDistanceAtFixMeters = null;
      return;
    }

    // ── Arrivée à destination ────────────────────────────────────────────
    // Dès que l'utilisateur atteint la destination (rayon d'arrivée, fix
    // fiable), on le félicite et on lui propose de terminer la navigation.
    // On n'évalue alors plus l'écart « hors itinéraire ».
    if (_checkArrival(p)) return;

    final user = LatLng(p.latitude, p.longitude);
    final split = splitRouteAtUser(
        user: user, route: route, cumulative: _routeCumulativeFor(route));
    _passedRoutePoints = split.passed;
    // Ancre de l'extrapolation le long du tracé (ticker de suivi) : la
    // progression et l'écart à la route sont issus du fix GPS brut.
    _routeAlongAtFixMeters = split.alongMeters;
    _routeDistanceAtFixMeters = split.distanceMeters;

    // ── Robustesse GPS ───────────────────────────────────────────────────
    // Un fix imprécis (perte de signal, tunnel, ville dense, reprise après
    // coupure) ne doit ni déclencher ni réarmer la détection « hors
    // itinéraire » : sinon l'app sollicite l'utilisateur à tort et en boucle.
    // En véhicule, un fix trop ancien (rejoué / mis en cache) est également
    // ignoré : on attend le prochain fix GPS frais.
    final fixAgeSeconds =
        DateTime.now().difference(p.timestamp).inMicroseconds / 1e6;
    final offRoute = evaluateOffRouteFix(
      distanceToRouteMeters: split.distanceMeters,
      gpsAccuracyMeters: p.accuracy,
      hasAccuracy: p.hasAccuracy,
      fixAgeSeconds: fixAgeSeconds,
      vehicleMode: _vehicleMode,
      baseMeters: _kOffRouteThresholdMeters,
      maxAccuracyMeters: _kMaxAccuracyForOffRouteMeters,
    );
    if (offRoute == null) {
      _offRoute.registerFix(offRoute: null);
      return;
    }

    // Debounce (≥ 4 s et plusieurs fixes réels consécutifs), armement et
    // anti-spam : la décision est prise par [OffRouteMonitor].
    final offRouteConfirmed = _offRoute.registerFix(
      offRoute: offRoute,
      promptActive: _offRoutePromptActive,
      recalculating: _routeRecalculating,
    );
    if (!offRouteConfirmed) return;

    if (_vehicleMode) {
      // En voiture : le recalcul est AUTOMATIQUE dès que la sortie de
      // trajet est confirmée (aucune action demandée au conducteur) ;
      // le nouvel itinéraire recommandé est appliqué directement.
      if (kDebugMode) {
        debugPrint('[Navigation] hors itinéraire (voiture) → '
            'recalcul automatique');
      }
      unawaited(_recalculateRouteFromCurrentPosition(
        autoSelectRecommended: true,
      ));
    } else {
      unawaited(_promptOffRoute());
    }
  }

  /// Détecte l'arrivée à destination et propose de terminer la navigation.
  ///
  /// Retourne `true` si l'utilisateur est arrivé (le reste du suivi — écart
  /// hors-itinéraire — n'est alors plus évalué).
  bool _checkArrival(Position p) {
    // Destination : point mémorisé du calcul, sinon fin du tracé.
    final dest = _routeDestination ??
        (_safeRoutePoints != null && _safeRoutePoints!.isNotEmpty
            ? _safeRoutePoints!.last
            : null);
    if (dest == null) return false;

    // Rayon d'arrivée (fix fiable), délai de grâce et « une seule
    // félicitation par itinéraire » : la décision est prise par
    // [ArrivalMonitor].
    final outcome = _arrival.checkArrival(
      position: LatLng(p.latitude, p.longitude),
      destination: dest,
      accuracyMeters: p.accuracy,
      hasAccuracy: p.hasAccuracy,
      routeStartedAt: _routeStartedAt,
      promptActive: _arrivalPromptActive,
    );
    if (outcome == ArrivalOutcome.notArrived) return false;
    if (outcome == ArrivalOutcome.arrivedWithPrompt) {
      unawaited(_promptArrival());
    }
    return true;
  }

  /// Dialogue de fin de navigation : félicite l'utilisateur (« Vous êtes
  /// arrivé(e) ») et propose de terminer la navigation (arrêt du suivi +
  /// suppression du tracé).
  Future<void> _promptArrival() async {
    if (_arrivalPromptActive || !mounted) return;
    _arrivalPromptActive = true;

    final label = _routeDestinationLabel;
    final stopNavigation = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.flag, color: Color(0xFF2E7D32), size: 28),
            SizedBox(width: 10),
            Expanded(child: Text('Vous êtes arrivé(e)')),
          ],
        ),
        content: Text(
          label.isEmpty
              ? 'Vous êtes arrivé(e) à destination.'
              : 'Vous êtes arrivé(e) à destination :\n$label',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Continuer'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: const Text('Terminer la navigation'),
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.primary,
              foregroundColor: Colors.black,
            ),
          ),
        ],
      ),
    );

    _arrivalPromptActive = false;
    if (stopNavigation == true && mounted) {
      _finishNavigation();
    }
  }

  /// Termine la navigation : arrête le suivi de l'itinéraire et supprime le
  /// tracé de la carte (Route Safe + portion parcourue + restrictions).
  void _finishNavigation() {
    if (!mounted) return;
    setState(() {
      _safeRoutePoints = null;
      _passedRoutePoints = null;
      _restrictedSegments = const [];
    });
    _routeDestination = null;
    _routeDestinationLabel = '';
    _routeStartedAt = null;
    _arrival.reset();
    _transitMonitor = null;
    _routeManeuvers = const [];
    _navigationTargetZoom = null;
    _activeRouteMode = null;
    _resetRouteFollowState();
    _offRoute.reset();
    _applyWakelock();
    _stopSmoothTickerIfIdle();
    if (kDebugMode) {
      debugPrint('[MapScreen] arrivée confirmée — navigation terminée, '
          'trajet supprimé');
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          backgroundColor: Color(0xFF2E7D32),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 4),
          content: Row(
            children: [
              Icon(Icons.flag, color: Colors.white, size: 20),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Navigation terminée — trajet supprimé.',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      );
  }

  // --------------------------------------------------------------------------
  // Navigation transports en commun — alerte de descente
  // --------------------------------------------------------------------------

  /// Initialise le moniteur de descente TC pour un itinéraire accepté.
  void _initTransitAlightMonitor(RouteResult route) {
    final transitLegs =
        route.transitLegs.where((l) => !l.isWalk).toList(growable: false);
    _transitMonitor = transitLegs.isEmpty
        ? null
        : TransitAlightMonitor(transitLegs: transitLegs);
  }

  /// À chaque position GPS : évalue les alertes de descente TC (position de
  /// l'avant-dernier arrêt, approche temporelle de l'arrivée).
  void _updateTransitAlightAlerts(Position p) {
    final monitor = _transitMonitor;
    if (monitor == null || _safeRoutePoints == null) return;
    final notifications = monitor.update(
      now: DateTime.now(),
      position: LatLng(p.latitude, p.longitude),
      gpsAccuracyMeters: p.accuracy,
      hasAccuracy: p.hasAccuracy,
    );
    for (final n in notifications) {
      _dispatchTransitAlight(n);
    }
  }

  /// Exécute les effets d'un événement de descente TC : message visuel,
  /// vibration, et son (si l'audio est activé dans les réglages).
  void _dispatchTransitAlight(TransitAlightNotification n) {
    final leg = n.leg;
    final alightName = (leg.toName ?? '').trim().isEmpty
        ? 'arrêt suivant'
        : leg.toName!.trim();
    final audio = AppPreferencesStore.instance.value.transitAlightSoundEnabled;

    switch (n.event) {
      case TransitAlightEvent.penultimateStopReached:
        // Alerte forte : message visuel + vibration insistante + son.
        _vibrateTransit(3);
        _playTransitSound(3, enabled: audio);
        showTransitAlightDialog(context, leg);
        break;
      case TransitAlightEvent.arrivalIn20s:
        _vibrateTransit(1);
        _playTransitSound(1, enabled: audio);
        showTransitSnack(
            context, 'Arrivée dans ~20 s — descendez à : $alightName');
        break;
      case TransitAlightEvent.arrivalIn5s:
        _vibrateTransit(2);
        _playTransitSound(2, enabled: audio);
        showTransitSnack(
          context,
          'Descendez maintenant : $alightName',
          strong: true,
        );
        break;
    }
  }

  /// Vibration répétée [count] fois (impulsions espacées de 320 ms).
  void _vibrateTransit(int count) {
    for (var i = 0; i < count; i++) {
      Future<void>.delayed(Duration(milliseconds: i * 320), () {
        if (!mounted) return;
        HapticFeedback.heavyImpact();
      });
    }
  }

  /// Son système répété [count] fois (désactivable via le réglage
  /// « Son des alertes de descente » ; la vibration reste toujours active).
  void _playTransitSound(int count, {required bool enabled}) {
    if (!enabled) return;
    for (var i = 0; i < count; i++) {
      Future<void>.delayed(Duration(milliseconds: i * 320), () {
        if (!mounted) return;
        SystemSound.play(SystemSoundType.alert);
      });
    }
  }

  /// Active/désactive le maintien d'écran allumé selon qu'une Route Safe est
  /// en cours de suivi.
  void _applyWakelock() {
    final keepAwake = _isTracking && _safeRoutePoints != null;
    if (keepAwake) {
      unawaited(WakelockPlus.enable());
    } else {
      unawaited(WakelockPlus.disable());
    }
  }

  /// Affiche la confirmation « hors itinéraire » et, le cas échéant,
  /// recalcule un nouvel itinéraire depuis la position actuelle.
  Future<void> _promptOffRoute() async {
    if (_offRoutePromptActive || !mounted) return;
    _offRoutePromptActive = true;

    final bool? recalc = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hors itinéraire'),
        content: const Text(
          'Vous vous êtes éloigné(e) de la route. '
          'Souhaitez-vous calculer un nouvel itinéraire ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Non'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Recalculer'),
          ),
        ],
      ),
    );

    _offRoutePromptActive = false;
    if (recalc == true && mounted) {
      await _recalculateRouteFromCurrentPosition();
    }
  }

  /// Relance un calcul d'itinéraire vers la dernière destination mémorisée,
  /// depuis la position GPS actuelle.
  ///
  /// [autoSelectRecommended] : `true` pour le recalcul AUTOMATIQUE en voiture
  /// (sortie de trajet confirmée) — l'itinéraire recommandé est alors appliqué
  /// directement, sans feuille de sélection à valider.
  Future<void> _recalculateRouteFromCurrentPosition({
    bool autoSelectRecommended = false,
  }) async {
    if (_routeRecalculating) return;
    final dest = _routeDestination;
    if (dest == null) {
      await _triggerRouteSafe();
      return;
    }
    final mode = _activeRouteMode ??
        AppPreferencesStore.instance.value.defaultTransportMode ??
        AppPreferencesStore.instance.value.lastTransportMode ??
        'pedestrian';
    _offRoute.rearm();
    _routeRecalculating = true;
    try {
      await _computeAndShowRoute(
        dest,
        _routeDestinationLabel,
        transportMode: mode,
        autoSelectRecommended: autoSelectRecommended,
      );
    } finally {
      _routeRecalculating = false;
    }
  }

  /// Calcule, à la demande (bouton « Voir les routes alternatives » de la
  /// feuille de sélection), des itinéraires alternatifs réellement distincts
  /// du tracé recommandé : la 2e route la moins longue, puis la 3e.
  Future<List<RouteResult>> _loadAlternativeRoutes({
    required LatLng start,
    required LatLng end,
    required List<RouteResult> existingRoutes,
    required RoutingProfile profile,
    required AvoidanceFilters filters,
  }) async {
    final result = await SafeRoutePlanner.instance.computeAlternatives(
      start: start,
      end: end,
      existingRoutes: existingRoutes,
      profile: profile,
      filters: filters,
    );
    if (kDebugMode) {
      debugPrint('[Navigation] alternatives → ${result.routes.length} '
          'itinéraire(s) distinct(s) (source=${result.source})');
    }
    return result.routes;
  }

  // --------------------------------------------------------------------------
  // Calcul de route et affichage du résultat
  // --------------------------------------------------------------------------

  Future<void> _computeAndShowRoute(
    LatLng destination,
    String destinationLabel, {
    bool isFailover = false,
    String? transportMode,
    bool autoSelectRecommended = false,
  }) async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final start = _userPosition != null
        ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
        : null;

    if (start == null) {
      showNoDestinationErrorSnack(context);
      return;
    }

    // Mémorise la destination pour permettre un recalcul « hors itinéraire ».
    _routeDestination = destination;
    _routeDestinationLabel = destinationLabel;

    // Choix du mode de transport :
    //   1. `transportMode` forcé par l'appelant (ex : icône d'événement) ;
    //   2. mode PAR DÉFAUT défini dans Réglages → Carte & itinéraires :
    //      la navigation démarre DIRECTEMENT, sans popup (enchaînement de
    //      plusieurs trajets sans friction) ;
    //   3. sinon popup bloquante (pré-remplie avec le dernier mode utilisé).
    final prefs = AppPreferencesStore.instance.value;
    String chosenMode;
    if (transportMode != null) {
      chosenMode = transportMode;
    } else if (prefs.defaultTransportMode != null) {
      chosenMode = prefs.defaultTransportMode!;
      if (kDebugMode) {
        debugPrint('[Navigation] mode par défaut (paramètres) → $chosenMode '
            '(lancement direct, sans popup)');
      }
    } else {
      final chosen = await _showTransportModePopup(
        currentMode: prefs.lastTransportMode ?? 'pedestrian',
      );
      if (chosen == null || !mounted) return;
      chosenMode = chosen;
      await AppPreferencesStore.instance.setLastTransportMode(chosenMode);
    }

    // Détermine le profil de routage selon le mode choisi.
    final routingProfile = transportModeToRoutingProfile(chosenMode);

    // ── Log diagnostic horodaté ────────────────────────────────────────
    final now = DateTime.now();
    final ts = '[${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}]';
    final profileLabel = chosenMode == 'car'
        ? 'voiture'
        : chosenMode == 'transit'
            ? 'transports'
            : 'piéton';
    debugPrint('$ts [Navigation] Envoi de la demande d\'itinéraire —'
        ' Profil: $profileLabel');
    // ────────────────────────────────────────────────────────────────────

    if (!mounted) return;
    showRouteSafeProgressSnack(
      context,
      isFailover
          ? s.mapRouteSafeFailover(destinationLabel)
          : s.mapRouteSafeCalculating(destinationLabel),
      isFailover: isFailover,
    );

    final filters = AvoidanceFilterStore.instance.value;

    // Multi-itinéraires (≤ 3) + garantie « 0 risque » via SafeRoutePlanner.
    final result = await SafeRoutePlanner.instance.computeRoutes(
      start: start,
      end: destination,
      profile: routingProfile,
      filters: filters,
    );

    if (!mounted) return;

    if (result.isNotEmpty) {
      final routes = result.routes;
      if (!mounted) return;
      final RouteResult? selected;
      if (autoSelectRecommended) {
        // Recalcul automatique (voiture hors itinéraire) : l'itinéraire
        // recommandé est appliqué directement, sans feuille de sélection.
        selected = routes.first;
      } else {
        selected = await RouteResultSheet.show(
          context,
          routes: routes,
          warnings: result.warnings,
          // Alternatives calculées à la demande (JIT) depuis le dialogue
          // d'aperçu. Quand le moteur a déjà fourni plusieurs tracés, la
          // feuille les affiche directement ; sinon on force le calcul d'un
          // tracé réellement différent (2e route la moins longue) en
          // contournant l'itinéraire recommandé.
          onRequestAlternatives: routes.length > 1
              ? null
              : () => _loadAlternativeRoutes(
                    start: start,
                    end: destination,
                    existingRoutes: routes,
                    profile: routingProfile,
                    filters: filters,
                  ),
        );
      }

      if (!mounted || selected == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
        }
        return;
      }
      // Copie non-nulle (promotion de type utilisable dans les closures).
      final RouteResult route = selected;

      // Le tracé est maintenant visible sur la carte.
      setState(() {
        _safeRoutePoints = route.points;
        _passedRoutePoints = null;
        _restrictedSegments = const [];
      });
      // Nouveau tracé : l'extrapolation le long de la route repart de zéro
      // (progression reconstruite au prochain fix GPS).
      _resetRouteFollowState();
      // Nouvelle navigation : réinitialise les garde-fous d'arrivée et
      // d'écart « hors itinéraire » (délai de grâce avant l'arrivée).
      _routeStartedAt = DateTime.now();
      _arrival.reset();
      _arrivalPromptActive = false;
      _offRoute.reset();
      _activeRouteMode = chosenMode;
      _routeManeuvers = navigationManeuvers(
        route: route.points,
        steps: route.steps,
        segments: route.segments,
      );
      _navigationTargetZoom = null;
      _initTransitAlightMonitor(route);
      _applyWakelock();
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      if (autoSelectRecommended) {
        // Confirmation discrète du recalcul automatique (voiture).
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: StreetPhareTheme.surface,
            duration: const Duration(seconds: 4),
            behavior: SnackBarBehavior.floating,
            content: Row(
              children: [
                Icon(Icons.alt_route,
                    color: StreetPhareTheme.primary, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.routeRecalculated(
                      route.distanceLabel,
                      route.durationLabel,
                    ),
                    style: TextStyle(color: StreetPhareTheme.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      _fitRouteBounds(route.points);
      _applyRoadRestrictions(route, routingProfile);
      return;
    }

    // Aucun itinéraire routable (SPG / GraphHopper / OSRM) n'a pu être
    // calculé. On n'affiche JAMAIS de tracé « à vol d'oiseau » : une
    // alternative doit suivre la voirie réelle. On prévient donc
    // l'utilisateur qu'aucun itinéraire n'est disponible (message dédié :
    // une destination existe bien, c'est le calcul qui a échoué).
    if (kDebugMode) {
      debugPrint('[Navigation] ❌ aucun itinéraire — '
          'source=${result.source} warnings=${result.warnings}');
    }
    if (mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }
    showNoDestinationErrorSnack(context, message: s.routeNotFound);
  }

  /// Affiche un popup bloquant demandant le mode de transport.
  /// Retourne le mode choisi sous forme de String ('pedestrian', 'car', 'transit').
  Future<String?> _showTransportModePopup({String? currentMode}) async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: StreetPhareTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.alt_route, color: StreetPhareTheme.primary, size: 24),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                s.routeTitle,
                style: TextStyle(
                  color: StreetPhareTheme.textPrimary,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              s.mapDestinationLongPressHint,
              style: TextStyle(
                color: StreetPhareTheme.textSecondary,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 16),
            MapTransportOption(
              icon: Icons.directions_walk,
              label: s.transportModePedestrian,
              onTap: () => Navigator.of(ctx).pop('pedestrian'),
            ),
            const SizedBox(height: 8),
            MapTransportOption(
              icon: Icons.directions_car,
              label: s.transportModeCar,
              onTap: () => Navigator.of(ctx).pop('car'),
            ),
            const SizedBox(height: 8),
            MapTransportOption(
              icon: Icons.directions_bus,
              label: s.transportModeTransit,
              onTap: () => Navigator.of(ctx).pop('transit'),
            ),
            const SizedBox(height: 12),
            Text(
              'Astuce : définissez un mode par défaut dans Réglages → '
              'Carte & itinéraires pour lancer directement les itinéraires '
              'suivants, sans cette fenêtre.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: StreetPhareTheme.textSecondary,
                fontSize: 11,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Centre et zoome la carte pour afficher l'INTÉGRALITÉ du trajet.
  void _fitRouteBounds(List<LatLng> points) {
    if (points.isEmpty) return;
    double minLat = points.first.latitude;
    double maxLat = points.first.latitude;
    double minLng = points.first.longitude;
    double maxLng = points.first.longitude;
    for (final p in points) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    final center = LatLng(
      (minLat + maxLat) / 2,
      (minLng + maxLng) / 2,
    );

    // Calcul du zoom dynamique basé sur la distance A→B à vol d'oiseau.
    double zoom = 13.0;
    if (points.length >= 2) {
      final start = points.first;
      final dest = points.last;
      final dLat = (dest.latitude - start.latitude) * math.pi / 180.0;
      final dLng = (dest.longitude - start.longitude) * math.pi / 180.0;
      final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
          math.cos(start.latitude * math.pi / 180.0) *
              math.cos(dest.latitude * math.pi / 180.0) *
              math.sin(dLng / 2) *
              math.sin(dLng / 2);
      final distMeters =
          6371000.0 * 2.0 * math.atan2(math.sqrt(a), math.sqrt(1 - a));

      // Zoom inversé : veut voir ~1.5× la distance sur l'écran (600 px approx).
      final midLatRad = center.latitude * math.pi / 180.0;
      final metersPerPixelAt17 = 0.597 * math.cos(midLatRad);
      final targetMetersPerPx = (distMeters * 1.5) / 600.0;
      final rawZoom =
          17.0 - math.log(targetMetersPerPx / metersPerPixelAt17) / math.ln2;
      zoom = rawZoom.clamp(10.0, 16.5);
    }

    void doMove() {
      try {
        _mapController.move(center, zoom);
      } catch (e) {
        debugPrint('[MapScreen] Échec animation bounds: $e');
      }
    }

    try {
      doMove();
    } catch (_) {
      WidgetsBinding.instance.addPostFrameCallback((_) => doMove());
    }
  }

  /// Détecte les portions restreintes d'un itinéraire et, en mode
  /// voiture/urgence, met à jour la surbrillance + avertit l'utilisateur.
  void _applyRoadRestrictions(RouteResult route, RoutingProfile profile) {
    final isMotor = profile == RoutingProfile.vehicle ||
        profile == RoutingProfile.emergency;
    if (!isMotor) {
      if (_restrictedSegments.isNotEmpty) {
        setState(() => _restrictedSegments = const []);
      }
      return;
    }

    final segments = SafeRoutePlanner.instance.detectRestrictedSegments(
      route.points,
    );
    setState(() => _restrictedSegments = segments);

    if (segments.isEmpty) return;

    // Alerte sonore + retour haptique.
    SystemSound.play(SystemSoundType.alert);
    HapticFeedback.vibrate();

    if (mounted) {
      showRoadViolationWarningDialog(context, segments);
    }
  }

  /// Calcule et trace une « route safe » vers un point (icône d'événement),
  /// sans popup de choix du mode : utilise le mode de transport par défaut.
  Future<void> _triggerSafeRouteToPoint(
      LatLng destination, String label) async {
    final prefs = AppPreferencesStore.instance.value;
    final mode =
        prefs.defaultTransportMode ?? prefs.lastTransportMode ?? 'pedestrian';
    await _computeAndShowRoute(destination, label, transportMode: mode);
  }

  // --------------------------------------------------------------------------
  // Sélecteur de destination
  // --------------------------------------------------------------------------

  Future<void> _openDestinationSelector() async {
    final selected = await showModalBottomSheet<RouteDestinationType>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => MapDestinationSelectorSheet(
        events: EventManager.instance.value,
        strings: lookupAppLocalizations(AppLocale.instance.value.locale),
      ),
    );

    // Fermé sans changement → on ne fait rien.
    if (selected == null) return;

    // La destination a changé → recalcul immédiat de l'itinéraire.
    await _triggerRouteSafe();
  }

  // --------------------------------------------------------------------------
  // Messagerie Hive P2P
  // --------------------------------------------------------------------------

  void _openMessaging() {
    final pos = _userPosition != null
        ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
        : null;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HiveMessagingScreen(userPosition: pos),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Signalement — feedback local immédiat
  // --------------------------------------------------------------------------

  Future<void> _openReportSheet() async {
    final type = await ReportBottomSheet.show(context);
    if (type == null || !mounted) return;
    _enterReportPlacement(type);
  }

  /// Entre en mode « choisir l'endroit » : affiche une icône glissable
  /// initialement positionnée sur l'utilisateur (ou le centre de la carte).
  void _enterReportPlacement(ReportType type) {
    final pos = _userPosition != null
        ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
        : _mapController.camera.center;
    setState(() {
      _pendingReportType = type;
      _placementPoint = pos;
    });
  }

  /// Annule le placement en cours.
  void _cancelReportPlacement() {
    if (!mounted) return;
    setState(() {
      _pendingReportType = null;
      _placementPoint = null;
    });
  }

  /// Verrouille la carte dès que le doigt appuie sur l'icône de placement.
  void _onPlacementDragStart(PointerDownEvent event) {
    setState(() => _draggingPlacement = true);
  }

  /// Déplace l'icône glissable en convertissant le delta d'écran en coordonnées.
  void _onPlacementDragMove(PointerMoveEvent event) {
    if (!_draggingPlacement) return;
    final point = _placementPoint;
    if (point == null) return;
    final screen = _mapController.camera.latLngToScreenOffset(point);
    final moved = _mapController.camera.screenOffsetToLatLng(
      screen + event.delta,
    );
    setState(() => _placementPoint = moved);
  }

  /// Déverrouille la carte au relâchement de l'icône.
  void _onPlacementDragEnd() {
    if (_draggingPlacement) {
      setState(() => _draggingPlacement = false);
    }
  }

  /// Confirme le signalement à la position choisie.
  Future<void> _confirmReportPlacement() async {
    final type = _pendingReportType;
    final point = _placementPoint;
    if (type == null || point == null) return;

    // ── Vérification de distance (anti-spam) ───────────────────────────
    // L'utilisateur ne peut signaler qu'à moins de 50 m de sa position réelle :
    // cela évite de spammer la carte à distance et garantit qu'il a
    // réellement la zone en vue.
    final userPos = _userPosition;
    if (userPos == null) {
      showReportSnackBar(
        context,
        'Position GPS indisponible. Activez la localisation et réessayez.',
        icon: Icons.location_off,
        backgroundColor: StreetPhareTheme.danger,
      );
      return;
    }
    final distance = const Distance().distance(
      LatLng(userPos.latitude, userPos.longitude),
      point,
    );
    if (distance > kMaxReportDistanceMeters) {
      showReportSnackBar(
        context,
        'Signalement trop éloigné (${distance.round()} m). '
        'Placez l\'icône à moins de '
        '${kMaxReportDistanceMeters.round()} m de votre position.',
        icon: Icons.wrong_location_outlined,
        backgroundColor: StreetPhareTheme.danger,
      );
      return;
    }

    final alertType = type.alertType;

    // Marqueur local immédiat (avant persistance réseau).
    _onLocalReportCreated(point, alertType);

    try {
      await NetworkCoordinator.instance.createAlert(
        type: alertType,
        latitude: point.latitude,
        longitude: point.longitude,
        description: type.label,
      );
      if (mounted) {
        showReportSnackBar(
          context,
          '✅ Signalement "${type.label}" enregistré.\n'
          'Visible des autres pairs dès 3 confirmations.',
          icon: type.icon,
          backgroundColor: type.color,
        );
      }
    } on SocketException {
      if (mounted) {
        showReportSnackBar(
          context,
          '📡 Signalement "${type.label}" enregistré localement.\n'
          'En attente d\'envoi — sera diffusé dès qu\'un pair est à portée.',
          icon: Icons.cloud_off,
          backgroundColor: StreetPhareTheme.primary,
        );
      }
    } catch (e) {
      if (mounted) {
        showReportSnackBar(
          context,
          'Erreur lors de l\'enregistrement : $e',
          icon: Icons.error_outline,
          backgroundColor: StreetPhareTheme.danger,
        );
      }
    }

    if (mounted) {
      setState(() {
        _pendingReportType = null;
        _placementPoint = null;
      });
    }
  }

  /// Callback déclenché dès la création locale du signalement.
  void _onLocalReportCreated(LatLng position, AlertType type) {
    if (!mounted) return;
    setState(() {
      _localReportMarker = position;
      _localReportType = type;
    });
    // Disparaît après 5 minutes (le temps que le signalement soit confirmé
    // par les pairs ou que l'utilisateur s'éloigne).
    _localReportTimer?.cancel();
    _localReportTimer = Timer(_kLocalReportMarkerLifetime, () {
      if (mounted) {
        setState(() {
          _localReportMarker = null;
          _localReportType = null;
        });
      }
    });
  }

  /// Label de version dynamique (ex: v0.4.0-alpha (Alpha)).
  String _buildVersionLabel() {
    final vc = VersionCheckService.instance;
    if (vc.isInitialized) {
      return AppVersion.parse('${vc.currentVersion}+${vc.buildNumber}').label;
    }
    return 'v0.4.0-alpha (Alpha)';
  }

  // --------------------------------------------------------------------------
  // Popup "À propos" (titre StreetPhare)
  // --------------------------------------------------------------------------

  void _showAboutDialog(BuildContext context) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.lightbulb, color: StreetPhareTheme.primary, size: 28),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                s.appTitle,
                style: TextStyle(
                  color: onSurface,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              MapAboutRow(
                  label: s.aboutVersion, value: _buildVersionLabel(), ctx: ctx),
              const SizedBox(height: 6),
              MapAboutRow(
                  label: s.aboutPlatform, value: 'Flutter / Dart', ctx: ctx),
              const SizedBox(height: 6),
              MapAboutRow(label: s.aboutLicense, value: 'GNU GPL v3', ctx: ctx),
              const SizedBox(height: 6),
              MapAboutRow(
                  label: s.aboutEncryption,
                  value: 'Hive local + Ed25519',
                  ctx: ctx),
              const SizedBox(height: 12),
              Text(
                s.aboutOpenSource,
                style: TextStyle(
                  color: StreetPhareTheme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                s.aboutDescription,
                style: TextStyle(
                  color: onSurface.withValues(alpha: 0.7),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.close),
          ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Intelligence collective — Alerte Panic Réseau
  // --------------------------------------------------------------------------

  void _onCollectivePanicAlert(CollectivePanicEvent event) {
    if (!mounted) return;
    // Son dédié aux alertes panic collectives (premier plan uniquement).
    unawaited(SoundService.instance.play(AppSound.panic));
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: StreetPhareTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: StreetPhareTheme.danger, width: 2),
        ),
        title: Row(
          children: [
            Icon(Icons.emergency, color: StreetPhareTheme.danger, size: 28),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                s.mapCollectivePanicTitle,
                style: TextStyle(
                  color: StreetPhareTheme.textPrimary,
                  fontSize: 17,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          s.mapCollectivePanicMessage(event.peerCount),
          style: TextStyle(
            color: StreetPhareTheme.textSecondary,
            fontSize: 14,
          ),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StreetPhareTheme.danger,
            ),
            onPressed: () {
              Navigator.of(ctx).pop();
              try {
                _mapController.move(event.center, 15.0);
              } catch (e) {
                debugPrint('[MapScreen] Échec navigation vers événement: $e');
              }
            },
            child: Text(s.mapViewOnMap),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.mapIgnore,
                style: TextStyle(color: StreetPhareTheme.textSecondary)),
          ),
        ],
      ),
    );
  }

  // --------------------------------------------------------------------------
  // Paramètres
  // --------------------------------------------------------------------------

  void _openSettings() => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
      );

  // --------------------------------------------------------------------------
  // PANIC
  // --------------------------------------------------------------------------

  Future<void> _triggerPanic() async {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final contacts = PanicContactStore.instance.value;
    if (contacts.isEmpty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: StreetPhareTheme.surface,
          title: Row(
            children: [
              Icon(Icons.warning_amber, color: StreetPhareTheme.danger),
              const SizedBox(width: 12),
              // Flexible : le titre passe à la ligne au lieu de déborder du
              // cadre (écrans étroits, grand facteur d'échelle du texte).
              Flexible(
                child: Text(
                  s.mapNoPanicContactTitle,
                  style: TextStyle(color: StreetPhareTheme.textPrimary),
                ),
              ),
            ],
          ),
          content: Text(
            s.mapNoPanicContactMessage,
            style: TextStyle(color: StreetPhareTheme.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(s.mapOpenSettings),
            ),
          ],
        ),
      );
      if (go == true && mounted) {
        // Raccourci direct : Paramètres → Urgence & sécurité, surbrillance
        // clignotante sur la section « Contacts d'urgence (PANIC) ».
        unawaited(SettingsScreen.openAt(
          context,
          section: SettingsSectionId.panicContacts,
        ));
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => AlertDialog(
        backgroundColor: StreetPhareTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: StreetPhareTheme.danger, width: 2),
        ),
        title: Row(
          children: [
            Icon(Icons.emergency, color: StreetPhareTheme.danger),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                s.mapPanicModeTitle,
                style: TextStyle(color: StreetPhareTheme.textPrimary),
              ),
            ),
          ],
        ),
        content: Text(
          s.mapPanicModeMessage(
            contacts.length,
            contacts.map((c) => '• ${c.name} (${c.phoneNumber})').join('\n'),
          ),
          style: TextStyle(color: StreetPhareTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(s.cancel),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: StreetPhareTheme.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(s.mapPanicModeActivate),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    // Numéros lus AVANT l'effacement d'urgence : le store des contacts est vidé
    // juste après, mais le SMS doit encore pouvoir partir.
    final phones = contacts.map((c) => c.phoneNumber).join(',');

    // Effacement d'urgence (« kill switch PANIC ») : dissolution du groupe de
    // confiance (positions des amis effacées, rotation des ID fixes), contacts
    // d'urgence, messages P2P, photos, alertes locales, journal… Le réseau
    // reste actif le temps que l'alerte PANIC parte (diffusion maillage + SMS).
    unawaited(EmergencyWipeService.instance.wipe());

    final position = await _getCurrentPositionSafe();

    if (position != null) {
      unawaited(NetworkCoordinator.instance.broadcastLocalPanic(
        latitude: position.latitude,
        longitude: position.longitude,
      ));
    }

    final message = _buildPanicMessage(position);
    final uri = Uri(
      scheme: 'sms',
      path: phones,
      queryParameters: {'body': message},
    );

    try {
      final launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) throw Exception('launchUrl returned false');
    } catch (e) {
      debugPrint('[Panic] impossible d\'ouvrir l\'app SMS : $e');
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: message));
      if (!mounted) return;
      unawaited(showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: StreetPhareTheme.surface,
          title: Row(
            children: [
              Icon(Icons.info_outline, color: StreetPhareTheme.primary),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  s.mapPanicSmsPreparedTitle,
                  style: TextStyle(color: StreetPhareTheme.textPrimary),
                ),
              ),
            ],
          ),
          content: Text(
            s.mapPanicSmsPreparedMessage(message),
            style: TextStyle(color: StreetPhareTheme.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.ok),
            ),
          ],
        ),
      ));
      return;
    }

    if (!mounted) return;
    unawaited(showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: StreetPhareTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.check_circle, color: StreetPhareTheme.primary),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                s.mapPanicAlertReadyTitle,
                style: TextStyle(color: StreetPhareTheme.textPrimary),
              ),
            ),
          ],
        ),
        content: Text(
          s.mapPanicAlertReadyMessage(contacts.length),
          style: TextStyle(color: StreetPhareTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.ok),
          ),
        ],
      ),
    ));
  }

  Future<Position?> _getCurrentPositionSafe() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) return null;
      }
      if (perm == LocationPermission.deniedForever) return null;
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
    } catch (e) {
      debugPrint('[Panic] erreur GPS : $e');
      return null;
    }
  }

  String _buildPanicMessage(Position? p) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final stamp = DateTime.now().toUtc().toIso8601String();
    final coords = p == null
        ? s.mapPanicNoGps
        : 'https://maps.google.com/?q=${p.latitude},${p.longitude} '
            '(${p.latitude.toStringAsFixed(5)}, ${p.longitude.toStringAsFixed(5)})';

    return s.mapPanicMessageBody(stamp, coords);
  }

  // --------------------------------------------------------------------------
  // Marqueurs d'alertes réseau (signalements validés / simulés)
  // --------------------------------------------------------------------------

  /// Construit les marqueurs des alertes réseau visibles.
  /// Un point n'apparaît que s'il est `active` (validé par consensus),
  /// ce qui inclut les alertes simulées injectées côté admin.
  List<Marker> _buildAlertMarkers() {
    final now = DateTime.now().toUtc();
    final isMars = SkinController.instance.value == AppSkin.marsAttacks;
    // Mémoïsation : la liste ne change qu'avec les alertes, le skin, la
    // seconde courante (les filtres TTL/visibilité dépendent de l'heure) ou
    // le signalement mis en surbrillance (demande de confirmation).
    final highlightId = _validationHighlightAlert?.id ?? '-';
    final key = '${identityHashCode(_remoteAlerts)}|$isMars|'
        '${now.millisecondsSinceEpoch ~/ 1000}|$highlightId';
    final cached = _alertMarkersMemo.lookup(key);
    if (cached != null) return cached;

    final markers = <Marker>[];
    for (final alert in _remoteAlerts) {
      if (!AlertVisibilityPolicy.isVisible(alert, now: now)) continue;
      // Politique TTL métier (Phase 2) : un signalement obsolète (TTL de son
      // type dépassé, ou fenêtre d'affichage « pending » écoulée) ne doit
      // pas réapparaître sur la carte — même s'il est encore en base jusqu'à
      // la prochaine purge, ou réinjecté par le backlog serveur.
      if (!AlertTtlPolicy.isAlertAlive(alert, now: now)) continue;
      if (AlertTtlPolicy.isPendingExpired(alert, now: now)) continue;
      final color = alertMarkerColor(alert.type);
      final icon = alertMarkerIcon(alert.type);
      final label = alertMarkerLabel(alert.type);
      // Icône personnalisée « Mars Attacks » (SVG) si le skin est actif.
      final marsAsset = isMars ? marsMarkerAsset(alert.type) : null;
      final tooltip = alert.description.isNotEmpty
          ? '$label — ${alert.description}'
          : label;
      // Point à confirmer : marqueur agrandi, liseré jaune épais + halo pour
      // ne pas le confondre avec un signalement voisin.
      final highlighted = highlightId == alert.id;
      markers.add(Marker(
        point: alert.position,
        // Garde le « haut » de l'icône vers le haut de l'écran quand la carte
        // tourne (contre-rotation = on garde le nord).
        rotate: true,
        width: highlighted ? 60 : 40,
        height: highlighted ? 60 : 40,
        child: Tooltip(
          message: tooltip,
          child: Container(
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.9),
              shape: BoxShape.circle,
              border: highlighted
                  ? Border.all(color: const Color(0xFFFFEB3B), width: 4)
                  : Border.all(color: Colors.white, width: 2),
              boxShadow: [
                BoxShadow(
                  color: highlighted
                      ? const Color(0xFFFFEB3B).withValues(alpha: 0.8)
                      : color.withValues(alpha: 0.5),
                  blurRadius: highlighted ? 14 : 8,
                  spreadRadius: highlighted ? 5 : 2,
                ),
              ],
            ),
            child: marsAsset != null
                ? SvgPicture.asset(marsAsset,
                    width: highlighted ? 32 : 22, height: highlighted ? 32 : 22)
                : Icon(icon, color: Colors.white, size: highlighted ? 30 : 20),
          ),
        ),
      ));
    }
    _alertMarkersMemo.store(key, markers);
    return markers;
  }

  /// Construit les marqueurs des amis de confiance (cercle vert « personne »).
  /// Seules les positions des IDs présents dans la liste de confiance sont
  /// affichées — aucune autre carte ne reçoit ces positions.
  List<Marker> _buildTrustFriendMarkers() {
    final positions = TrustGroupService.instance.positions.value;
    if (positions.isEmpty) {
      _trustMarkersMemo.invalidate();
      return const <Marker>[];
    }

    final members = TrustGroupService.instance.members.value;

    // Signature : entrées affichées (ID + position + fraîcheur) et alias.
    // `isStale` dépend de l'heure → recalculé ici à chaque appel.
    final sb = StringBuffer();
    for (final m in members) {
      sb
        ..write(m.fixedId)
        ..write('=')
        ..write(m.displayName)
        ..write(',');
    }
    sb.write('#');
    for (final p in positions.values) {
      sb
        ..write(p.fixedId)
        ..write(':')
        ..write(p.point.latitude)
        ..write(':')
        ..write(p.point.longitude)
        ..write(':')
        ..write(p.isStale ? 'S' : 'F')
        ..write(',');
    }
    final key = sb.toString();
    final cached = _trustMarkersMemo.lookup(key);
    if (cached != null) return cached;

    final markers = <Marker>[];
    final aliasByFid = <String, String>{};
    for (final m in members) {
      // Nom affiché : alias local → pseudo partagé → « Ami ».
      aliasByFid[m.fixedId] = m.displayName;
    }

    for (final p in positions.values) {
      if (p.isStale) continue;
      final alias = aliasByFid[p.fixedId] ?? 'Ami';
      markers.add(Marker(
        point: p.point,
        rotate: true,
        width: 36,
        height: 36,
        child: Tooltip(
          message: '$alias (partage en direct)',
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              TrustFriendAvatar(
                fixedId: p.fixedId,
                size: 36,
              ),
              Positioned(
                right: -1,
                bottom: -1,
                child: Container(
                  width: 13,
                  height: 13,
                  decoration: BoxDecoration(
                    color: const Color(0xFF43A047),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                ),
              ),
            ],
          ),
        ),
      ));
    }
    _trustMarkersMemo.store(key, markers);
    return markers;
  }

  /// Construit les marqueurs des street-medics actifs (croix blanche sur
  /// fond rouge). Distinct en « mode alerté » quand le medic est en mission.
  List<Marker> _buildStreetMedicMarkers() {
    final service = StreetMedicService.instance;
    final alertedMedicId = (service.myCall != null && service.myCall!.isActive)
        ? service.myCall!.medicId
        : service.activeMission?.medicId;
    final activeMission = service.activeMission;

    // Signature : medics actifs (ID/position/fraîcheur), medic alerté et
    // mission en cours (blessé). `stale` dépend de l'heure → recalculé ici.
    final sb = StringBuffer();
    sb
      ..write(alertedMedicId ?? '-')
      ..write('#');
    for (final sm in service.activeStreetmedics.value) {
      sb
        ..write(sm.userId)
        ..write(':')
        ..write(sm.latitude)
        ..write(':')
        ..write(sm.longitude)
        ..write(':')
        ..write(sm.stale ? 'S' : 'F')
        ..write(',');
    }
    if (activeMission != null && activeMission.isActive) {
      sb
        ..write('#')
        ..write(activeMission.medicId)
        ..write(':')
        ..write(activeMission.injuredLatitude)
        ..write(':')
        ..write(activeMission.injuredLongitude);
    }
    final key = sb.toString();
    final cached = _medicMarkersMemo.lookup(key);
    if (cached != null) return cached;

    final markers = <Marker>[];
    for (final sm in service.activeStreetmedics.value) {
      if (sm.latitude == null || sm.longitude == null || sm.stale) continue;
      markers.add(Marker(
        point: LatLng(sm.latitude!, sm.longitude!),
        rotate: true,
        width: 40,
        height: 40,
        child: Tooltip(
          message: sm.userId == alertedMedicId
              ? 'Street-medic en intervention'
              : 'Street-medic',
          child: StreetMedicMarkerIcon(alerted: sm.userId == alertedMedicId),
        ),
      ));
    }
    // Marqueur du blessé (visible par le medic en intervention uniquement).
    if (activeMission != null && activeMission.isActive) {
      markers.add(Marker(
        point: LatLng(
            activeMission.injuredLatitude, activeMission.injuredLongitude),
        rotate: true,
        width: 40,
        height: 40,
        child: Tooltip(
          message: 'Blessé',
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: const Color(0xFF1565C0),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
            child: const Icon(Icons.accessible, color: Colors.white, size: 20),
          ),
        ),
      ));
    }
    _medicMarkersMemo.store(key, markers);
    return markers;
  }

  // --------------------------------------------------------------------------
  // Couches événements (mémoïsées) + tick temporel
  // --------------------------------------------------------------------------

  /// Cache de la géométrie des événements (cf. [_buildEventLayers]).
  String? _eventGeometrySignature;
  List<Polyline> _cachedEventPolylines = const [];
  List<Marker> _cachedEventMarkers = const [];

  /// Caches des marqueurs mémoïsés (alertes / amis / street-medics) : la clé
  /// de chaque builder capture tout ce dont dépend la liste.
  final MemoizedValue<List<Marker>> _alertMarkersMemo = MemoizedValue();
  final MemoizedValue<List<Marker>> _trustMarkersMemo = MemoizedValue();
  final MemoizedValue<List<Marker>> _medicMarkersMemo = MemoizedValue();

  /// Tick temporel des événements (1 Hz) : la carte n'est reconstruite que si
  /// une donnée temporelle affichée change réellement (tracé devenu visible,
  /// étape active franchie) — et non plus à chaque seconde.
  void _onEventsTick() {
    if (!mounted) return;
    final events = EventManager.instance.value;
    if (events.isEmpty) return;
    final signature = computeEventGeometrySignature(
      localeCode: AppLocale.instance.value.code,
      events: events,
      now: DateTime.now().toUtc(),
      userLatLng: _userPosition != null
          ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
          : null,
    );
    if (signature == _eventGeometrySignature) return;
    // Mémorisé pour ne pas empiler plusieurs setState avant le prochain build
    // (la signature définitive est recalculée dans `_buildEventLayers`).
    _eventGeometrySignature = signature;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  /// Couches complètes de la carte : géométrie des événements (mémoïsée) +
  /// marqueurs utilisateur / signalement local / alertes / street-medics /
  /// amis de confiance (chacun mémoïsé par sa propre clé).
  MapEventLayers _buildEventLayers(List<EventModel> events) {
    final s = lookupAppLocalizations(AppLocale.instance.value.locale);
    final now = DateTime.now().toUtc();
    final userLatLng = _userPosition != null
        ? LatLng(_userPosition!.latitude, _userPosition!.longitude)
        : null;

    // 1) Géométrie des événements (tracés + marqueurs) : partie coûteuse
    //    (décodage GeoJSON des tracés, recherche des segments, marqueurs
    //    détaillés) → mémoïsée tant que sa signature ne change pas.
    final signature = computeEventGeometrySignature(
      localeCode: AppLocale.instance.value.code,
      events: events,
      now: now,
      userLatLng: userLatLng,
    );
    if (signature != _eventGeometrySignature) {
      final built = _buildEventGeometryLayers(events, now, userLatLng, s);
      _cachedEventPolylines = built.polylines;
      _cachedEventMarkers = built.markers;
      _eventGeometrySignature = signature;
    }

    final polylines = <Polyline>[..._cachedEventPolylines];
    final markers = <Marker>[..._cachedEventMarkers];

    if (_userPointMarker != null) {
      markers.add(Marker(
        point: _userPointMarker!,
        rotate: true,
        width: 44,
        height: 44,
        child: const MapUserPointMarker(),
      ));
    }

    // Marqueur local de signalement immédiat.
    final localMarker = _buildLocalReportMarker();
    if (localMarker != null) markers.add(localMarker);

    // Marqueurs des alertes réseau (signalements validés / simulés).
    markers.addAll(_buildAlertMarkers());
    markers.addAll(_buildStreetMedicMarkers());
    markers.addAll(_buildTrustFriendMarkers());

    return MapEventLayers(polylines: polylines, markers: markers);
  }

  /// Construit la géométrie propre aux événements (tracés, étapes, POI,
  /// sorties, zones). Appelée uniquement quand la signature change
  /// (cf. [_buildEventLayers]).
  MapEventLayers _buildEventGeometryLayers(
    List<EventModel> events,
    DateTime now,
    LatLng? userLatLng,
    AppLocalizations s,
  ) {
    final polylines = <Polyline>[];
    final markers = <Marker>[];

    for (int i = 0; i < events.length; i++) {
      final event = events[i];
      final color = kMapEventColors[i % kMapEventColors.length];

      if (!event.isRouteVisible(now)) continue;

      final allPoints = event.decodeRoute();
      if (allPoints.isEmpty) continue;

      if (event.waypoints.isEmpty) {
        polylines.add(Polyline(
          points: allPoints,
          color: color,
          strokeWidth: 4.5,
        ));
      } else {
        final activeStep = event.activeStepIndex(now: now, userPos: userLatLng);

        if (activeStep >= event.waypoints.length) {
          polylines.add(Polyline(
            points: allPoints,
            color: color.withValues(alpha: 0.30),
            strokeWidth: 2.5,
          ));
          continue;
        }

        final segmentPoints = event.getSegmentPoints(activeStep, allPoints);
        if (segmentPoints.length >= 2) {
          polylines.add(Polyline(
            points: segmentPoints,
            color: color,
            strokeWidth: 5,
          ));
        }

        final currentWp = event.waypoints[activeStep];
        markers.add(Marker(
          point: currentWp.position,
          rotate: true,
          width: 100,
          height: 72,
          child: LongPressDetector(
            onLongPress: () => _triggerSafeRouteToPoint(
              currentWp.position,
              'Événement : ${currentWp.label}',
            ),
            child: MapWaypointMarker(
              label: currentWp.label,
              timeStr: currentWp.formattedTime,
              color: color,
              isCurrent: true,
            ),
          ),
        ));

        if (activeStep + 1 < event.waypoints.length) {
          final nextWp = event.waypoints[activeStep + 1];
          markers.add(Marker(
            point: nextWp.position,
            rotate: true,
            width: 100,
            height: 72,
            child: LongPressDetector(
              onLongPress: () => _triggerSafeRouteToPoint(
                nextWp.position,
                'Événement : ${nextWp.label}',
              ),
              child: MapWaypointMarker(
                label: nextWp.label,
                timeStr: nextWp.formattedTime,
                color: color.withValues(alpha: 0.65),
                isCurrent: false,
              ),
            ),
          ));
        }
      }

      for (final cc in event.careCenters) {
        markers.add(Marker(
          point: cc.position,
          rotate: true,
          width: 36,
          height: 36,
          child: LongPressDetector(
            onLongPress: () => _triggerSafeRouteToPoint(cc.position, cc.label),
            child: Tooltip(
              triggerMode: TooltipTriggerMode.tap,
              message: cc.label,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF1B5E20),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: const Icon(Icons.medical_services,
                    color: Colors.white, size: 18),
              ),
            ),
          ),
        ));
      }

      for (final ep in event.exitPoints) {
        markers.add(Marker(
          point: ep.position,
          rotate: true,
          width: 36,
          height: 36,
          child: LongPressDetector(
            onLongPress: () => _triggerSafeRouteToPoint(ep.position, ep.label),
            child: Tooltip(
              triggerMode: TooltipTriggerMode.tap,
              message: '${s.mapDestinationExit} : ${ep.label}',
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF1565C0),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: const Icon(Icons.exit_to_app,
                    color: Colors.white, size: 18),
              ),
            ),
          ),
        ));
      }

      for (final sz in event.safeZones) {
        markers.add(Marker(
          point: sz.position,
          rotate: true,
          width: 40,
          height: 40,
          child: LongPressDetector(
            onLongPress: () => _triggerSafeRouteToPoint(sz.position, sz.label),
            child: Tooltip(
              triggerMode: TooltipTriggerMode.tap,
              message: '🛡 ${s.mapDestinationSafeZone} : ${sz.label}',
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF2E7D32),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: const Icon(Icons.shield, color: Colors.white, size: 20),
              ),
            ),
          ),
        ));
      }
    }

    return MapEventLayers(polylines: polylines, markers: markers);
  }

  // --------------------------------------------------------------------------
  // Message de bienvenue de démarrage
  // --------------------------------------------------------------------------

  /// Affiche le message de bienvenue aléatoire (3 s) choisi par
  /// [GreetingService] selon l'historique d'utilisation.
  ///
  /// Appelé depuis `onMapReady`, en même temps que le son de démarrage :
  /// le message apparaît donc quand la carte est réellement visible.
  Future<void> _showWelcomeGreeting() async {
    final greeting = await GreetingService.instance.nextGreeting();
    if (greeting == null || !mounted) return;
    showWelcomeGreetingToast(context, message: greeting.message);
  }

  // --------------------------------------------------------------------------
  // Build
  // --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLanguage>(
        valueListenable: AppLocale.instance,
        builder: (context, _, child) {
          final s = lookupAppLocalizations(AppLocale.instance.value.locale);
          return ValueListenableBuilder<AppThemeMode>(
              valueListenable: ThemeController.instance,
              builder: (context, themeMode, _) {
                final brightness = MediaQuery.platformBrightnessOf(context);
                final isDark = themeMode == AppThemeMode.dark ||
                    (themeMode == AppThemeMode.system &&
                        brightness == Brightness.dark);
                final tileUrl = isDark ? _kTileUrlDark : _kTileUrlLight;

                return ValueListenableBuilder<List<EventModel>>(
                  valueListenable: EventManager.instance,
                  builder: (context, events, _) {
                    final layers = _buildEventLayers(events);

                    // ── SafeArea global pour Android 15+ (Edge-to-Edge) ──
                    // Android 15 impose le mode Edge-to-Edge par défaut :
                    // l'interface s'affiche derrière les barres système.
                    // Le SafeArea bottom garantit que les FABs et le contenu
                    // restent au-dessus de la barre de navigation gestuelle.
                    return Scaffold(
                      body: SafeArea(
                        top: false,
                        bottom: true,
                        child: Stack(
                          children: [
                            _buildMapView(
                                s: s,
                                isDark: isDark,
                                tileUrl: tileUrl,
                                layers: layers),

                            if (!_mapReady) _buildMapLoadingOverlay(s: s),

                            _buildTopBar(s: s),

                            if (events.isNotEmpty)
                              _buildEventsBar(events: events),

                            _buildLeftNavDrawer(),

                            _buildDestinationIndicator(),

                            _buildRightToolsDrawer(),

                            // ── Mode placement de signalement ─────────────────
                            if (_pendingReportType != null &&
                                _placementPoint != null)
                              Positioned(
                                top: 12,
                                left: 12,
                                right: 12,
                                child: MapPlacementBanner(
                                  type: _pendingReportType!,
                                  outOfZone: _isPlacementOutOfZone,
                                  onCancel: _cancelReportPlacement,
                                  onConfirm: _confirmReportPlacement,
                                ),
                              ),

                            // ── [DEBUG] Bouton de débogage ────
                            if (kDebugMode)
                              Positioned(
                                top: 0,
                                right: 0,
                                child: SafeArea(
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                        top: 64, right: 12),
                                    child: MapDebugButton(
                                      userPosition: _userPosition,
                                      safeRoutePoints: _safeRoutePoints,
                                      mapReady: _mapReady,
                                      isTracking: _isTracking,
                                    ),
                                  ),
                                ),
                              ),

                            // ── Bandeau d'isolement critique ──────────────────────────
                            MapConnectivityBanner(strings: s),

                            // ── Bouton « Partager ma position » (haut de carte) ──
                            StreetMedicSharingToggle(
                              userPosition: _userPosition != null
                                  ? LatLng(
                                      _userPosition!.latitude,
                                      _userPosition!.longitude,
                                    )
                                  : null,
                            ),

                            // ── Overlay street-medic (mission + appel) ─────
                            StreetMedicOverlay(
                              userPosition: _userPosition != null
                                  ? LatLng(
                                      _userPosition!.latitude,
                                      _userPosition!.longitude,
                                    )
                                  : null,
                              onPanic: _triggerPanic,
                              panicLabel: s.panicButton,
                            ),

                            // ── Badge « Éclaireur certifié » (déplaçable) ──
                            const ScoutCertifiedBadge(),
                          ],
                        ), // Stack
                      ), // SafeArea
                    );
                  },
                );
              });
        });
  }

  // --------------------------------------------------------------------------
  // Sous-arbres du build (extraits le 30/12/2026 — audit §2.1, palier 3)
  // --------------------------------------------------------------------------

  // ── Carte ──────────────────────────────────────────────
  // RepaintBoundary : isole les repeints de la carte
  // (tuiles, tracés, marqueurs — caméra animée à
  // ~60 fps en navigation) des overlays (FABs,
  // badges, barre supérieure) et inversement.
  Widget _buildMapView(
      {required AppLocalizations s,
      required bool isDark,
      required String tileUrl,
      required MapEventLayers layers}) {
    return RepaintBoundary(
      child: FlutterMap(
        mapController: _mapController,
        options: MapOptions(
          initialCenter: _defaultCenter,
          initialZoom: _defaultZoom,
          minZoom: 3,
          // 20 pour pouvoir séparer deux
          // signalements très proches lors d'une
          // demande de confirmation (sur-zoom des
          // tuiles au-delà de 19, `maxNativeZoom`).
          maxZoom: 20,
          interactionOptions: InteractionOptions(
            flags:
                _draggingPlacement ? InteractiveFlag.none : InteractiveFlag.all,
          ),
          onLongPress: _onMapLongPress,
          onPositionChanged: (camera, hasGesture) {
            // Désactive le suivi auto ET l'orientation
            // dès que l'utilisateur déplace la carte
            // à la main.
            if (hasGesture && (_followUser || _followHeading)) {
              setState(() {
                _followUser = false;
                _followHeading = false;
              });
              _stopSmoothTickerIfIdle();
            }
          },
          onMapReady: () {
            if (!mounted) return;
            setState(() => _mapReady = true);
            // Son de démarrage : la carte vient d'apparaître (une seule fois
            // par lancement de l'application).
            unawaited(SoundService.instance.playMapStartOnce());
            // Message de bienvenue éphémère (3 s), affiché en même temps que
            // le son : le ton s'adapte à l'historique d'utilisation (première
            // visite, retour rapide, habitude, absence courte ou longue).
            unawaited(_showWelcomeGreeting());
            // Demande de centrage en attente (ex : app
            // lancée par le tap d'une notification de
            // signalement) : appliquée dès que la carte
            // est prête.
            final pending = _pendingMapFocus;
            if (pending != null) {
              _pendingMapFocus = null;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _moveMapTo(pending);
              });
            }
          },
        ),
        children: [
          TileLayer(
            key: ValueKey('tiles_$isDark'),
            urlTemplate: tileUrl,
            fallbackUrl: kStreetPhareOsmTileUrlTemplate,
            userAgentPackageName: 'com.streetphare.app',
            tileProvider: _tileProvider,
            maxNativeZoom: 19,
            errorTileCallback: (tile, error, stackTrace) {
              if (kDebugMode) {
                debugPrint('[MapScreen] tuile en échec: $error');
              }
            },
            tileBuilder: isDark ? darkModeTileBuilder : null,
            tileDisplay: const TileDisplay.fadeIn(
              duration: Duration(milliseconds: 350),
            ),
          ),
          // ── Zone de signalement autorisée ─────────────
          // Pendant le placement d'un signalement, un
          // cercle discret autour de l'utilisateur
          // matérialise la distance maximale autorisée
          // (50 m). Déclaré avant les routes et les
          // marqueurs pour ne jamais les masquer.
          if (_pendingReportType != null &&
              _placementPoint != null &&
              _userPosition != null)
            CircleLayer(circles: _buildReportZoneCircles()),
          // ── Halo du signalement à confirmer ──────
          // Demandes de confirmation : le point à
          // confirmer est entouré d'un halo (cercle
          // au sol) sous le marqueur agrandi, pour ne
          // pas le confondre avec un signalement
          // voisin. Déclaré avant les marqueurs pour
          // ne pas masquer les icônes.
          if (_validationHighlightAlert != null)
            CircleLayer(circles: _buildValidationHighlightCircles()),
          // ── ORDRE DES COUCHES IMPORTANT ─────────────
          // La « Route Safe » doit TOUJOURS être déclarée
          // APRÈS les polylignes d'événements pour être
          // rendue au-dessus de celles-ci.
          if (layers.polylines.isNotEmpty)
            PolylineLayer(polylines: layers.polylines),
          if (_safeRoutePoints != null && _safeRoutePoints!.length >= 2)
            SafeRouteLayer(
                routePoints: _safeRoutePoints!,
                passedPoints: _passedRoutePoints),
          if (_restrictedSegments.isNotEmpty)
            RestrictedSegmentLayer(segments: _restrictedSegments),
          // Marqueur utilisateur : position lissée /
          // extrapolée mise à jour par le ticker via
          // ValueNotifier. Ce ValueListenableBuilder ne
          // reconstruit QUE ce petit MarkerLayer (et non
          // toute la liste des marqueurs) à chaque frame
          // du suivi (~60 fps en navigation).
          if (_userPosition != null)
            ValueListenableBuilder<LatLng?>(
              valueListenable: _displayPositionNotifier,
              builder: (context, displayPos, _) => MarkerLayer(
                markers: [_buildUserMarker(displayPos)],
              ),
            ),
          // Autres marqueurs : listes mémoïsées,
          // reconstruites au rythme des setState de
          // l'écran (pas à chaque frame du ticker).
          if (layers.markers.isNotEmpty ||
              (_pendingReportType != null && _placementPoint != null))
            MarkerLayer(
              markers: [
                ...layers.markers,
                if (_pendingReportType != null && _placementPoint != null)
                  _buildPlacementMarker()!,
              ],
            ),
          if (_locating)
            Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 12, bottom: 24),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(StreetPhareTheme.primary),
                  ),
                ),
              ),
            ),
          if (_positionError != null)
            Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 12, bottom: 24),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: StreetPhareTheme.surface.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.gps_off,
                          size: 12, color: StreetPhareTheme.textSecondary),
                      const SizedBox(width: 4),
                      Text(
                        _positionError!,
                        style: TextStyle(
                            color: StreetPhareTheme.textSecondary,
                            fontSize: 10),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          // ── Position GPS peu fiable : risque d'erreur ──
          // Placé SOUS les boutons street-medic / PANIC
          // (overlay en bas à gauche, bottom: 32) et À
          // DROITE du bouton d'information OpenStreetMap
          // (disque de 28 px + marge 8 px → x ∈ [8, 36]).
          if (_gpsUnreliable && _positionError == null)
            Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 44, bottom: 6),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF6F00).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.gps_not_fixed,
                          size: 12, color: Colors.white),
                      const SizedBox(width: 4),
                      Text(
                        _gpsUnreliableBadge(s),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ExpandableAttributionLayer(
            alignment: Alignment.bottomLeft,
            initialExpansionDuration: Duration.zero,
            expandedBuilder: (context) =>
                const Text('© OpenStreetMap contributors'),
          ),
        ],
      ),
    );
  }

  // ── Écran de chargement carte ───────────────────────────
  Widget _buildMapLoadingOverlay({required AppLocalizations s}) {
    return Container(
      color: Colors.black.withValues(alpha: 0.6),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(
              valueColor:
                  AlwaysStoppedAnimation<Color>(StreetPhareTheme.primary),
            ),
            const SizedBox(height: 16),
            Text(
              s.mapLoadingTiles,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Barre supérieure ────────────────────────────────────
  Widget _buildTopBar({required AppLocalizations s}) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: StreetPhareTheme.surface.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: ValueListenableBuilder<AppPreferences>(
                  valueListenable: AppPreferencesStore.instance,
                  builder: (_, prefs, o) {
                    return Offstage(
                      offstage: prefs.lowVisionMode,
                      child: GestureDetector(
                        onTap: () => _showAboutDialog(context),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.lightbulb,
                                color: StreetPhareTheme.primary, size: 18),
                            const SizedBox(width: 8),
                            Text(
                              s.appTitle,
                              style: TextStyle(
                                color: StreetPhareTheme.textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              // Seul élément extensible de la barre : le badge des pairs
              // (compteur + libellé localisé) se tronque proprement (ellipsis)
              // au lieu de faire déborder la barre sur un écran étroit ou avec
              // un texte agrandi. Le bouton Réglages reste collé à droite.
              const Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: MapPeerCounterBadge(),
                ),
              ),
              MapCircleIconButton(
                icon: Icons.settings_outlined,
                onTap: _openSettings,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Chips d'événements (sélection active) ──────────────
  Widget _buildEventsBar({required List<EventModel> events}) {
    return ValueListenableBuilder<AppPreferences>(
      valueListenable: AppPreferencesStore.instance,
      builder: (context, prefs, _) {
        return Positioned(
          top: 126,
          left: 12,
          right: 80,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: events.asMap().entries.map((entry) {
                final i = entry.key;
                final ev = entry.value;
                final col = kMapEventColors[i % kMapEventColors.length];
                final isVisible = ev.isRouteVisible();
                final isActive = prefs.activeEventIndex == i;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: GestureDetector(
                    onTap: () =>
                        AppPreferencesStore.instance.setActiveEventIndex(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: isActive ? col : col.withValues(alpha: 0.50),
                        borderRadius: BorderRadius.circular(14),
                        border: isActive
                            ? Border.all(color: Colors.white, width: 2)
                            : null,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isVisible ? Icons.navigation : Icons.lock_clock,
                            color: Colors.white,
                            size: 12,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            ev.title,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (isActive) ...[
                            const SizedBox(width: 4),
                            const Icon(Icons.check_circle,
                                color: Colors.white, size: 12),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        );
      },
    );
  }

  // ── Tiroir « nav » (cap / recentrer / effacer route) ─────────────────
  Widget _buildLeftNavDrawer() {
    return MapEdgeDrawer(
      edge: MapDrawerEdge.left,
      label: 'nav',
      panelWidth: 48,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Orientation auto selon le cap (heading-up)
          Material(
            elevation: 4,
            shape: const CircleBorder(),
            color: _followHeading
                ? StreetPhareTheme.primary
                : StreetPhareTheme.surface.withValues(alpha: 0.9),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                setState(() => _followHeading = !_followHeading);
                if (_followHeading) {
                  // Oriente immédiatement + active le
                  // suivi pour rester centré.
                  _rotateMapToHeading();
                  if (!_followUser) {
                    setState(() => _followUser = true);
                    _animateToUser();
                  }
                } else {
                  // Rétablit le nord vers le haut.
                  try {
                    _mapController.rotate(0);
                  } catch (e) {
                    debugIgnored('map_screen', e);
                  }
                }
              },
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(
                  _followHeading ? Icons.navigation : Icons.explore_outlined,
                  color: _followHeading
                      ? Colors.white
                      : StreetPhareTheme.textSecondary,
                  size: 24,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          // Recentrer / suivre la position GPS
          Material(
            elevation: 4,
            shape: const CircleBorder(),
            color: StreetPhareTheme.surface.withValues(alpha: 0.9),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                if (!_isTracking) {
                  _initUserLocation();
                  return;
                }
                // Bascule le mode « suivre » et
                // recentre immédiatement si activé.
                setState(() {
                  _followUser = !_followUser;
                });
                if (_followUser) _animateToUser();
              },
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(
                  !_isTracking
                      ? Icons.gps_not_fixed
                      : _followUser
                          ? Icons.my_location
                          : Icons.gps_fixed,
                  color: _followUser
                      ? StreetPhareTheme.primary
                      : StreetPhareTheme.textSecondary,
                  size: 24,
                ),
              ),
            ),
          ),
          // Effacer la Route Safe
          if (_safeRoutePoints != null) ...[
            const SizedBox(height: 8),
            Material(
              elevation: 4,
              shape: const CircleBorder(),
              color: StreetPhareTheme.surface.withValues(alpha: 0.9),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  setState(() {
                    _safeRoutePoints = null;
                    _passedRoutePoints = null;
                    _restrictedSegments = const [];
                  });
                  _routeStartedAt = null;
                  _arrival.reset();
                  _transitMonitor = null;
                  _routeManeuvers = const [];
                  _navigationTargetZoom = null;
                  _activeRouteMode = null;
                  _resetRouteFollowState();
                  _offRoute.rearm();
                  _applyWakelock();
                },
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Icon(
                    Icons.clear,
                    color: StreetPhareTheme.danger,
                    size: 24,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── Indicateur de destination actuelle ─────────────────
  Widget _buildDestinationIndicator() {
    return ValueListenableBuilder<AppPreferences>(
      valueListenable: AppPreferencesStore.instance,
      builder: (context, prefs, _) {
        return Positioned(
          right: 80,
          bottom: 120,
          child: GestureDetector(
            onTap: _openDestinationSelector,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: StreetPhareTheme.surface.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: StreetPhareTheme.primary.withValues(alpha: 0.5),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.my_location,
                      size: 13, color: StreetPhareTheme.primary),
                  const SizedBox(width: 5),
                  Text(
                    prefs.routeDestinationType.label,
                    style: TextStyle(
                      color: StreetPhareTheme.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.expand_less,
                      size: 14, color: StreetPhareTheme.textSecondary),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Tiroir « utilitaires » (signalement / route safe / p2p) ──────────
  Widget _buildRightToolsDrawer() {
    return MapEdgeDrawer(
      edge: MapDrawerEdge.right,
      label: 'utilitaires',
      panelWidth: 56,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MapActionFab(
            icon: Icons.add_alert,
            backgroundColor: StreetPhareTheme.primary,
            foregroundColor: Colors.black,
            onPressed: _openReportSheet,
          ),
          const SizedBox(height: 12),
          MapActionFab(
            icon: Icons.shield_outlined,
            backgroundColor: StreetPhareTheme.surface,
            foregroundColor: StreetPhareTheme.primary,
            borderColor: StreetPhareTheme.primary,
            onPressed: () => _triggerRouteSafe(),
          ),
          const SizedBox(height: 12),
          MapActionFab(
            icon: Icons.forum_outlined,
            backgroundColor: StreetPhareTheme.surface,
            foregroundColor: StreetPhareTheme.primary,
            borderColor: StreetPhareTheme.primary,
            onPressed: _openMessaging,
          ),
        ],
      ),
    );
  }
}
