import 'dart:async';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/bootstrap/app_bootstrap.dart';
import '../../../core/cache/cache_manager.dart';
import '../../../core/services/permission_guard_screen.dart';
import '../../../core/services/permission_guard_service.dart';
import '../../../core/theme/streetphare_theme.dart';
import '../../../network/network_coordinator.dart';
import '../../../network/server_heartbeat_service.dart';
import '../../../services/connectivity_service.dart';
import '../../../services/version_check_service.dart';
import '../../bug_report/presentation/bug_report_service.dart';
import '../../events/presentation/event_manager.dart';
import '../../geofencing/presentation/geofencing_service.dart';
import '../../geofencing/presentation/proximity_validation_service.dart';
import '../../map/map_cache_manager.dart';
import '../../map/presentation/map_screen.dart';
import '../../messaging/presentation/hive_messaging_service.dart';
import '../../routing/infrastructure/osmand_native_channel.dart';
import '../../start_screen/data/start_screen_store.dart';
import '../../start_screen/presentation/start_screen.dart';
import '../../tutorial/data/tutorial_store.dart';
import '../../tutorial/presentation/tutorial_screen.dart';

/// Écran de chargement (Splash Screen) de StreetPhare.
///
/// Logique métier appliquée :
///   1. Initialisation du `CacheManager` :
///       - Mise à jour de l'horodatage d'ouverture
///       - Vérification de la validité du cache (< 24h)
///   2. Si le cache a expiré : purge puis téléchargement simulé
///      des données initiales (tuiles de la zone locale).
///   3. Géolocalisation précoce : obtention de la position pour
///      vérifier que les tuiles locales sont en cache avant de
///      quitter le loader (bloquant).
///   4. Redirection automatique vers `MapScreen`.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  // Étape de progression affichée à l'utilisateur
  String _statusMessage = 'Initialisation…';
  double _progress = 0.0;

  // Contrôleur d'animation pour le logo
  late final AnimationController _logoController;
  late final Animation<double> _logoAnimation;

  // Index courant du tooltip affiché
  int _tooltipIndex = 0;

  // Tooltips aléatoires (astuces + messages d'attente)
  static const List<String> _tooltips = [
    '💡 Appuyez longuement sur la carte pour définir votre destination.',
    '📍 Activez le GPS pour une navigation précise en temps réel.',
    '🛡 La Route Safe vous guide vers la zone sécurisée la plus proche.',
    '📱 Scannez un QR code pour rejoindre un événement StreetPhare.',
    '🔒 Toutes vos communications sont chiffrées de bout en bout.',
    '🚨 En cas d\'urgence, utilisez le bouton PANIC pour alerter vos contacts.',
    '🗺️ Les tuiles de carte sont mises en cache pour fonctionner hors-ligne.',
    '👥 StreetPhare fonctionne en P2P, sans dépendre d\'un serveur central.',
    '🌙 Le mode sombre économise la batterie et préserve votre vision nocturne.',
    '🔄 Les itinéraires s\'adaptent en temps réel selon les signalements.',
    '📊 Consultez les statistiques de votre événement depuis le dashboard.',
    '🔔 Activez les notifications pour recevoir les alertes de proximité.',
  ];

  @override
  void initState() {
    super.initState();

    // Tooltip aléatoire au lancement
    _tooltipIndex = math.Random().nextInt(_tooltips.length);

    // Animation du logo : pulsation continue
    _logoController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
    _logoAnimation = Tween<double>(begin: 0.9, end: 1.1).animate(
      CurvedAnimation(parent: _logoController, curve: Curves.easeInOut),
    );

    // Lancement de la séquence de démarrage
    _bootstrap();
  }

  @override
  void dispose() {
    _logoController.dispose();
    super.dispose();
  }

  /// Séquence complète de démarrage
  Future<void> _bootstrap() async {
    try {
      // Étape -1 : le contrôle de version (kill-switch) part dès le début du
      // splash, en parallèle du bootstrap applicatif (stores, keystore,
      // réseau…) : il chevauche cette initialisation et ne s'ajoute plus à la
      // durée du démarrage (le serveur peut mettre plusieurs secondes à
      // répondre ou être injoignable).
      final versionCheckFuture = _checkVersionWhenReady();

      // Étape -0.5 : attendre la fin du bootstrap lancé par `main()` (stores,
      // keystore, réseau, services). Le splash est affiché pendant ce temps
      // (animation + astuces), donc le premier frame n'attend rien.
      _updateProgress(0.02, 'Initialisation des services…');
      await AppBootstrap.ready;

      // Étape 0 : Vérification des permissions indispensables (maillage P2P)
      _updateProgress(0.05, 'Vérification des permissions…');
      if (mounted) {
        final guardResult = await PermissionGuardService.instance.checkAll();
        if (!guardResult.allGranted) {
          // Bloque le démarrage : affiche l'écran de permission.
          // L'utilisateur doit accorder toutes les permissions pour continuer.
          await _showPermissionGuard();
          // Après le guard, on revérifie ; si toujours pas accordé,
          // on laisse l'utilisateur bloqué (le guard ne pop que si OK).
          return;
        }
      }

      // Étape 1 : recherche de position GPS lancée EN PARALLÈLE du cache et
      // des tuiles (dernière position connue ou fix court ~4 s).
      _updateProgress(0.15, 'Vérification de la version…');
      final positionFuture = _getInitialPosition();

      // Étape 2 : Vérification du cache
      _updateProgress(0.25, 'Vérification du cache local…');
      final status = await CacheManager.instance.initialize();
      debugPrint('[Splash] Statut du cache : $status');

      // Étape 3 : Si le cache a expiré, on le purge
      if (status == CacheStatus.expired) {
        _updateProgress(0.35, 'Cache expiré, purge en cours…');
        await CacheManager.instance.purge();
        await Future.delayed(const Duration(milliseconds: 400));
      }

      // Étape 4 : Géolocalisation précoce (bloquante pour le loader)
      _updateProgress(0.45, 'Recherche de votre position…');
      _tooltipIndex = (_tooltipIndex + 1) % _tooltips.length;
      final position = await positionFuture;

      // Étape 5 : Vérification des tuiles en cache autour de la position
      _updateProgress(0.65, 'Vérification des tuiles locales…');
      _tooltipIndex = (_tooltipIndex + 1) % _tooltips.length;
      final tilesReady = await _ensureLocalTilesReady(position);

      if (!tilesReady) {
        _updateProgress(0.80, 'Téléchargement des tuiles de votre zone…');
        _tooltipIndex = (_tooltipIndex + 1) % _tooltips.length;
        // Le téléchargement effectif sera fait par flutter_map au premier
        // affichage. On laisse un délai pour que le cache manager s'initialise.
        await Future.delayed(const Duration(milliseconds: 1200));
      }

      // Étape 5b : Initialisation du moteur de routage embarqué (bloquante).
      // On attend que GraphHopper soit prêt (ou échoue) avant de rediriger,
      // avec remontée de progression depuis le natif.
      _updateProgress(0.85, 'Initialisation du moteur de routage…');
      _tooltipIndex = (_tooltipIndex + 1) % _tooltips.length;
      await _waitForRoutingEngine();

      // Étape 5c : Kill-switch — le contrôle de version a été lancé dès le
      // début du splash ; on ne l'attend qu'ici, juste avant de quitter le
      // splash (le plus souvent déjà terminé → coût résiduel nul).
      await versionCheckFuture;
      if (VersionCheckService.instance.isObsolete) {
        // Kill switch : version installée inférieure à `min_required`.
        // On coupe TOUTES les émissions réseau avant de rester bloqué sur le
        // dialogue de mise à jour, pour qu'une version obsolète/compromise ne
        // continue pas d'alimenter le maillage ni le serveur.
        await _cutNetworkForKillSwitch();
        return;
      }

      _updateProgress(1.0, 'Prêt !');
      await Future.delayed(const Duration(milliseconds: 400));

      // Étape 6 : Redirection vers l'écran principal.
      if (!mounted) return;

      if (StartScreenStore.instance.isFirstLaunch) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const _StartScreenBridge(),
          ),
        );
      } else if (TutorialStore.instance.isFirstLaunch) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const _TutorialThenMapBridge(),
          ),
        );
      } else {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const MapScreen()),
        );
      }
    } catch (e) {
      debugPrint('[Splash] Erreur de démarrage : $e');
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Erreur : $e';
      });
    }
  }

  /// Kill switch applicatif : coupe toutes les émissions réseau de
  /// l'application (maillage P2P, relais WebSocket, heartbeat, messagerie,
  /// géorepérage, remontée d'alertes et de bugs) lorsqu'une version obsolète
  /// est détectée par `GET /api/version/check`.
  ///
  /// Chaque arrêt est isolé : un service non démarré, déjà arrêté ou en échec
  /// ne doit ni empêcher les autres de s'arrêter, ni lever.
  Future<void> _cutNetworkForKillSwitch() async {
    Future<void> stop(String label, FutureOr<void> Function() action) async {
      try {
        await action();
      } catch (e) {
        debugPrint('[KillSwitch] arrêt « $label » impossible : $e');
      }
    }

    await stop('coordinateur réseau', () {
      return NetworkCoordinator.instance.dispose();
    });
    await stop('heartbeat serveur', () {
      ServerHeartbeatService.instance.stop();
    });
    await stop('messagerie P2P', () {
      HiveMessagingService.instance.stop();
    });
    await stop('géorepérage', () {
      GeofencingService.instance.stop();
    });
    await stop('validation de proximité', () {
      return ProximityValidationService.instance.dispose();
    });
    await stop('événements', () {
      EventManager.instance.stop();
    });
    await stop('rapports de bug', () {
      BugReportService.instance.stop();
    });
    await stop('connectivité', () {
      ConnectivityService.instance.dispose();
    });

    _updateProgress(1.0, 'Mise à jour requise');
    debugPrint('[KillSwitch] émissions réseau coupées (version obsolète).');
  }

  /// Lance le contrôle de version (kill-switch) dès que le service de version
  /// est initialisé (PackageInfo chargé par le bootstrap), en parallèle du
  /// reste du démarrage.
  ///
  /// Tant que [VersionCheckService.init] n'a pas tourné, `currentVersion` est
  /// vide : comparer la version donnerait un résultat faux (kill-switch
  /// déclenché à tort). On patiente donc (au plus ~2 s) puis on vérifie.
  Future<void> _checkVersionWhenReady() async {
    for (var i = 0; i < 40; i++) {
      if (VersionCheckService.instance.isInitialized) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (!mounted || !VersionCheckService.instance.isInitialized) return;
    await VersionCheckService.instance.checkVersion(context);
  }

  /// Affiche l'écran de blocage des permissions et attend que
  /// l'utilisateur les accorde toutes. Redirige vers la carte
  /// une fois les permissions obtenues, ou reste bloqué.
  Future<void> _showPermissionGuard() async {
    final granted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => const PermissionGuardScreen(),
      ),
    );

    // Si l'utilisateur a accordé toutes les permissions, on reprend
    // le flux de démarrage normal (sans repasser par le splash).
    if (granted == true && mounted) {
      // On saute directement à l'écran principal approprié.
      if (StartScreenStore.instance.isFirstLaunch) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const _StartScreenBridge(),
          ),
        );
      } else if (TutorialStore.instance.isFirstLaunch) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => const _TutorialThenMapBridge(),
          ),
        );
      } else {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const MapScreen()),
        );
      }
    }
  }

  /// Obtient la position GPS initiale de manière sécurisée.
  /// En cas d'échec, retourne une position par défaut (Paris).
  Future<Position> _getInitialPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        debugPrint('[Splash] GPS désactivé, position par défaut.');
        return Position(
          latitude: 48.8566,
          longitude: 2.3522,
          timestamp: DateTime.now(),
          accuracy: 999,
          altitude: 0,
          altitudeAccuracy: 999,
          heading: 0,
          headingAccuracy: 999,
          speed: 0,
          speedAccuracy: 999,
        );
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) {
          debugPrint('[Splash] Permission GPS refusée.');
          return Position(
            latitude: 48.8566,
            longitude: 2.3522,
            timestamp: DateTime.now(),
            accuracy: 999,
            altitude: 0,
            altitudeAccuracy: 999,
            heading: 0,
            headingAccuracy: 999,
            speed: 0,
            speedAccuracy: 999,
          );
        }
      }
      if (perm == LocationPermission.deniedForever) {
        return Position(
          latitude: 48.8566,
          longitude: 2.3522,
          timestamp: DateTime.now(),
          accuracy: 999,
          altitude: 0,
          altitudeAccuracy: 999,
          heading: 0,
          headingAccuracy: 999,
          speed: 0,
          speedAccuracy: 999,
        );
      }
      // 1) Dernière position connue récente (< 2 min) : réponse immédiate,
      //    sans attendre un fix GPS (qui peut prendre plusieurs secondes).
      try {
        final lastKnown = await Geolocator.getLastKnownPosition();
        if (lastKnown != null &&
            DateTime.now().difference(lastKnown.timestamp) <
                const Duration(minutes: 2)) {
          return lastKnown;
        }
      } catch (_) {
        // Ignoré : on tente la position courante.
      }
      // 2) Sinon position courante, avec un délai court : le splash ne doit
      //    pas attendre un fix GPS complet (la carte affinera ensuite).
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.low,
          timeLimit: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      debugPrint('[Splash] Erreur GPS : $e');
      return Position(
        latitude: 48.8566,
        longitude: 2.3522,
        timestamp: DateTime.now(),
        accuracy: 999,
        altitude: 0,
        altitudeAccuracy: 999,
        heading: 0,
        headingAccuracy: 999,
        speed: 0,
        speedAccuracy: 999,
      );
    }
  }

  /// Vérifie que les tuiles autour de la position sont présentes dans
  /// le cache local. Initialise le [MapCacheManager] au passage.
  ///
  /// Retourne `true` si des tuiles sont déjà en cache, `false` sinon.
  Future<bool> _ensureLocalTilesReady(Position position) async {
    try {
      await MapCacheManager.instance.init();
      final hasTiles = await MapCacheManager.instance.hasCachedTiles();

      // Marque la zone comme préchargée (centre sur la position)
      if (!hasTiles) {
        await MapCacheManager.instance.preloadZone(
          zoneLabel: 'Position actuelle',
          centerLat: position.latitude,
          centerLng: position.longitude,
          radiusKm: 2.0,
        );
      }

      debugPrint('[Splash] Tuiles en cache : $hasTiles');
      return hasTiles;
    } catch (e) {
      debugPrint('[Splash] Erreur vérification tuiles : $e');
      return false;
    }
  }

  /// Attend l'initialisation du moteur de routage embarqué.
  ///
  /// Le moteur GraphHopper continue de s'initialiser en arrière-plan (lancé
  /// dès le bootstrap, `OsmAndNativeChannel.initEngine()` est idempotent) :
  /// le splash n'attend qu'un court délai de grâce afin de ne JAMAIS bloquer
  /// le démarrage sur un import OSM potentiellement long (jusqu'à 90 s
  /// auparavant). Tant que le moteur n'est pas prêt, le calcul d'itinéraire
  /// bascule automatiquement sur la cascade en ligne (OSRM).
  Future<void> _waitForRoutingEngine() async {
    final channel = OsmAndNativeChannel.instance;
    if (!channel.isSupported) {
      _updateProgress(
          0.95, 'Moteur de routage indisponible sur cette plateforme');
      return;
    }

    void onProgress() {
      if (!mounted) return;
      final p = channel.initProgress.value;
      final msg = p.message.isNotEmpty
          ? p.message
          : 'Initialisation du moteur de routage…';
      if (p.stage == 'extract') {
        _updateProgress(0.86, msg);
      } else if (p.stage == 'import') {
        _updateProgress(0.90, msg);
      } else if (p.stage == 'ready') {
        _updateProgress(0.96, 'Moteur de routage prêt');
      } else if (p.stage == 'error') {
        _updateProgress(0.90, msg);
      }
    }

    channel.initProgress.addListener(onProgress);
    try {
      final ready = await channel.initEngine().timeout(
            const Duration(seconds: 3),
            onTimeout: () => false,
          );
      if (!mounted) return;
      if (ready) {
        _updateProgress(0.96, 'Moteur de routage prêt');
      } else if (channel.initProgress.value.stage == 'error') {
        _updateProgress(
            0.96, 'Moteur de routage indisponible — itinéraires en ligne');
      } else {
        // Import/initialisation encore en cours en arrière-plan : on laisse
        // l'utilisateur accéder à la carte, le moteur devient disponible
        // dès qu'il est prêt (itinéraires en ligne en attendant).
        _updateProgress(
            0.96, 'Moteur de routage en préparation — itinéraires en ligne');
      }
    } catch (e) {
      debugPrint('[Splash] Init moteur routage : $e');
      if (mounted) {
        _updateProgress(
            0.96, 'Moteur de routage indisponible — itinéraires en ligne');
      }
    } finally {
      channel.initProgress.removeListener(onProgress);
    }
  }

  void _updateProgress(double value, String message) {
    if (!mounted) return;
    setState(() {
      _progress = value;
      _statusMessage = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: StreetPhareTheme.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // --- Logo (placeholder pulsant) ---
                ScaleTransition(
                  scale: _logoAnimation,
                  child: _LogoPlaceholder(),
                ),
                const SizedBox(height: 32),

                // --- Nom de l'application ---
                Text(
                  'StreetPhare',
                  style: TextStyle(
                    color: StreetPhareTheme.textPrimary,
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Cartographie citoyenne en temps réel',
                  style: TextStyle(
                    color: StreetPhareTheme.textSecondary,
                    fontSize: 14,
                  ),
                  textAlign: TextAlign.center,
                ),

                const SizedBox(height: 24),

                // --- Tooltip aléatoire (astuce / message d'attente) ---
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 600),
                  child: Container(
                    key: ValueKey(_tooltipIndex),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: StreetPhareTheme.surface.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _tooltips[_tooltipIndex],
                      style: TextStyle(
                        color: StreetPhareTheme.textSecondary,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),

                const SizedBox(height: 32),

                // --- Indicateur de chargement ---
                SizedBox(
                  width: 220,
                  child: Column(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: _progress,
                          minHeight: 6,
                          backgroundColor: StreetPhareTheme.surface,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            StreetPhareTheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _statusMessage,
                        style: TextStyle(
                          color: StreetPhareTheme.textSecondary,
                          fontSize: 13,
                        ),
                        textAlign: TextAlign.center,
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
  }
}

// ============================================================================
// Bridge tutoriel → MapScreen (premier démarrage uniquement)
// ============================================================================

/// Widget intermédiaire affiché lors du premier démarrage.
///
/// Il affiche le [TutorialScreen] en mode `isFirstLaunch = true`.
/// Lorsque l'utilisateur ferme le tutoriel ("Passer" ou "Terminer"),
/// [TutorialStore.markTutorialSeen] est appelé et on redirige
/// automatiquement vers [MapScreen].
class _TutorialThenMapBridge extends StatefulWidget {
  const _TutorialThenMapBridge();

  @override
  State<_TutorialThenMapBridge> createState() => _TutorialThenMapBridgeState();
}

class _TutorialThenMapBridgeState extends State<_TutorialThenMapBridge> {
  @override
  void initState() {
    super.initState();
    // On pousse le TutorialScreen immédiatement après le premier build.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showTutorial());
  }

  Future<void> _showTutorial() async {
    if (!mounted) return;
    // Attend que l'utilisateur ferme le tutoriel (pop).
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const TutorialScreen(isFirstLaunch: true),
      ),
    );
    // Une fois le tutoriel fermé, on navigue vers MapScreen.
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const MapScreen()),
    );
  }

  /// Fond neutre pendant la transition (pas de flash blanc/noir).
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: StreetPhareTheme.background,
      body: Center(
        child: CircularProgressIndicator(
          valueColor: AlwaysStoppedAnimation<Color>(StreetPhareTheme.primary),
        ),
      ),
    );
  }
}

// ============================================================================
// Bridge StartScreen → MapScreen (tout premier lancement)
// ============================================================================

/// Widget intermédiaire affiché lors du tout premier lancement.
///
/// Il affiche le [StartScreen] pour le choix de la langue.
/// Lorsque l'utilisateur clique sur "Commencer",
/// [StartScreen] redirige automatiquement vers [MapScreen].
class _StartScreenBridge extends StatefulWidget {
  const _StartScreenBridge();

  @override
  State<_StartScreenBridge> createState() => _StartScreenBridgeState();
}

class _StartScreenBridgeState extends State<_StartScreenBridge> {
  @override
  void initState() {
    super.initState();
    // On pousse le StartScreen immédiatement après le premier build.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showStartScreen());
  }

  Future<void> _showStartScreen() async {
    if (!mounted) return;
    // Attend que l'utilisateur ferme le StartScreen (pop).
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const StartScreen(),
      ),
    );
    // Une fois le StartScreen fermé, on navigue vers MapScreen.
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const MapScreen()),
    );
  }

  /// Fond neutre pendant la transition (pas de flash blanc/noir).
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: StreetPhareTheme.background,
      body: Center(
        child: CircularProgressIndicator(
          valueColor: AlwaysStoppedAnimation<Color>(StreetPhareTheme.primary),
        ),
      ),
    );
  }
}

// ============================================================================
// Logo placeholder
// ============================================================================

/// Placeholder pour le logo de StreetPhare.
///
/// Pour le MVP, on utilise un cercle ambré stylisé évoquant un
/// lampadaire. Remplaçable par une image `Image.asset('assets/logo.png')`
/// lorsque les assets seront disponibles.
class _LogoPlaceholder extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 120,
      height: 120,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [StreetPhareTheme.primary, StreetPhareTheme.accent],
        ),
        boxShadow: [
          BoxShadow(
            color: StreetPhareTheme.primary.withValues(alpha: 0.5),
            blurRadius: 30,
            spreadRadius: 4,
          ),
        ],
      ),
      child: const Icon(
        Icons.lightbulb_outline,
        size: 60,
        color: Colors.white,
      ),
    );
  }
}
